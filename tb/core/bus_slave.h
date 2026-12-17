// tb/core/bus_slave.h: memory and ports behind the i486 bus, for tb/core
// (from HSoC's tb/cpu/bus_slave.h, cut to what the core drives so far:
// memory reads and writes, code reads, I/O reads and writes, locked sequences, INTA
// pairs and special cycles; no HOLD, AHOLD or EADS#). An I/O read of a port's byte adds one to it (as the testbench's
// model's IN does), so a port read twice, or read early, shows in the
// ports' compare. Each transfer waits 0 to
// max_wait clocks; a read transfer ends with BRDY# (burst_percent) or RDY#;
// KEN# makes every data read a line, except in the uncached window (E000h to
// FFFFh, for odd seeds: the board's VRAM, M2c) and a read with PCD (the core caches
// nothing of it: the data book, 6.2.12); a code read is a line whatever KEN# (it decides
// only the line's install, as on HSoC's tb/cpu); BOFF# comes at random (boff_rate per
// 1000 clocks), abandoning the cycle under way. The protocol is checked as it
// goes (the data book's chapter 7, HSoC's board/bus/bus.h): one cycle at a
// time, the burst order, BLAST# on a cycle's last transfer and only there,
// an I/O cycle a single transfer below port 10000h; LOCK# (D69) from a
// memory read's first clock, holding only memory reads and writes, released
// after a write's ready, its writes covering every byte it read; an INTA pair
// (the data book, 7.2.10) locked, its first cycle at byte address 4, its
// second at 0 answered with `inta_vector`; a special cycle (7.2.11) at
// address 0, one transfer: HLT's (BE2#) and a shutdown's (BE0#) counted, the
// others refused (the core makes none yet). `head_access` marks the
// ADS# of a cycle only the oldest instruction makes (I/O, or a read with
// PCD): the testbench checks that every older store, and no younger, is in
// memory by then. `written` lists the memory bytes the bus wrote (the
// testbench takes them each clock); `io_wrote` a dword written to the ports
// this clock (the testbench's IRQ_PORT). A memory address at or past
// `high_from` is served from `high_to` on in the memory (tb/quake: the
// board's VRAM at E0000000h).
#include <cstdint>
#include <cstdio>
#include <vector>

struct BusSlave {
    int max_wait = 0, burst_percent = 100, boff_rate = 0;
    uint32_t uncached_from = ~0u, uncached_to = ~0u;   // reads in [from, to) (placed: below) get KEN# inactive
    uint32_t high_from = 0;                            // the high window (0: none): its first address, its place
    size_t high_to = 0;
    uint32_t random_state = 1;
    // the cycle under way
    bool active = false, write = false, io = false;   // (io: an I/O cycle)
    bool special = false, inta = false;                // (a special cycle; an INTA cycle)
    bool inta_second = false;                          // the INTA pair's first cycle has ended
    uint8_t inta_vector = 0;                           // the second's vector (the testbench's)
    bool inta_answered = false;                        // the second's ready this clock
    bool io_wrote = false;                             // a write to the ports this clock: its dword and value
    uint32_t io_dword = 0, io_value = 0;
    uint32_t dword = 0, first = 0;   // the transfer's address >> 2, and the burst order's first
    int wait = 0;
    bool code = false;               // the cycle is a code read
    bool line_reading = false;       // a line read (a code read's, or a data read's KEN# made one): its transfers so far
    int line_count = 0;
    bool continuing = false;         // a line ended early by RDY#: the next cycle goes on with it
    uint32_t continue_line = 0, continue_first = 0;
    bool ken = false, ken_before = false;   // KEN# driven this clock, and at the last edge
    bool pcd = false;                // the cycle's PCD (no line, whatever KEN#)
    bool head_access = false;        // an I/O cycle or a read with PCD started this clock
    std::vector<size_t> written;     // the memory bytes written since the testbench took them
    // a locked sequence: under way; its last cycle a write that ended; the bytes it read and wrote ({dword, lanes})
    bool in_lock = false, lock_last_write = false;
    std::vector<uint32_t> lock_read, lock_written;
    int boff_left = 0, boff_length = 0;
    unsigned long cycles = 0, boffs = 0, lines = 0, uncached = 0, ios = 0;   // (uncached: memory reads with PCD)
    unsigned long memory_writes = 0;
    unsigned long locks = 0, inta_pairs = 0, halts = 0, shutdowns = 0;

    // the bus's behaviour from a seed: 0 the fastest (no waits, every transfer a burst, no BOFF#)
    void choose(unsigned seed) {
        if (seed == 0) return;
        random_state = seed * 2654435761u | 1;
        max_wait = seed % 4;
        burst_percent = 50 + seed % 51;
        boff_rate = (seed % 3) * 10;
        if (seed % 2) uncached_from = 0xE000, uncached_to = 0x10000;
    }
    uint32_t random() {
        random_state ^= random_state << 13; random_state ^= random_state >> 17; random_state ^= random_state << 5;
        return random_state;
    }
    int error(const char *what) { fprintf(stderr, "bus: %s (address %08X)\n", what, dword << 2); return 1; }

    // before each clock's edge, the core's pins settled: the slave's pins for this edge (0 or an error)
    // a memory byte's place in the memory (`mask` its size less one)
    size_t place(uint32_t address, size_t mask) const {
        return (high_from && address >= high_from ? high_to + (address - high_from) : address) & mask;
    }
    template <class Core> int clock(Core &core, std::vector<uint8_t> &memory, std::vector<uint8_t> &ports) {
        size_t mask = memory.size() - 1;
        core.bus_rdy_n = 1;
        core.bus_brdy_n = 1;
        ken_before = ken;
        head_access = false;
        inta_answered = false;
        io_wrote = false;
        // LOCK#, checked every clock (kept through a BOFF# of a locked sequence)
        if (!core.bus_lock_n && !in_lock) {
            bool inta_start = !core.bus_ads_n && !core.bus_m_io && !core.bus_d_c && !core.bus_w_r;
            if ((core.bus_ads_n || core.bus_w_r || !core.bus_m_io || !core.bus_d_c) && !inta_start)
                return error("LOCK# not starting with a memory data read or INTA");
            in_lock = true; lock_last_write = false; lock_read.clear(); lock_written.clear();
            if (!inta_start) locks++;                // (an INTA pair's lock is none of an instruction's)
        } else if (core.bus_lock_n && in_lock) {
            if (!lock_last_write || active) return error("LOCK# released but not after a write's ready");
            for (uint32_t read : lock_read) {
                uint32_t got = 0;
                for (uint32_t wrote : lock_written)
                    if (wrote >> 4 == read >> 4) got |= wrote & 15;
                if ((read & got & 15) != (read & 15)) return error("LOCK# released before the read bytes were written back");
            }
            in_lock = false;
        }
        // BOFF#: the cycle under way is abandoned (the core starts it again)
        if (boff_left > 0) {
            if (!core.bus_ads_n && boff_left < boff_length) return error("ADS# during BOFF#");
            boff_left--;
        } else if (boff_rate && (int)(random() % 1000) < boff_rate) {
            boff_length = boff_left = 2 + random() % 4;
            boffs++;
            active = false; continuing = false; line_reading = false;
        }
        core.bus_boff_n = boff_left == 0;
        if (boff_left > 0) { ken = false; core.bus_ken_n = 1; return 0; }
        if (!core.bus_ads_n) {                      // T1: a cycle starts
            if (active) return error("ADS# inside a cycle");
            bool own = !core.bus_m_io && !core.bus_d_c;  // the core's own: a special cycle, or INTA
            if (!core.bus_d_c && !own && !(core.bus_m_io && !core.bus_w_r))
                return error("a cycle that isn't a data, code, I/O, special or INTA cycle");
            active = true;
            dword = core.bus_a; first = dword;
            special = own && core.bus_w_r;
            inta = own && !core.bus_w_r;
            write = core.bus_w_r && !special;
            io = !core.bus_m_io && !own;
            code = core.bus_m_io && !core.bus_d_c && !core.bus_w_r;
            if (special) {
                unsigned enabled = ~core.bus_be_n & 15;
                if (dword != 0 || (enabled != 4 && enabled != 1)) return error("a special cycle not HLT's or a shutdown's");
                (enabled == 4 ? halts : shutdowns)++;
                if (in_lock) return error("a special cycle inside a locked sequence");
            }
            if (inta) {
                if ((~core.bus_be_n & 15) != 1 || dword != (inta_second ? 0u : 1u) || core.bus_lock_n)
                    return error("an INTA cycle not the pair's (BE0#, address 4 then 0, locked)");
            }
            pcd = core.bus_pcd;
            if (pcd && !write && !io) uncached++;
            if (io) ios++;
            if (io && dword >> 14) return error("an I/O cycle above port FFFF");
            if (in_lock && !inta) {
                if (io) return error("an I/O cycle inside a locked sequence");
                (write ? lock_written : lock_read).push_back(dword << 4 | (~core.bus_be_n & 15));
                lock_last_write = false;
            }
            head_access = io || (pcd && !write);
            bool goes_on = continuing && (dword >> 2) == continue_line && !write;
            if (goes_on) first = continue_first; else line_reading = false;
            continuing = false;
            wait = max_wait ? random() % (max_wait + 1) : 0;
            uint32_t address = (uint32_t)place(dword * 4, mask);
            ken = !write && !io && !special && !inta && !(address >= uncached_from && address < uncached_to);
            core.bus_ken_n = !ken;
            cycles++;
            return 0;
        }
        if (!active) { ken = false; core.bus_ken_n = 1; return 0; }
        core.bus_ken_n = !ken;
        if (core.bus_a != dword) return error("the address isn't the burst order's");
        if (wait > 0) { wait--; return 0; }
        bool last = !core.bus_blast_n;
        if (special || inta) {                      // the core's own: one transfer, RDY#
            if (!last) return error("no BLAST# on a special or INTA cycle");
            if (inta) {
                core.bus_d_in = inta_second ? (random() & 0xFFFFFF00u) | inta_vector : random();
                if (inta_second) { inta_pairs++; inta_answered = true; lock_last_write = true; }
                inta_second = !inta_second;
            }
            core.bus_rdy_n = 0;
            active = false;
            return 0;
        }
        if (write) {                                // a write: one transfer
            if (!last) return error("a write without BLAST#");
            if (!core.bus_d_drive) return error("a write without its data");
            for (int k = 0; k < 4; k++)
                if (!(core.bus_be_n >> k & 1)) {
                    uint8_t byte = (uint8_t)(core.bus_d_out >> (8 * k));
                    if (io) ports[(dword * 4 + k) & (ports.size() - 1)] = byte;
                    else {
                        memory[place(dword * 4 + k, mask)] = byte;
                        written.push_back(place(dword * 4 + k, mask));
                    }
                }
            if (io) { io_wrote = true; io_dword = dword; io_value = core.bus_d_out; } else memory_writes++;
            core.bus_rdy_n = 0;
            active = false;
            lock_last_write = in_lock;
            return 0;
        }
        uint32_t value = 0;
        if (io) {                                   // an I/O read: the enabled ports' bytes, each then one more
            if (!last) return error("no BLAST# on an I/O read");
            for (int k = 0; k < 4; k++)
                if (!(core.bus_be_n >> k & 1)) value |= (uint32_t)ports[(dword * 4 + k) & (ports.size() - 1)]++ << (8 * k);
            core.bus_d_in = value;
            core.bus_rdy_n = 0;
            active = false;
            return 0;
        }
        for (int k = 0; k < 4; k++) value |= (uint32_t)memory[place(dword * 4 + k, mask)] << (8 * k);
        core.bus_d_in = value;
        // the line: a code read, or KEN# active at the edge before its first transfer
        if (!line_reading && (code || ken_before && !pcd)) { line_reading = true; line_count = 0; lines++; }
        if (line_reading) {
            bool line_last = ++line_count == 4;
            if (last != line_last) return error(last ? "BLAST# before a line's last transfer" : "no BLAST# on a line's last transfer");
            if (line_last) line_reading = false;
        } else if (!last) return error("no BLAST# on a single read");
        bool burst = (int)(random() % 100) < burst_percent;
        if (burst) core.bus_brdy_n = 0; else core.bus_rdy_n = 0;
        if (last || !burst) {                       // (RDY#: the core starts a new cycle for the rest of the line)
            active = false;
            if (!last) { continuing = true; continue_line = dword >> 2; continue_first = first; }
            return 0;
        }
        // the burst goes on: the next dword in the i486 order
        uint32_t d = dword & 3, f = first & 3;
        uint32_t next = d == f ? f ^ 1 : d == (f ^ 1) ? f ^ 2 : f ^ 3;
        dword = (dword & ~3u) | next;
        wait = max_wait ? random() % (max_wait + 1) : 0;
        return 0;
    }
};
