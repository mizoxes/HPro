/* expect.c: what a test program leaves on the first-light board (step4_plan.md,
 * first light; rtl/bringup/test_board.sv), from the model: the program
 * loaded at 0, the ports set as tb/core sets them (port p holds p * 37 + 11,
 * an IN adding one to each byte it reads), run from the reset state to its
 * end, the first instruction that jumps to itself (`jmp $`). Writes, in
 * DIRECTORY:
 *   memory.bin   the board's 256 KB at the end
 *   ports.bin    the 64 K ports at the end
 *   state.txt    "end", the end's address; "eax" ... "edi", "flags" (OF SF
 *                ZF AF PF CF, as the board keeps them); "instructions"
 * and says why a program can't be compared on the board (exit 3): it reads
 * the time-stamp counter (the core's differs from the model's), runs a
 * transcendental (within an ulp of the model's, not equal), reaches memory
 * past the board's, shuts down, or doesn't end within the limit.
 * usage: expect PROGRAM.bin DIRECTORY */
#include "../../model/model.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define RAM_SIZE (16u << 20)
#define BOARD_MEMORY (256u << 10)
#define PORTS 65536u
#define LIMIT 10000000ul
static uint8_t *ram, ports[PORTS];
static const char *unusable;          /* why the program can't be compared on the board */

static uint32_t bus_read(void *ctx, uint32_t a, int bytes) {
    uint32_t v = 0;
    (void)ctx;
    if (a + (uint32_t)bytes > BOARD_MEMORY) unusable = "it reaches memory past the board's 256 KB";
    for (int k = 0; k < bytes; k++) v |= (uint32_t)ram[(a + (uint32_t)k) % RAM_SIZE] << (8 * k);
    return v;
}
static void bus_write(void *ctx, uint32_t a, int bytes, uint32_t v) {
    (void)ctx;
    if (a + (uint32_t)bytes > BOARD_MEMORY) unusable = "it reaches memory past the board's 256 KB";
    for (int k = 0; k < bytes; k++) ram[(a + (uint32_t)k) % RAM_SIZE] = (uint8_t)(v >> (8 * k));
}
static uint32_t bus_in(void *ctx, uint16_t port, int bytes) {
    uint32_t v = 0;
    (void)ctx;
    for (int k = 0; k < bytes; k++) v |= (uint32_t)ports[(port + k) % PORTS]++ << (8 * k);
    return v;
}
static void bus_out(void *ctx, uint16_t port, int bytes, uint32_t v) {
    (void)ctx;
    for (int k = 0; k < bytes; k++) ports[(port + k) % PORTS] = (uint8_t)(v >> (8 * k));
}
static int acknowledge(void *ctx) { (void)ctx; return 0; }

/* the instruction at a linear address past its prefixes: 0F 31 (RDTSC), or D9 F0-F3, F9, FB, FE, FF (the
   transcendentals) */
static const char *unpredictable(uint32_t at) {
    uint8_t b;
    for (int k = 0; k < 15; k++) {
        b = ram[at % RAM_SIZE];
        if (b != 0x26 && b != 0x2E && b != 0x36 && b != 0x3E && b != 0x64 && b != 0x65 && b != 0x66 && b != 0x67
            && b != 0xF0 && b != 0xF2 && b != 0xF3) break;
        at++;
    }
    uint8_t next = ram[(at + 1) % RAM_SIZE];
    if (b == 0x0F && next == 0x31) return "it reads the time-stamp counter (the core's is not the model's)";
    if (b == 0xD9 && ((next >= 0xF0 && next <= 0xF3) || next == 0xF9 || next == 0xFB || next >= 0xFE))
        return "it runs a transcendental (within an ulp of the model's, not equal)";
    return NULL;
}

int main(int argc, char **argv) {
    if (argc != 3) { fprintf(stderr, "usage: %s PROGRAM.bin DIRECTORY\n", argv[0]); return 2; }
    ram = calloc(RAM_SIZE, 1);
    FILE *f = fopen(argv[1], "rb");
    if (!f) { perror(argv[1]); return 2; }
    size_t size = fread(ram, 1, RAM_SIZE, f);
    fclose(f);
    if (size > BOARD_MEMORY) unusable = "it is larger than the board's 256 KB";
    for (uint32_t p = 0; p < PORTS; p++) ports[p] = (uint8_t)(p * 37 + 11);

    model_t m;
    m.bus = (bus_t){NULL, bus_read, bus_write, bus_in, bus_out, acknowledge};
    model_reset(&m, 0);
    unsigned long instructions = 0;
    uint32_t end = 0;
    for (;;) {
        uint32_t at = m.seg[1].base + m.eip;           /* (CS's base: the linear address) */
        const char *why = unpredictable(at);
        if (why && !unusable) unusable = why;
        step_t step = model_step(&m);
        if (step == STEP_SHUTDOWN) { unusable = "it shuts down"; break; }
        if (step == STEP_OK) instructions++;
        if (step == STEP_OK && m.seg[1].base + m.eip == at && ram[at % RAM_SIZE] == 0xEB
            && ram[(at + 1) % RAM_SIZE] == 0xFE) { end = at; break; }   /* (`jmp $`: a REP's step stays too) */
        if (instructions >= LIMIT) { unusable = "it doesn't end within 10 million instructions"; break; }
    }
    if (unusable) { printf("%s: %s\n", argv[1], unusable); return 3; }

    char path[4096];
    snprintf(path, sizeof path, "%s/memory.bin", argv[2]);
    if (!(f = fopen(path, "wb"))) { perror(path); return 2; }
    fwrite(ram, 1, BOARD_MEMORY, f);
    fclose(f);
    snprintf(path, sizeof path, "%s/ports.bin", argv[2]);
    if (!(f = fopen(path, "wb"))) { perror(path); return 2; }
    fwrite(ports, 1, PORTS, f);
    fclose(f);
    snprintf(path, sizeof path, "%s/state.txt", argv[2]);
    if (!(f = fopen(path, "w"))) { perror(path); return 2; }
    static const char *names[8] = {"eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi"};
    uint32_t e = m.eflags;                              /* OF SF ZF AF PF CF, high to low */
    uint32_t flags = (e >> 11 & 1) << 5 | (e >> 7 & 1) << 4 | (e >> 6 & 1) << 3 | (e >> 4 & 1) << 2
                   | (e >> 2 & 1) << 1 | (e & 1);
    fprintf(f, "end %08X\n", end);
    for (int r = 0; r < 8; r++) fprintf(f, "%s %08X\n", names[r], m.reg[r]);
    fprintf(f, "flags %02X\ninstructions %lu\n", flags, instructions);
    fclose(f);
    return 0;
}
