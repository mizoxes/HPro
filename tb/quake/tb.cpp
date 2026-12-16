// tb/quake/tb.cpp: Quake on the core (step4_plan.md M7a), from reset to a frame count, each frame's screen
// written as a picture. The memory is the board's as Quake's port sees it (tools/trace/qtrace.c's): 64 MB of
// RAM from 0, holding the program at 0, its argument line at 013FF000h and its pak at 01400000h, and the display
// controller's VRAM at E0000000h, which the bus serves from 64 MB on, uncached. The bus slave answers as tb/core's
// at seed 0 (no waits, every read a burst), or at HPRO_BUS_SEED's (waits, RDY#, BOFF#). The port's debug window: OUT B0h a console character
// ((sequence << 8) | character), printed; OUT B4h the frame count after each frame. The palette is the display
// controller's (OUT 144h its index, OUT 148h an entry's 00RRGGBBh, the index then one more).
//
// The architectural model runs beside the core, an instruction for each the core retires, its addresses
// compared; and at each frame the core's screen is compared with the model's. (Quake's sines and arctangents
// are the core's within an ulp of the host's, D78, not always the model's: a run that parts from the model
// stops there, and says so.)
//
// usage: Vquake PROGRAM.bin PAK ARGS.txt FRAMES SCREENS
//   runs until Quake's frame FRAMES ends, writing SCREENS_NNN.ppm (320x200) at each frame's end; its progress
//   every 4M clocks.
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <vector>
#include "Vcore.h"
#include "Vcore___024root.h"
#include "../core/bus_slave.h"
extern "C" {
#include "../../model/model.h"
}

static const size_t MEMORY_BYTES = 128u << 20;   // RAM (64 MB), then the VRAM's place
static const uint32_t RAM_BYTES = 64u << 20, VRAM = 0xE0000000u, VRAM_PLACE = 64u << 20;
static const uint32_t ARGS_ADDRESS = 0x013FF000u, PAK_ADDRESS = 0x01400000u;
static const uint16_t CONSOLE_PORT = 0xB0, FRAME_PORT = 0xB4, PALETTE_INDEX = 0x144, PALETTE_DATA = 0x148;
static const int WIDTH = 320, HEIGHT = 200;

static std::vector<uint8_t> core_memory(MEMORY_BYTES), model_memory(MEMORY_BYTES);
static std::vector<uint8_t> core_ports(1 << 16);

// the model's memory, placed as the bus slave places the core's
static size_t model_place(uint32_t address) {
    return (address >= VRAM ? VRAM_PLACE + (address - VRAM) : address) & (MEMORY_BYTES - 1);
}
static uint32_t model_read(void *, uint32_t address, int bytes) {
    uint32_t value = 0;
    for (int k = 0; k < bytes; k++) value |= (uint32_t)model_memory[model_place(address + k)] << (8 * k);
    return value;
}
static void model_write(void *, uint32_t address, int bytes, uint32_t value) {
    for (int k = 0; k < bytes; k++) model_memory[model_place(address + k)] = (uint8_t)(value >> (8 * k));
}
static uint32_t model_in(void *, uint16_t, int) { return 0xFFFFFFFFu; }
static void model_out(void *, uint16_t, int, uint32_t) {}
static int model_acknowledge(void *) { return 0; }

static bool load(const char *path, uint32_t address) {
    FILE *f = fopen(path, "rb");
    if (!f) { perror(path); return false; }
    size_t room = RAM_BYTES - address, got = fread(core_memory.data() + address, 1, room, f);
    bool fits = got < room || getc(f) == EOF;
    fclose(f);
    if (!fits) fprintf(stderr, "%s doesn't fit at %08X\n", path, address);
    return fits;
}

// a screen as a binary PPM: the VRAM's bytes through the palette
static bool write_screen(const char *prefix, unsigned frame, const uint32_t *palette) {
    char path[512];
    snprintf(path, sizeof path, "%s_%03u.ppm", prefix, frame);
    FILE *f = fopen(path, "wb");
    if (!f) { perror(path); return false; }
    fprintf(f, "P6\n%d %d\n255\n", WIDTH, HEIGHT);
    for (int i = 0; i < WIDTH * HEIGHT; i++) {
        uint32_t rgb = palette[core_memory[VRAM_PLACE + i]];
        uint8_t pixel[3] = {(uint8_t)(rgb >> 16), (uint8_t)(rgb >> 8), (uint8_t)rgb};
        fwrite(pixel, 1, 3, f);
    }
    fclose(f);
    return true;
}

int main(int argc, char **argv) {
    if (argc != 6) { fprintf(stderr, "usage: %s PROGRAM.bin PAK ARGS.txt FRAMES SCREENS\n", argv[0]); return 2; }
    unsigned frames = (unsigned)strtoul(argv[4], nullptr, 0);
    setvbuf(stdout, nullptr, _IONBF, 0);              // (the console as it comes)
    if (!load(argv[1], 0) || !load(argv[3], ARGS_ADDRESS) || !load(argv[2], PAK_ADDRESS)) return 2;
    model_memory = core_memory;
    model_t m;
    m.bus = (bus_t){nullptr, model_read, model_write, model_in, model_out, model_acknowledge};
    model_reset(&m, 0);

    BusSlave bus;
    bus.choose(getenv("HPRO_BUS_SEED") ? (unsigned)strtoul(getenv("HPRO_BUS_SEED"), nullptr, 0) : 0);
    bus.high_from = VRAM;
    bus.high_to = VRAM_PLACE;
    bus.uncached_from = VRAM_PLACE;
    bus.uncached_to = VRAM_PLACE + (1u << 20);
    Vcore core;
    core.bus_rdy_n = core.bus_brdy_n = core.bus_ken_n = core.bus_boff_n = 1;
    core.intr = core.nmi = 0;
    core.reset = 1;
    for (int k = 0; k < 2; k++) { core.clk = 0; core.eval(); core.clk = 1; core.eval(); }
    core.reset = 0;

    uint32_t palette[256] = {};
    unsigned palette_index = 0, frame = 0;
    unsigned long clocks = 0, instructions = 0, frame_clocks = 0, frame_instructions = 0, since_retirement = 0;
    // (for perf's figures: the model's steps, a REP's each element as its trace's; the micro-ops retired)
    unsigned long steps = 0, micro_ops = 0, frame_steps = 0, frame_micro_ops = 0, frame_lines = 0, frame_writes = 0;
    // (paged: the page walks, and the code TLB's fills from the main TLB)
    unsigned long walks = 0, code_fills = 0, frame_walks = 0, frame_code_fills = 0;
    while (frame < frames) {
        core.clk = 0;
        core.eval();
        if (bus.clock(core, core_memory, core_ports)) {
            fprintf(stderr, "quake: the bus at clock %lu (model EIP %08X)\n", clocks, m.eip);
            return 1;
        }
        bus.written.clear();
        core.eval();
        walks += core.rootp->core__DOT__walk_done;
        code_fills += core.rootp->core__DOT__code_refill;
        if (bus.io_wrote) {
            uint16_t port = (uint16_t)(bus.io_dword * 4);
            if (port == CONSOLE_PORT) putchar((int)(bus.io_value & 0xFF));
            if (port == PALETTE_INDEX) palette_index = bus.io_value & 0xFF;
            if (port == PALETTE_DATA) palette[palette_index++ & 0xFF] = bus.io_value & 0xFFFFFF;
            if (port == FRAME_PORT) {
                frame = bus.io_value;
                unsigned long differing = 0;
                for (int i = 0; i < WIDTH * HEIGHT; i++)
                    differing += core_memory[VRAM_PLACE + i] != model_memory[VRAM_PLACE + i];
                fprintf(stderr, "frame %u: %lu instructions, %lu clocks (%.2f a clock); %lu pixels not the "
                        "model's\n", frame, instructions - frame_instructions, clocks - frame_clocks,
                        (double)(instructions - frame_instructions) / (double)(clocks - frame_clocks), differing);
                double frame_step_count = (double)(steps - frame_steps);
                fprintf(stderr, "  %lu steps, %.3f clocks and %.3f micro-ops a step; %lu lines filled, %lu dword "
                        "writes\n", steps - frame_steps, (double)(clocks - frame_clocks) / frame_step_count,
                        (double)(micro_ops - frame_micro_ops) / frame_step_count, bus.lines - frame_lines,
                        bus.memory_writes - frame_writes);
                if (walks > frame_walks || code_fills > frame_code_fills)
                    fprintf(stderr, "  %lu page walks, %lu code TLB fills\n", walks - frame_walks,
                            code_fills - frame_code_fills);
                frame_walks = walks;
                frame_code_fills = code_fills;
                frame_instructions = instructions;
                frame_clocks = clocks;
                frame_steps = steps;
                frame_micro_ops = micro_ops;
                frame_lines = bus.lines;
                frame_writes = bus.memory_writes;
                if (!write_screen(argv[5], frame, palette)) return 2;
            }
        }
        // each instruction the core retires, the model's next (a REP string an element a step; its batches retire
        // micro-ops, not the instruction, until its last)
        if (core.retired) since_retirement = 0;
        micro_ops += (unsigned long)__builtin_popcount(core.retired);
        for (int k = 0; k < 3 && (core.retired >> k & 1); k++) {
            if (!(core.retired_last >> k & 1)) continue;
            uint32_t eip = core.retired_eip[k], model_eip = m.seg[CS].base + m.eip;
            if (eip != model_eip) {
                fprintf(stderr, "quake: instruction %lu retired at %08X, the model is at %08X (clock %lu)\n",
                        instructions, eip, model_eip, clocks);
                return 1;
            }
            step_t step;
            do { step = model_step(&m); steps++; }
            while (step == STEP_OK && m.seg[CS].base + m.eip == eip);
            if (step != STEP_OK) {
                fprintf(stderr, "quake: the model stopped at %08X\n", eip);
                return 1;
            }
            instructions++;
        }
        core.clk = 1;
        core.eval();
        if (++clocks % (1ul << 22) == 0)
            fprintf(stderr, "quake: clock %lu, %lu instructions, model EIP %08X\n", clocks, instructions, m.eip);
        if (++since_retirement > 100000) {
            fprintf(stderr, "quake: no retirement for 100000 clocks at clock %lu (model EIP %08X)\n", clocks, m.eip);
            return 1;
        }
    }
    fflush(stdout);
    fprintf(stderr, "quake: %u frames, %lu instructions, %lu clocks\n", frame, instructions, clocks);
    return 0;
}
