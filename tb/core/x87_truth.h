// x87_truth: the truth the benches check the transcendentals against (quadmath's 113 bits): the function of x
// reduced exactly by the x87's pi/2 to 66 bits, P (x = q P + r, q to nearest), atan(y / x) (FPATAN's, of
// the quadrant: atan2), 2^x - 1 (F2XM1's), y log2 x (FYL2X's) or y log2(1 + x) (FYL2XP1's), and whether a result is that truth rounded by RC (a tiny one denormal, or with UE
// unmasked wrapped), the truth taken within 0.03 ulp (M5d3's bound on the error before rounding). Its users link
// -lquadmath.
#pragma once
#include <cstdint>
#include <quadmath.h>
struct reg80 { uint64_t m; uint16_t se; } __attribute__((packed));
enum truth_function { TRUTH_SINE, TRUTH_COSINE, TRUTH_TANGENT, TRUTH_ARCTANGENT, TRUTH_EXPONENTIAL, TRUTH_LOGARITHM,
                      TRUTH_LOGARITHM_PLUS_ONE };
static __float128 value_of(reg80 v) {
    int exponent = v.se & 0x7FFF;
    __float128 r = ldexpq((__float128)v.m, (exponent ? exponent : 1) - 16383 - 63);   // (a denormal's at 1)
    return v.se >> 15 ? -r : r;
}
// whether a transcendental's result v is below the smallest normal (UE masked: denormal; unmasked: wrapped, its
// exponent from 24576 down, past any result's)
static bool tiny(reg80 v, bool underflow_masked) {
    int exponent = v.se & 0x7FFF;
    return underflow_masked ? exponent == 0 && v.m != 0 : exponent > 0x5000 && exponent < 0x7FFF;
}
// whether FPATAN's operands are special (the host's rules: no truth): a NaN, an unsupported encoding; y 0 over x +0 or
// above, y finite over +infinity (0)
static bool arctangent_special(reg80 y, reg80 x) {
    auto top = [](reg80 v) { return (v.se & 0x7FFF) == 0x7FFF; };
    auto odd = [&](reg80 v) { return (top(v) && v.m << 1 != 0) || ((v.se & 0x7FFF) != 0 && !(v.m >> 63)); };
    bool zero_y = (y.se & 0x7FFF) == 0 && y.m == 0, infinite_x = top(x) && x.m << 1 == 0;
    return odd(y) || odd(x) || (!(x.se >> 15) && (zero_y || (infinite_x && !top(y))));
}
// the logarithms' argument: x, or 1 + x (exact in quad for x from 2^-40 on; from 2^64 on x, as the host's: its 1
// below x's last bit)
static __float128 argument_of(reg80 x, truth_function function) {
    bool plus_one = function == TRUTH_LOGARITHM_PLUS_ONE && (x.se & 0x7FFF) - 16383 < 64;
    return plus_one ? 1 + value_of(x) : value_of(x);
}
// whether the function's value is exact (in quad), so a result must be its rounding: F2XM1's at +-1 (1 and
// -1/2), the logarithms' where their argument is a power of two (y times an integer)
static bool truth_exact(reg80 x, truth_function function) {
    if (function == TRUTH_EXPONENTIAL) return (x.se & 0x7FFF) == 16383 && x.m == 1ull << 63;
    if (function != TRUTH_LOGARITHM && function != TRUTH_LOGARITHM_PLUS_ONE) return false;
    int exponent = (x.se & 0x7FFF) - 16383, power;
    if (function == TRUTH_LOGARITHM_PLUS_ONE && exponent < -40) return false;
    return frexpq(argument_of(x, function), &power) == 0.5Q;
}
// whether FYL2X's (or FYL2XP1's) operands are special (the host's rules: no truth): either not a finite nonzero number
// (an unsupported encoding, a NaN, a zero, an infinity), x below 0 (FYL2XP1's: from -1 down), FYL2X's x 1
static bool logarithm_special(reg80 y, reg80 x, bool plus_one) {
    auto ordinary = [](reg80 v) {
        int exponent = v.se & 0x7FFF;
        return exponent != 0x7FFF && (exponent == 0 ? v.m != 0 : v.m >> 63);
    };
    bool negative = x.se >> 15, past_minus_one = negative && (x.se & 0x7FFF) >= 16383;
    bool one = x.se == 16383 && x.m == 1ull << 63;
    return !ordinary(y) || !ordinary(x) || (plus_one ? past_minus_one : negative || one);
}
// whether F2XM1's x is special (the host's rules: no truth): not a number in [-1, 1], or a zero
static bool exponential_special(reg80 x) {
    int exponent = x.se & 0x7FFF;
    return exponent == 0x7FFF || (exponent != 0 && !(x.m >> 63)) || (exponent == 0 && x.m == 0)
        || (exponent >= 16383 && !(exponent == 16383 && x.m == 1ull << 63));
}
// sin x, cos x or tan x by P (x normal, |x| < 2^63); atan(y / x) (neither a NaN nor unsupported); 2^x - 1
static __float128 truth(reg80 x, truth_function function, reg80 y = {}) {
    if (function == TRUTH_LOGARITHM || function == TRUTH_LOGARITHM_PLUS_ONE) {
        int exponent = (x.se & 0x7FFF) - 16383;
        if (function == TRUTH_LOGARITHM_PLUS_ONE && exponent < -40)   // (y x first: x may be a quad subnormal)
            return value_of(y) * value_of(x) * (1 - value_of(x) / 2) / M_LN2q;
        return value_of(y) * log2q(argument_of(x, function));
    }
    if (function == TRUTH_EXPONENTIAL) {                            // (from 1/2: 2^x less 1, exact at +-1)
        __float128 v = value_of(x);
        return fabsq(v) >= 0.5Q ? exp2q(v) - 1 : expm1q(v * M_LN2q);
    }
    if (function == TRUTH_ARCTANGENT) {
        bool infinite_y = (y.se & 0x7FFF) == 0x7FFF, infinite_x = (x.se & 0x7FFF) == 0x7FFF;
        __float128 vy = infinite_y ? (y.se >> 15 ? -1 : 1) * HUGE_VALQ : value_of(y);
        __float128 vx = infinite_x ? (x.se >> 15 ? -1 : 1) * HUGE_VALQ : value_of(x);
        return atan2q(vy, vx);
    }
    const unsigned __int128 P = (unsigned __int128)0x3 << 64 | 0x243F6A8885A308D3ull;   // (lsb 2^-65)
    int e = (x.se & 0x7FFF) - 16383;
    unsigned __int128 q = 0;
    __float128 r = fabsq(value_of(x));
    if (e >= -2) {                                                  // (below, |x| < P/2: r is |x|)
        unsigned __int128 X = (unsigned __int128)x.m << (e + 2);    // (|x| in 2^-65s: exact, e <= 62)
        q = X / P;                                                  // (then to nearest: X + P/2 would overflow)
        __int128 rest = (__int128)(X - q * P);
        if (2 * rest > (__int128)P) { q++; rest -= (__int128)P; }
        r = ldexpq((__float128)rest, -65);
    }
    __float128 sine = sinq(r), cosine = cosq(r), v;
    if (function == TRUTH_TANGENT) v = q & 1 ? -cosine / sine : sine / cosine;
    else {
        if (function == TRUTH_SINE) v = q & 1 ? cosine : sine;
        else v = q & 1 ? -sine : cosine;
        if (q >> 1 & 1) v = -v;
    }
    return x.se >> 15 && function != TRUTH_COSINE ? -v : v;
}
// v (nonzero) rounded to the register format by RC: below the smallest normal, denormal (UE masked: rounded at
// 2^-16445) or, unmasked, its exponent wrapped up by 24576 (tiny after rounding)
static reg80 rounded(__float128 v, int rc, bool underflow_masked = true) {
    bool negative = v < 0;
    int ex;
    __float128 fraction = frexpq(negative ? -v : v, &ex);           // (in [1/2, 1))
    int exponent = ex - 1 + 16383, below = underflow_masked && exponent < 1 ? 1 - exponent : 0;
    __float128 scaled = ldexpq(fraction, 64 - below);               // (normal: in [2^63, 2^64))
    uint64_t m = (uint64_t)scaled;
    __float128 rest = scaled - m;
    bool up = rc == 0 ? rest > 0.5Q || (rest == 0.5Q && (m & 1)) : rc == 1 ? rest > 0 && negative
            : rc == 2 ? rest > 0 && !negative : false;
    if (up && ++m == 0) { m = 1ull << 63; exponent++; }
    if (below) exponent = m >> 63;                                  // (a denormal, or rounded up to the smallest normal)
    else if (exponent < 1) exponent += 24576;
    return {m, (uint16_t)(exponent | negative << 15)};
}
// whether r is t rounded by RC, t within 0.03 ulp; `up_known` when that leaves the rounding one way and r is
// clear of t by more (else C1 is the flow's own error's: the host's alike; nor for a wrapped result), `up` then
// whether it raised the magnitude (C1); an exact t (truth_exact) must round to r alone. Below 2^-16420
// quadmath's subnormals lack the bits, and from 2^16383 on its range: any r passes (the host's is the check).
static bool rounds_truth(reg80 r, __float128 t, int rc, bool &up_known, bool &up, bool underflow_masked = true,
                         bool exact = false) {
    up_known = up = false;
    if (fabsq(t) < ldexpq(1, -16420) || !(fabsq(t) < ldexpq(1, 16383))) return true;
    __float128 slack = ldexpq(fabsq(t), -64) * 0.06Q;              // (0.03 ulp or more)
    reg80 low = rounded(t - slack, rc, underflow_masked), high = rounded(t + slack, rc, underflow_masked);
    auto same = [](reg80 a, reg80 b) { return a.m == b.m && a.se == b.se; };
    bool wrapped = !underflow_masked && fabsq(t) < ldexpq(1, -16382);   // (its value 2^24576 times the result's)
    up_known = (exact || (same(low, high) && fabsq(value_of(low) - t) > slack)) && !wrapped;
    up = fabsq(value_of(r)) > fabsq(t);
    if (exact) return same(r, rounded(t, rc, underflow_masked));
    return same(r, low) || same(r, high);
}
