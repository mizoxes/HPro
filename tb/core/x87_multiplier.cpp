// x87_multiplier (FMUL's unit) against the host's x87: random register value pairs (every class: zeros, denormals
// and pseudo-denormals, the unsupported encodings, infinities, NaNs; significands with long runs of ones and zeros,
// and of few bits, so products are exact or tie), their product's exponent aimed near underflow (into the
// denormals, and at the edge where rounding decides tininess), near overflow, or anywhere; each PC and RC, every
// exception masked but OE and UE now and then (their wrapped results); the result's bits, the exceptions and C1
// compared. The host must be an x86 with an x87 (x86-64 has one): its FLD m80, FMULP and FNSAVE are the reference
// (FNSAVE: no wait, so no trap).
#include "Vx87_multiplier.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
struct reg80 { uint64_t m; uint16_t se; } __attribute__((packed));
static void host(reg80 a, reg80 b, int pc, int rc, int unmasked, reg80 &r, int &sw) {
    uint16_t cw = (0x007F & ~unmasked) | pc << 8 | rc << 10, s;
    uint8_t image[108];                    // (FNSAVE's: no wait, so an unmasked exception never traps)
    __asm__ volatile("fninit; fldcw %2; fldt %3; fldt %4; fmulp; fnstsw %1; fnsave %0"
                     : "=m"(image), "=m"(s) : "m"(cw), "m"(a), "m"(b));
    __builtin_memcpy(&r, image + 28, 10);  // (ST(0))
    sw = s;
}
static uint64_t rnd() { return (uint64_t)rand() << 62 ^ (uint64_t)rand() << 31 ^ (uint64_t)rand(); }
static uint64_t significand() {
    uint64_t m = rnd();
    switch (rand() % 8) {
    case 0: m &= ~0ull << (rand() % 64); break;
    case 1: m |= (1ull << (rand() % 64)) - 1; break;
    case 2: m &= ~0ull << (40 + rand() % 24); break;     // few bits: an exact product, or a tie
    case 3: m = ~0ull << (rand() % 64); break;            // ones, then zeros: products near all ones
    default: break;
    }
    if (rand() % 16) m |= 1ull << 63;                     // (else an unnormal, a denormal, or a pseudo-NaN)
    return m;
}
static int clamp(int e) { return e < 0 ? 0 : e > 0x7FFF ? 0x7FFF : e; }
int main(int argc, char **argv) {
    long n = argc > 1 ? atol(argv[1]) : 1000000, bad = 0;
    Vx87_multiplier *c = new Vx87_multiplier;
    srand(5);
    static const int pcs[4] = {0, 2, 3, 1};
    for (long i = 0; i < n; i++) {
        reg80 a, b;
        a.m = significand(); b.m = significand();
        int ea, eb, kind = rand() % 20;
        if (kind < 3) { ea = rand() % 0x7FFF; eb = rand() % 0x7FFF; }
        else if (kind < 5) { ea = 0; eb = rand() % 2 ? 0 : 16383 + rand() % 200 - 100; }   // a denormal (or zero)
        else if (kind < 6) { ea = 0x7FFF; eb = rand() % 2 ? 0x7FFF : rand() % 2 ? 0 : 16383; }  // specials
        else {
            int target = kind < 12 ? (rand() % 140) - 70        // the product's exponent near underflow
                       : kind < 16 ? 0x7FFE + (rand() % 8) - 4  // near overflow
                       : 16383 + (rand() % 200) - 100;
            ea = clamp(rand() % 0x7FFE + 1);
            eb = clamp(target - ea + 16383);
        }
        if (ea == 0 && rand() % 3 == 0) a.m = 0;
        if (ea == 0x7FFF && rand() % 3 == 0) a.m = 1ull << 63;
        if (eb == 0 && rand() % 3 == 0) b.m = 0;
        if (eb == 0x7FFF && rand() % 3 == 0) b.m = 1ull << 63;
        a.se = (uint16_t)(ea | (rand() & 1) << 15);
        b.se = (uint16_t)(eb | (rand() & 1) << 15);
        if (kind == 19) {                  // the tininess edge: ones that round up to the smallest normal, or not
            a.m = ~0ull << (rand() % 40); b.m = 1ull << 63 | (rand() & 1);
            ea = rand() % 0x7FFE + 1; eb = clamp(16383 - ea + rand() % 3 - 1);
            a.se = (uint16_t)(ea | (rand() & 1) << 15); b.se = (uint16_t)(eb | (rand() & 1) << 15);
        }
        if (rand() % 2) { reg80 t = a; a = b; b = t; }
        int pc = pcs[rand() % 4], rc = rand() & 3;
        int unmasked = (rand() % 4 == 0 ? 8 : 0) | (rand() % (kind == 19 ? 2 : 4) == 0 ? 16 : 0);   // OE, UE now and then
        reg80 hr; int sw;
        host(a, b, pc, rc, unmasked, hr, sw);
        c->a[0] = (uint32_t)a.m; c->a[1] = (uint32_t)(a.m >> 32); c->a[2] = a.se;
        c->b[0] = (uint32_t)b.m; c->b[1] = (uint32_t)(b.m >> 32); c->b[2] = b.se;
        c->precision = pc; c->rounding = rc;
        c->overflow_masked = !(unmasked & 8); c->underflow_masked = !(unmasked & 16);
        c->eval();
        uint64_t cm = (uint64_t)c->result[1] << 32 | c->result[0];
        int cse = c->result[2] & 0xFFFF, flags = c->raised & 0x3F, c1 = c->raised >> 6 & 1;
        if (cm != hr.m || cse != hr.se || flags != (sw & 0x3F) || c1 != (sw >> 9 & 1)) {
            if (bad++ < 12)
                printf("pc %d rc %d  %04X:%016llX %04X:%016llX  host %04X:%016llX %02X %d  core %04X:%016llX %02X %d\n",
                       pc, rc, a.se, (unsigned long long)a.m, b.se, (unsigned long long)b.m,
                       hr.se, (unsigned long long)hr.m, sw & 0x3F, sw >> 9 & 1, cse, (unsigned long long)cm, flags, c1);
        }
    }
    printf("%ld of %ld differ\n", bad, n);
    return bad != 0;
}
