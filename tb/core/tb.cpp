// tb/core: the core alone (rtl/core/core.sv) against HSoC's model (D1),
// compared at every retired instruction: its address, then the eight
// registers, the status flags and DF after each clock that ends with a whole
// instruction retired (an instruction's micro-ops may retire over two
// clocks). The program is a flat binary at address 0 that ends at `jmp $`
// (tools/random_program.py). The core fetches from its own copy of the
// memory, a block answered the clock after it is asked for, and reads and
// writes data through the i486 bus, behind which the same copy is
// (bus_slave.h); the model has a copy of its own. So with the 64 K ports:
// the bus slave's and the model's, each a byte a port, a read adding one to
// it. When the core reaches `jmp $`, the bench runs on until every store is
// written and compares the two memories and the two port spaces.
//
// usage: Vcore PROGRAM.bin [BUS_SEED]   (exit 0 when the core reaches `jmp $` in step with the model; the
// seed chooses the bus's waits, bursts and BOFF#: 0, the default, is the fastest bus)
#include "Vcore.h"
#include "bus_slave.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <vector>
extern "C" {
#include "../../model/model.h"
}

static const size_t MEMORY_BYTES = 1 << 16;
static std::vector<uint8_t> core_memory(MEMORY_BYTES), model_memory(MEMORY_BYTES);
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
static int acknowledge(void *) { return 0; }

// the model's status flags in the core's order, {OF, SF, ZF, AF, PF, CF}
static unsigned model_flags(uint32_t eflags) {
    return ((eflags >> 11 & 1) << 5) | ((eflags >> 7 & 1) << 4) | ((eflags >> 6 & 1) << 3) |
           ((eflags >> 4 & 1) << 2) | ((eflags >> 2 & 1) << 1) | (eflags & 1);
}

int main(int argc, char **argv) {
    if (argc != 2 && argc != 3) { fprintf(stderr, "usage: %s PROGRAM.bin [BUS_SEED]\n", argv[0]); return 2; }
    BusSlave bus;
    bus.choose(argc == 3 ? (unsigned)strtoul(argv[2], nullptr, 0) : 0);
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

    Vcore core;
    core.bus_rdy_n = core.bus_brdy_n = core.bus_ken_n = core.bus_boff_n = 1;
    core.reset = 1;
    for (int k = 0; k < 2; k++) { core.clk = 0; core.eval(); core.clk = 1; core.eval(); }
    core.reset = 0;

    unsigned long clocks = 0, instructions = 0, since_retirement = 0;
    bool draining = false;                         // at `jmp $`: until the last stores are written
    unsigned long drained = 0;
    for (;;) {
        core.clk = 0;
        core.eval();
        // what this clock does, seen before its edge: the bus slave's pins for it
        if (bus.clock(core, core_memory, core_ports)) {
            fprintf(stderr, "%s: the bus at clock %lu (model EIP %08X)\n", argv[1], clocks, m.eip);
            return 1;
        }
        // (the model has run exactly the instructions older than the one at the head)
        if (bus.head_access && core_memory != model_memory) {
            fprintf(stderr, "%s: an access at the head at clock %lu without the older stores in memory (model EIP %08X)\n",
                    argv[1], clocks, m.eip);
            return 1;
        }
        core.eval();
        bool fetching = core.fetch_request;
        uint32_t block = core.fetch_block;
        unsigned retired = core.retired, last = core.retired_last;   // (in order: 0, 1, 3 or 7)
        uint32_t eips[3] = {core.retired_eip[0], core.retired_eip[1], core.retired_eip[2]};
        bool unknown = core.decode_unknown;
        core.clk = 1;
        core.eval();
        clocks++;
        if (fetching)
            for (int w = 0; w < 4; w++) core.fetch_bytes[w] = read_bytes(core_memory, block * 16 + w * 4, 4);

        if (draining) {
            if (!core.stores_written) {
                if (++drained > 10000) {
                    fprintf(stderr, "%s: the stores not written 10000 clocks after `jmp $`\n", argv[1]);
                    return 1;
                }
                continue;
            }
            for (size_t a = 0; a < MEMORY_BYTES; a++)
                if (core_memory[a] != model_memory[a]) {
                    fprintf(stderr, "%s: memory at %05zX: core %02X, model %02X\n", argv[1], a, core_memory[a],
                            model_memory[a]);
                    return 1;
                }
            for (size_t p = 0; p < PORT_BYTES; p++)
                if (core_ports[p] != model_ports[p]) {
                    fprintf(stderr, "%s: port %04zX: core %02X, model %02X\n", argv[1], p, core_ports[p], model_ports[p]);
                    return 1;
                }
            printf("%s: passed (%lu instructions, %lu clocks; bus: %lu cycles, %lu line reads, %lu uncached reads, "
                   "%lu I/O cycles, %lu BOFF#)\n", argv[1], instructions, clocks, bus.cycles, bus.lines, bus.uncached,
                   bus.ios, bus.boffs);
            return 0;
        }
        if (!retired) {
            if (++since_retirement > 1000) {
                fprintf(stderr, "%s: no retirement for 1000 clocks at clock %lu (model EIP %08X)%s\n", argv[1],
                        clocks, m.eip, unknown ? ", the decoder held at an unknown instruction" : "");
                return 1;
            }
            continue;
        }
        since_retirement = 0;
        uint32_t eip = 0;
        bool whole = false;                        // the clock's last micro-op ends its instruction
        for (int k = 0; k < 3 && (retired >> k & 1); k++) {
            whole = last >> k & 1;
            if (!whole) continue;
            eip = eips[k];
            if (eip != m.eip) {
                fprintf(stderr, "%s: instruction %lu retired at %08X, the model is at %08X\n", argv[1],
                        instructions, eip, m.eip);
                return 1;
            }
            if (model_step(&m) != STEP_OK) {
                fprintf(stderr, "%s: the model faulted at %08X\n", argv[1], eip);
                return 1;
            }
            instructions++;
        }
        if (!whole) continue;
        bool same = model_flags(m.eflags) == core.flags && (m.eflags >> 10 & 1) == core.direction;
        for (int r = 0; r < 8; r++) same = same && core.registers[r] == m.reg[r];
        if (!same) {
            fprintf(stderr, "%s: after instruction %lu at %08X:\n  core ", argv[1], instructions, eip);
            for (int r = 0; r < 8; r++) fprintf(stderr, " %08X", core.registers[r]);
            fprintf(stderr, " flags %02X DF %d\n  model", core.flags, core.direction);
            for (int r = 0; r < 8; r++) fprintf(stderr, " %08X", m.reg[r]);
            fprintf(stderr, " flags %02X DF %d\n", model_flags(m.eflags), (int)(m.eflags >> 10 & 1));
            return 1;
        }
        if (m.eip == eip) draining = true;
    }
}
