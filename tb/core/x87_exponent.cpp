// x87_exponent (FRNDINT's, FSCALE's and FXTRACT's unit, combinational) against the host's x87: random register
// values of every class (zeros, denormals and pseudo-denormals, the unsupported encodings, infinities, NaNs;
// significands with long runs of ones and zeros, and of few bits); FRNDINT's a around the binary point (from
// 2^-3 to 2^66, and anywhere), FSCALE's b from 2^-2 to 2^18 (integers and not, and infinities), its a aimed
// so a × 2^n lands near underflow or overflow, or b past 2^16 (n held there: beyond even the wrapped range), FXTRACT's a anywhere; each PC and RC, every exception masked but
// OE and UE now and then (their wrapped results); the result's bits (FXTRACT's two: its significand, then its
// exponent), the exceptions and C1 compared. The host must be an x86 with an x87 (x86-64 has one): its FLD m80,
// FRNDINT, FSCALE, FXTRACT and FNSAVE are the reference (FNSAVE: no wait, so no trap).
#include "Vx87_exponent.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
struct reg80 { uint64_t m; uint16_t se; } __attribute__((packed));
enum { ROUND, SCALE, SIGNIFICAND, EXPONENT };   // (x87_exponent_operation_t)
enum { FRNDINT, FSCALE, FXTRACT };
// the host's ST(0) and ST(1) after the instruction on ST(0) = a, ST(1) = b
static void host(int which, reg80 a, reg80 b, int pc, int rc, int unmasked, reg80 &r0, reg80 &r1, int &sw) {
    uint16_t cw = (0x007F & ~unmasked) | pc << 8 | rc << 10, s;
    uint8_t image[108];
    if (which == FRNDINT)
        __asm__ volatile("fninit; fldcw %2; fldt %3; fldt %4; .byte 0xD9, 0xFC; fnstsw %1; fnsave %0"
                         : "=m"(image), "=m"(s) : "m"(cw), "m"(b), "m"(a));
    else if (which == FSCALE)
        __asm__ volatile("fninit; fldcw %2; fldt %3; fldt %4; .byte 0xD9, 0xFD; fnstsw %1; fnsave %0"
                         : "=m"(image), "=m"(s) : "m"(cw), "m"(b), "m"(a));
    else
        __asm__ volatile("fninit; fldcw %2; fldt %3; .byte 0xD9, 0xF4; fnstsw %1; fnsave %0"
                         : "=m"(image), "=m"(s) : "m"(cw), "m"(a));
    __builtin_memcpy(&r0, image + 28, 10);
    __builtin_memcpy(&r1, image + 38, 10);
    sw = s;
}
static uint64_t rnd() { return (uint64_t)rand() << 62 ^ (uint64_t)rand() << 31 ^ (uint64_t)rand(); }
static uint64_t significand() {
    uint64_t m = rnd();
    switch (rand() % 9) {
    case 0: m &= ~0ull << (rand() % 64); break;
    case 1: m |= (1ull << (rand() % 64)) - 1; break;
    case 2: m &= ~0ull << (40 + rand() % 24); break;      // few bits: an integer, or a half
    case 3: m = ~0ull << (rand() % 64); break;
    case 4: m = 1ull << 63; break;
    default: break;
    }
    if (rand() % 16) m |= 1ull << 63;                     // (else an unnormal, a denormal, or a pseudo-NaN)
    return m;
}
static int clamp(int e) { return e < 0 ? 0 : e > 0x7FFF ? 0x7FFF : e; }
static int special_exponent() { return rand() % 2 ? 0x7FFF : 0; }
static Vx87_exponent *c;
// the unit's result for an operation: its value, its exceptions, its C1
static reg80 unit(int op, reg80 a, reg80 b, int &flags, int &c1) {
    c->operation = op;
    c->a[0] = (uint32_t)a.m; c->a[1] = (uint32_t)(a.m >> 32); c->a[2] = a.se;
    c->b[0] = (uint32_t)b.m; c->b[1] = (uint32_t)(b.m >> 32); c->b[2] = b.se;
    c->eval();
    reg80 r;
    r.m = (uint64_t)c->result[1] << 32 | c->result[0];
    r.se = c->result[2] & 0xFFFF;
    flags = c->raised & 0x3F;
    c1 = c->raised >> 6 & 1;
    return r;
}
int main(int argc, char **argv) {
    long n = argc > 1 ? atol(argv[1]) : 1000000, bad = 0;
    c = new Vx87_exponent;
    srand(11);
    static const int pcs[4] = {0, 2, 3, 1};
    for (long i = 0; i < n; i++) {
        int which = rand() % 3, kind = rand() % 20, ea, eb;
        reg80 a, b;
        a.m = significand(); b.m = significand();
        a.se = b.se = 0;
        if (kind < 2) { ea = special_exponent(); eb = special_exponent(); }
        else if (kind < 4) { ea = rand() % 0x7FFF; eb = rand() % 0x7FFF; }
        else if (which == FRNDINT) { ea = 16383 + rand() % 70 - 3; eb = 16383; }
        else if (which == FSCALE && kind < 6) { ea = rand() % 0x7FFF; eb = 16383 + 16 + rand() % 20; }   // n held
        else if (which == FSCALE) {
            eb = 16383 + rand() % 21 - 2;                 // n up to 2^18
            if (rand() % 3 == 0) b.m &= ~0ull << (63 - (eb - 16383 > 0 ? eb - 16383 : 0));   // (an integer)
            int shift = eb >= 16383 ? (int)(b.m >> (63 - (eb - 16383 < 18 ? eb - 16383 : 18))) : 0;
            int target = kind < 10 ? rand() % 140 - 70 : kind < 15 ? 0x7FFE + rand() % 8 - 4 : rand() % 0x7FFF;
            ea = clamp(target + (rand() % 2 ? shift : -shift));
            if (rand() % 2) b.se |= 0x8000, ea = clamp(target + shift);
        } else { ea = rand() % 0x7FFF; eb = 16383; }
        if (ea == 0 && rand() % 3 == 0) a.m = 0;
        if (ea == 0x7FFF && rand() % 3 == 0) a.m = 1ull << 63;
        if (eb == 0 && rand() % 3 == 0) b.m = 0;
        if (eb == 0x7FFF && rand() % 3 == 0) b.m = 1ull << 63;
        a.se = (uint16_t)(ea | (rand() & 1) << 15);
        b.se = (uint16_t)(eb | (b.se & 0x8000) | (rand() % 4 == 0) << 15);
        int pc = pcs[rand() % 4], rc = rand() & 3;
        int unmasked = (rand() % 4 == 0 ? 8 : 0) | (rand() % 4 == 0 ? 16 : 0);   // OE, UE now and then
        reg80 h0, h1; int sw;
        host(which, a, b, pc, rc, unmasked, h0, h1, sw);
        c->rounding = rc;
        c->overflow_masked = !(unmasked & 8); c->underflow_masked = !(unmasked & 16);
        int flags, c1, flags2 = 0, c1_2 = 0;
        reg80 r0, r1 = h1;
        if (which == FXTRACT) {
            r0 = unit(SIGNIFICAND, a, b, flags, c1);
            r1 = unit(EXPONENT, a, b, flags2, c1_2);
        } else r0 = unit(which == FRNDINT ? ROUND : SCALE, a, b, flags, c1);
        flags |= flags2; c1 |= c1_2;
        if (r0.m != h0.m || r0.se != h0.se || r1.m != h1.m || r1.se != h1.se || flags != (sw & 0x3F)
            || c1 != (sw >> 9 & 1)) {
            static const char *names[3] = {"frndint", "fscale", "fxtract"};
            if (bad++ < 16)
                printf("%s pc %d rc %d um %02X  %04X:%016llX %04X:%016llX  host %04X:%016llX %04X:%016llX %02X %d"
                       "  unit %04X:%016llX %04X:%016llX %02X %d\n", names[which], pc, rc, unmasked,
                       a.se, (unsigned long long)a.m, b.se, (unsigned long long)b.m,
                       h0.se, (unsigned long long)h0.m, h1.se, (unsigned long long)h1.m, sw & 0x3F, sw >> 9 & 1,
                       r0.se, (unsigned long long)r0.m, r1.se, (unsigned long long)r1.m, flags, c1);
        }
    }
    printf("%ld of %ld differ\n", bad, n);
    return bad != 0;
}
