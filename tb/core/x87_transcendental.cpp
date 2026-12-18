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
// alone), out of range `unchanged`; and its clocks: from the start to finishing 24, a tangent's 42, an
// arctangent's 37, an exponential's 25, a logarithm's 34, a special's 7, with the claim six clocks before
// finishing and the wakeup two. The host must be an x86 with an x87 (x86-64 has one): its instructions and
// FNSTSW are the reference. A general result is checked against the truth too (x87_truth.h): it must be the
// truth rounded by RC, and C1 whether that rounding raised the magnitude (where the truth's slack leaves it
// one way).
#include "Vx87_transcendental_bench.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include "x87_truth.h"
#include "x87_operands.h"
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
        } else if (clocks != (special ? 7 : op == TANGENT ? 42 : op == ARCTANGENT ? 37 : op == EXPONENTIAL ? 25
                                    : logarithm ? 34 : 24) || claimed != clocks - 6
                   || woken != clocks - 2) {
            if (slow++ < 12)
                printf("%s %04X:%016llX: finishing after %d clocks, claimed at %d, woken at %d\n", names[op], x.se,
                       (unsigned long long)x.m, clocks, claimed, woken);
        }
    }
    printf("%ld of %ld differ (%ld an ulp from the host's), %ld at the wrong clocks\n", bad, n, off, slow);
    return bad != 0 || slow != 0;
}
