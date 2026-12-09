// tb/core: the core alone (rtl/core/core.sv) against HSoC's model (D1),
// compared at every retirement: the retiring instruction's address, then
// the eight registers and the status flags after the clock's last. The
// program is a flat binary at address 0 that ends at `jmp $`
// (tools/random_program.py); the core fetches from the same memory,
// answering each block the clock after it is asked for. Milestone M1: one
// micro-op an instruction, so a retirement is one model step.
//
// usage: Vcore PROGRAM.bin   (exit 0 when the core reaches `jmp $` in step with the model)
#include "Vcore.h"
#include <cstdint>
#include <cstdio>
#include <vector>
extern "C" {
#include "../../model/model.h"
}

static std::vector<uint8_t> memory(1 << 16);

static uint32_t read_memory(void *, uint32_t address, int bytes) {
    uint32_t value = 0;
    for (int k = 0; k < bytes; k++)
        value |= (uint32_t)(address + k < memory.size() ? memory[address + k] : 0) << (8 * k);
    return value;
}
static void write_memory(void *, uint32_t, int, uint32_t) {}
static uint32_t read_port(void *, uint16_t, int) { return 0xFFFFFFFFu; }
static void write_port(void *, uint16_t, int, uint32_t) {}
static int acknowledge(void *) { return 0; }

// the model's status flags in the core's order, {OF, SF, ZF, AF, PF, CF}
static unsigned model_flags(uint32_t eflags) {
    return ((eflags >> 11 & 1) << 5) | ((eflags >> 7 & 1) << 4) | ((eflags >> 6 & 1) << 3) |
           ((eflags >> 4 & 1) << 2) | ((eflags >> 2 & 1) << 1) | (eflags & 1);
}

int main(int argc, char **argv) {
    if (argc != 2) { fprintf(stderr, "usage: %s PROGRAM.bin\n", argv[0]); return 2; }
    FILE *f = fopen(argv[1], "rb");
    if (!f) { perror(argv[1]); return 2; }
    size_t size = fread(memory.data(), 1, memory.size(), f);
    fclose(f);
    (void)size;

    model_t m;
    m.bus = (bus_t){nullptr, read_memory, write_memory, read_port, write_port, acknowledge};
    model_reset(&m, 0);

    Vcore core;
    core.reset = 1;
    for (int k = 0; k < 2; k++) { core.clk = 0; core.eval(); core.clk = 1; core.eval(); }
    core.reset = 0;

    unsigned long clocks = 0, instructions = 0, since_retirement = 0;
    for (;;) {
        core.clk = 0;
        core.eval();
        // what this clock does, seen before its edge
        bool fetching = core.fetch_request;
        uint32_t block = core.fetch_block;
        unsigned retired = core.retired;           // (in order: 0, 1, 3 or 7)
        uint32_t eips[3] = {core.retired_eip[0], core.retired_eip[1], core.retired_eip[2]};
        bool unknown = core.decode_unknown;
        core.clk = 1;
        core.eval();
        clocks++;
        if (fetching)
            for (int w = 0; w < 4; w++) core.fetch_bytes[w] = read_memory(nullptr, block * 16 + w * 4, 4);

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
        for (int k = 0; k < 3 && (retired >> k & 1); k++) {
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
        bool same = model_flags(m.eflags) == core.flags;
        for (int r = 0; r < 8; r++) same = same && core.registers[r] == m.reg[r];
        if (!same) {
            fprintf(stderr, "%s: after instruction %lu at %08X:\n  core ", argv[1], instructions, eip);
            for (int r = 0; r < 8; r++) fprintf(stderr, " %08X", core.registers[r]);
            fprintf(stderr, " flags %02X\n  model", core.flags);
            for (int r = 0; r < 8; r++) fprintf(stderr, " %08X", m.reg[r]);
            fprintf(stderr, " flags %02X\n", model_flags(m.eflags));
            return 1;
        }
        if (m.eip == eip) {
            printf("%s: passed (%lu instructions, %lu clocks)\n", argv[1], instructions, clocks);
            return 0;
        }
    }
}
