// tb/core/bus_slave.h: memory behind the i486 bus, for tb/core (from HSoC's
// tb/cpu/bus_slave.h, cut to what the core drives so far: memory reads and
// writes, no I/O, LOCK#, HOLD, AHOLD or EADS#). Each transfer waits 0 to
// max_wait clocks; a read transfer ends with BRDY# (burst_percent) or RDY#;
// KEN# makes every read a line; BOFF# comes at random (boff_rate per 1000
// clocks), abandoning the cycle under way. The protocol is checked as it
// goes (the data book's chapter 7, HSoC's board/bus/bus.h): one cycle at a
// time, the burst order, BLAST# on a cycle's last transfer and only there.
#include <cstdint>
#include <cstdio>
#include <vector>

struct BusSlave {
    int max_wait = 0, burst_percent = 100, boff_rate = 0;
    uint32_t random_state = 1;
    // the cycle under way
    bool active = false, write = false;
    uint32_t dword = 0, first = 0;   // the transfer's address >> 2, and the burst order's first
    int wait = 0;
    bool line_reading = false;       // a read KEN# made a line: its transfers so far
    int line_count = 0;
    bool continuing = false;         // a line ended early by RDY#: the next cycle goes on with it
    uint32_t continue_line = 0, continue_first = 0;
    bool ken = false, ken_before = false;   // KEN# driven this clock, and at the last edge
    int boff_left = 0, boff_length = 0;
    unsigned long cycles = 0, boffs = 0, lines = 0;

    // the bus's behaviour from a seed: 0 the fastest (no waits, every transfer a burst, no BOFF#)
    void choose(unsigned seed) {
        if (seed == 0) return;
        random_state = seed * 2654435761u | 1;
        max_wait = seed % 4;
        burst_percent = 50 + seed % 51;
        boff_rate = (seed % 3) * 10;
    }
    uint32_t random() {
        random_state ^= random_state << 13; random_state ^= random_state >> 17; random_state ^= random_state << 5;
        return random_state;
    }
    int error(const char *what) { fprintf(stderr, "bus: %s (address %08X)\n", what, dword << 2); return 1; }

    // before each clock's edge, the core's pins settled: the slave's pins for this edge (0 or an error)
    template <class Core> int clock(Core &core, std::vector<uint8_t> &memory) {
        size_t mask = memory.size() - 1;
        core.bus_rdy_n = 1;
        core.bus_brdy_n = 1;
        ken_before = ken;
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
            if (!core.bus_m_io || !core.bus_d_c) return error("a cycle that isn't a memory data cycle");
            active = true;
            dword = core.bus_a; first = dword;
            write = core.bus_w_r;
            bool goes_on = continuing && (dword >> 2) == continue_line && !write;
            if (goes_on) first = continue_first; else line_reading = false;
            continuing = false;
            wait = max_wait ? random() % (max_wait + 1) : 0;
            ken = !write;
            core.bus_ken_n = !ken;
            cycles++;
            return 0;
        }
        if (!active) { ken = false; core.bus_ken_n = 1; return 0; }
        core.bus_ken_n = !ken;
        if (core.bus_a != dword) return error("the address isn't the burst order's");
        if (wait > 0) { wait--; return 0; }
        bool last = !core.bus_blast_n;
        if (write) {                                // a write: one transfer
            if (!last) return error("a write without BLAST#");
            if (!core.bus_d_drive) return error("a write without its data");
            for (int k = 0; k < 4; k++)
                if (!(core.bus_be_n >> k & 1)) memory[(dword * 4 + k) & mask] = (uint8_t)(core.bus_d_out >> (8 * k));
            core.bus_rdy_n = 0;
            active = false;
            return 0;
        }
        uint32_t value = 0;
        for (int k = 0; k < 4; k++) value |= (uint32_t)memory[(dword * 4 + k) & mask] << (8 * k);
        core.bus_d_in = value;
        // the line: KEN# active at the edge before its first transfer
        if (!line_reading && ken_before) { line_reading = true; line_count = 0; lines++; }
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
