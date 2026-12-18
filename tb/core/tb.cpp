// tb/core: the core alone (rtl/core/core.sv) against HSoC's model (D1),
// compared at every retired instruction: its address, then the eight
// registers, the status flags, DF and ID, and the x87's state (but FCS and FDS) after each clock that ends with a whole
// instruction retired (an instruction's micro-ops may retire over two
// clocks). The program is a flat binary at address 0 that ends at `jmp $`
// (tools/random_program.py) or HLT at CPL 0 (h86's programs; with external
// events, the HLT after testlib's OUT 84h: the others are run, and an event
// wakes the core). The core reads its code and reads and writes
// its data through the i486 bus, behind which is a copy of the memory
// (bus_slave.h); the model has a copy of its own. So with the 64 K ports:
// the bus slave's and the model's, each a byte a port, a read adding one to
// it. The data cache is write-back (D22): memory as the program sees it is
// the bus's with the bytes stored into the cache, in lines still there, and
// not written on the bus since (`cached` and `evicted`, from the cache's
// write pipeline), and those of lines that have left, until the bus writes
// them (`leaving`: a dirty byte lost when its line leaves is caught at the
// end). When the core reaches the end, the bench runs on until every store
// is in the cache or written and compares the two memories, so seen, and
// the two port spaces.
// RDTSC reads the caller's counter in the model: it is given the value the
// core's RDTSC retired with (EAX's and EDX's micro-ops, as they retire),
// checked to be a sample of the core's counter taken since the previous one
// (HSoC's check).
// External events (external_events.h: HPRO_IRQ=SEED, or the program's
// requests): when the core takes one, the model is given it (its pin) at the
// same boundary: before the instruction the core delivers it at, or, within a
// REP string, at the element where the core's ECX stands; and one the model
// could take must be taken within 16 instructions.
// A transcendental instruction's results (D78) are accepted within an ulp of
// the model's, and each of a general operand's must be the truth rounded by
// RC, with C1 its direction where that is known (x87_truth.h): the results
// its micro-ops commit are then copied into the model's registers, and its C1
// into the model's status word, so the two stay in step (HSoC's testbench
// copies them so).
// An instruction that faults keeps the stores its micro-ops committed before the fault, as on x86 (its registers
// are as before it; a restart writes them again): the model, whose log drops them, is given them before it steps
// the fault (`unfinished`, read from the store queue as they retire). A page walk's restart is no fault: the
// instruction ends, the model's step. A REP string's elements are the model's
// steps: their stores its own.
//
// usage: Vcore PROGRAM.bin [BUS_SEED [TSC]]   (exit 0 when the core reaches the end in step with the model; the
// seed chooses the bus's waits, bursts and BOFF#: 0, the default, is the fastest bus; TSC, the counter after
// reset, 0 by default: a value below a wrap of its low half tests RDTSC's two reads)
#include "Vcore.h"
#include "Vcore___024root.h"
#include "bus_slave.h"
#include "external_events.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <vector>
extern "C" {
#include "../../model/model.h"
#include "x87_truth.h"
}

// hpro_pkg's register numbers the bench reads
enum { CONTROL = 10, CR0 = 11, CR2 = 12, CR3 = 13, GDT_BASE = 14, GDT_LIMIT = 15, IDT_BASE = 16, IDT_LIMIT = 17,
       SELECTOR = 18, TASK_SELECTOR = 25, DR0 = 28, DR6 = 32, DR7 = 33, TR3 = 34, X87_NAME = 39 };
enum { X87_WORD_BITS = 108 };   // hpro_pkg's x87_word_t: an x87 value in its low 80 bits
static const size_t MEMORY_BYTES = 1 << 24;   // (HSoC's CPU bench's: stage B's segments reach 202000h, E's window 600000h)
static std::vector<uint8_t> core_memory(MEMORY_BYTES), model_memory(MEMORY_BYTES);
static std::vector<int> cached(MEMORY_BYTES, -1);   // a byte stored into the data cache, its line there, not on the bus since
static std::vector<int> leaving(MEMORY_BYTES, -1);  // such a byte whose line has left the cache, on its way to the bus
static const size_t PORT_BYTES = 1 << 16;
static std::vector<uint8_t> core_ports(PORT_BYTES), model_ports(PORT_BYTES);

static uint32_t read_bytes(const std::vector<uint8_t> &memory, uint32_t address, int bytes) {
    uint32_t value = 0;
    for (int k = 0; k < bytes; k++)
        value |= (uint32_t)(address + k < memory.size() ? memory[address + k] : 0) << (8 * k);
    return value;
}
static uint32_t model_read(void *, uint32_t address, int bytes) { return read_bytes(model_memory, address, bytes); }
static void model_write(void *, uint32_t address, int bytes, uint32_t value) {
    for (int k = 0; k < bytes; k++)
        if (address + k < model_memory.size()) model_memory[address + k] = (uint8_t)(value >> (8 * k));
}
static uint32_t read_port(void *, uint16_t port, int bytes) {
    uint32_t value = 0;
    for (int k = 0; k < bytes; k++) value |= (uint32_t)model_ports[(port + k) & (PORT_BYTES - 1)]++ << (8 * k);
    return value;
}
static void write_port(void *, uint16_t port, int bytes, uint32_t value) {
    for (int k = 0; k < bytes; k++) model_ports[(port + k) & (PORT_BYTES - 1)] = (uint8_t)(value >> (8 * k));
}
static ExternalEvents events;
static int acknowledge(void *) { return events.vector; }   // (INTR's, as the core's INTA pair read it)

static bool is_rdtsc(uint32_t address) {
    return read_bytes(model_memory, address, 2) == 0x310F;
}

// an instruction's prefixes: whether LOCK and REP (F2h or F3h) are among them; the address past them
static uint32_t past_prefixes(uint32_t address, bool &lock, bool &repeat) {
    lock = repeat = false;
    for (;; address++) {
        uint8_t byte = (uint8_t)read_bytes(model_memory, address, 1);
        if (byte == 0xF0) lock = true;
        else if (byte == 0xF2 || byte == 0xF3) repeat = true;
        else if (byte != 0x66 && byte != 0x67 && byte != 0x26 && byte != 0x2E && byte != 0x36 && byte != 0x3E &&
                 byte != 0x64 && byte != 0x65) return address;
    }
}
// a locked instruction (LOCK on the i486's lockable forms, or XCHG with memory; LOCK elsewhere is ignored, as
// the model ignores it): the bus must show a locked sequence for each
static bool is_locked(uint32_t address) {
    bool lock, repeat;
    uint32_t at = past_prefixes(address, lock, repeat);
    unsigned byte = read_bytes(model_memory, at, 1), next = read_bytes(model_memory, at + 1, 1);
    bool two_byte = byte == 0x0F;
    unsigned opcode = two_byte ? next : byte, modrm = read_bytes(model_memory, at + 1 + two_byte, 1);
    unsigned reg = modrm >> 3 & 7;
    if (modrm >> 6 == 3) return false;             // (a register form)
    if (!two_byte && (opcode == 0x86 || opcode == 0x87)) return true;
    bool lockable = two_byte ? opcode == 0xAB || opcode == 0xB3 || opcode == 0xBB || (opcode & 0xFE) == 0xC0
                               || (opcode & 0xFE) == 0xB0 || (opcode == 0xBA && reg > 4)
                             : (opcode < 0x40 && (opcode & 6) == 0 && (opcode >> 3 & 7) != 7)
                               || ((opcode & 0xFC) == 0x80 && reg != 7) || ((opcode & 0xFE) == 0xF6 && (reg >> 1) == 1)
                               || ((opcode & 0xFE) == 0xFE && (reg >> 1) == 0);
    return lock && lockable;
}
// each GDT descriptor's accessed bit, in the model's memory: a segment load that sets one does so
// with a locked read-modify-write (spec §2), a locked sequence on the bus
static std::vector<bool> accessed_descriptors(uint32_t gdt_base, uint16_t gdt_limit) {
    std::vector<bool> accessed;
    for (uint32_t offset = 8; offset + 7 <= gdt_limit; offset += 8)
        accessed.push_back(read_bytes(model_memory, gdt_base + offset + 4, 4) >> 8 & 1);
    return accessed;
}
// the segment register an instruction loads from the GDT (MOV Sreg, POP Sreg, LDS, LES, LFS, LGS, LSS), else -1
static int loaded_segment(uint32_t address) {
    bool lock, repeat;
    uint32_t at = past_prefixes(address, lock, repeat);
    uint8_t byte = (uint8_t)read_bytes(model_memory, at, 1), next = (uint8_t)read_bytes(model_memory, at + 1, 1);
    if (byte == 0x8E) return next >> 3 & 7;
    if (byte == 0x07 || byte == 0x17 || byte == 0x1F) return byte >> 3;
    if (byte == 0xC4 || byte == 0xC5) return byte == 0xC4 ? 0 : 3;
    if (byte == 0x0F && (next == 0xA1 || next == 0xA9)) return next >> 3 & 7;
    if (byte == 0x0F && (next == 0xB2 || next == 0xB4 || next == 0xB5)) return next & 7;
    return -1;
}
// an instruction that loads CS's descriptor: a far JMP or CALL, RETF, IRET, INT n, INT 3, and INTO with OF set
static bool loads_code_segment(uint32_t address, bool overflow) {
    bool lock, repeat;
    uint32_t at = past_prefixes(address, lock, repeat);
    unsigned byte = read_bytes(model_memory, at, 1), reg = read_bytes(model_memory, at + 1, 1) >> 3 & 7;
    return byte == 0xEA || byte == 0x9A || byte == 0xCA || byte == 0xCB || byte == 0xCF || byte == 0xCC
        || byte == 0xCD || (byte == 0xCE && overflow) || (byte == 0xFF && (reg == 3 || reg == 5));
}
// LTR (0F 00 /3): it sets its TSS descriptor's busy bit with a locked read-modify-write
static bool loads_task(uint32_t address) {
    bool lock, repeat;
    uint32_t at = past_prefixes(address, lock, repeat);
    return read_bytes(model_memory, at, 2) == 0x000F && (read_bytes(model_memory, at + 2, 1) >> 3 & 7) == 3;
}
// a REP string instruction: the core retires it once, the model steps it an element at a time
static bool is_repeated_string(uint32_t address) {
    bool lock, repeat;
    uint8_t byte = (uint8_t)read_bytes(model_memory, past_prefixes(address, lock, repeat), 1);
    return repeat && ((byte >= 0x6C && byte <= 0x6F) || (byte >= 0xA4 && byte <= 0xA7) || (byte >= 0xAA && byte <= 0xAF));
}

// a transcendental instruction (D9 F0-F3, F9, FB, FE, FF: F2XM1, FYL2X, FPTAN, FPATAN, FYL2XP1, FSINCOS, FSIN,
// FCOS), its results within an ulp of the host's (D78): its second byte, else 0
static uint32_t transcendental(uint32_t address) {
    bool lock, repeat;
    uint32_t at = past_prefixes(address, lock, repeat);
    uint32_t modrm = read_bytes(model_memory, at + 1, 1);
    bool is = read_bytes(model_memory, at, 1) == 0xD9 && (modrm <= 0xF3 && modrm >= 0xF0 || modrm == 0xF9 ||
                                                          modrm == 0xFB || modrm == 0xFE || modrm == 0xFF);
    return is ? modrm : 0;
}
// the truths a transcendental's results must round, in the order its micro-ops commit them (FSIN's, FCOS's,
// FSINCOS's cosine and sine, FPTAN's 1.0, exact, and tangent, FPATAN's of y = ST(1) over x = ST(0), F2XM1's,
// FYL2X's and FYL2XP1's of y = ST(1) and x = ST(0)), and the result whose rounding is C1; none for an operand not
// a normal number below 2^63 (FPATAN's, F2XM1's and the logarithms': special)
struct Truths { std::vector<int> functions; size_t c1_result; };   // (a truth_function, or EXACT)
enum { EXACT = -1 };
static Truths truths(uint32_t modrm, reg80 x, reg80 y) {
    if (modrm == 0xF3) return arctangent_special(y, x) ? Truths{{}, 0} : Truths{{TRUTH_ARCTANGENT}, 0};
    if (modrm == 0xF0) return exponential_special(x) ? Truths{{}, 0} : Truths{{TRUTH_EXPONENTIAL}, 0};
    if (modrm == 0xF1 || modrm == 0xF9) {
        bool plus_one = modrm == 0xF9;
        return logarithm_special(y, x, plus_one) ? Truths{{}, 0}
             : Truths{{plus_one ? TRUTH_LOGARITHM_PLUS_ONE : TRUTH_LOGARITHM}, 0};
    }
    int e = (x.se & 0x7FFF) - 16383;
    if (!(x.m >> 63) || (x.se & 0x7FFF) == 0 || (x.se & 0x7FFF) == 0x7FFF || e >= 63) return {{}, 0};
    if (modrm == 0xFE) return {{TRUTH_SINE}, 0};
    if (modrm == 0xFF) return {{TRUTH_COSINE}, 0};
    if (modrm == 0xFB) return {{TRUTH_COSINE, TRUTH_SINE}, 0};
    if (modrm == 0xF2) return {{EXACT, TRUTH_TANGENT}, 1};
    return {{}, 0};
}
// two x87 values' distance in ulps (the same sign; else past any tolerance)
static uint64_t ulps(const uint8_t x[10], const uint8_t y[10]) {
    if ((x[9] ^ y[9]) >> 7) return ~0ull;
    auto ordinal = [](const uint8_t v[10]) {
        uint64_t m; memcpy(&m, v, 8);
        return (__int128)((v[9] & 0x7F) << 8 | v[8]) << 63 | (m & ~(1ull << 63));
    };
    __int128 d = ordinal(x) - ordinal(y);
    if (d < 0) d = -d;
    return d >> 64 ? ~0ull : (uint64_t)d;              // (past 2^64 ulps: past any tolerance)
}

// the model's status flags in the core's order, {OF, SF, ZF, AF, PF, CF}
static unsigned model_flags(uint32_t eflags) {
    return ((eflags >> 11 & 1) << 5) | ((eflags >> 7 & 1) << 4) | ((eflags >> 6 & 1) << 3) |
           ((eflags >> 4 & 1) << 2) | ((eflags >> 2 & 1) << 1) | (eflags & 1);
}

// ... and its decoded flags in the core's decoded_flags_t, {RF, ID, IOPL, IF, TF, DF}
static unsigned model_decoded_flags(uint32_t eflags) {
    return ((eflags >> 16 & 1) << 6) | ((eflags >> 21 & 1) << 5) | ((eflags >> 12 & 3) << 3) | ((eflags >> 9 & 1) << 2)
         | ((eflags >> 8 & 1) << 1) | (eflags >> 10 & 1);
}

// a segment register's hidden part on the core (core.sv's descriptors: descriptor_t, ES first)
// a segment's hidden part as the core keeps it (6: TR's)
static uint32_t descriptor_high(Vcore___024root *root, int s) {
    return s == 6 ? root->core__DOT__task_descriptor >> 32 : root->core__DOT__descriptors[2 * s + 1];
}
static uint32_t descriptor_low(Vcore___024root *root, int s) {
    return s == 6 ? (uint32_t)root->core__DOT__task_descriptor : root->core__DOT__descriptors[2 * s];
}

// the x87's state on the core, as FNSAVE would store it (the model's fpu_t): ST(0) to ST(7) from the stack's
// names, the tag word from the empty slots and the values' classes, the status word as FNSTSW reads it
struct X87State { uint16_t control, status, tag, fop, fcs, fds; uint32_t fip, fdp; uint8_t st[8][10]; };
// a full register's tag: valid 0, zero 1, special 2 (a denormal, an infinity, a NaN, an unsupported encoding)
static unsigned tag_of(uint64_t significand, unsigned exponent) {
    return exponent == 0 && significand == 0 ? 1 : exponent == 0 || exponent == 0x7FFF || !(significand >> 63) ? 2 : 0;
}
static uint64_t bits(const uint32_t *words, int low, int count) {   // a field of a wide value (count <= 64)
    uint64_t value = 0;
    for (int b = 0; b < count; b++) value |= (uint64_t)(words[(low + b) / 32] >> ((low + b) % 32) & 1) << b;
    return value;
}
static X87State core_x87(Vcore___024root *root) {
    X87State x;
    uint64_t stack = root->core__DOT__architectural_stack;   // {top, names[7:0], empty[7:0]}
    unsigned top = (unsigned)(stack >> 32 & 7), empty = (unsigned)(stack & 0xFF);
    const uint32_t *file = root->core__DOT__architectural_x87.data();   // x87_word_t [24:0], a value low
    x.control = (uint16_t)root->core__DOT__architectural[CONTROL];
    x.status = (uint16_t)root->core__DOT__status_word;              // (TOP, ES and B in it)
    x.fip = root->core__DOT__architectural_fip;
    x.fdp = root->core__DOT__architectural_fdp;
    x.fop = root->core__DOT__architectural_fop;
    x.fcs = root->core__DOT__architectural_fcs;
    x.fds = root->core__DOT__architectural_fds;
    x.tag = 0;
    for (unsigned slot = 0; slot < 8; slot++) {
        unsigned name = (unsigned)(stack >> (8 + 3 * slot) & 7);
        uint64_t significand = bits(file, X87_WORD_BITS * (int)name, 64);
        unsigned exponent = (unsigned)bits(file, X87_WORD_BITS * (int)name + 64, 15);
        unsigned tag = empty >> slot & 1 ? 3 : tag_of(significand, exponent);
        x.tag |= (uint16_t)(tag << (2 * slot));
        uint8_t *st = x.st[(slot - top) & 7];
        for (int k = 0; k < 8; k++) st[k] = (uint8_t)(significand >> (8 * k));
        uint64_t high = bits(file, X87_WORD_BITS * (int)name + 64, 16);
        st[8] = (uint8_t)high;
        st[9] = (uint8_t)(high >> 8);
    }
    return x;
}
static bool x87_agrees(const X87State &x, const fpu_t &f) {
    return x.control == f.control && x.status == f.status && x.tag == f.tag && x.fip == f.fip && x.fdp == f.fdp
        && x.fop == f.fop && x.fcs == f.fcs && x.fds == f.fds && memcmp(x.st, f.st, sizeof x.st) == 0;
}
static void print_x87(const char *who, uint16_t control, uint16_t status, uint16_t tag, uint32_t fip, uint16_t fop,
                      uint32_t fdp, uint16_t fcs, uint16_t fds, const uint8_t st[8][10]) {
    fprintf(stderr, "  %s CW %04X SW %04X TW %04X FIP %08X FOP %03X FDP %08X FCS %04X FDS %04X\n       ", who, control,
            status, tag, fip, fop, fdp, fcs, fds);
    for (int i = 0; i < 8; i++) {
        fprintf(stderr, " %02X%02X:", st[i][9], st[i][8]);
        for (int k = 7; k >= 0; k--) fprintf(stderr, "%02X", st[i][k]);
    }
    fprintf(stderr, "\n");
}

// a store's bytes as the store queue holds it (its entry, as store_queue.sv writes them: two dwords' lanes from
// its offset, the second the next page's first when it crosses one)
using Bytes = std::vector<std::pair<size_t, uint8_t>>;
static void store_bytes(Vcore___024root *root, unsigned entry, Bytes &bytes) {
    uint32_t dword = root->core__DOT__u_store_queue__DOT__dword[entry];       // (address bits 31:2)
    uint64_t frames = root->core__DOT__u_store_queue__DOT__frame[entry];      // (two page numbers, 20 bits each)
    unsigned lanes = root->core__DOT__u_store_queue__DOT__lanes[entry];
    uint64_t placed = root->core__DOT__u_store_queue__DOT__store_data[entry]
                      << (8 * root->core__DOT__u_store_queue__DOT__offset[entry]);
    bool crosses = root->core__DOT__u_store_queue__DOT__crosses >> entry & 1;
    for (int k = 0; k < 8; k++) {
        if (!(lanes >> k & 1)) continue;
        uint64_t address = k < 4 ? (frames & 0xFFFFF) << 12 | (dword & 0x3FF) << 2 | k
                         : crosses ? (frames >> 20) << 12 | (k - 4)
                         : (frames & 0xFFFFF) << 12 | ((dword + 1) & 0x3FF) << 2 | (k - 4);
        bytes.push_back({(size_t)address & (MEMORY_BYTES - 1), (uint8_t)(placed >> (8 * k))});
    }
}

// memory as the program on the core sees it: the bus's, with the bytes the data cache holds dirty
static std::vector<uint8_t> core_view() {
    std::vector<uint8_t> view = core_memory;
    for (size_t a = 0; a < MEMORY_BYTES; a++)
        if (cached[a] >= 0) view[a] = (uint8_t)cached[a];
    return view;
}
// ... against the model's, but for the bytes stored since the model's last step (the oldest instruction's own,
// when its micro-ops retire over more than a clock)
// the first byte at which memory differs from the model's, but those `stored`; -1 when it agrees
static long disagreement(const std::vector<size_t> &stored) {
    std::vector<uint8_t> view = core_view();
    for (size_t a : stored) view[a] = model_memory[a];
    for (size_t a = 0; a < view.size(); a++) if (view[a] != model_memory[a]) return (long)a;
    return -1;
}

int main(int argc, char **argv) {
    const bool trace = getenv("HPRO_TRACE") != nullptr;   // each instruction's clock and address as it retires
    const bool to_shutdown = getenv("HPRO_TO_SHUTDOWN") != nullptr;   // a shutdown in step with the model's ends
                                                                       // the program (h86's lockstep ones)
    const bool verdict_kept = getenv("HPRO_VERDICT") != nullptr;   // a self-checking program's OUT 84h (HSoC's
                                                                     // testlib): 0 when it passed
    if (argc < 2 || argc > 4) { fprintf(stderr, "usage: %s PROGRAM.bin [BUS_SEED [TSC]]\n", argv[0]); return 2; }
    BusSlave bus;
    bus.choose(argc >= 3 ? (unsigned)strtoul(argv[2], nullptr, 0) : 0);
    FILE *f = fopen(argv[1], "rb");
    if (!f) { perror(argv[1]); return 2; }
    size_t size = fread(core_memory.data(), 1, core_memory.size(), f);
    fclose(f);
    (void)size;
    model_memory = core_memory;
    for (size_t p = 0; p < PORT_BYTES; p++) core_ports[p] = (uint8_t)(p * 37 + 11);
    model_ports = core_ports;

    model_t m;
    m.bus = (bus_t){nullptr, model_read, model_write, read_port, write_port, acknowledge};
    model_reset(&m, 0);
    if (getenv("HPRO_IRQ")) events.seed(strtoul(getenv("HPRO_IRQ"), nullptr, 0));
    struct Owed { int kind; unsigned long at; };   // an event the core took (the clock it took it in), for the
    std::deque<Owed> owed_events;                  // model at its delivery: the retirements this testbench sees
                                                   // then commit, a clock after retiring, so are older; a delivery
                                                   // retires before the next is taken, seen in the same clock

    Vcore core;
    core.bus_rdy_n = core.bus_brdy_n = core.bus_ken_n = core.bus_boff_n = 1;
    core.reset = 1;
    for (int k = 0; k < 2; k++) { core.clk = 0; core.eval(); core.clk = 1; core.eval(); }
    core.reset = 0;
    if (argc == 4) core.rootp->core__DOT__tsc = strtoull(argv[3], nullptr, 0);

    unsigned long clocks = 0, instructions = 0, since_retirement = 0, locked = 0;   // (locked: locked instructions
                                                                                     // run, accessed bits set)
    const int DRAIN_CLOCKS = 100000;               // the end's wait for every store in memory
    unsigned long walk_locks = 0;                  // page walks' locked read-modify-writes (an A or D bit set)
    unsigned long flushes = 0;                     // redirects at retirement (mispredicts)
    unsigned long refetches = 0;                   // ... that start fetch again (not resteered when they executed)
    std::vector<size_t> stored;                    // the bytes stored since the model's last step
    Bytes unfinished;                              // the stores of an instruction not ended, as they retire ...
    bool trap_owed = false, trap_taken = false;   // a debug trap the model delivered and the core is yet to;
    bool debug_taken_before = false;               // the core took one since the bench's last step (M6f)
    Bytes kept_stores;                             // ... and of one that faulted: the model's before its step
    unsigned retiring_stores = 0;                  // the core's retiring micro-ops that are stores
    uint64_t rdtsc_value = 0, last_tsc = 0;        // the retiring RDTSC's EDX:EAX; the last one's
    std::vector<std::vector<uint8_t>> results;     // the x87 values the retiring instruction's micro-ops wrote
    bool c1 = false, kept = false, faulted = false;   // ... its C1 (a round-up, a stack fault's overflow); whether
                                                      // it was kept (an unmasked exception's: it wrote nothing);
                                                      // whether it was a stack fault (its values the indefinite)
    bool underflow = false;                           // ... whether it raised UE
    bool draining = false;                         // at the end: until the last stores are written
    bool verdict_end = false;                      // ... at a verdict's HLT, with external events: at once
    bool shut_down = false;                        // ... a shutdown's
    unsigned long drained = 0;
    unsigned long rest_for = 0;                  // clocks at rest (halted or shut down) since the last retirement
    bool rested = false;                           // at rest the clock before
    unsigned long rest_cycles = 0;                 // the bus's special cycles as the core came to rest
    bool model_shut_down = false;                  // the model stepped to the core's shutdown
    for (;;) {
        core.clk = 0;
        bool intr_pin, nmi_pin;
        events.clock(clocks, intr_pin, nmi_pin);
        core.intr = intr_pin;
        core.nmi = nmi_pin;
        core.eval();
        // what this clock does, seen before its edge: the bus slave's pins for it
        bus.inta_vector = events.vector;
        if (bus.clock(core, core_memory, core_ports)) {
            fprintf(stderr, "%s: the bus at clock %lu (model EIP %08X)\n", argv[1], clocks, m.eip);
            return 1;
        }
        // the bytes stored this clock: on the bus (no longer the cache's alone, unless the cache has had a newer
        // store since: a locked store's write reaches the bus after the stores behind it hit the line), or into
        // the cache; and a line leaving the cache (its dirty bytes on their way to the bus, or lost)
        for (size_t a : bus.written) {
            if (cached[a] == core_memory[a]) cached[a] = -1;
            if (leaving[a] == core_memory[a]) leaving[a] = -1;
            stored.push_back(a);
        }
        bus.written.clear();
        auto *root = core.rootp;
        // (a line past memory, which the bus aliases, is a wrong path's fill: its leaving is no byte's here)
        if (size_t line = root->core__DOT__u_data_memory__DOT__u_cache__DOT__evicted_line;
            root->core__DOT__u_data_memory__DOT__u_cache__DOT__evicted && line * 16 < MEMORY_BYTES)
            for (int k = 0; k < 16; k++)
                if (int &byte = cached[line * 16 + k]; byte >= 0) { leaving[line * 16 + k] = byte; byte = -1; }
        if (root->core__DOT__u_data_memory__DOT__u_cache__DOT__cached)
            for (int k = 0; k < 8; k++)
                if (root->core__DOT__u_data_memory__DOT__u_cache__DOT__cached_lanes >> k & 1) {
                    size_t a = ((size_t)root->core__DOT__u_data_memory__DOT__u_cache__DOT__cached_dword * 4 + k)
                               & (MEMORY_BYTES - 1);
                    cached[a] = (int)(root->core__DOT__u_data_memory__DOT__u_cache__DOT__cached_data >> (8 * k) & 0xFF);
                    stored.push_back(a);
                }
        // (the model has run exactly the instructions older than the one at the head; that one's own stores
        // may be in memory too, when its micro-ops retire over more than a clock. A debug trap's delivery the
        // model has made and the core is making, its page walks at the head, isn't checked: its stores are in
        // the model's memory already)
        if (long a = bus.head_access && !trap_owed ? disagreement(stored) : -1; a >= 0) {
            fprintf(stderr, "%s: an access at the head at clock %lu without the older stores in memory (model EIP "
                    "%08X; at %05lX: core %02X, model %02X)\n", argv[1], clocks, m.eip, a, core_view()[a],
                    model_memory[a]);
            return 1;
        }
        core.eval();
        unsigned retired = core.retired, last = core.retired_last;   // (in order: 0, 1, 3 or 7)
        unsigned retired_stores = retiring_stores;   // (the core's retirement, registered: `retired`)
        retiring_stores = root->core__DOT__retire_store;
        // the external events, with the bus slave's pins for this clock in: INTR's INTA pair answered; a program's
        // request; the core taking one (its kind the one raised: INTR acknowledged, or NMI), owed to the model at
        // its delivery
        // (at rest: once its special cycle, halt's or shutdown's, has run, and only then INTA's)
        bool resting = core.halted || core.shutdown;
        if (resting && !rested) rest_cycles = bus.halts + bus.shutdowns;
        rested = resting;
        if (resting && (bus.inta_answered || root->core__DOT__external_taken)
            && bus.halts + bus.shutdowns == rest_cycles) {
            fprintf(stderr, "%s: an event taken at rest at clock %lu before the special cycle\n", argv[1], clocks);
            return 1;
        }
        if (bus.inta_answered) events.inta_done();
        if (bus.io_wrote && bus.io_dword == ExternalEvents::IRQ_PORT / 4) events.ask(clocks, bus.io_value);
        trap_taken = trap_taken || debug_taken_before;   // (a #DB taken last clock: this clock's commit can be
        debug_taken_before = root->core__DOT__debug_taken;   // the instruction before it)
        if (root->core__DOT__external_taken) {
            int kind = root->core__DOT__inta_done ? ExternalEvents::INTR : ExternalEvents::NMI;
            if (!(kind == ExternalEvents::INTR ? events.intr_raised && events.acknowledged : events.nmi_raised)) {
                fprintf(stderr, "%s: the core took %s at clock %lu, not raised\n", argv[1],
                        kind == ExternalEvents::INTR ? "INTR" : "NMI", clocks);
                return 1;
            }
            if (trace) fprintf(stderr, "clock %lu: takes %s%s\n", clocks, kind == ExternalEvents::INTR ? "INTR" : "NMI",
                               core.halted ? " (halted)" : core.shutdown ? " (shut down)" : "");
            owed_events.push_back({kind, clocks});
            events.took(clocks, kind);
        }
        uint32_t eips[3] = {core.retired_eip[0], core.retired_eip[1], core.retired_eip[2]};
        uint32_t values[3] = {root->core__DOT__commit_value[0], root->core__DOT__commit_value[1],
                              root->core__DOT__commit_value[2]};
        uint32_t destinations = root->core__DOT__commit_destination;   // three register_t: {valid, number[5:0], high_byte}
        uint32_t x87_values[(3 * X87_WORD_BITS + 31) / 32];             // three x87_word_t (a value low)
        memcpy(x87_values, root->core__DOT__commit_x87_value.data(), sizeof x87_values);
        uint64_t raised = root->core__DOT__commit_raised;              // three x87_raised_t, 14 bits each
        unsigned commit_kept = root->core__DOT__commit_kept;
        unsigned store_entry = root->core__DOT__u_store_queue__DOT__committed;   // (`retired`'s stores commit now)
        bool flushing = root->core__DOT__flush;
        // (a page walk's flush is no fault: its instruction is fetched again and ends, a whole step of the
        // model's, which makes its stores and their walks' dirty bits itself)
        bool faulting = flushing && !root->core__DOT__commit_page_walk;
        flushes += flushing;
        refetches += root->core__DOT__flush_fetch;
        walk_locks += root->core__DOT__u_data_memory__DOT__table_push;
        core.clk = 1;
        core.eval();
        clocks++;

        if (draining) {
            if (!core.stores_written && !verdict_end) {
                // (a WBINVD's sweep may still run: a cache all dirty is 1024 write-backs of four bus writes)
                if (++drained > DRAIN_CLOCKS) {
                    fprintf(stderr, "%s: the stores not written %d clocks after the end\n", argv[1], DRAIN_CLOCKS);
                    return 1;
                }
                continue;
            }
            // (a verdict's end compares at once: a line's write-back may still be on its way, its bytes the
            // memory's; otherwise every one has been written, or was lost)
            std::vector<uint8_t> view = core_view();
            for (size_t a = 0; a < MEMORY_BYTES; a++)
                if (leaving[a] >= 0 && verdict_end) view[a] = (uint8_t)leaving[a];
                else if (leaving[a] >= 0) {
                    fprintf(stderr, "%s: the write-back of %05zX lost\n", argv[1], a);
                    return 1;
                }
            for (size_t a = 0; a < MEMORY_BYTES; a++)
                if (view[a] != model_memory[a]) {
                    fprintf(stderr, "%s: memory at %05zX: core %02X, model %02X\n", argv[1], a, view[a],
                            model_memory[a]);
                    return 1;
                }
            for (size_t p = 0; p < PORT_BYTES; p++)
                if (core_ports[p] != model_ports[p]) {
                    fprintf(stderr, "%s: port %04zX: core %02X, model %02X\n", argv[1], p, core_ports[p], model_ports[p]);
                    return 1;
                }
            if (bus.locks != locked + walk_locks) {
                fprintf(stderr, "%s: %lu locked instructions and %lu page walks' writes, %lu locked sequences on the bus\n",
                        argv[1], locked, walk_locks, bus.locks);
                return 1;
            }
            uint32_t verdict = 0, untouched = 0;   // (never written: as the ports start)
            for (int k = 0; k < 4; k++) {
                verdict |= (uint32_t)model_ports[0x84 + k] << (8 * k);
                untouched |= (uint32_t)(uint8_t)((0x84 + k) * 37 + 11) << (8 * k);
            }
            // (a program whose end is a shutdown says so first: OUT 86h, EAX 5Dh, as HSoC's runner takes it; or
            // it is run to its HLT or shutdown, in step with the model's, as HSoC's H86_LOCKSTEP are)
            bool shutdown_said = model_ports[0x86] == 0x5D;
            if (shut_down ? !(shutdown_said || to_shutdown) : shutdown_said) {
                fprintf(stderr, "%s: %s\n", argv[1], shut_down ? "an unexpected shutdown" : "no shutdown, expected");
                return 1;
            }
            if (verdict_kept && !shut_down && verdict != 0 && verdict != untouched) {
                fprintf(stderr, "%s: the program reported its check %u failed\n", argv[1], verdict);
                return 1;
            }
            printf("%s: passed (%lu instructions, %lu clocks, %lu flushes, %lu refetching; bus: %lu cycles, "
                   "%lu line reads, %lu uncached reads, %lu I/O cycles, %lu locked sequences, %lu BOFF#; %lu external "
                   "events taken of %lu raised, %lu INTA pairs, %lu halts)\n", argv[1],
                   instructions, clocks, flushes, refetches, bus.cycles,
                   bus.lines, bus.uncached, bus.ios, bus.locks, bus.boffs, events.taken, events.raised, bus.inta_pairs,
                   bus.halts);
            return 0;
        }
        // (a fault: the instruction not ended keeps what it stored, its micro-ops that retire with the flush too)
        auto keep_unfinished = [&] {
            kept_stores.insert(kept_stores.end(), unfinished.begin(), unfinished.end());
            unfinished.clear();
        };
        auto give_kept = [&] {                     // (to the model, before it steps the fault)
            for (auto [a, value] : kept_stores) model_memory[a] = value;
            kept_stores.clear();
        };
        if (!retired) {
            if (faulting) keep_unfinished();
            if (core.shutdown && !model_shut_down) {   // a shutdown, as the model's at its instruction
                give_kept();
                if (model_step(&m) != STEP_SHUTDOWN) {
                    fprintf(stderr, "%s: the core shut down at %08X, the model didn't\n", argv[1], m.eip);
                    return 1;
                }
                model_shut_down = true;
            }
            if (core.shutdown && (!events.enabled || model_ports[0x86] == 0x5D)) {   // the end (none can wake it,
                draining = shut_down = true;                                           // or the program says so)
                continue;
            }
            if (resting) since_retirement = 0;     // (an event wakes it: the bench's next within DROP_AFTER)
            if (resting ? ++rest_for > 2 * ExternalEvents::DROP_AFTER : ++since_retirement > 1000) {
                fprintf(stderr, "%s: no retirement for %lu clocks at clock %lu (model EIP %08X)%s; external events "
                        "%lu taken of %lu raised, outstanding (1 INTR, 2 NMI): %d, %lu INTA pairs, %lu halts\n", argv[1],
                        since_retirement - 1, clocks, m.eip, resting ? ", at rest" : "", events.taken, events.raised,
                        events.intr_raised + 2 * events.nmi_raised, bus.inta_pairs, bus.halts);
                return 1;
            }
            continue;
        }
        since_retirement = rest_for = 0;
        model_shut_down = false;
        uint32_t eip = 0;
        bool whole = false;                        // the clock's last micro-op ends its instruction
        bool compares = true;                      // ... and the core's state is the model's step's
        for (int k = 0; k < 3 && (retired >> k & 1); k++) {
            if ((retired_stores >> k & 1) && !(commit_kept >> k & 1)) {
                if (!is_repeated_string(m.eip)) store_bytes(root, store_entry % 16, unfinished);
                store_entry++;
            }
            if (trace)
                fprintf(stderr, "  %08X: register %u value %08X\n", eips[k], destinations >> (8 * k + 1) & 63,
                        values[k]);
            if (is_rdtsc(eips[k]) && !trap_taken) {    // an RDTSC's half: EAX's micro-op, then EDX's (not a
                                                       // #DB's delivery at its address: M6f)
                unsigned number = destinations >> (8 * k + 1) & 63;
                if (number == 0) rdtsc_value = (rdtsc_value & ~0xFFFFFFFFull) | values[k];
                if (number == 2) rdtsc_value = (rdtsc_value & 0xFFFFFFFFull) | (uint64_t)values[k] << 32;
            }
            unsigned destination = destinations >> (8 * k) & 0xFF;
            unsigned number = destination >> 1 & 63;
            if (destination >> 7 && number >= X87_NAME && number < X87_NAME + 8) {   // a value name's
                std::vector<uint8_t> value(10);
                for (int b = 0; b < 80; b++) value[b / 8] |= (uint8_t)((x87_values[(X87_WORD_BITS * k + b) / 32] >> ((X87_WORD_BITS * k + b) % 32) & 1) << (b % 8));
                results.push_back(value);
            }
            c1 = c1 || (raised >> (14 * k + 6) & 1) || (raised >> (14 * k + 8) & 1);   // (round_up, condition[1])
            kept = kept || (commit_kept >> k & 1);
            faulted = faulted || (raised >> (14 * k + 11) & 1);
            underflow = underflow || (raised >> (14 * k + 4) & 1);
            whole = last >> k & 1;
            if (!whole) continue;
            eip = eips[k];
            if (trace) fprintf(stderr, "clock %lu: %08X\n", clocks, eip);
            if (trap_owed) {                           // (the model's step delivered it with the instruction before)
                trap_owed = trap_taken = false;
                stored.clear();
                unfinished.clear();
                continue;
            }
            if (eip != m.eip) {
                fprintf(stderr, "%s: instruction %lu retired at %08X, the model is at %08X\n", argv[1],
                        instructions, eip, m.eip);
                return 1;
            }
            stored.clear();
            unfinished.clear();
            // the core's pseudo instruction delivers the external event it took (at the EIP it pushes, not the
            // instruction there): the model takes it there too
            bool owed = !owed_events.empty() && clocks - 1 > owed_events.front().at;
            if (is_rdtsc(eip) && !owed && !trap_taken) {
                uint64_t now = root->core__DOT__tsc;
                if (rdtsc_value < last_tsc || rdtsc_value > now) {
                    fprintf(stderr, "%s: RDTSC at %08X gave %016llX, not between the last %016llX and the counter "
                            "%016llX\n", argv[1], eip, (unsigned long long)rdtsc_value, (unsigned long long)last_tsc,
                            (unsigned long long)now);
                    return 1;
                }
                last_tsc = m.tsc = rdtsc_value;
            }
            bool locks = is_locked(eip);
            bool repeated = is_repeated_string(eip);
            reg80 operand, dividend;                       // (a transcendental's, FPATAN's y, and its RC and UM)
            uint16_t status_before = m.fpu.status;
            memcpy(&operand, m.fpu.st[0], 10);
            memcpy(&dividend, m.fpu.st[1], 10);
            int rc = m.fpu.control >> 10 & 3;
            bool underflow_masked = m.fpu.control >> 4 & 1;
            bool overflow = m.eflags >> 11 & 1;            // (INTO's)
            uint32_t gdt_base = m.gdt_base;                // (the table as the instruction starts: LGDT's old one)
            uint16_t gdt_limit = m.gdt_limit;
            std::vector<bool> accessed = accessed_descriptors(gdt_base, gdt_limit);
            unsigned cpl = m.seg[CS].selector & 3;
            if (owed) {                                    // (within a REP string, at the element where the
                                                           // core's ECX stands)
                for (int k = 0; k < (1 << 20) && is_repeated_string(m.eip) && m.reg[1] != core.registers[1]; k++)
                    if (model_step(&m) != STEP_OK) {
                        fprintf(stderr, "%s: the model's REP string at %08X ended before ECX %08X\n", argv[1],
                                m.eip, core.registers[1]);
                        return 1;
                    }
                if (owed_events.front().kind == ExternalEvents::NMI) m.nmi = 1; else m.intr = 1;
            }
            give_kept();                                   // (after the accessed bits are read)
            step_t step;                                   // (an event's: its delivery, the core's pseudo
            do                                             // instruction's; HLT's: the model halts)
                if (step = model_step(&m); step != STEP_OK && step != STEP_EVENT
                                           && !(step == STEP_HALTED && read_bytes(model_memory, eip, 1) == 0xF4)) {
                    fprintf(stderr, "%s: the model stopped at %08X\n", argv[1], eip);
                    return 1;
                }
            while (repeated && m.eip == eip && step == STEP_OK);
            m.intr = 0;
            // a debug trap after the instruction (M6f): the model delivers it in the instruction's step, the core
            // after it, at its next boundary (unless the core took it already: a REP's batch, which the bench
            // doesn't see end); the core's state is the step's after that delivery. (An external event's step
            // leaves the model's debug_trap as it was: it delivers before the model clears it)
            if (step == STEP_EVENT && m.debug_trap && !trap_taken && !owed) trap_owed = true, compares = false;
            trap_taken = false;
            if (owed && step != STEP_EVENT) {
                fprintf(stderr, "%s: the core delivered an external event at %08X, the model didn't take it\n",
                        argv[1], eip);
                return 1;
            }
            if (owed) owed_events.pop_front();
            // an event the model could take: the core must take it within 16 instructions
            if (m.eflags & 0x200) events.arm(clocks);
            bool nmi_takeable = events.nmi_raised && !m.nmi_blocked;
            bool intr_takeable = events.intr_raised && !events.acknowledged && (m.eflags & 0x200) != 0;
            if (step == STEP_OK && !m.shadow && (nmi_takeable || intr_takeable) && ++events.waited > 16) {
                fprintf(stderr, "%s: %s pending for 16 instructions the model could take it at (the last %08X)\n",
                        argv[1], nmi_takeable ? "NMI" : "INTR", eip);
                return 1;
            }
            locked += locks && step == STEP_OK;
            // a locked sequence for each accessed bit set; and through a GDT not 4-aligned (a descriptor read in
            // the assist's long form, which sets the bit locked whether it was set or not), for a segment load, a
            // CS load, unless it faulted (its check comes before its locked read), or an event's delivery (its
            // handler's CS), two for a ring change (CS's and SS's); and for LTR, unless it faulted
            std::vector<bool> accessed_after = accessed_descriptors(gdt_base, gdt_limit);
            unsigned set = 0;                              // (a store may clear one: not counted)
            for (size_t d = 0; d < accessed.size(); d++) set += accessed_after[d] && !accessed[d];
            int segment = loaded_segment(eip);
            bool ring_change = (m.seg[CS].selector & 3) != cpl;
            locked += (gdt_base & 3) && ring_change ? 2
                    : set ? set : (gdt_base & 3) && (step == STEP_EVENT
                                                     || step == STEP_OK && (loads_code_segment(eip, overflow)
                                                                            || segment >= 0 && (m.seg[segment].selector
                                                                                                & 0xFFFC) != 0));
            locked += step == STEP_OK && loads_task(eip);
            instructions++;
            // a transcendental: its values within an ulp, the truth rounded by RC, copied into the model (in order:
            // FSINCOS's and FPTAN's pushed value first, so ST(0), then ST(1)); C1 the core's, and UE where a result
            // and the model's are an ulp apart about the smallest normal (FPATAN's: the host takes a small quotient
            // rounded alone)
            if (uint32_t modrm = transcendental(eip); modrm && !kept && !owed) {
                Truths expected = faulted ? Truths{{}, 0} : truths(modrm, operand, dividend);
                bool tiny_apart = false;                   // a result an ulp from the model's about the smallest normal
                for (size_t r = 0; r < results.size(); r++) {
                    uint8_t *st = m.fpu.st[r];
                    bool up_known = false, up = false;
                    reg80 result;
                    memcpy(&result, results[r].data(), 10);
                    bool checked = r < expected.functions.size(), exact = checked && expected.functions[r] == EXACT;
                    if (exact ? memcmp(st, results[r].data(), 10) != 0
                        : checked && (!rounds_truth(result, truth(operand, truth_function(expected.functions[r]), dividend),
                                                    rc, up_known, up, underflow_masked,
                                                    truth_exact(operand, truth_function(expected.functions[r])))
                                      || (r == expected.c1_result && up_known && c1 != up))) {
                        fprintf(stderr, "%s: instruction %lu at %08X: its result ST(%zu) %04X:%016llX (C1 %d) is not the "
                                "truth rounded by RC %d\n", argv[1], instructions, eip, r, result.se,
                                (unsigned long long)result.m, c1, rc);
                        return 1;
                    }
                    if (memcmp(st, results[r].data(), 10) != 0 && ulps(st, results[r].data()) > 1) {
                        fprintf(stderr, "%s: instruction %lu at %08X: its result ST(%zu) more than an ulp from the model's:"
                                " core %02X%02X:", argv[1], instructions, eip, r, results[r][9], results[r][8]);
                        for (int b = 7; b >= 0; b--) fprintf(stderr, "%02X", results[r][b]);
                        fprintf(stderr, ", model %02X%02X:", st[9], st[8]);
                        for (int b = 7; b >= 0; b--) fprintf(stderr, "%02X", st[b]);
                        fprintf(stderr, "\n");
                        return 1;
                    }
                    reg80 model;
                    memcpy(&model, st, 10);
                    if (memcmp(st, results[r].data(), 10) != 0 && (tiny(result, underflow_masked) || tiny(model, underflow_masked)))
                        tiny_apart = true;
                    memcpy(st, results[r].data(), 10);
                    unsigned slot = (m.fpu.status >> 11) + r & 7;   // (its tag the core's value's)
                    m.fpu.tag = (uint16_t)((m.fpu.tag & ~(3 << 2 * slot)) | tag_of(result.m, result.se & 0x7FFF) << 2 * slot);
                }
                m.fpu.status = (uint16_t)((m.fpu.status & ~(1 << 9)) | c1 << 9);
                if (tiny_apart) {                          // (UE its own result's, and ES and B by it)
                    m.fpu.status = (uint16_t)((m.fpu.status & ~0x10) | (status_before & 0x10) | underflow << 4);
                    bool pending = m.fpu.status & ~m.fpu.control & 0x3F;
                    m.fpu.status = (uint16_t)((m.fpu.status & ~0x8080) | (pending ? 0x8080 : 0));
                }
            }
            results.clear();
            c1 = kept = faulted = underflow = false;
        }
        if (faulting) keep_unfinished();
        if (!whole || !compares) continue;
        bool same = model_flags(m.eflags) == core.flags && model_decoded_flags(m.eflags) == core.decoded_flags;
        for (int r = 0; r < 8; r++) same = same && core.registers[r] == m.reg[r];
        X87State x87 = core_x87(root);
        if (!x87_agrees(x87, m.fpu)) {
            fprintf(stderr, "%s: after instruction %lu at %08X, the x87:\n", argv[1], instructions, eip);
            print_x87("core ", x87.control, x87.status, x87.tag, x87.fip, x87.fop, x87.fdp, x87.fcs, x87.fds, x87.st);
            print_x87("model", m.fpu.control, m.fpu.status, m.fpu.tag, m.fpu.fip, m.fpu.fop, m.fpu.fdp, m.fpu.fcs, m.fpu.fds,
                      m.fpu.st);
            return 1;
        }
        const uint32_t *file = root->core__DOT__architectural.data();
        enum { SYSTEM_REGISTERS = 18 };
        uint32_t system[SYSTEM_REGISTERS] = {file[CR0], file[CR2], file[CR3], file[GDT_BASE], file[GDT_LIMIT],
                                             file[IDT_BASE], file[IDT_LIMIT], file[DR0], file[DR0 + 1], file[DR0 + 2],
                                             file[DR0 + 3], file[DR6], file[DR7]};
        uint32_t model_system[SYSTEM_REGISTERS] = {m.cr0, m.cr2, m.cr3, m.gdt_base, m.gdt_limit, m.idt_base,
                                                   m.idt_limit, m.dr[0], m.dr[1], m.dr[2], m.dr[3], m.dr6, m.dr7};
        for (int t = 0; t < 5; t++) {
            system[13 + t] = file[TR3 + t];
            model_system[13 + t] = m.testreg[3 + t];
        }
        if (memcmp(system, model_system, sizeof system)) {
            fprintf(stderr, "%s: after instruction %lu at %08X, CR0 CR2 CR3 GDTR IDTR DR0-DR3 DR6 DR7 TR3-TR7:\n",
                    argv[1], instructions, eip);
            for (const uint32_t *v : {system, model_system}) {
                fprintf(stderr, "  %s", v == system ? "core " : "model");
                for (int r = 0; r < SYSTEM_REGISTERS; r++) fprintf(stderr, " %08X", v[r]);
                fprintf(stderr, "\n");
            }
            return 1;
        }
        for (int s = 0; s < 7; s++) {                  // the selectors and the hidden parts, TR's last (the type's accessed
            uint32_t high = descriptor_high(root, s), low = descriptor_low(root, s);   // bit aside: the model keeps
            segment_t c;                                                               // it as it read it)
            c.selector = (uint16_t)file[s == 6 ? TASK_SELECTOR : SELECTOR + s];
            c.base = (high & 0xFF000000u) | (high & 0xFF) << 16 | low >> 16;
            c.limit = (high & 0xF0000u) | (low & 0xFFFF);
            if (high & 0x800000u) c.limit = c.limit << 12 | 0xFFF;
            c.type = high >> 8 & 15;
            c.s = high >> 12 & 1;
            c.dpl = high >> 13 & 3;
            c.present = high >> 15 & 1;
            c.big = high >> 22 & 1;
            const segment_t &g = s == 6 ? m.tr : m.seg[s];
            if (c.selector != g.selector || c.base != g.base || c.limit != g.limit || (c.type ^ g.type) & 14
                || c.s != g.s || c.dpl != g.dpl || c.present != g.present || c.big != g.big) {
                fprintf(stderr, "%s: after instruction %lu at %08X, segment %d (selector base limit type S DPL P B):\n",
                        argv[1], instructions, eip, s);
                for (const segment_t *v : {(const segment_t *)&c, &g})
                    fprintf(stderr, "  %s %04X %08X %08X %X %d %d %d %d\n", v == &c ? "core " : "model", v->selector,
                            v->base, v->limit, v->type, v->s, v->dpl, v->present, v->big);
                return 1;
            }
        }
        if (!same) {
            fprintf(stderr, "%s: after instruction %lu at %08X:\n  core ", argv[1], instructions, eip);
            for (int r = 0; r < 8; r++) fprintf(stderr, " %08X", core.registers[r]);
            fprintf(stderr, " flags %02X decoded %02X\n  model", core.flags, core.decoded_flags);
            for (int r = 0; r < 8; r++) fprintf(stderr, " %08X", m.reg[r]);
            fprintf(stderr, " flags %02X decoded %02X\n", model_flags(m.eflags), model_decoded_flags(m.eflags));
            return 1;
        }
        // the end: jmp $, or HLT next at CPL 0 (where it halts: above, it raises #GP); with external events, the
        // HLT after testlib's verdict (OUT 84h, EAX: its head access found every older store written, so memory
        // is compared at once, before an event taken after it can store: a WBINVD's sweep may still run), the
        // others run (an event wakes the core)
        // (the HLT may have retired with the instruction before it: then the model is halted past it)
        uint32_t end_hlt = m.halted ? eip : m.eip;
        bool verdict = read_bytes(model_memory, end_hlt - 2, 1) == 0xE7 && read_bytes(model_memory, end_hlt - 1, 1) == 0x84;
        if (m.eip == eip || read_bytes(model_memory, end_hlt, 1) == 0xF4 && (m.seg[CS].selector & 3) == 0
                            && (!events.enabled || verdict)) {
            draining = true;
            verdict_end = events.enabled && verdict;
            events.stop();
        }
    }
}
