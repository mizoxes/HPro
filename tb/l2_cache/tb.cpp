// tb/l2_cache/tb.cpp: the Quake board's L2 (rtl/bringup/l2_cache.sv, step4_plan.md M7c) alone, at 64 sets a
// way so its lines are replaced often: random line reads and dword writes, as the board makes them (a write
// only while the cache is idle; a read held until read_done), over 64 KB of a C++ DDR4 that answers each line's
// WRAP burst after a random wait. Every half read must be the memory's, as the writes left it (a write goes to
// the memory at once, as the board posts it, and into the cache). Prints the hits and misses.
// usage: Vl2_cache [SEED [OPERATIONS]]
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include "Vl2_cache.h"

static const uint32_t DDR_BASE = 0x10000000u, BYTES = 64 * 1024;
static Vl2_cache top;
static uint8_t memory[BYTES];
static unsigned long clocks;

// the DDR4's read side: one burst at a time, its two beats after a random wait, in WRAP order
static struct { bool busy; uint32_t address; int wait, beat; } ddr;

static void tick() {
    // the DDR4 answers on the clock's inputs, before the edge
    top.m_axi_arready = !ddr.busy;
    top.m_axi_rvalid = ddr.busy && ddr.wait == 0;
    if (top.m_axi_rvalid) {
        uint32_t half = (ddr.address & ~31u) | ((ddr.address ^ (uint32_t)(ddr.beat * 16)) & 16u);
        memcpy(top.m_axi_rdata.data(), memory + half, 16);
    }
    top.clk = 0; top.eval();
    bool taking_ask = top.m_axi_arvalid && top.m_axi_arready, giving_beat = top.m_axi_rvalid && top.m_axi_rready;
    if (taking_ask) {
        if (top.m_axi_arlen != 1 || top.m_axi_arburst != 2 || top.m_axi_arsize != 4 || top.m_axi_araddr % 16 != 0) {
            fprintf(stderr, "l2_cache: a burst not two WRAP beats of 16 bytes at %08X\n", top.m_axi_araddr);
            exit(1);
        }
        ddr = { true, top.m_axi_araddr - DDR_BASE, rand() % 20, 0 };
    } else if (giving_beat) {
        if (++ddr.beat == 2) ddr.busy = false; else ddr.wait = rand() % 3;
    } else if (ddr.busy && ddr.wait > 0) ddr.wait--;
    top.clk = 1; top.eval();
    clocks++;
}

int main(int argc, char **argv) {
    unsigned seed = argc > 1 ? (unsigned)strtoul(argv[1], nullptr, 0) : 1;
    long operations = argc > 2 ? strtol(argv[2], nullptr, 0) : 200000;
    srand(seed);
    for (uint32_t k = 0; k < BYTES; k++) memory[k] = (uint8_t)rand();
    top.read_allowed = 1;
    top.reset = 1;
    tick(); tick();
    top.reset = 0;
    long reads = 0, hits = 0;
    for (long n = 0; n < operations; n++) {
        while (!top.idle) tick();
        uint32_t address = (uint32_t)rand() % BYTES;
        if (rand() % 3 == 0) {                                  // a dword's lanes written
            uint32_t data = (uint32_t)rand(), lanes = 1 + rand() % 15;
            for (int b = 0; b < 4; b++)
                if (lanes >> b & 1) memory[(address & ~3u) + b] = (uint8_t)(data >> (8 * b));
            top.write = 1; top.write_dword = address >> 2; top.write_data = data; top.write_lanes = lanes;
            tick();
            top.write = 0;
        } else {                                                // a 16-byte half read
            unsigned long asked = clocks;
            top.read = 1; top.read_line = address >> 4;
            for (;;) {
                top.clk = 0; top.eval();                        // (read_done and read_data as the clock ends)
                if (top.read_done) break;
                tick();
                if (clocks - asked > 1000) { fprintf(stderr, "l2_cache: a read not done in 1000 clocks\n"); return 1; }
            }
            uint8_t got[16];
            memcpy(got, top.read_data.data(), 16);
            reads++;
            hits += clocks - asked == 3;
            if (memcmp(got, memory + (address & ~15u), 16)) {
                fprintf(stderr, "l2_cache: operation %ld, the half at %05X not the memory's\n", n, address & ~15u);
                return 1;
            }
            tick();
            top.read = 0;
        }
    }
    printf("l2_cache: %ld operations (seed %u), %ld reads, %ld hits (three clocks), every half the memory's\n",
           operations, seed, reads, hits);
    return 0;
}
