// x87_adder (FADD and FSUB's unit) against the host's x87: random register value pairs (every class: zeros,
// denormals and pseudo-denormals, the unsupported encodings, infinities, NaNs; exponents close together and far
// apart, near overflow and underflow; significands with long runs of ones and zeros), add or subtract, each PC
// and RC, every exception masked; the result's bits, the exceptions and C1 compared. The host must be an x86
// with an x87 (x86-64 has one): its FLD m80, FADD/FSUB and FSTP m80 are the reference.
#include "Vx87_adder.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
struct reg80 { uint64_t m; uint16_t se; } __attribute__((packed));
static void host(reg80 a, reg80 b, int subtract, int pc, int rc, reg80 &r, int &sw) {
    uint16_t cw = 0x007F | pc << 8 | rc << 10, s;
    // ST(1) = a, ST(0) = b; Intel's FSUBP ST(1), ST (DE E9: a - b) and FADDP (DE C1), as bytes (GNU as swaps
    // the AT&T names of FSUBP and FSUBRP)
    if (subtract) __asm__ volatile("fninit; fldcw %2; fldt %3; fldt %4; .byte 0xDE, 0xE9; fnstsw %1; fstpt %0"
                                   : "=m"(r), "=m"(s) : "m"(cw), "m"(a), "m"(b));
    else __asm__ volatile("fninit; fldcw %2; fldt %3; fldt %4; .byte 0xDE, 0xC1; fnstsw %1; fstpt %0"
                          : "=m"(r), "=m"(s) : "m"(cw), "m"(a), "m"(b));
    __asm__ volatile("fninit");
    sw = s;
}
static uint64_t rnd() { return (uint64_t)rand() << 62 ^ (uint64_t)rand() << 31 ^ (uint64_t)rand(); }
static reg80 operand(int near) {           // near: an exponent close to the other's (cancellation, rounding)
    reg80 v;
    uint64_t m = rnd();
    switch (rand() % 6) {
    case 0: m &= ~0ull << (rand() % 64); break;
    case 1: m |= (1ull << (rand() % 64)) - 1; break;
    default: break;
    }
    int kind = rand() % 20, e;
    if (near >= 0) e = near + (rand() % 9) - 4;
    else if (kind < 8) e = 16383 + (rand() % 200) - 100;
    else if (kind < 10) e = (rand() % 70) + 1;          // near underflow
    else if (kind < 12) e = 0x7FFE - (rand() % 4);      // near overflow
    else if (kind < 14) e = 0;                          // zero, denormal, pseudo-denormal
    else if (kind < 15) e = 0x7FFF;                     // infinity, NaN, pseudo
    else if (kind < 16) e = rand() & 0x7FFF;
    else e = 16383 + (rand() % 80) - 40;
    if (e < 0) e = 0;
    if (e > 0x7FFF) e = 0x7FFF;
    if (rand() % 16) m |= 1ull << 63;                   // (else an unnormal, a denormal, or a pseudo-NaN)
    if (e == 0 && rand() % 3 == 0) m = 0;
    if (e == 0x7FFF && rand() % 3 == 0) m = 1ull << 63;
    v.m = m;
    v.se = (uint16_t)(e | (rand() & 1) << 15);
    return v;
}
int main(int argc, char **argv) {
    long n = argc > 1 ? atol(argv[1]) : 1000000, bad = 0;
    Vx87_adder *c = new Vx87_adder;
    srand(3);
    static const int pcs[4] = {0, 2, 3, 1};
    for (long i = 0; i < n; i++) {
        reg80 a = operand(-1), b = operand(rand() % 2 ? (a.se & 0x7FFF) : -1);
        int subtract = rand() & 1, pc = pcs[rand() % 4], rc = rand() & 3;
        if (rand() % 32 == 0) { b = a; if (rand() & 1) b.se ^= 0x8000; }   // exact cancellation, doubling
        reg80 hr; int sw;
        host(a, b, subtract, pc, rc, hr, sw);
        c->a[0] = (uint32_t)a.m; c->a[1] = (uint32_t)(a.m >> 32); c->a[2] = a.se;
        c->b[0] = (uint32_t)b.m; c->b[1] = (uint32_t)(b.m >> 32); c->b[2] = b.se;
        c->subtract = subtract; c->precision = pc; c->rounding = rc;
        c->eval();
        uint64_t cm = (uint64_t)c->result[1] << 32 | c->result[0];
        int cse = c->result[2] & 0xFFFF, flags = c->raised & 0x3F, c1 = c->raised >> 6 & 1;
        if (cm != hr.m || cse != hr.se || flags != (sw & 0x3F) || c1 != (sw >> 9 & 1)) {
            if (bad++ < 12)
                printf("%s pc %d rc %d  %04X:%016llX %04X:%016llX  host %04X:%016llX %02X %d  core %04X:%016llX %02X %d\n",
                       subtract ? "sub" : "add", pc, rc, a.se, (unsigned long long)a.m, b.se, (unsigned long long)b.m,
                       hr.se, (unsigned long long)hr.m, sw & 0x3F, sw >> 9 & 1, cse, (unsigned long long)cm, flags, c1);
        }
    }
    printf("%ld of %ld differ\n", bad, n);
    return bad != 0;
}
