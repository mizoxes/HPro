// x87_transcendental (the transcendental unit) against the host's x87: FSIN, FCOS, FSINCOS's sine (its C1
// never raised: the instruction's is the cosine's) and FPTAN's tangent of random operands (every
// class: zeros, denormals and pseudo-denormals, the unsupported encodings, infinities, NaNs; tiny ones, ones below
// pi/4 and around it, up to 2^63 and past it, and near multiples of pi/2), each RC, UM now and then unmasked (a
// denormal's sine wrapped); the result within an ulp of
// the host's (D78; a special's exact), the flags and C2 exact (C1 aside: it follows each one's rounding), out of
// range `unchanged`; and its clocks: from the start to finishing 23, a tangent's 41, a special's 7, with the claim six clocks
// before finishing and the wakeup two. The host must be an x86 with an x87 (x86-64 has one): its FSIN, FCOS and
// FNSTSW and FPTAN are the reference. A general result is checked against the truth too (x87_truth.h): it must be the truth
// rounded by RC, and C1 whether that rounding raised the magnitude (where the truth's slack leaves it one way).
#include "Vx87_transcendental.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include "x87_truth.h"
enum { SINE, COSINE, SINCOS_SINE, TANGENT };   // (x87_transcendental_operation_t)
// (UE unmasked: FNCLEX before the store, which would take the pending exception; FNINIT after, masking all)
static reg80 host(reg80 x, int op, int rc, bool underflow_masked, int &sw) {
    reg80 r; uint16_t s, cw = (0x036F | underflow_masked << 4) | rc << 10;
    if (op == TANGENT)                    // (its tangent ST(1): out of range, nothing pushed, the store's not compared)
        __asm__ volatile("fninit; fldcw %3; fldt %2; fptan; fnstsw %1; fnclex; fstp %%st(0); fstpt %0; fninit" : "=m"(r), "=m"(s) : "m"(x), "m"(cw));
    else if (op != COSINE) __asm__ volatile("fninit; fldcw %3; fldt %2; fsin; fnstsw %1; fnclex; fstpt %0; fninit" : "=m"(r), "=m"(s) : "m"(x), "m"(cw));
    else __asm__ volatile("fninit; fldcw %3; fldt %2; fcos; fnstsw %1; fnclex; fstpt %0; fninit" : "=m"(r), "=m"(s) : "m"(x), "m"(cw));
    sw = s;
    return r;
}
static uint64_t rnd() { return (uint64_t)rand() << 62 ^ (uint64_t)rand() << 31 ^ (uint64_t)rand(); }
// an operand: mostly a number from 2^-70 to 2^64, now and then a class, or near a multiple of pi/2
static reg80 operand() {
    reg80 v;
    v.m = rnd() | 1ull << 63;
    int kind = rand() % 16;
    if (kind == 0) { v.se = 0x7FFF; if (rand() % 2) v.m = 1ull << 63; }          // an infinity, a NaN
    else if (kind == 1) { v.se = 0; v.m = rand() % 3 ? rnd() >> (rand() % 64) : 0; }   // a zero, a denormal
    else if (kind == 2) { v.se = 1 + rand() % 0x7FFE; v.m &= ~(1ull << 63); }   // unsupported
    else if (kind == 3) v.se = rand() % 0x7FFF;                                 // anywhere
    else if (kind < 6) {                                                        // near n pi/2
        long double x = (long double)(1 + rand() % 1000000) * 1.57079632679489661923L;
        __builtin_memcpy(&v, &x, 10);
        v.m += (uint64_t)(rand() % 64) - 32;
    } else if (kind < 10) v.se = 16383 - 1 - rand() % 12;                       // below 1
    else if (kind < 12) v.se = 16383 - rand() % 70;                             // tiny
    else v.se = 16383 + rand() % 66;                                            // to 2^65
    v.se |= (rand() % 2) << 15;
    return v;
}
// the values' distance in ulps (both finite, the same sign; else a large number)
static uint64_t ulps(reg80 x, reg80 y) {
    if ((x.se ^ y.se) >> 15) return ~0ull;
    auto ordinal = [](reg80 v) { return (__int128)(v.se & 0x7FFF) << 63 | (v.m & ~(1ull << 63)); };
    __int128 d = ordinal(x) - ordinal(y);
    return (uint64_t)(d < 0 ? -d : d);
}
static Vx87_transcendental *c;
static void tick() { c->clk = 0; c->eval(); c->clk = 1; c->eval(); }
int main(int argc, char **argv) {
    long n = argc > 1 ? atol(argv[1]) : 1000000, bad = 0, slow = 0, off = 0;
    c = new Vx87_transcendental;
    srand(7);
    c->reset = 1; tick(); c->reset = 0; c->flush = 0;
    for (long i = 0; i < n; i++) {
        int op = rand() % 4, rc = rand() & 3, sw;
        bool underflow_masked = rand() % 4 != 0;
        reg80 x = operand(), hr = host(x, op, rc, underflow_masked, sw);
        c->a[0] = (uint32_t)x.m; c->a[1] = (uint32_t)(x.m >> 32); c->a[2] = x.se;
        c->operation = op; c->rounding = rc; c->underflow_masked = underflow_masked;
        c->start = 1; c->eval();
        int clocks = 1, claimed = -1, woken = -1;
        tick(); c->start = 0; c->eval();
        while (!c->finishing && clocks < 100) {
            if (c->claim) claimed = clocks;
            if (c->waking) woken = clocks;
            tick(); clocks++;
        }
        reg80 cr = {(uint64_t)c->result[1] << 32 | c->result[0], (uint16_t)c->result[2]};
        int flags = c->raised & 0x3F, c2 = c->raised >> 9 & 1, unchanged = c->raised >> 13 & 1;
        tick();                                           // (the write: the unit free again)
        bool out = sw >> 10 & 1;                          // (out of range: C2, ST(0) as it was)
        int x_exponent = x.se & 0x7FFF;
        bool special = out || x_exponent == 0 || x_exponent == 0x7FFF || !(x.m >> 63);
        uint64_t distance = out ? 0 : ulps(cr, hr);
        bool exact = special ? distance == 0 : distance <= 1;
        if (!special) {                                   // (the truth: the result its rounding, C1 its direction)
            bool up_known, up;
            truth_function function = op == COSINE ? TRUTH_COSINE : op == TANGENT ? TRUTH_TANGENT : TRUTH_SINE;
            exact = exact && rounds_truth(cr, truth(x, function), rc, up_known, up)
                          && (op == SINCOS_SINE ? (c->raised >> 6 & 1) == 0 : !up_known || (c->raised >> 6 & 1) == up);
        }
        if (distance == 1) off++;
        if (!exact || flags != (sw & 0x3F) || c2 != out || unchanged != out) {
            if (bad++ < 12)
                printf("%s rc %d  %04X:%016llX  host %04X:%016llX %02X C2 %d  unit %04X:%016llX %02X C2 %d%s\n",
                       op == SINE ? "fsin" : op == COSINE ? "fcos" : op == TANGENT ? "fptan" : "fsincos's sine", rc, x.se, (unsigned long long)x.m, hr.se, (unsigned long long)hr.m,
                       sw & 0x3F, out, cr.se, (unsigned long long)cr.m, flags, c2, unchanged ? " unchanged" : "");
        } else if (clocks != (special ? 7 : op == TANGENT ? 41 : 23) || claimed != clocks - 6 || woken != clocks - 2) {
            if (slow++ < 12)
                printf("%04X:%016llX: finishing after %d clocks, claimed at %d, woken at %d\n", x.se,
                       (unsigned long long)x.m, clocks, claimed, woken);
        }
    }
    printf("%ld of %ld differ (%ld an ulp from the host's), %ld at the wrong clocks\n", bad, n, off, slow);
    return bad != 0 || slow != 0;
}
