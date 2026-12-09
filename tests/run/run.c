/* run.c: runs a test program on the architectural model (spec §6).
 *
 * The program is a flat binary loaded at address 0 of a 16 MB RAM, entered
 * at 0 in the reset state (flat, ring 0). It talks to the testbench through
 * the board's debug window (I/O 80h-BFh), the same ports on the CPU's
 * testbenches:
 *     OUT 80h, AL    a character to the console
 *     OUT 84h, EAX   the end: EAX = 0 passed, else the failing check's number
 * usage: run PROGRAM.bin [MAX_INSTRUCTIONS] [-t]   (-t: a line per instruction)
 *        run -h86 PROGRAM.bin [MAX_INSTRUCTIONS]   one of h86's programs (tests/h86): its end is HLT with
 *            EAX = 600Dh (passed) or anything else (EBX = the failing check); the I/O ports hold what
 *            was written (the board's scratch ports) */
#include "../../model/model.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define RAM_SIZE (16u << 20)
static uint8_t *ram;
static int finished, result;
static int shutdown_expected;   /* OUT 86h, EAX = 5Dh: the program's end is a shutdown (stage C2's tests) */
static int h86;                 /* -h86: the end at HLT with EAX = 600Dh; scratch I/O ports */
static uint8_t scratch[65536 + 4];

static uint32_t bus_read(void *ctx, uint32_t a, int bytes) {
    uint32_t v = 0;
    (void)ctx;
    for (int k = 0; k < bytes; k++) v |= (uint32_t)(a + (uint32_t)k < RAM_SIZE ? ram[a + (uint32_t)k] : 0xFF) << (8 * k);
    return v;
}
static void bus_write(void *ctx, uint32_t a, int bytes, uint32_t v) {
    (void)ctx;
    for (int k = 0; k < bytes; k++) if (a + (uint32_t)k < RAM_SIZE) ram[a + (uint32_t)k] = (uint8_t)(v >> (8 * k));
}
static uint32_t bus_in(void *ctx, uint16_t port, int bytes) {
    uint32_t v = 0;
    (void)ctx;
    if (!h86) return 0xFFFFFFFFu;
    for (int k = 0; k < bytes; k++) v |= (uint32_t)scratch[(port + k) & 0xFFFF] << (8 * k);
    return v;
}
static void bus_out(void *ctx, uint16_t port, int bytes, uint32_t v) {
    (void)ctx;
    if (h86) { for (int k = 0; k < bytes; k++) scratch[(port + k) & 0xFFFF] = (uint8_t)(v >> (8 * k)); return; }
    if (port == 0x80) putchar((int)(v & 0xFF));
    if (port == 0x84) { finished = 1; result = (int)v; }
    if (port == 0x86) shutdown_expected = v == 0x5D;
}
static int bus_ack(void *ctx) { (void)ctx; return 32; }

int main(int argc, char **argv) {
    if (argc > 2 && !strcmp(argv[1], "-h86")) { h86 = 1; argv++; argc--; }
    if (argc < 2) { fprintf(stderr, "usage: run [-h86] PROGRAM.bin [MAX_INSTRUCTIONS] [-t]\n"); return 2; }
    unsigned long max = argc > 2 && argv[2][0] != '-' ? strtoul(argv[2], 0, 10) : 10000000ul;
    int trace = argc > 2 && !strcmp(argv[argc - 1], "-t");
    ram = calloc(RAM_SIZE, 1);
    FILE *f = fopen(argv[1], "rb");
    if (!f) { perror(argv[1]); return 2; }
    size_t n = fread(ram, 1, RAM_SIZE, f);
    fclose(f);
    (void)n;
    model_t m;
    memset(&m, 0, sizeof m);
    m.bus = (bus_t){0, bus_read, bus_write, bus_in, bus_out, bus_ack};
    model_reset(&m, 0);
    unsigned long count;
    for (count = 0; count < max && !finished; count++) {
        uint32_t eip = m.eip;
        step_t s = model_step(&m);
        m.tsc++;
        if (trace) printf("%08X -> %08X  %s\n", eip, m.eip, s == STEP_EVENT ? "event" : "");
        if (s == STEP_SHUTDOWN && shutdown_expected) { printf("%s: passed: the expected shutdown at %08X (%lu instructions)\n", argv[1], eip, count); return 0; }
        if (s == STEP_SHUTDOWN) { printf("%s: shutdown at %08X\n", argv[1], eip); return 1; }
        if (h86 && s == STEP_HALTED) {
            if (m.reg[0] == 0x600D) { printf("%s: passed (%lu instructions)\n", argv[1], count); return 0; }
            printf("%s: halted with EAX %08X, check %u (EIP %08X)\n", argv[1], m.reg[0], m.reg[3], eip);
            return 1;
        }
        if (s == STEP_HALTED && !(m.eflags & F_IF)) { printf("%s: halted with interrupts off at %08X\n", argv[1], eip); return 1; }
    }
    if (!finished) { printf("%s: no result after %lu instructions (EIP %08X)\n", argv[1], count, m.eip); return 1; }
    if (result) printf("%s: check %d failed\n", argv[1], result);
    else printf("%s: passed (%lu instructions)\n", argv[1], count);
    return result != 0;
}
