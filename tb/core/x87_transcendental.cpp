// x87_transcendental (the transcendental unit) against the host's x87: FSIN, FCOS, FSINCOS's sine (its C1
// never raised: the instruction's is the cosine's), FPTAN's tangent, FPATAN, F2XM1, FYL2X and FYL2XP1 of random
// operands: every class (zeros, denormals and pseudo-denormals, the unsupported encodings, infinities, NaNs);
// tiny ones (below 2^-68 the host's sine and tangent are x, its cosine 1, exact: specials), ones below pi/4 and
// around it, up to 2^63 and past it, near multiples of pi/2; FPATAN's y also near x, or x scaled down; F2XM1's
// x mostly in [-1, 1], near its table's points k/512 and +-1; the logarithms' x near 1 and powers of two, tiny
// and huge, FYL2XP1's near -1 and 0, their y huge or tiny now and then (an overflow, an underflow). Each RC, OM
// and UM now and then unmasked (a huge or tiny result wrapped). The result within an ulp of the host's (D78; a
// special's exact), the flags and C2 exact (C1 aside: it follows each one's rounding; UE too where the two
// results differ about the smallest normal: the host takes a small argument as its own result, rounding it
// alone), out of range `unchanged`; and its clocks: from the start to finishing 23, a tangent's 41, an
// arctangent's 35, an exponential's 24, a logarithm's 32, a special's 7, with the claim six clocks before
// finishing and the wakeup two. The host must be an x86 with an x87 (x86-64 has one): its instructions and
// FNSTSW are the reference. A general result is checked against the truth too (x87_truth.h): it must be the
// truth rounded by RC, and C1 whether that rounding raised the magnitude (where the truth's slack leaves it
// one way).
#include "Vx87_transcendental_bench.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include "x87_truth.h"
enum { SINE, COSINE, SINCOS_SINE, TANGENT, ARCTANGENT, EXPONENTIAL, LOGARITHM, LOGARITHM_PLUS_ONE };   // (x87_transcendental_operation_t)
// (UE unmasked: FNCLEX before the store, which would take the pending exception; FNINIT after, masking all)
static reg80 host(reg80 x, reg80 y, int op, int rc, bool overflow_masked, bool underflow_masked, int &sw) {
    reg80 r; uint16_t s, cw = 0x0367 | overflow_masked << 3 | underflow_masked << 4 | rc << 10;
    if (op == LOGARITHM)
        __asm__ volatile("fninit; fldcw %4; fldt %3; fldt %2; fyl2x; fnstsw %1; fnclex; fstpt %0; fninit" : "=m"(r), "=m"(s) : "m"(x), "m"(y), "m"(cw));
    else if (op == LOGARITHM_PLUS_ONE)
        __asm__ volatile("fninit; fldcw %4; fldt %3; fldt %2; fyl2xp1; fnstsw %1; fnclex; fstpt %0; fninit" : "=m"(r), "=m"(s) : "m"(x), "m"(y), "m"(cw));
    else if (op == EXPONENTIAL)
        __asm__ volatile("fninit; fldcw %3; fldt %2; f2xm1; fnstsw %1; fnclex; fstpt %0; fninit" : "=m"(r), "=m"(s) : "m"(x), "m"(cw));
    else if (op == ARCTANGENT)
        __asm__ volatile("fninit; fldcw %4; fldt %3; fldt %2; fpatan; fnstsw %1; fnclex; fstpt %0; fninit" : "=m"(r), "=m"(s) : "m"(x), "m"(y), "m"(cw));
    else if (op == TANGENT)                    // (its tangent ST(1): out of range, nothing pushed, the store's not compared)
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
// FPATAN's y: as an operand, or near x, or x scaled down (to a tiny quotient)
static reg80 dividend(reg80 x) {
    int kind = rand() % 4;
    if (kind == 0) { x.m += (uint64_t)(rand() % 64) - 32; x.se ^= (rand() % 2) << 15; return x; }
    if (kind == 1) { reg80 y = operand(); y.se = (y.se & 0x8000) | ((x.se & 0x7FFF) - rand() % 80); return y; }
    return operand();
}
// F2XM1's x: mostly in [-1, 1] (tiny too), near k/512 and +-1 now and then; else an operand
static reg80 power(void) {
    int kind = rand() % 8;
    if (kind < 3) return operand();
    reg80 v;
    if (kind < 5) {                                                 // near k/512 (k from -512 to 512)
        long double x = (long double)(rand() % 1025 - 512) / 512;
        __builtin_memcpy(&v, &x, 10);
        if (x == 0) { v.se = 16383 - 10 - rand() % 60; v.m = rnd() | 1ull << 63; }
        else v.m += (uint64_t)(rand() % 64) - 32;
        if (!(v.m >> 63)) v.m = ~0ull - rand() % 64, v.se--;       // (below a power of 2)
        return v;
    }
    v.m = rnd() | 1ull << 63;
    v.se = (kind == 5 ? 16383 - rand() % 2 : 16383 - 1 - rand() % 80) | (rand() % 2) << 15;
    if (kind == 5 && (v.se & 0x7FFF) == 16383) v.m = rand() % 2 ? 1ull << 63 : (1ull << 63) + rand() % 4;   // (+-1, past)
    return v;
}
// the logarithms' x: near 1 or a power of two (or one), tiny or huge; FYL2XP1's near -1 and 0 too; else an operand
static reg80 argument(bool plus_one) {
    int kind = rand() % 8;
    if (kind < 2) return operand();
    reg80 v;
    v.m = rnd() | 1ull << 63;
    v.se = 16383;
    if (kind == 2) v.m = rand() % 2 ? 1ull << 63 : (1ull << 63) + rand() % 64;   // (1, just past)
    else if (kind == 3) { v.m = ~0ull - rand() % 64; v.se = 16382; }            // (just below 1)
    else if (kind == 4) { v.se = 1 + rand() % 0x7FFE; if (rand() % 2) v.m = 1ull << 63; }   // (anywhere; a power of 2)
    else if (kind == 5) v.se = 16383 - 1 - rand() % (plus_one ? 80 : 12);        // (below 1; FYL2XP1's tiny)
    else if (kind == 6) { v.se = 16383 + rand() % 70; if (rand() % 2) v.m = 1ull << 63; }   // (to 2^70; a power of 2)
    else v.se = 16383 - rand() % 3;                                             // (FYL2X's x about 1)
    if (plus_one && rand() % 2) {                                               // (FYL2XP1: x about -1, or below 0)
        v.se |= 0x8000;
        if (kind == 2 || kind == 6) v.se = 0xBFFE, v.m = ~0ull - rand() % 64;   // (just above -1)
    }
    return v;
}
// the logarithms' y: an operand, now and then huge or tiny (to overflow, underflow), or 1
static reg80 multiplier(void) {
    reg80 v = operand();
    int kind = rand() % 8;
    if (kind == 0) v.se = (v.se & 0x8000) | (0x7FFE - rand() % 16);
    else if (kind == 1) v.se = (v.se & 0x8000) | (1 + rand() % 16);
    else if (kind == 2) v = {1ull << 63, 16383};
    return v;
}
// the values' distance in ulps (both finite, the same sign; else a large number)
static uint64_t ulps(reg80 x, reg80 y) {
    if ((x.se ^ y.se) >> 15) return ~0ull;
    auto ordinal = [](reg80 v) { return (__int128)(v.se & 0x7FFF) << 63 | (v.m & ~(1ull << 63)); };
    __int128 d = ordinal(x) - ordinal(y);
    if (d < 0) d = -d;
    return d >> 64 ? ~0ull : (uint64_t)d;              // (past 2^64 ulps: past any tolerance)
}
static Vx87_transcendental_bench *c;
static void tick() { c->clk = 0; c->eval(); c->clk = 1; c->eval(); }
int main(int argc, char **argv) {
    long n = argc > 1 ? atol(argv[1]) : 1000000, bad = 0, slow = 0, off = 0;
    c = new Vx87_transcendental_bench;
    srand(7);
    c->reset = 1; tick(); c->reset = 0; c->flush = 0;
    const char *names[8] = {"fsin", "fcos", "fsincos's sine", "fptan", "fpatan", "f2xm1", "fyl2x", "fyl2xp1"};
    for (long i = 0; i < n; i++) {
        int op = rand() % 8, rc = rand() & 3, sw;
        bool overflow_masked = rand() % 4 != 0, underflow_masked = rand() % 4 != 0;
        bool logarithm = op == LOGARITHM || op == LOGARITHM_PLUS_ONE;
        reg80 x = op == EXPONENTIAL ? power() : logarithm ? argument(op == LOGARITHM_PLUS_ONE) : operand();
        reg80 y = logarithm ? multiplier() : dividend(x), hr = host(x, y, op, rc, overflow_masked, underflow_masked, sw);
        c->x[0] = (uint32_t)x.m; c->x[1] = (uint32_t)(x.m >> 32); c->x[2] = x.se;
        c->y[0] = (uint32_t)y.m; c->y[1] = (uint32_t)(y.m >> 32); c->y[2] = y.se;
        c->operation = op; c->rounding = rc; c->overflow_masked = overflow_masked; c->underflow_masked = underflow_masked;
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
        bool special = op == ARCTANGENT ? arctangent_special(y, x) : op == EXPONENTIAL ? exponential_special(x)
                     : logarithm ? logarithm_special(y, x, op == LOGARITHM_PLUS_ONE)
                     : out || x_exponent < 16383 - 68 || x_exponent == 0x7FFF || !(x.m >> 63);   // (below 2^-68: x, 1)
        uint64_t distance = out ? 0 : ulps(cr, hr);
        bool exact = special ? distance == 0 : distance <= 1;
        int host_flags = sw & 0x3F;
        if (!special) {                                   // (the truth: the result its rounding, C1 its direction)
            bool up_known, up;
            truth_function function = op == COSINE ? TRUTH_COSINE : op == TANGENT ? TRUTH_TANGENT
                                    : op == ARCTANGENT ? TRUTH_ARCTANGENT : op == EXPONENTIAL ? TRUTH_EXPONENTIAL
                                    : op == LOGARITHM ? TRUTH_LOGARITHM : op == LOGARITHM_PLUS_ONE
                                    ? TRUTH_LOGARITHM_PLUS_ONE : TRUTH_SINE;
            exact = exact && rounds_truth(cr, truth(x, function, y), rc, up_known, up, underflow_masked,
                                         truth_exact(x, function))
                          && (op == SINCOS_SINE ? (c->raised >> 6 & 1) == 0 : !up_known || (c->raised >> 6 & 1) == up);
            if (distance != 0 && (tiny(cr, underflow_masked) || tiny(hr, underflow_masked)))
                host_flags = (host_flags & ~0x10) | (flags & 0x10);   // (UE: each one's own result's)
        }
        if (distance == 1) off++;
        if (!exact || flags != host_flags || c2 != out || unchanged != out) {
            if (bad++ < 12)
                printf("%s rc %d om %d um %d  %04X:%016llX / %04X:%016llX  host %04X:%016llX %02X C2 %d  unit %04X:%016llX %02X C2 %d%s\n",
                       names[op], rc, overflow_masked, underflow_masked, y.se, (unsigned long long)y.m, x.se, (unsigned long long)x.m,
                       hr.se, (unsigned long long)hr.m, sw & 0x3F, out, cr.se, (unsigned long long)cr.m, flags, c2,
                       unchanged ? " unchanged" : "");
        } else if (clocks != (special ? 7 : op == TANGENT ? 41 : op == ARCTANGENT ? 35 : op == EXPONENTIAL ? 24
                                    : logarithm ? 32 : 23) || claimed != clocks - 6
                   || woken != clocks - 2) {
            if (slow++ < 12)
                printf("%s %04X:%016llX: finishing after %d clocks, claimed at %d, woken at %d\n", names[op], x.se,
                       (unsigned long long)x.m, clocks, claimed, woken);
        }
    }
    printf("%ld of %ld differ (%ld an ulp from the host's), %ld at the wrong clocks\n", bad, n, off, slow);
    return bad != 0 || slow != 0;
}
