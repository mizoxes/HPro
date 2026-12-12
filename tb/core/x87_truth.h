// x87_truth: the truth the benches check the transcendentals against (quadmath's 113 bits): the function of x
// reduced exactly by the x87's pi/2 to 66 bits, P (x = q P + r, q to nearest), and whether a result is that truth
// rounded by RC, the truth taken within 0.03 ulp (the unit's error before rounding, 0.022). Its users link
// -lquadmath.
#pragma once
#include <cstdint>
#include <quadmath.h>
struct reg80 { uint64_t m; uint16_t se; } __attribute__((packed));
enum truth_function { TRUTH_SINE, TRUTH_COSINE, TRUTH_TANGENT };
static __float128 value_of(reg80 v) {
    __float128 r = ldexpq((__float128)v.m, (v.se & 0x7FFF) - 16383 - 63);
    return v.se >> 15 ? -r : r;
}
// sin x, cos x or tan x by P (x normal, |x| < 2^63)
static __float128 truth(reg80 x, truth_function function) {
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
// v rounded to the register format by RC (a normal result)
static reg80 rounded(__float128 v, int rc) {
    bool negative = v < 0;
    int ex;
    __float128 scaled = ldexpq(frexpq(negative ? -v : v, &ex), 64);   // (in [2^63, 2^64))
    uint64_t m = (uint64_t)scaled;
    __float128 rest = scaled - m;
    bool up = rc == 0 ? rest > 0.5Q || (rest == 0.5Q && (m & 1)) : rc == 1 ? rest > 0 && negative
            : rc == 2 ? rest > 0 && !negative : false;
    if (up && ++m == 0) { m = 1ull << 63; ex++; }
    return {m, (uint16_t)((ex - 1 + 16383) | negative << 15)};
}
// whether r is t rounded by RC, t within 0.03 ulp; `up_known` when that leaves the rounding one way and r is
// clear of t by more (else C1 is the unit's own error's: the host's alike), `up` then whether it raised the
// magnitude (C1)
static bool rounds_truth(reg80 r, __float128 t, int rc, bool &up_known, bool &up) {
    __float128 slack = ldexpq(fabsq(t), -64) * 0.06Q;              // (0.03 ulp or more)
    reg80 low = rounded(t - slack, rc), high = rounded(t + slack, rc);
    auto same = [](reg80 a, reg80 b) { return a.m == b.m && a.se == b.se; };
    up_known = same(low, high) && fabsq(value_of(low) - t) > slack;
    up = fabsq(value_of(r)) > fabsq(t);
    return same(r, low) || same(r, high);
}
