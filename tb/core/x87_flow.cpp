// x87_flow (the microcoded x87's fixed-point micro-ops, step4_plan.md M8b, M8c) against a C model, the host's
// x87 and the truth: random words (fixed points of every size and sign, scales near and far, notes) through each
// micro-op and its forms, x87 operands of every class through the steps that take them. ADDX, SHIFTX, NORMX,
// SELECTX, the steps (FPATAN's, the sine's and cosine's, F2XM1's, the logarithms'), TABLEX, MULX and REDUCEX (its x a normal operand below
// 2^63, its q the flow's) are integer arithmetic, compared bit for bit with the model below (its tables and
// constants read from x87_tables.svh, the RTL's own), the class steps' flags too; FLOATX's rounding is the
// host's x87 (FLD m80, FADD or FSCALE under RC at 64 bits, FNSAVE: no wait, so no trap; its inexact form a bit
// below the value): its result, PE, UE, OE and C1 compared. Built combinational (PIPELINED 0), or pipelined and
// clocked: each result at its stage. Combinational, the whole flows run too (docs/notes/m8_flows.md: FPATAN's 29
// micro-ops; FSIN's and FCOS's 21, a special's TRIG_CLASS alone; FSINCOS's, its sine's and cosine's; FPTAN's;
// F2XM1's 23; FYL2X's and FYL2XP1's 29), each on COUNT operands (x87_operands.h's) under each RC, OM and UM,
// checked: the result within an ulp of the host's (a special's exact), the truth rounded by RC with C1 its
// direction (FSINCOS's the cosine's), the flags the host's, out of range C2 and `unchanged`.
// usage: Vx87_flow COUNT TABLES.svh [pipelined]
#include "Vx87_flow.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <cctype>
#include <cstring>
#include <map>
#include <string>
#include <vector>
#include "x87_operands.h"

typedef __int128 i128;
typedef unsigned __int128 u128;
enum { ADDX, SHIFTX, NORMX, SELECTX, STEP, TABLEX, MULX, FLOATX, REDUCEX, OPERATIONS };   // hpro_pkg's x87_flow_t
enum { ATAN_CLASS, ATAN_P, ATAN_Q, ATAN_K, ATAN_NUM, ATAN_NORM, ATAN_BASE, ATAN_DONE,       // x87_step_t
       TRIG_CLASS, TRIG_X, TRIG_T, TRIG_LEAD, TAN_NORM, EXP_CLASS, EXP_FIX, LEAD, EXP_T, EXP_SUM,
       LOG_CLASS, LOG_ARGUMENT, LOG_HALVE, LOG_SUM, ATAN_DEN, STEPS };
enum { TABLE_RECIPROCAL, TABLE_ARCTANGENT, TABLE_TRIG_FIRST, TABLE_TRIG_SECOND, TABLE_EXPONENTIAL,   // flow_table_t
       TABLE_LOG_RECIPROCAL, TABLE_LOG, TABLES };
enum { SUBTRACTS = 0, AT_ZERO = 0, COMPLEMENT = 0, HALVED = 1, CONSTANT_B = 2, CONSTANT_ADDEND = 3, B_WHICH = 4,
       B_NEGATED = 8, ADDEND_WHICH = 9, ADDEND_NEGATED = 13, INEXACT = 0, NOTED_SIGN = 1, QUIET_C1 = 2,
       NOTED_EXACT = 3, FUNCTION_COSINE = 5, PLUS_ONE = 5, STEP_AT_ZERO = 7 };
enum { SPECIAL = 3, SWAPPED = 0, X_NEGATIVE = 1, Y_NEGATIVE = 2, W_NEGATIVE = 0, TAKEN = 0, ALONE = 1,   // notes
       USES_COSINE = 0, NEGATE = 1, REDUCED = 2, K_ZERO = 0, KEPT = 0, SMALL = 1, EXACT = 2 };
enum { IE = 0, DE = 1, ZE = 2, UE = 4, PE = 5, C2 = 9, UNCHANGED = 13 };                     // x87_raised_t's bits
enum { ONE = 1, ONE_HALF = 2, ONE_THIRD = 3, ONE_FIFTH = 4, ONE_SIXTH = 5, ONE_24TH = 6, ONE_120TH = 7,
       ONE_720TH = 8, LN2 = 9, HALF_PI = 10, TWO_OVER_PI = 11, ONE_FOURTH = 12, ONE_SEVENTH = 13, LOG2_E = 14 };                                                           // flow_constant_t's
static const char *CONSTANT_NAMES[] = {nullptr, nullptr, "ONE_HALF", "ONE_THIRD", "ONE_FIFTH", "ONE_SIXTH",
                                       "ONE_24TH", "ONE_120TH", "ONE_720TH", "LN2", "HALF_PI_FIXED", nullptr,
                                       "ONE_FOURTH", "ONE_SEVENTH", "LOG2_E"};
static i128 constants[16];                     // flow_constant_t's, 84 bits (the lsb 2^-82)
static std::vector<uint32_t> reciprocal;       // RECIPROCAL_TABLE
static std::vector<i128> arctangent;           // ARCTANGENT_TABLE (4097 rows)
static std::vector<i128> sine, cosine;         // SINE_TABLE, COSINE_TABLE (403 rows: k/512 to pi/4)
static std::vector<i128> half_power;           // EXPONENTIAL_TABLE (1025 rows: 2^(k/512) / 2, k from -512)
static std::vector<uint32_t> log_reciprocal;   // LOG_RECIPROCAL_TABLE (385 rows: R_k, k from -128)
static std::vector<i128> log_table;            // LOG_TABLE (1 + T_k)
static u128 half_pi;                           // HALF_PI, P: pi/2 to 66 bits (the lsb 2^-65)

static i128 wrap(i128 v, int bits) { return (i128)((u128)v << (128 - bits)) >> (128 - bits); }   // sign-extended
static u128 random128() { u128 v = 0; for (int k = 0; k < 8; k++) v = v << 16 ^ (u128)(rand() & 0xFFFF); return v; }

struct word { int notes; int scale; i128 fixed; };   // x87_scaled_t: notes 4, scale 18 signed, fixed 86 signed
static void put(VlWide<4> &w, word v) {
    u128 all = ((u128)v.fixed & (((u128)1 << 86) - 1)) | (u128)(v.scale & 0x3FFFF) << 86 | (u128)v.notes << 104;
    for (int k = 0; k < 4; k++) w[k] = (uint32_t)(all >> (32 * k));
}
static word get(const VlWide<4> &w) {
    u128 all = 0;
    for (int k = 3; k >= 0; k--) all = all << 32 | w[k];
    word v;
    v.fixed = wrap((i128)all, 86);
    v.scale = (int)((all >> 86) & 0x3FFFF);
    if (v.scale & 0x20000) v.scale -= 0x40000;
    v.notes = (int)((all >> 104) & 0xF);
    return v;
}
static int top_bit(u128 m) {                 // m's highest set bit (m not 0)
    return (uint64_t)(m >> 64) ? 127 - __builtin_clzll((uint64_t)(m >> 64)) : 63 - __builtin_clzll((uint64_t)m);
}
static bool same(word a, word b) { return a.notes == b.notes && a.scale == b.scale && a.fixed == b.fixed; }

// ---- the model ----
static i128 constant_of(int which, int negated) { return negated ? -constants[which] : constants[which]; }
static i128 shifted(i128 v, int left) {
    if (left >= 86 || left <= -86) return 0;
    return left >= 0 ? wrap((i128)((u128)v << left), 86) : v >> -left;
}
// an x87 value in a word (its low 80 bits) and back
static word value_word(reg80 v) { return {0, 0, (i128)v.se << 64 | v.m}; }
static reg80 value_in(word w) { return {(uint64_t)w.fixed, (uint16_t)((u128)w.fixed >> 64)}; }
// hpro_pkg's x87_class_of, x87_normal_of and x87_nan_result
struct value_class { bool zero, denormal, infinity, nan, signaling, unsupported; };
static value_class class_of(reg80 v) {
    int exponent = v.se & 0x7FFF;
    bool integer_bit = v.m >> 63, top = exponent == 0x7FFF, ones = (v.m << 1) != 0;
    return {exponent == 0 && v.m == 0, exponent == 0 && v.m != 0, top && integer_bit && !ones,
            top && integer_bit && ones, top && integer_bit && ones && !(v.m >> 62 & 1), !integer_bit && exponent != 0};
}
struct normal { uint64_t significand; int exponent; };
static normal normal_of(reg80 v) {
    int zeros = v.m ? __builtin_clzll(v.m) : 0, exponent = v.se & 0x7FFF;
    return {v.m << zeros, (exponent == 0 ? 1 : exponent) - 16383 - zeros};
}
static reg80 nan_result(reg80 a, reg80 b) {
    auto key = [](reg80 v) { return (u128)(v.m & ~(1ull << 63)) << 1 | (u128)!(v.se >> 15); };
    reg80 r = !class_of(b).nan || (class_of(a).nan && key(a) >= key(b)) ? a : b;
    r.m |= 1ull << 62;
    return r;
}
static u128 at_one(u128 m, int top) { return (top >= 82 ? m >> (top - 82) : m << (82 - top)) & (((u128)1 << 86) - 1); }
// the sine's and cosine's x special (TRIG_CLASS's `special`): all but a normal x from 2^-68 to below 2^63
static bool trig_special(reg80 x) {
    int exponent = x.se & 0x7FFF;
    return exponent == 0 || exponent == 0x7FFF || !(x.m >> 63) || exponent - 16383 < -68 || exponent - 16383 > 62;
}
// the sine's k: a rounded to 2^-9 (x87_flow.sv's point); the exponential's, signed (its power)
static int point_of(word a) { return (int)(wrap(a.fixed + ((i128)1 << 72), 86) >> 73) & 0x1FF; }
static int power_of(word a) { return (int)(wrap(a.fixed + ((i128)1 << 72), 86) >> 73); }
// the logarithms' row: k + 128, k = m' - 1 rounded to 2^-9 (x87_flow.sv's log_row)
static int log_row(i128 m) { return (int)(wrap(m - ((i128)1 << 82) + ((i128)1 << 72), 86) >> 73) + 128 & 0x1FF; }
// the steps (x87_flow.sv's): FPATAN's, a and b its y and x, or the words named; the sine's and cosine's, F2XM1's,
// a its x or the words named; raised the flags (the class steps'), UM a denormal's sine wrapped
static word step_model(uint32_t imm, word a, word b, bool underflow_masked, int &raised) {
    int step = imm & 31;
    word r = {0, 0, 0};
    raised = 0;
    reg80 y = value_in(a), x = value_in(b);
    value_class y_class = class_of(y), x_class = class_of(x);
    normal y_normal = normal_of(y), x_normal = normal_of(x);
    // (x87_flow.sv's order_key: the exponent, 0 read as 1, then the significand)
    auto key_above = [](reg80 p, reg80 q) {
        int pe = p.se & 0x7FFF ? p.se & 0x7FFF : 1, qe = q.se & 0x7FFF ? q.se & 0x7FFF : 1;
        return pe != qe ? pe > qe : p.m > q.m;
    };
    bool above = y_class.infinity ? !x_class.infinity
               : x_class.infinity || y_class.zero ? false
               : x_class.zero || key_above(y, x);
    bool z_zero = y_class.zero || x_class.zero || y_class.infinity != x_class.infinity;
    normal smaller = above ? x_normal : y_normal, larger = above ? y_normal : x_normal;
    int d = smaller.exponent - larger.exponent;
    bool swapped = a.notes >> SWAPPED & 1, x_negative = a.notes >> X_NEGATIVE & 1, y_negative = a.notes >> Y_NEGATIVE & 1;
    switch (step) {
    case ATAN_CLASS: {
        reg80 special = {0xC000000000000000ull, 0xFFFF};                     // (the indefinite)
        bool denormal = x_class.denormal || y_class.denormal;
        r.notes = 1 << SPECIAL;
        if (x_class.unsupported || y_class.unsupported) raised = 1 << IE;
        else if (x_class.nan || y_class.nan) {
            raised = (x_class.signaling || y_class.signaling) << IE;
            special = nan_result(y, x);
        } else if ((y_class.zero && !(x.se >> 15)) || (x_class.infinity && !(x.se >> 15) && !y_class.infinity)) {
            special = {0, (uint16_t)(y.se & 0x8000)};
            raised = denormal << DE;
        } else {
            r.notes = 0;
            raised = denormal << DE;
        }
        if (r.notes) r.fixed = (i128)special.se << 64 | special.m;
        break;
    }
    case ATAN_P:
        r.notes = above << SWAPPED | (x.se >> 15) << X_NEGATIVE | (y.se >> 15) << Y_NEGATIVE;
        r.fixed = (i128)smaller.significand << 19;
        if (z_zero) r.fixed = 0;
        else if (d >= -18) r.fixed >>= -d;
        else r.scale = d;
        break;
    case ATAN_Q: r.fixed = (i128)larger.significand << 19; break;
    case ATAN_K: {
        uint64_t estimate = ((uint64_t)(a.fixed >> 66) & 0x1FFFF) * ((uint64_t)(b.fixed >> 68) & 0x3FFF);
        int k = a.scale != 0 ? 0 : (int)(estimate >> 18) > 4096 ? 4096 : (int)(estimate >> 18);
        r.notes = a.notes;
        r.fixed = (i128)k << 70;
        break;
    }
    case ATAN_NUM:
        r = a;
        if (b.fixed != 0) { r.scale = 0; r.fixed = wrap(a.fixed - b.fixed, 86); }
        break;
    case ATAN_DEN:
        r = a;
        if (a.fixed >> 83 & 1) r.fixed = a.fixed >> 1;
        break;
    case ATAN_NORM: {
        u128 m = a.fixed < 0 ? (u128)-a.fixed : (u128)a.fixed, den = (u128)b.fixed & (((u128)1 << 86) - 1);
        int top = m ? top_bit(m) : 0, den_top = den ? top_bit(den) : 0;
        r.notes = (a.fixed < 0) << W_NEGATIVE;
        r.fixed = (i128)at_one(m, top);
        r.scale = (int)wrap(a.scale + top - den_top, 18);
        break;
    }
    case TAN_NORM: {
        u128 m = a.fixed < 0 ? (u128)-a.fixed : (u128)a.fixed, den = (u128)b.fixed & (((u128)1 << 86) - 1);
        int top = m ? top_bit(m) : 0, den_top = den ? top_bit(den) : 0;
        r.notes = ((a.notes ^ b.notes) >> NEGATE & 1) << NEGATE;
        r.fixed = (i128)at_one(m, top);
        r.scale = (int)wrap(a.scale - b.scale + top - den_top, 18);
        break;
    }
    case ATAN_BASE: {
        i128 half_pi = constants[HALF_PI], base = !swapped && !x_negative ? a.fixed : swapped && !x_negative
                     ? half_pi - a.fixed : !swapped ? half_pi + half_pi - a.fixed : half_pi + a.fixed;
        r.fixed = wrap(y_negative ? -base : base, 86);
        r.notes = (y_negative ^ (swapped != x_negative)) << TAKEN | (a.fixed == 0 && !swapped && !x_negative) << ALONE;
        break;
    }
    case ATAN_DONE: {
        bool alone = a.notes >> ALONE & 1;
        i128 lead = alone ? b.fixed : b.scale > 0 ? 0 : shifted(b.fixed, b.scale), base = alone ? 0 : a.fixed;
        r.fixed = wrap((a.notes >> TAKEN ^ b.notes >> W_NEGATIVE) & 1 ? base - lead : base + lead, 86);
        r.scale = alone ? b.scale : 0;
        break;
    }
    case TRIG_CLASS: {                                  // (y is a's value: the sine's x)
        bool cosine_of = imm >> FUNCTION_COSINE & 1, out = !y_class.nan && !y_class.infinity && !y_class.denormal
                         && !y_class.zero && y_normal.exponent >= 63;
        bool tiny_argument = (y.se & 0x7FFF) != 0 && y_normal.exponent < -68;
        reg80 special = y, one = {1ull << 63, 0x3FFF};
        if (y_class.unsupported || y_class.infinity) { raised = 1 << IE; special = {0xC000000000000000ull, 0xFFFF}; }
        else if (y_class.nan) { raised = y_class.signaling << IE; special.m |= 1ull << 62; }
        else if (y_class.zero) { if (cosine_of) special = one; }
        else if (y_class.denormal || tiny_argument) {
            raised = y_class.denormal << DE | 1 << PE;
            if (cosine_of) special = one;
            else if (y_class.denormal && y.m >> 63) special.se = (uint16_t)((y.se & 0x8000) | 1);
            else if (y_class.denormal) {
                raised |= 1 << UE;
                if (!underflow_masked)
                    special = {y_normal.significand, (uint16_t)((y.se & 0x8000) | ((y_normal.exponent + 16383 + 24576) & 0x7FFF))};
            }
        } else if (out) raised = 1 << UNCHANGED | 1 << C2;
        r = value_word(special);                        // (a general x: itself)
        break;
    }
    case EXP_CLASS: {                                   // (y is a's value: x)
        reg80 special = y;
        r.notes = 1 << SPECIAL;
        if (y_class.unsupported) { raised = 1 << IE; special = {0xC000000000000000ull, 0xFFFF}; }
        else if (y_class.nan) { raised = y_class.signaling << IE; special.m |= 1ull << 62; }
        else if (y_class.infinity) { if (y.se >> 15) special = {1ull << 63, 0xBFFF}; }
        else if ((y.se & 0x7FFF) >= 16383) {
            raised = 1 << PE;
            if (y.se == 0xBFFF && y.m == 1ull << 63) special = {1ull << 63, 0xBFFE};
        }
        else if (!y_class.zero) { r.notes = 0; raised = y_class.denormal << DE; }
        if (r.notes) r.fixed = (i128)special.se << 64 | special.m;
        break;
    }
    case EXP_FIX: {
        i128 lead = (i128)y_normal.significand << 19;
        r.fixed = shifted(y.se >> 15 ? -lead : lead, y_normal.exponent);
        break;
    }
    case LEAD: {
        i128 lead = (i128)y_normal.significand << 19;
        r = {0, y_normal.exponent, y.se >> 15 ? -lead : lead};
        break;
    }
    case EXP_T: r.fixed = wrap(a.fixed - ((i128)power_of(a) << 73), 86); break;
    case LOG_CLASS: {                                   // (y a's value, x b's)
        bool plus_one = imm >> PLUS_ONE & 1, x_negative = x.se >> 15;
        bool log_negative = plus_one ? x_negative : (x.se & 0x7FFF) < 16383;
        bool log_infinite = x_class.infinity || (!plus_one && x_class.zero);
        bool log_zero = plus_one ? x_class.zero : x.se == 16383 && x.m == 1ull << 63;
        reg80 special = {0xC000000000000000ull, 0xFFFF};
        r.notes = 1 << SPECIAL;
        if (x_class.unsupported || y_class.unsupported) raised = 1 << IE;
        else if (x_class.nan || y_class.nan) {
            raised = (x_class.signaling || y_class.signaling) << IE;
            special = nan_result(y, x);
        } else if ((x_negative && (plus_one ? x_class.infinity : !x_class.zero)) || (log_infinite && y_class.zero)
                   || (log_zero && y_class.infinity)) raised = 1 << IE;
        else if (plus_one && x_negative && (x.se & 0x7FFF) >= 16383) {
            if (y_class.zero || y_class.infinity) special = {y.m, (uint16_t)(y.se ^ 0x8000)};
            else { special = x; raised = 1 << PE | y_class.denormal << DE; }
        } else if (log_infinite || log_zero || y_class.zero || y_class.infinity) {
            bool infinite = log_infinite || y_class.infinity;
            special = {infinite ? 1ull << 63 : 0, (uint16_t)(((y.se >> 15) ^ log_negative) << 15 | (infinite ? 0x7FFF : 0))};
            raised = !plus_one && x_class.zero && !y_class.infinity ? 1 << ZE : (x_class.denormal || y_class.denormal) << DE;
        } else {
            r.notes = 0;
            raised = (x_class.denormal || y_class.denormal) << DE;
        }
        if (r.notes) r.fixed = (i128)special.se << 64 | special.m;
        break;
    }
    case LOG_ARGUMENT: {                                // (x a's value: y here)
        bool plus_one = imm >> PLUS_ONE & 1;
        i128 lead = (i128)y_normal.significand << 19, one = (i128)1 << 82;
        r.notes = (plus_one && y_normal.exponent < -10) << SMALL;
        if (!plus_one || y_normal.exponent >= 0) {
            r.scale = wrap(y_normal.exponent, 18);
            r.fixed = plus_one && y_normal.exponent < 64 ? lead + shifted(one, -y_normal.exponent) : lead;
        } else r.fixed = y.se >> 15 ? one - shifted(lead, y_normal.exponent) : one + shifted(lead, y_normal.exponent);
        break;
    }
    case LOG_HALVE:
        r = a;
        if (a.fixed >> 81 & 1) { r.scale = (int)wrap(a.scale + 1, 18); r.fixed = a.fixed >> 1; }
        r.notes = (r.notes & ~(1 << KEPT)) | (log_row(r.fixed) == 128 && r.scale == 0) << KEPT;
        if (imm >> STEP_AT_ZERO & 1) r.scale = 0;
        break;
    case LOG_SUM:
        if (a.notes >> KEPT & 1) { r.scale = b.scale; r.fixed = b.fixed; break; }
        else {
            int e_magnitude = a.scale < 0 ? -a.scale : a.scale, e_bits = 0;
            while (e_bits < 17 && e_magnitude >> e_bits) e_bits++;
            i128 sum = ((i128)a.scale << 82) + a.fixed - ((i128)1 << 82) + shifted(b.fixed, b.scale);
            r.scale = e_bits;
            r.fixed = wrap(sum >> e_bits, 86);
            r.notes = (b.fixed == 0) << EXACT;
        }
        break;
    case EXP_SUM:
        r = a.notes >> K_ZERO & 1 ? b : word{0, 0, wrap(a.fixed * 2 - ((i128)1 << 82) + b.fixed, 86)};
        break;
    case TRIG_X: r = {0, y_normal.exponent, (i128)y_normal.significand << 19}; break;
    case TRIG_T: r = a; r.scale = 0; r.fixed = wrap(a.fixed - ((i128)point_of(a) << 73), 86); break;
    case TRIG_LEAD: {
        u128 m = a.fixed < 0 ? (u128)-a.fixed : (u128)a.fixed;
        int top = m ? top_bit(m) : 0;
        r = a;
        if (point_of(a)) { r.scale = 0; r.fixed = wrap(a.fixed - ((i128)point_of(a) << 73), 86); }
        else if (a.notes >> REDUCED & 1) { r.scale = top - 82; r.fixed = (i128)at_one(m, top); }
        else { r.scale = b.scale; r.fixed = b.fixed; }
        if (a.notes >> USES_COSINE & 1) r.fixed = wrap(-r.fixed, 86);
        break;
    }
    }
    return r;
}
// REDUCEX (x87_flow.sv's): r = |x| - q P (x a normal value below 2^63, q x/P's floor or one less: the flow's),
// one step down to |r| <= P/2, its magnitude at scale 0 (|x| itself below 2^-1); the notes
static word reduce_model(uint32_t imm, word a, word b) {
    reg80 x = value_in(a);
    normal n = normal_of(x);
    bool cosine_of = imm >> FUNCTION_COSINE & 1, reduced = n.exponent >= -1, r_negative = false;
    int quadrant = 0;
    word r = {0, 0, 0};
    if (reduced) {
        u128 q = (u128)b.fixed, X = (u128)n.significand << (n.exponent + 2);
        i128 rest = (i128)(X - q * half_pi);
        quadrant = (int)(q & 3);
        if (2 * rest > (i128)half_pi) { rest -= (i128)half_pi; quadrant = (quadrant + 1) & 3; }
        r_negative = rest < 0;
        r.fixed = (r_negative ? -rest : rest) << 17;
    } else {
        int left = n.exponent + 19;
        r.fixed = left >= 0 ? (i128)n.significand << left : left <= -64 ? 0 : (i128)(n.significand >> -left);
    }
    bool odd = quadrant & 1, half = quadrant >> 1 & 1;
    bool negate = cosine_of ? half ^ odd ^ (odd && r_negative) : (x.se >> 15) ^ half ^ (!odd && r_negative);
    r.notes = (cosine_of ? !odd : odd) << USES_COSINE | negate << NEGATE | reduced << REDUCED;
    return r;
}
static word model(int op, uint32_t imm, word a, word b, bool underflow_masked, int &raised) {
    word r = a;
    raised = 0;
    switch (op) {
    case STEP: r = step_model(imm, a, b, underflow_masked, raised); break;
    case REDUCEX: r = reduce_model(imm, a, b); break;
    case ADDX:
        r.fixed = wrap(imm >> SUBTRACTS & 1 ? a.fixed - b.fixed : a.fixed + b.fixed, 86);
        if (a.fixed == 0) r.scale = b.scale;
        break;
    case SHIFTX: {
        int target = (int)(imm & 0x3FFFF);
        if (target & 0x20000) target -= 0x40000;
        r.scale = target;
        r.fixed = shifted(a.fixed, a.scale - target);
        break;
    }
    case NORMX: {
        u128 m = a.fixed < 0 ? (u128)-a.fixed : (u128)a.fixed;
        if (m == 0) break;
        int top = top_bit(m);
        m = top >= 82 ? m >> (top - 82) : m << (82 - top);
        r.fixed = a.fixed < 0 ? -(i128)m : (i128)m;
        r.scale = imm >> AT_ZERO & 1 ? 0 : wrap(a.scale + top - 82, 18);
        break;
    }
    case SELECTX: if (a.notes >> (imm & 3) & 1) r = b; break;
    case TABLEX: {
        int k = (int)(a.fixed >> 70) & 0x1FFF, which = imm & 7;
        bool swapped = a.notes >> USES_COSINE & 1;
        r.scale = which == TABLE_LOG ? a.scale : 0;
        if (which == TABLE_EXPONENTIAL) r.notes = (power_of(a) == 0) << K_ZERO;
        r.fixed = which == TABLE_LOG ? log_table[log_row(a.fixed)]
                : which == TABLE_LOG_RECIPROCAL ? (i128)log_reciprocal[log_row(a.fixed)] << 69
                : which == TABLE_EXPONENTIAL ? half_power[power_of(a) + 512]
                : which == TABLE_ARCTANGENT ? arctangent[k & 0x1000 ? 4096 : k & 0xFFF]
                : which == TABLE_TRIG_FIRST ? (swapped ? cosine : sine)[point_of(a)]
                : which == TABLE_TRIG_SECOND ? (swapped ? sine : cosine)[point_of(a)]
                : (i128)reciprocal[(int)(a.fixed >> 69) & 0x1FFF] << 68;
        break;
    }
    case MULX: {
        i128 f = wrap(a.fixed, 84), g;
        if (imm >> CONSTANT_B & 1) g = wrap(constant_of(imm >> B_WHICH & 15, imm >> B_NEGATED & 1), 84);
        else if (imm >> COMPLEMENT & 1) g = wrap(((i128)1 << 83) - wrap(b.fixed, 84), 84);
        else g = wrap(b.fixed, 84);
        int scale = a.scale + (imm >> CONSTANT_B & 1 ? 0 : b.scale);
        if (imm >> HALVED & 1) { f >>= 1; g >>= 1; scale += 2; }
        // floor(f g / 2^82), g = gh 2^42 + gl: floor((f gh + floor(f gl / 2^42)) / 2^40)
        i128 gl = g & (((i128)1 << 42) - 1), gh = g >> 42;
        i128 product = (f * gh + ((f * gl) >> 42)) >> 40;
        i128 addend = imm >> CONSTANT_ADDEND & 1 ? constant_of(imm >> ADDEND_WHICH & 15, imm >> ADDEND_NEGATED & 1) : 0;
        r.fixed = wrap(product + addend, 86);
        r.scale = wrap(scale, 18);
        break;
    }
    }
    return r;
}

// ---- FLOATX's reference: the host's x87 ----
static reg80 exact(int sign, u128 m, int exponent) {   // +-m (at most 64 significant bits) times 2^exponent, normal
    reg80 v = {0, 0};
    if (m == 0) return v;
    int top = top_bit(m);
    v.m = (uint64_t)(top >= 63 ? m >> (top - 63) : m << (63 - top));
    v.se = (uint16_t)(sign << 15 | (16383 + top + exponent));
    return v;
}
// fixed 2^(scale - 82) rounded by RC at 64 bits: as high + low (its top bits and its low 22, each exact) when its
// exponent is ordinary, else (its significant bits at most 64: random_word's) as the fixed point times 2^half,
// each exact, half the exponent in each (FMUL rounds as x87_round does, C1 too; FSCALE's C1 differs).
// Inexact (ordinary exponents): a bit below its 64 significant bits too (below a short value's 64th, the low
// part; below a long one's lsb, in the low part), so the host's sum is rounded once. Negated: its sign the other
static void host_float(word a, bool inexact, bool negated, int rc, int unmasked, reg80 &r, int &sw) {
    int sign = (a.fixed < 0) ^ negated;
    u128 m = a.fixed < 0 ? (u128)-a.fixed : (u128)a.fixed;
    uint16_t cw = (uint16_t)((0x007F & ~unmasked) | 3 << 8 | rc << 10), s;
    uint8_t image[108];
    if (a.scale > -16000 && a.scale < 16000) {
        reg80 high = exact(sign, m >> 22, 22 + a.scale - 82), low = exact(sign, m & ((1u << 22) - 1), a.scale - 82);
        if (inexact && top_bit(m) < 64) { high = exact(sign, m, a.scale - 82); low = exact(sign, 1, a.scale - 82 + top_bit(m) - 66); }
        else if (inexact) low = exact(sign, (m & ((1u << 22) - 1)) << 1 | 1, a.scale - 83);
        __asm__ volatile("fninit; fldcw %2; fldt %3; fldt %4; faddp; fnstsw %1; fnsave %0"
                         : "=m"(image), "=m"(s) : "m"(cw), "m"(high), "m"(low));
    } else {
        int half = (a.scale - 82) / 2;
        reg80 x = exact(sign, m, a.scale - 82 - half), power = exact(0, 1, half);
        __asm__ volatile("fninit; fldcw %2; fldt %3; fldt %4; fmulp; fnstsw %1; fnsave %0"
                         : "=m"(image), "=m"(s) : "m"(cw), "m"(x), "m"(power));
    }
    memcpy(&r, image + 28, 10);
    sw = s;
}

// a word: its fixed point's bits from none to all, now and then a run of ones; far, a scale past the ordinary
// exponents, its significant bits at most 64 (FSCALE's operand: host_float's)
static word random_word(int far) {
    word v;
    int bits = far ? rand() % 65 : rand() % 87;
    u128 m = bits ? random128() >> (128 - bits) : 0;
    if (!far && rand() % 8 == 0) m |= ((u128)1 << (rand() % 86 + 1)) - 1;
    if (far && bits) m <<= rand() % (87 - bits);
    v.fixed = wrap(rand() & 1 ? -(i128)m : (i128)m, 86);
    v.scale = far ? rand() % 33000 - 16500 : rand() % 200 - 100;
    v.notes = rand() & 15;
    return v;
}

static i128 hex_value(const char *p) {           // hex digits (and _) from p
    i128 v = 0;
    for (; isxdigit((unsigned char)*p) || *p == '_'; p++)
        if (*p != '_') v = v << 4 | (i128)(isdigit((unsigned char)*p) ? *p - '0' : (*p | 0x20) - 'a' + 10);
    return v;
}
static bool read_tables(const char *path) {
    FILE *f = fopen(path, "r");
    if (!f) { perror(path); return false; }
    std::map<std::string, i128> named;
    char line[512];
    bool in_reciprocal = false, in_log_reciprocal = false;
    std::vector<i128> *rows = nullptr;             // an 84-bit table being read
    while (fgets(line, sizeof line, f)) {
        if (strstr(line, "LOG_RECIPROCAL_TABLE [")) { in_log_reciprocal = true; continue; }
        if (strstr(line, "RECIPROCAL_TABLE [")) { in_reciprocal = true; continue; }
        if (strstr(line, " LOG_TABLE [")) { rows = &log_table; continue; }
        if (strstr(line, " ARCTANGENT_TABLE [")) { rows = &arctangent; continue; }
        if (strstr(line, " SINE_TABLE [")) { rows = &sine; continue; }
        if (strstr(line, " COSINE_TABLE [")) { rows = &cosine; continue; }
        if (strstr(line, " EXPONENTIAL_TABLE [")) { rows = &half_power; continue; }
        if (rows) {
            for (char *p = strstr(line, "84'h"); p; p = strstr(p + 4, "84'h")) rows->push_back(hex_value(p + 4));
            if (strstr(line, "};")) rows = nullptr;
            continue;
        }
        if (char *p = strstr(line, "HALF_PI_RECIPROCAL = 72'h")) { constants[TWO_OVER_PI] = hex_value(p + 25) << 10; continue; }
        if (char *p = strstr(line, " HALF_PI = 66'h")) { half_pi = (u128)hex_value(p + 15); continue; }
        if (in_reciprocal || in_log_reciprocal) {
            for (char *p = strstr(line, "14'h"); p; p = strstr(p + 4, "14'h"))
                (in_reciprocal ? reciprocal : log_reciprocal).push_back((uint32_t)strtoul(p + 4, nullptr, 16));
            if (strstr(line, "};")) in_reciprocal = in_log_reciprocal = false;
            continue;
        }
        char name[64], digits[64];
        if (sscanf(line, " localparam logic [83:0] %63s = 84'h%63[0-9A-Fa-f_];", name, digits) == 2)
            named[name] = hex_value(digits);
    }
    fclose(f);
    constants[0] = 0;
    constants[1] = (i128)1 << 82;
    for (int k = 2; k <= LOG2_E; k++) {
        if (k == TWO_OVER_PI) continue;
        if (!named.count(CONSTANT_NAMES[k])) { fprintf(stderr, "x87_flow: %s not in %s\n", CONSTANT_NAMES[k], path); return false; }
        constants[k] = named[CONSTANT_NAMES[k]];
    }
    if (reciprocal.size() != 8192) { fprintf(stderr, "x87_flow: RECIPROCAL_TABLE has %zu entries\n", reciprocal.size()); return false; }
    if (arctangent.size() != 4097) { fprintf(stderr, "x87_flow: ARCTANGENT_TABLE has %zu entries\n", arctangent.size()); return false; }
    if (sine.size() != 403 || cosine.size() != 403) { fprintf(stderr, "x87_flow: SINE_TABLE, COSINE_TABLE not 403 rows\n"); return false; }
    if (half_power.size() != 1025) { fprintf(stderr, "x87_flow: EXPONENTIAL_TABLE has %zu rows\n", half_power.size()); return false; }
    if (log_reciprocal.size() != 385 || log_table.size() != 385) { fprintf(stderr, "x87_flow: LOG_RECIPROCAL_TABLE, LOG_TABLE not 385 rows\n"); return false; }
    if (!half_pi || !constants[TWO_OVER_PI]) { fprintf(stderr, "x87_flow: HALF_PI or HALF_PI_RECIPROCAL not in %s\n", path); return false; }
    return true;
}

// a micro-op and what it must give
struct trial { int op; uint32_t imm; word a, b; int rc, unmasked; };
// a normal operand below 2^63 (REDUCEX's x: TRIG_CLASS's general one)
static reg80 general_operand() {
    for (;;) {
        reg80 x = operand();
        int exponent = x.se & 0x7FFF;
        if (exponent != 0 && exponent - 16383 <= 62 && x.m >> 63) return x;
    }
}
// the sine's a: in [0, pi/4], now and then small (to k 0)
static word reduced_word() {
    u128 m = random128() % (half_pi << 16) >> (rand() % 4 == 0 ? rand() % 90 : 0);
    return {rand() & 7, 0, (i128)m};
}
// the logarithms' m' (LOG_HALVE's): in [0.75, 1.5), its significand's 64 bits, at a scale; its notes
static word argument_word() {
    i128 m = ((i128)3 << 80) + (i128)(random128() % ((u128)3 << 80)) & ~(((i128)1 << 18) - 1);
    return {rand() & 15, rand() % 4 ? rand() % 9 - 4 : rand() % 32893 - 16446, m};
}
// the exponential's x fixed: in [-1, 1] at scale 0
static word power_word() {
    i128 m = (i128)(random128() % (((u128)1 << 82) + 1)) >> (rand() % 4 == 0 ? rand() % 90 : 0);
    return {rand() & 15, 0, rand() & 1 ? -m : m};
}
static trial random_trial() {
    trial t;
    t.op = rand() % OPERATIONS;
    t.imm = (uint32_t)rand() & 0x3FFF;
    if (t.op == STEP) t.imm = (uint32_t)(rand() % STEPS) | (uint32_t)(rand() & 1) << FUNCTION_COSINE;
    if (t.op == SHIFTX) t.imm = (uint32_t)(rand() % 300 - 150) & 0x3FFFF;
    if (t.op == TABLEX) t.imm = (uint32_t)(rand() % TABLES);
    if (t.op == MULX && t.imm >> CONSTANT_B & 1) t.imm = (t.imm & ~(15u << B_WHICH)) | (uint32_t)(rand() % 12) << B_WHICH;
    if (t.op == MULX) t.imm = (t.imm & ~(15u << ADDEND_WHICH)) | (uint32_t)(rand() % 12) << ADDEND_WHICH;
    t.a = random_word(t.op == FLOATX && rand() % 4 == 0);
    t.b = random_word(0);
    if (t.op == FLOATX && (t.a.scale <= -16000 || t.a.scale >= 16000)) t.imm &= ~(1u << INEXACT);   // (host_float's)
    int step = t.imm & 31;
    if (t.op == STEP && step <= ATAN_Q) {                          // (x87 operands: y and x)
        reg80 x = operand();
        t.a = value_word(dividend(x));
        t.b = value_word(x);
    }
    if (t.op == STEP && (step == TRIG_CLASS || step == TRIG_X)) t.a = value_word(operand());
    if (t.op == STEP && (step == TRIG_T || step == TRIG_LEAD) && rand() % 2) t.a = reduced_word();
    if (t.op == STEP && step >= EXP_CLASS && step <= LEAD) t.a = value_word(power());
    if (t.op == STEP && step == EXP_T) t.a = power_word();
    if (t.op == STEP && step == LOG_CLASS) {                       // (y and x)
        t.b = value_word(argument(t.imm >> PLUS_ONE & 1));
        t.a = value_word(multiplier());
    }
    if (t.op == STEP && step == LOG_ARGUMENT) t.a = value_word(argument(t.imm >> PLUS_ONE & 1));
    if (t.op == STEP && step == LOG_HALVE) {                       // (m normalized, at E)
        t.imm |= (uint32_t)(rand() & 1) << STEP_AT_ZERO;
        t.a = argument_word();
        t.a.fixed = ((i128)1 << 82) + (t.a.fixed & (((i128)1 << 82) - 1));
    }
    if (t.op == STEP && step == LOG_SUM) {                         // (1 + T_k at E, the series)
        t.a = argument_word();
        t.b.fixed = wrap(t.b.fixed, 84) >> (rand() % 12);
    }
    if (t.op == REDUCEX) {                                         // (x and its q, as the flow makes it)
        int ignored;
        t.a = value_word(general_operand());
        word magnitude = model(STEP, TRIG_X, t.a, t.b, true, ignored);
        word scaled = model(MULX, 1u << CONSTANT_B | TWO_OVER_PI << B_WHICH, magnitude, t.b, true, ignored);
        t.b = model(SHIFTX, 82, scaled, t.b, true, ignored);
    }
    if (t.op == ADDX && rand() % 2) t.b.scale = t.a.scale;
    if (t.op == TABLEX || (t.op == MULX && rand() % 2)) { t.a.fixed = wrap(t.a.fixed, 84); t.a.scale = rand() % 9 - 4; }
    if (t.op == TABLEX && t.imm >= TABLE_LOG_RECIPROCAL) t.a = argument_word();
    else if (t.op == TABLEX && t.imm == TABLE_EXPONENTIAL) t.a = power_word();
    else if (t.op == TABLEX && t.imm >= TABLE_TRIG_FIRST) t.a = reduced_word();
    t.rc = rand() & 3;
    t.unmasked = (t.op == FLOATX || (t.op == STEP && step == TRIG_CLASS)) && rand() % 8 == 0 ? (rand() & 1 ? 0x08 : 0x10) : 0;
    return t;
}
static void hex86(char *out, i128 v) { sprintf(out, "%016llx%016llx", (unsigned long long)((u128)v >> 64), (unsigned long long)v); }
// the unit's answer to t (its result word, or FLOATX's value and raised; TRIG_CLASS's class) against the model's
// or the host's
static bool check(const trial &t, const VlWide<4> &result, int raised) {
    int want_raised = 0;
    char a[40], b[40], got_text[40], want_text[40];
    hex86(a, t.a.fixed); hex86(b, t.b.fixed);
    if (t.op == FLOATX) {
        u128 got = 0;
        for (int k = 3; k >= 0; k--) got = got << 32 | result[k];
        reg80 want = {0, 0};
        int sw = 0;
        if (t.b.notes >> SPECIAL & 1) { want.m = (uint64_t)t.b.fixed; want.se = (uint16_t)((u128)t.b.fixed >> 64); }
        else if (t.a.fixed != 0)
            host_float(t.a, (t.imm >> INEXACT & 1) && !(t.imm >> NOTED_EXACT & t.a.notes >> EXACT & 1),
                       (t.imm >> NOTED_SIGN & t.a.notes >> NEGATE) & 1, t.rc, t.unmasked, want, sw);
        if ((t.imm >> INEXACT & t.imm >> NOTED_EXACT & t.a.notes >> EXACT & 1) && !(t.b.notes >> SPECIAL & 1)
            && t.a.fixed != 0)                             // (exact: PE still, UE with a denormal, FLOATX's)
            sw |= 0x20 | ((want.se & 0x7FFF) == 0 ? 0x10 : 0);
        // PE UE OE (the status word's bits 5:3, the raised's exceptions alike), and C1 the round-up when inexact
        // (quiet: none)
        want_raised = (sw & 0x38) | ((sw & 0x20) && (sw >> 9 & 1) && !(t.imm >> QUIET_C1 & 1) ? 0x40 : 0);
        int got_raised = (raised & 0x38) | ((raised & 0x20) && (raised & 0x40) ? 0x40 : 0);
        if ((uint64_t)got == want.m && (uint16_t)(got >> 64) == want.se && got_raised == want_raised) return true;
        printf("FLOATX%s%s a (%x) %s scale %d, b's notes %x, rc %d, unmasked %02x: %04x %016llx raised %02x, the host's %04x %016llx %02x\n",
               t.imm >> INEXACT & 1 ? " inexact" : "", t.imm >> NOTED_SIGN & 1 ? " noted" : "", t.a.notes, a, t.a.scale, t.b.notes, t.rc, t.unmasked, (unsigned)(uint16_t)(got >> 64), (unsigned long long)got,
               got_raised, want.se, (unsigned long long)want.m, want_raised);
        return false;
    }
    word want = model(t.op, t.imm, t.a, t.b, !(t.unmasked & 0x10), want_raised), got = get(result);
    if (same(got, want) && raised == want_raised) return true;
    hex86(got_text, got.fixed); hex86(want_text, want.fixed);
    printf("op %d imm %05x a (%x %d %s) b (%x %d %s): (%x %d %s) raised %02x, the model's (%x %d %s) %02x\n",
           t.op, t.imm, t.a.notes, t.a.scale, a, t.b.notes, t.b.scale, b, got.notes, got.scale, got_text, raised,
           want.notes, want.scale, want_text, want_raised);
    return false;
}
// TRIG_CLASS's branch, as it executes: x special (every other micro-op's 0)
static bool check_special(const trial &t, bool special) {
    bool want = t.op == STEP && (t.imm & 31) == TRIG_CLASS && trig_special(value_in(t.a));
    if (special == want) return true;
    printf("op %d imm %05x: special %d, the model's %d\n", t.op, t.imm, special, want);
    return false;
}

// ---- the flows (docs/notes/m8_flows.md), on the combinational unit: a micro-op an eval ----
static Vx87_flow *unit;
// a micro-op of three clocks (hpro_pkg's flow_long): its result the long one
static bool long_op(int op, uint32_t imm) {
    if (op != STEP) return op != ADDX && op != SHIFTX && op != SELECTX;
    switch (imm & 31) {
    case ATAN_CLASS: case ATAN_P: case ATAN_NORM: case TRIG_CLASS: case TRIG_X: case TRIG_LEAD: case TAN_NORM:
    case EXP_CLASS: case EXP_FIX: case LEAD: case LOG_CLASS: case LOG_ARGUMENT: case LOG_SUM: return true;
    default: return false;
    }
}
static word run(int op, uint32_t imm, word a, word b, int rc, bool overflow_masked, bool underflow_masked, int &raised) {
    put(unit->a, a); put(unit->b, b);
    unit->operation = op; unit->immediate = imm; unit->rounding = rc;
    unit->overflow_masked = overflow_masked; unit->underflow_masked = underflow_masked;
    unit->clk = 0;
    unit->eval();
    raised = long_op(op, imm) ? unit->long_raised : 0;
    return get(long_op(op, imm) ? unit->long_result : unit->quick);
}
// atan(y / x) by the flow's micro-ops, in the sequencer's order; its flags (the exceptions, C1 at bit 6)
static reg80 fpatan_flow(reg80 y_value, reg80 x_value, int rc, bool om, bool um, int &raised) {
    word y = value_word(y_value), x = value_word(x_value), none = {0, 0, 0};
    int class_raised, float_raised, ignored;
    auto op = [&](int code, uint32_t imm, word a, word b) { return run(code, imm, a, b, rc, om, um, ignored); };
    const uint32_t complement = 1u << COMPLEMENT;
    word p = op(STEP, ATAN_P, y, x), q = op(STEP, ATAN_Q, y, x);
    word r0 = op(TABLEX, TABLE_RECIPROCAL, q, none), k = op(STEP, ATAN_K, p, r0);
    word cp = op(MULX, 0, k, p), cq = op(MULX, 0, k, q);
    word den = op(ADDX, 0, q, cp), num = op(STEP, ATAN_NUM, p, cq);
    word den_n = op(STEP, ATAN_DEN, den, none), num_n = op(STEP, ATAN_NORM, num, den);
    word rd = op(TABLEX, TABLE_RECIPROCAL, den_n, none);
    word d0 = op(MULX, 0, den_n, rd), n0 = op(MULX, 0, num_n, rd);
    word d1 = op(MULX, complement, d0, d0), n1 = op(MULX, complement, n0, d0);
    word d2 = op(MULX, complement, d1, d1), n2 = op(MULX, complement, n1, d1);
    word square = op(MULX, 1u << HALVED, n2, n2), n3 = op(MULX, complement, n2, d2);
    word v = op(SHIFTX, 0, square, none);
    word polynomial = op(MULX, 1u << CONSTANT_B | ONE_FIFTH << B_WHICH | 1u << CONSTANT_ADDEND
                               | ONE_THIRD << ADDEND_WHICH | 1u << ADDEND_NEGATED, v, none);
    word n3v = op(MULX, 0, n3, v), n3vp = op(MULX, 0, n3v, polynomial);
    word special = run(STEP, ATAN_CLASS, y, x, rc, om, um, class_raised);
    word a_k = op(TABLEX, TABLE_ARCTANGENT, k, none), base = op(STEP, ATAN_BASE, a_k, none);
    word lead = op(ADDX, 0, n3, n3vp), sum = op(STEP, ATAN_DONE, base, lead);
    word result = run(FLOATX, 1u << INEXACT, sum, special, rc, om, um, float_raised);
    raised = (class_raised | float_raised) & 0x3F | (float_raised & 0x40);
    return value_in(result);
}
// COUNT operand pairs through FPATAN's flow, checked as the header says
static long check_fpatan(long n) {
    long bad = 0, off = 0;
    for (long i = 0; i < n; i++) {
        int rc = rand() & 3, sw, raised;
        bool om = rand() % 4 != 0, um = rand() % 4 != 0;
        reg80 x = operand(), y = dividend(x), hr = host(x, y, ARCTANGENT, rc, om, um, sw);
        reg80 cr = fpatan_flow(y, x, rc, om, um, raised);
        bool special = arctangent_special(y, x);
        uint64_t distance = ulps(cr, hr);
        bool exact = special ? distance == 0 : distance <= 1;
        int flags = raised & 0x3F, host_flags = sw & 0x3F;
        if (!special) {                                   // (the truth: the result its rounding, C1 its direction)
            bool up_known, up;
            exact = exact && rounds_truth(cr, truth(x, TRUTH_ARCTANGENT, y), rc, up_known, up, um,
                                         truth_exact(x, TRUTH_ARCTANGENT))
                          && (!up_known || (raised >> 6 & 1) == up);
            if (distance != 0 && (tiny(cr, um) || tiny(hr, um)))
                host_flags = (host_flags & ~0x10) | (flags & 0x10);   // (UE: each one's own result's)
        }
        if (distance == 1) off++;
        if ((!exact || flags != host_flags) && bad++ < 12)
            printf("fpatan flow rc %d om %d um %d  %04X:%016llX / %04X:%016llX  host %04X:%016llX %02X  flow %04X:%016llX %02X\n",
                   rc, om, um, y.se, (unsigned long long)y.m, x.se, (unsigned long long)x.m, hr.se,
                   (unsigned long long)hr.m, host_flags, cr.se, (unsigned long long)cr.m, flags);
    }
    printf("%ld FPATAN flows: %ld differ (%ld an ulp from the host's)\n", n, bad, off);
    return bad;
}

// sin x or cos x by the flow's micro-ops: TRIG_CLASS's value where x is special (the sequencer's branch), else
// the general flow's; its flags (the exceptions, C1 at bit 6, C2, unchanged)
// the sine's or cosine's flow of a general x to its sum (sin a or cos a, before FLOATX; its sign in its notes)
static word trig_sum(word x, uint32_t function, int rc, bool om, bool um) {
    word none = {0, 0, 0};
    int ignored;
    auto op = [&](int code, uint32_t imm, word a, word b) { return run(code, imm, a, b, rc, om, um, ignored); };
    word magnitude = op(STEP, TRIG_X, x, none);
    word scaled = op(MULX, 1u << CONSTANT_B | TWO_OVER_PI << B_WHICH, magnitude, none);
    word q = op(SHIFTX, 82, scaled, none);
    word a = op(REDUCEX, function, x, q);
    word t = op(STEP, TRIG_T, a, none), lead = op(STEP, TRIG_LEAD, a, magnitude);
    word s = op(TABLEX, TABLE_TRIG_FIRST, a, none), c = op(TABLEX, TABLE_TRIG_SECOND, a, none);
    word u = op(MULX, 0, t, t), product = op(MULX, 0, c, lead);
    word product_u = op(MULX, 0, product, u), s_u = op(MULX, 0, s, u);
    word q_s = op(MULX, 1u << CONSTANT_B | ONE_120TH << B_WHICH | 1u << CONSTANT_ADDEND | ONE_SIXTH << ADDEND_WHICH
                        | 1u << ADDEND_NEGATED, u, none);
    word q_c = op(MULX, 1u << CONSTANT_B | ONE_24TH << B_WHICH | 1u << CONSTANT_ADDEND | ONE_HALF << ADDEND_WHICH
                        | 1u << ADDEND_NEGATED, u, none);
    word product_u_q = op(MULX, 0, product_u, q_s), s_u_q = op(MULX, 0, s_u, q_c);
    word first = op(ADDX, 0, s, product), second = op(ADDX, 0, s_u_q, product_u_q);
    return op(ADDX, 0, first, second);
}
// a sine's, cosine's or tangent's flow (x87_operands.h's SINE, COSINE, TANGENT): the class, a special's end, or
// the general x's sum, its quotient for the tangent (FPTAN's: the sine's sum over the cosine's), FLOATX
static reg80 trig_flow(reg80 x_value, int function, int rc, bool om, bool um, int &raised) {
    word x = value_word(x_value), none = {0, 0, 0};
    int class_raised, float_raised, ignored;
    auto op = [&](int code, uint32_t imm, word a, word b) { return run(code, imm, a, b, rc, om, um, ignored); };
    const uint32_t cosine = 1u << FUNCTION_COSINE, complement = 1u << COMPLEMENT;
    word classed = run(STEP, TRIG_CLASS | (function == COSINE ? cosine : 0), x, none, rc, om, um, class_raised);
    if (unit->special) {
        raised = class_raised;
        return value_in(classed);
    }
    word result = trig_sum(x, function == COSINE ? cosine : 0, rc, om, um);
    if (function == TANGENT) {
        word n = result, d = trig_sum(x, cosine, rc, om, um);
        word d_n = op(NORMX, 1u << AT_ZERO, d, none), n_n = op(STEP, TAN_NORM, n, d);
        word seed = op(TABLEX, TABLE_RECIPROCAL, d_n, none);
        word d0 = op(MULX, 0, d_n, seed), n0 = op(MULX, 0, n_n, seed);
        word d1 = op(MULX, complement, d0, d0), n1 = op(MULX, complement, n0, d0);
        word d2 = op(MULX, complement, d1, d1), n2 = op(MULX, complement, n1, d1);
        result = op(MULX, complement, n2, d2);
    }
    result = run(FLOATX, 1u << INEXACT | 1u << NOTED_SIGN, result, classed, rc, om, um, float_raised);
    raised = float_raised;                              // (a general x's class raises nothing)
    return value_in(result);
}
// COUNT operands through the sine's, cosine's or tangent's flow, checked as the header says
static long check_trig(long n, int function) {
    const char *name = function == SINE ? "FSIN" : function == COSINE ? "FCOS" : "FPTAN";
    long bad = 0, off = 0;
    for (long i = 0; i < n; i++) {
        int rc = rand() & 3, sw, raised;
        bool om = rand() % 4 != 0, um = rand() % 4 != 0;
        reg80 x = operand(), hr = host(x, x, function, rc, om, um, sw);
        reg80 cr = trig_flow(x, function, rc, om, um, raised);
        int exponent = x.se & 0x7FFF;
        bool out = sw >> 10 & 1;                          // (out of range: C2, ST(0) as it was)
        if (out) hr = x;                                  // (the host's FPTAN then pushes nothing)
        bool special = out || exponent < 16383 - 68 || exponent == 0x7FFF || !(x.m >> 63);   // (below 2^-68: x, 1)
        uint64_t distance = ulps(cr, hr);
        bool exact = special ? distance == 0 : distance <= 1;
        int flags = raised & 0x3F, host_flags = sw & 0x3F;
        if (!special) {                                   // (the truth: the result its rounding, C1 its direction)
            bool up_known, up;
            truth_function truth_of = function == SINE ? TRUTH_SINE : function == COSINE ? TRUTH_COSINE : TRUTH_TANGENT;
            exact = exact && rounds_truth(cr, truth(x, truth_of), rc, up_known, up, um, false)
                          && (!up_known || (raised >> 6 & 1) == up);
            if (distance != 0 && (tiny(cr, um) || tiny(hr, um)))
                host_flags = (host_flags & ~0x10) | (flags & 0x10);   // (UE: each one's own result's)
        }
        if (distance == 1) off++;
        if ((!exact || flags != host_flags || (raised >> C2 & 1) != out || (raised >> UNCHANGED & 1) != out)
            && bad++ < 12)
            printf("%s flow rc %d om %d um %d  %04X:%016llX  host %04X:%016llX %02X C2 %d  flow %04X:%016llX %02X C2 %d\n",
                   name, rc, om, um, x.se, (unsigned long long)x.m, hr.se,
                   (unsigned long long)hr.m, host_flags, out, cr.se, (unsigned long long)cr.m, flags, raised >> C2 & 1);
    }
    printf("%ld %s flows: %ld differ (%ld an ulp from the host's)\n", n, name, bad, off);
    return bad;
}

// the host's FSINCOS: the sine and the cosine (out of range: x, nothing pushed), its status word
static void host_sincos(reg80 x, int rc, bool om, bool um, reg80 &sine, reg80 &cosine, int &sw) {
    uint16_t s, cw = (uint16_t)(0x0367 | om << 3 | um << 4 | rc << 10);
    __asm__ volatile("fninit; fldcw %4; fldt %3; fsincos; fnstsw %2; fnclex; fstpt %1; fstpt %0; fninit"
                     : "=m"(sine), "=m"(cosine), "=m"(s) : "m"(x), "m"(cw));
    sw = s;
    if (sw >> 10 & 1) sine = x;
}
// COUNT operands through FSINCOS's two functions (its flow's sine and cosine, x87_flows.sv's), checked as
// check_trig's: each within an ulp of the host's and the truth's rounding, C1 the cosine's direction, the flags
// the two's together, the host's
static long check_sincos(long n) {
    long bad = 0, off = 0;
    for (long i = 0; i < n; i++) {
        int rc = rand() & 3, sw, sine_raised, cosine_raised;
        bool om = rand() % 4 != 0, um = rand() % 4 != 0;
        reg80 x = operand(), host_sine, host_cosine;
        host_sincos(x, rc, om, um, host_sine, host_cosine, sw);
        reg80 sine = trig_flow(x, SINE, rc, om, um, sine_raised), cosine = trig_flow(x, COSINE, rc, om, um, cosine_raised);
        int raised = (sine_raised | cosine_raised) & ~0x40 | (cosine_raised & 0x40);
        int exponent = x.se & 0x7FFF;
        bool out = sw >> 10 & 1;
        bool special = out || exponent < 16383 - 68 || exponent == 0x7FFF || !(x.m >> 63);
        uint64_t distance = ulps(sine, host_sine), cosine_distance = out ? 0 : ulps(cosine, host_cosine);
        bool exact = special ? distance == 0 && cosine_distance == 0 : distance <= 1 && cosine_distance <= 1;
        int flags = raised & 0x3F, host_flags = sw & 0x3F;
        if (!special) {
            bool up_known, up, ignored_known, ignored;
            exact = exact && rounds_truth(sine, truth(x, TRUTH_SINE), rc, ignored_known, ignored, um, false)
                          && rounds_truth(cosine, truth(x, TRUTH_COSINE), rc, up_known, up, um, false)
                          && (!up_known || (raised >> 6 & 1) == up);
            if ((distance != 0 && (tiny(sine, um) || tiny(host_sine, um)))
                || (cosine_distance != 0 && (tiny(cosine, um) || tiny(host_cosine, um))))
                host_flags = (host_flags & ~0x10) | (flags & 0x10);   // (UE: each one's own result's)
        }
        if (distance == 1 || cosine_distance == 1) off++;
        if ((!exact || flags != host_flags || (raised >> C2 & 1) != out || (raised >> UNCHANGED & 1) != out)
            && bad++ < 12)
            printf("fsincos flow rc %d om %d um %d  %04X:%016llX  host %04X:%016llX %04X:%016llX %02X  flow %04X:%016llX "
                   "%04X:%016llX %02X\n", rc, om, um, x.se, (unsigned long long)x.m, host_sine.se,
                   (unsigned long long)host_sine.m, host_cosine.se, (unsigned long long)host_cosine.m, host_flags,
                   sine.se, (unsigned long long)sine.m, cosine.se, (unsigned long long)cosine.m, flags);
    }
    printf("%ld FSINCOS flows: %ld differ (%ld an ulp from the host's)\n", n, bad, off);
    return bad;
}

// 2^x - 1 by F2XM1's flow (x87_flows.sv's micro-ops, no branch: FLOATX takes the class's value where x is
// special); its flags (the exceptions, C1 at bit 6)
static reg80 exponential_flow(reg80 x_value, int rc, bool om, bool um, int &raised) {
    word x = value_word(x_value), none = {0, 0, 0};
    int class_raised, float_raised, ignored;
    auto op = [&](int code, uint32_t imm, word a, word b) { return run(code, imm, a, b, rc, om, um, ignored); };
    auto by = [](int constant) { return 1u << CONSTANT_B | (uint32_t)constant << B_WHICH; };
    auto plus = [](int constant) { return 1u << CONSTANT_ADDEND | (uint32_t)constant << ADDEND_WHICH; };
    word special = run(STEP, EXP_CLASS, x, none, rc, om, um, class_raised);
    word fixed = op(STEP, EXP_FIX, x, none), lead = op(STEP, LEAD, x, none);
    word t = op(STEP, EXP_T, fixed, none), h = op(TABLEX, TABLE_EXPONENTIAL, fixed, none);
    word u = op(MULX, by(LN2), t, none), twice_t = op(ADDX, 0, t, t);
    word lead_u = op(MULX, by(LN2), lead, none), twice_u = op(MULX, by(LN2), twice_t, none);
    word w1 = op(MULX, by(ONE_SIXTH) | plus(ONE_HALF), u, none), square = op(MULX, 0, u, u);
    word w2 = op(MULX, by(ONE_120TH) | plus(ONE_24TH), u, none), g = op(MULX, 0, h, twice_u);
    word one_a = op(MULX, plus(ONE), u, w1), cube = op(MULX, 0, square, u);
    word square_720th = op(MULX, by(ONE_720TH), square, none);
    g = op(SELECTX, K_ZERO, g, lead_u);
    word tail = op(ADDX, 0, w2, square_720th), b = op(MULX, 0, cube, tail), v = op(ADDX, 0, one_a, b);
    word sum = op(STEP, EXP_SUM, h, op(MULX, 0, g, v));
    word result = run(FLOATX, 1u << INEXACT, sum, special, rc, om, um, float_raised);
    raised = (class_raised | float_raised) & 0x3F | (float_raised & 0x40);
    return value_in(result);
}
// COUNT operands (x87_operands.h's power()) through F2XM1's flow, checked as the header says
static long check_f2xm1(long n) {
    long bad = 0, off = 0;
    for (long i = 0; i < n; i++) {
        int rc = rand() & 3, sw, raised;
        bool om = rand() % 4 != 0, um = rand() % 4 != 0;
        reg80 x = power(), hr = host(x, x, EXPONENTIAL, rc, om, um, sw);
        reg80 cr = exponential_flow(x, rc, om, um, raised);
        bool special = exponential_special(x);
        uint64_t distance = ulps(cr, hr);
        bool exact = special ? distance == 0 : distance <= 1;
        int flags = raised & 0x3F, host_flags = sw & 0x3F;
        if (!special) {                                   // (the truth: the result its rounding, C1 its direction)
            bool up_known, up;
            exact = exact && rounds_truth(cr, truth(x, TRUTH_EXPONENTIAL), rc, up_known, up, um,
                                         truth_exact(x, TRUTH_EXPONENTIAL))
                          && (!up_known || (raised >> 6 & 1) == up);
            if (distance != 0 && (tiny(cr, um) || tiny(hr, um)))
                host_flags = (host_flags & ~0x10) | (flags & 0x10);   // (UE: each one's own result's)
        }
        if (distance == 1) off++;
        if ((!exact || flags != host_flags) && bad++ < 12)
            printf("f2xm1 flow rc %d om %d um %d  %04X:%016llX  host %04X:%016llX %02X  flow %04X:%016llX %02X\n",
                   rc, om, um, x.se, (unsigned long long)x.m, hr.se, (unsigned long long)hr.m, host_flags, cr.se,
                   (unsigned long long)cr.m, flags);
    }
    printf("%ld F2XM1 flows: %ld differ (%ld an ulp from the host's)\n", n, bad, off);
    return bad;
}

// y log2 x (FYL2X) or y log2(1 + x) (FYL2XP1) by their flow (x87_flows.sv's micro-ops, no branch); its flags
static reg80 logarithm_flow(reg80 y_value, reg80 x_value, bool plus_one, int rc, bool om, bool um, int &raised) {
    word y = value_word(y_value), x = value_word(x_value), none = {0, 0, 0};
    int class_raised, float_raised, ignored;
    auto op = [&](int code, uint32_t imm, word a, word b) { return run(code, imm, a, b, rc, om, um, ignored); };
    auto by = [](int constant, bool negated) { return 1u << CONSTANT_B | (uint32_t)constant << B_WHICH | (uint32_t)negated << B_NEGATED; };
    auto plus = [](int constant) { return 1u << CONSTANT_ADDEND | (uint32_t)constant << ADDEND_WHICH; };
    uint32_t function = (uint32_t)plus_one << PLUS_ONE;
    word special = run(STEP, LOG_CLASS | function, y, x, rc, om, um, class_raised);
    word m = op(NORMX, 0, op(STEP, LOG_ARGUMENT | function, x, none), none);
    word x_lead = op(STEP, LEAD, x, none), y_lead = op(STEP, LEAD, y, none);
    word m_at_e = op(STEP, LOG_HALVE, m, none), m_at_zero = op(STEP, LOG_HALVE | 1u << STEP_AT_ZERO, m, none);
    word r = op(TABLEX, TABLE_LOG_RECIPROCAL, m_at_zero, none), t = op(TABLEX, TABLE_LOG, m_at_e, none);
    word z = op(MULX, plus(ONE) | 1u << ADDEND_NEGATED, m_at_zero, r), z_normalized = op(NORMX, 0, z, none);
    word square = op(MULX, 0, z, z), first = op(MULX, by(ONE_HALF, true) | plus(ONE), z, none);
    word second = op(MULX, by(ONE_FOURTH, true) | plus(ONE_THIRD), z, none);
    word third = op(MULX, by(ONE_SIXTH, true) | plus(ONE_FIFTH), z, none);
    word lead = op(SELECTX, KEPT, z, op(SELECTX, SMALL, z_normalized, x_lead));
    word scaled_lead = op(MULX, by(LOG2_E, false) | 1u << HALVED, lead, none);
    word fourth = op(MULX, 0, square, square);
    word third_more = op(ADDX, 0, third, op(MULX, by(ONE_SEVENTH, false), square, none));
    word q = op(ADDX, 0, op(ADDX, 0, first, op(MULX, 0, square, second)), op(MULX, 0, fourth, third_more));
    word log = op(STEP, LOG_SUM, t, op(MULX, 0, scaled_lead, q));
    word result = run(FLOATX, 1u << INEXACT | 1u << NOTED_EXACT, op(MULX, 0, log, y_lead), special, rc, om, um,
                      float_raised);
    raised = (class_raised | float_raised) & 0x3F | (float_raised & 0x40);
    return value_in(result);
}
// COUNT operand pairs (x87_operands.h's argument() and multiplier()) through FYL2X's or FYL2XP1's flow, checked
// as the header says
static long check_logarithm(long n, bool plus_one) {
    const char *name = plus_one ? "FYL2XP1" : "FYL2X";
    truth_function function = plus_one ? TRUTH_LOGARITHM_PLUS_ONE : TRUTH_LOGARITHM;
    long bad = 0, off = 0;
    for (long i = 0; i < n; i++) {
        int rc = rand() & 3, sw, raised;
        bool om = rand() % 4 != 0, um = rand() % 4 != 0;
        reg80 x = argument(plus_one), y = multiplier();
        reg80 hr = host(x, y, plus_one ? LOGARITHM_PLUS_ONE : LOGARITHM, rc, om, um, sw);
        reg80 cr = logarithm_flow(y, x, plus_one, rc, om, um, raised);
        bool special = logarithm_special(y, x, plus_one);
        uint64_t distance = ulps(cr, hr);
        bool exact = special ? distance == 0 : distance <= 1;
        int flags = raised & 0x3F, host_flags = sw & 0x3F;
        if (!special) {                                   // (the truth: the result its rounding, C1 its direction)
            bool up_known, up;
            exact = exact && rounds_truth(cr, truth(x, function, y), rc, up_known, up, um, truth_exact(x, function))
                          && (!up_known || (raised >> 6 & 1) == up);
            if (distance != 0 && (tiny(cr, um) || tiny(hr, um)))
                host_flags = (host_flags & ~0x10) | (flags & 0x10);   // (UE: each one's own result's)
        }
        if (distance == 1) off++;
        if ((!exact || flags != host_flags) && bad++ < 12)
            printf("%s flow rc %d om %d um %d  %04X:%016llX %04X:%016llX  host %04X:%016llX %02X  flow %04X:%016llX %02X\n",
                   name, rc, om, um, y.se, (unsigned long long)y.m, x.se, (unsigned long long)x.m, hr.se,
                   (unsigned long long)hr.m, host_flags, cr.se, (unsigned long long)cr.m, flags);
    }
    printf("%ld %s flows: %ld differ (%ld an ulp from the host's)\n", n, name, bad, off);
    return bad;
}

int main(int argc, char **argv) {
    // PIPELINED: a long micro-op's result two clocks after it (the unit built so)
    bool pipelined = argc == 4 && !strcmp(argv[3], "pipelined");
    if ((argc != 3 && !pipelined) || !read_tables(argv[2])) {
        fprintf(stderr, "usage: %s COUNT TABLES.svh [pipelined]\n", argv[0]);
        return 2;
    }
    long n = atol(argv[1]), bad = 0, counts[OPERATIONS] = {0};
    Vx87_flow *c = new Vx87_flow;
    srand(8);
    std::vector<trial> trials(n);
    for (long i = 0; i < n; i++) { trials[i] = random_trial(); counts[trials[i].op]++; }
    int long_delay = pipelined ? 2 : 0;
    for (long i = 0; i < n + long_delay; i++) {
        const trial &t = trials[i < n ? i : n - 1];
        put(c->a, t.a); put(c->b, t.b);
        c->operation = t.op; c->immediate = t.imm; c->rounding = t.rc;
        c->overflow_masked = !(t.unmasked & 0x08); c->underflow_masked = !(t.unmasked & 0x10);
        c->clk = 0;
        c->eval();
        if (i < n && !check_special(t, c->special)) bad++;
        if (i < n && !long_op(t.op, t.imm) && !check(t, c->quick, 0)) bad++;
        long j = i - long_delay;
        if (j >= 0 && j < n && long_op(trials[j].op, trials[j].imm) && !check(trials[j], c->long_result, c->long_raised))
            bad++;
        if (bad > 10) break;
        c->clk = 1;
        c->eval();
    }
    printf("%ld micro-ops (ADDX %ld, SHIFTX %ld, NORMX %ld, SELECTX %ld, STEP %ld, TABLEX %ld, MULX %ld, FLOATX %ld, "
           "REDUCEX %ld)%s: %ld differ\n", n, counts[ADDX], counts[SHIFTX], counts[NORMX], counts[SELECTX], counts[STEP],
           counts[TABLEX], counts[MULX], counts[FLOATX], counts[REDUCEX], pipelined ? ", pipelined" : "", bad);
    if (!pipelined) {
        unit = c;
        bad += check_fpatan(n);
        bad += check_trig(n, SINE);
        bad += check_trig(n, COSINE);
        bad += check_sincos(n);
        bad += check_trig(n, TANGENT);
        bad += check_f2xm1(n);
        bad += check_logarithm(n, false);
        bad += check_logarithm(n, true);
    }
    delete c;
    return bad != 0;
}
