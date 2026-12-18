// x87_operands: the transcendental functions' random operands and the host's x87 answers (every class,
// FPATAN's y near x, F2XM1's x near its table's points, the logarithms' x near 1), shared by the transcendental
// unit's check (x87_transcendental.cpp) and the flows' (x87_flow.cpp)
#pragma once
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
