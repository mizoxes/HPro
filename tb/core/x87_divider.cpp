// x87_divider (FDIV's and FSQRT's unit) against the host's x87: random register value pairs (every class: zeros,
// denormals and pseudo-denormals, the unsupported encodings, infinities, NaNs; significands with long runs of ones
// and zeros, and of few bits, so quotients and roots are exact or tie; divisors of significand 1.0), their
// quotient's exponent aimed near underflow, near overflow, or anywhere; a / b or a's root, each PC and RC, every
// exception masked but OE and UE now and then (their wrapped results); the result's bits, the exceptions and C1
// compared, and its clocks: from the start to finishing 35, 30 or 15 by PC (36, 31, 16 from grant to a consumer), 7
// for a special or a divisor of significand 1.0, with the claim six clocks before finishing and the wakeup two. The
// host must be an x86 with an x87 (x86-64 has one): its FLD m80, FDIVP, FSQRT and FNSAVE are the reference (FNSAVE:
// no wait, so no trap).
#include "Vx87_divider.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
struct reg80 { uint64_t m; uint16_t se; } __attribute__((packed));
static void host(reg80 a, reg80 b, int root, int pc, int rc, int unmasked, reg80 &r, int &sw) {
    uint16_t cw = (0x007F & ~unmasked) | pc << 8 | rc << 10, s;
    uint8_t image[108];                    // (FNSAVE's: no wait, so an unmasked exception never traps)
    // ST(1) = a, ST(0) = b; Intel's FDIVP ST(1), ST (DE F9: a / b), as bytes (GNU as swaps the AT&T names);
    // FSQRT (D9 FA) of a alone
    if (root) __asm__ volatile("fninit; fldcw %2; fldt %3; .byte 0xD9, 0xFA; fnstsw %1; fnsave %0"
                               : "=m"(image), "=m"(s) : "m"(cw), "m"(a));
    else __asm__ volatile("fninit; fldcw %2; fldt %3; fldt %4; .byte 0xDE, 0xF9; fnstsw %1; fnsave %0"
                          : "=m"(image), "=m"(s) : "m"(cw), "m"(a), "m"(b));
    __builtin_memcpy(&r, image + 28, 10);  // (ST(0))
    sw = s;
}
static uint64_t rnd() { return (uint64_t)rand() << 62 ^ (uint64_t)rand() << 31 ^ (uint64_t)rand(); }
static uint64_t significand() {
    uint64_t m = rnd();
    switch (rand() % 9) {
    case 0: m &= ~0ull << (rand() % 64); break;
    case 1: m |= (1ull << (rand() % 64)) - 1; break;
    case 2: m &= ~0ull << (40 + rand() % 24); break;     // few bits: an exact quotient or root, or a tie
    case 3: m = ~0ull << (rand() % 64); break;
    case 4: m = 1ull << 63; break;                        // 1.0: a power of 2
    default: break;
    }
    if (rand() % 16) m |= 1ull << 63;                     // (else an unnormal, a denormal, or a pseudo-NaN)
    return m;
}
static int clamp(int e) { return e < 0 ? 0 : e > 0x7FFF ? 0x7FFF : e; }
// whether the unit's result is a special one (no digits): an operand that is not a finite nonzero number of a
// supported encoding, or a root of a number below zero
static bool ordinary(reg80 v) {
    int e = v.se & 0x7FFF;
    return e != 0x7FFF && v.m != 0 && (e == 0 || v.m >> 63);
}
static bool special(reg80 a, reg80 b, int root) {
    return root ? !ordinary(a) || a.se >> 15 : !ordinary(a) || !ordinary(b);
}
static Vx87_divider *c;
static void tick() { c->clk = 0; c->eval(); c->clk = 1; c->eval(); }
int main(int argc, char **argv) {
    long n = argc > 1 ? atol(argv[1]) : 1000000, bad = 0, slow = 0;
    c = new Vx87_divider;
    srand(7);
    c->reset = 1; tick(); c->reset = 0; c->flush = 0;
    static const int pcs[4] = {0, 2, 3, 1};
    for (long i = 0; i < n; i++) {
        reg80 a, b;
        a.m = significand(); b.m = significand();
        int root = rand() % 3 == 0, ea, eb, kind = rand() % 20;
        if (kind < 3) { ea = rand() % 0x7FFF; eb = rand() % 0x7FFF; }
        else if (kind < 5) { ea = rand() % 2 ? 0 : 16383 + rand() % 200 - 100; eb = rand() % 2 ? 0 : 16383 + rand() % 200 - 100; }
        else if (kind < 6) { ea = rand() % 2 ? 0x7FFF : rand() % 2 ? 0 : 16383; eb = rand() % 2 ? 0x7FFF : rand() % 2 ? 0 : 16383; }
        else {
            int target = kind < 12 ? (rand() % 140) - 70        // the quotient's exponent near underflow
                       : kind < 15 ? 0x7FFE + (rand() % 8) - 4  // near overflow
                       : 16383 + (rand() % 200) - 100;
            eb = clamp(rand() % 0x7FFE + 1);
            ea = clamp(target + eb - 16383);
        }
        if (ea == 0 && rand() % 3 == 0) a.m = 0;
        if (ea == 0x7FFF && rand() % 3 == 0) a.m = 1ull << 63;
        if (eb == 0 && rand() % 3 == 0) b.m = 0;
        if (eb == 0x7FFF && rand() % 3 == 0) b.m = 1ull << 63;
        a.se = (uint16_t)(ea | (rand() & 1) << 15);
        b.se = (uint16_t)(eb | (rand() & 1) << 15);
        if (root && rand() % 4) a.se &= 0x7FFF;           // (mostly positive radicands)
        int pc = pcs[rand() % 4], rc = rand() & 3;
        int unmasked = (rand() % 4 == 0 ? 8 : 0) | (rand() % 4 == 0 ? 16 : 0);   // OE, UE now and then
        reg80 hr; int sw;
        host(a, b, root, pc, rc, unmasked, hr, sw);
        c->a[0] = (uint32_t)a.m; c->a[1] = (uint32_t)(a.m >> 32); c->a[2] = a.se;
        c->b[0] = (uint32_t)b.m; c->b[1] = (uint32_t)(b.m >> 32); c->b[2] = b.se;
        c->root = root; c->precision = pc; c->rounding = rc;
        c->overflow_masked = !(unmasked & 8); c->underflow_masked = !(unmasked & 16); c->denormal_operand = 0;
        c->start = 1; c->eval(); tick(); c->start = 0; c->eval();
        int clocks = 1, claimed = -1, woken = -1;
        while (!c->finishing && clocks < 100) {
            if (c->claim) claimed = clocks;
            if (c->waking) woken = clocks;
            tick(); clocks++;
        }
        uint64_t cm = (uint64_t)c->result[1] << 32 | c->result[0];
        int cse = c->result[2] & 0xFFFF, flags = c->raised & 0x3F, c1 = c->raised >> 6 & 1;
        tick();                                           // (the write: the unit free again)
        int digits = pc == 0 ? 12 : pc == 2 ? 27 : 32;
        bool power_of_2 = !root && b.m && (b.m << __builtin_clzll(b.m)) == 1ull << 63;   // (normalized: 1.0)
        int expected = special(a, b, root) || power_of_2 ? 7 : digits + 3;
        if (cm != hr.m || cse != hr.se || flags != (sw & 0x3F) || c1 != (sw >> 9 & 1)) {
            if (bad++ < 12)
                printf("%s pc %d rc %d  %04X:%016llX %04X:%016llX  host %04X:%016llX %02X %d  core %04X:%016llX %02X %d\n",
                       root ? "sqrt" : "div", pc, rc, a.se, (unsigned long long)a.m, b.se, (unsigned long long)b.m,
                       hr.se, (unsigned long long)hr.m, sw & 0x3F, sw >> 9 & 1, cse, (unsigned long long)cm, flags, c1);
        } else if (clocks != expected || claimed != clocks - 6 || woken != clocks - 2) {
            if (slow++ < 12)
                printf("%s pc %d %04X:%016llX %04X:%016llX: finishing after %d clocks, claimed at %d, woken at %d\n",
                       root ? "sqrt" : "div", pc, a.se, (unsigned long long)a.m, b.se, (unsigned long long)b.m,
                       clocks, claimed, woken);
        }
    }
    printf("%ld of %ld differ, %ld at the wrong clocks\n", bad, n, slow);
    return bad != 0 || slow != 0;
}
