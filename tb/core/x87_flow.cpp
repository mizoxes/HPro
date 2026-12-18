// x87_flow (the microcoded x87's fixed-point micro-ops, step4_plan.md M8b, M8c) against a C model, the host's
// x87 and the truth: random words (fixed points of every size and sign, scales near and far, notes) through each
// micro-op and its forms, x87 operands of every class through the steps that take them. ADDX, SHIFTX, NORMX,
// SELECTX, the steps (FPATAN's), TABLEX and MULX are integer arithmetic, compared bit for bit with the model
// below (its tables and constants read from x87_tables.svh, the unit's own), ATAN_CLASS's flags too; FLOATX's
// rounding is the host's x87 (FLD m80, FADD or FSCALE under RC at 64 bits, FNSAVE: no wait, so no trap; its
// inexact form a bit below the value): its result, PE, UE, OE and C1 compared. Built combinational (PIPELINED
// 0), or pipelined and clocked: each result at its stage. Combinational, the whole FPATAN flow (its 29 micro-ops,
// docs/notes/m8_flows.md) runs too, on COUNT operand pairs (x87_operands.h's, the transcendental unit's check's)
// under each RC, OM and UM, checked as that check checks the unit: the result within an ulp of the host's (a
// special's exact), the truth rounded by RC with C1 its direction, the flags the host's.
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
enum { ADDX, SHIFTX, NORMX, SELECTX, STEP, TABLEX, MULX, FLOATX, OPERATIONS };   // hpro_pkg's x87_flow_t
enum { ATAN_CLASS, ATAN_P, ATAN_Q, ATAN_K, ATAN_NUM, ATAN_NORM, ATAN_BASE, ATAN_DONE, STEPS };   // x87_step_t
enum { TABLE_RECIPROCAL, TABLE_ARCTANGENT };                                      // flow_table_t
enum { SUBTRACTS = 0, AT_ZERO = 0, COMPLEMENT = 0, HALVED = 1, CONSTANT_B = 2, CONSTANT_ADDEND = 3, B_WHICH = 4,
       B_NEGATED = 8, ADDEND_WHICH = 9, ADDEND_NEGATED = 13, INEXACT = 0 };
enum { SPECIAL = 3, SWAPPED = 0, X_NEGATIVE = 1, Y_NEGATIVE = 2, W_NEGATIVE = 0, TAKEN = 0, ALONE = 1 };   // notes
enum { IE = 0, DE = 1 };
enum { ONE_THIRD = 3, ONE_FIFTH = 4, HALF_PI = 10 };                                // flow_constant_t's
static const char *CONSTANT_NAMES[] = {nullptr, nullptr, "ONE_HALF", "ONE_THIRD", "ONE_FIFTH", "ONE_SIXTH",
                                       "ONE_24TH", "ONE_120TH", "ONE_720TH", "LN2", "HALF_PI_FIXED"};
static i128 constants[16];                     // flow_constant_t's, 84 bits (the lsb 2^-82)
static std::vector<uint32_t> reciprocal;       // RECIPROCAL_TABLE
static std::vector<i128> arctangent;           // ARCTANGENT_TABLE (4097 rows)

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
// FPATAN's steps (x87_flow.sv's): a and b its y and x, or the words named; raised its flags (ATAN_CLASS's)
static word step_model(int step, word a, word b, int &raised) {
    word r = {0, 0, 0};
    raised = 0;
    reg80 y = value_in(a), x = value_in(b);
    value_class y_class = class_of(y), x_class = class_of(x);
    normal y_normal = normal_of(y), x_normal = normal_of(x);
    bool above = y_class.infinity ? !x_class.infinity
               : x_class.infinity || y_class.zero ? false
               : x_class.zero || y_normal.exponent > x_normal.exponent
                 || (y_normal.exponent == x_normal.exponent && y_normal.significand > x_normal.significand);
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
    case ATAN_NORM: {
        u128 m = a.fixed < 0 ? (u128)-a.fixed : (u128)a.fixed, den = (u128)b.fixed & (((u128)1 << 86) - 1);
        int top = m ? top_bit(m) : 0, den_top = den ? top_bit(den) : 0;
        r.notes = (a.fixed < 0) << W_NEGATIVE;
        r.fixed = (i128)at_one(m, top);
        r.scale = (int)wrap(a.scale + top - den_top, 18);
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
    }
    return r;
}
static word model(int op, uint32_t imm, word a, word b, int &raised) {
    word r = a;
    raised = 0;
    switch (op) {
    case STEP: r = step_model(imm & 15, a, b, raised); break;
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
        int k = (int)(a.fixed >> 70) & 0x1FFF;
        r.scale = 0;
        r.fixed = (imm & 3) == TABLE_ARCTANGENT ? arctangent[k & 0x1000 ? 4096 : k & 0xFFF]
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
// each exact, half the exponent in each (FMUL rounds as the unit's x87_round does, C1 too; FSCALE's C1 differs).
// Inexact (ordinary exponents): a bit below its 64 significant bits too (below a short value's 64th, the low
// part; below a long one's lsb, in the low part), so the host's sum is rounded once
static void host_float(word a, bool inexact, int rc, int unmasked, reg80 &r, int &sw) {
    int sign = a.fixed < 0;
    u128 m = sign ? (u128)-a.fixed : (u128)a.fixed;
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

static bool read_tables(const char *path) {
    FILE *f = fopen(path, "r");
    if (!f) { perror(path); return false; }
    std::map<std::string, i128> named;
    char line[512];
    bool in_reciprocal = false, in_arctangent = false;
    while (fgets(line, sizeof line, f)) {
        if (strstr(line, "RECIPROCAL_TABLE [")) { in_reciprocal = !strstr(line, "LOG_RECIPROCAL"); continue; }
        if (strstr(line, " ARCTANGENT_TABLE [")) { in_arctangent = true; continue; }
        if (in_arctangent) {
            for (char *p = strstr(line, "84'h"); p; p = strstr(p + 4, "84'h")) {
                i128 v = 0;
                for (char *q = p + 4; isxdigit((unsigned char)*q) || *q == '_'; q++)
                    if (*q != '_') v = v << 4 | (i128)(isdigit((unsigned char)*q) ? *q - '0' : (*q | 0x20) - 'a' + 10);
                arctangent.push_back(v);
            }
            if (strstr(line, "};")) in_arctangent = false;
            continue;
        }
        if (in_reciprocal) {
            for (char *p = strstr(line, "14'h"); p; p = strstr(p + 4, "14'h")) reciprocal.push_back((uint32_t)strtoul(p + 4, nullptr, 16));
            if (strstr(line, "};")) in_reciprocal = false;
            continue;
        }
        char name[64], digits[64];
        if (sscanf(line, " localparam logic [83:0] %63s = 84'h%63[0-9A-Fa-f_];", name, digits) == 2) {
            i128 v = 0;
            for (char *p = digits; *p; p++) if (*p != '_') v = v << 4 | (i128)strtoul((char[]){*p, 0}, nullptr, 16);
            named[name] = v;
        }
    }
    fclose(f);
    constants[0] = 0;
    constants[1] = (i128)1 << 82;
    for (int k = 2; k <= 10; k++) {
        if (!named.count(CONSTANT_NAMES[k])) { fprintf(stderr, "x87_flow: %s not in %s\n", CONSTANT_NAMES[k], path); return false; }
        constants[k] = named[CONSTANT_NAMES[k]];
    }
    if (reciprocal.size() != 8192) { fprintf(stderr, "x87_flow: RECIPROCAL_TABLE has %zu entries\n", reciprocal.size()); return false; }
    if (arctangent.size() != 4097) { fprintf(stderr, "x87_flow: ARCTANGENT_TABLE has %zu entries\n", arctangent.size()); return false; }
    return true;
}

// a micro-op and what it must give
struct trial { int op; uint32_t imm; word a, b; int rc, unmasked; };
static trial random_trial() {
    trial t;
    t.op = rand() % OPERATIONS;
    t.imm = (uint32_t)rand() & 0x3FFF;
    if (t.op == STEP) t.imm = (uint32_t)(rand() % STEPS);
    if (t.op == SHIFTX) t.imm = (uint32_t)(rand() % 300 - 150) & 0x3FFFF;
    if (t.op == MULX && t.imm >> CONSTANT_B & 1) t.imm = (t.imm & ~(15u << B_WHICH)) | (uint32_t)(rand() % 11) << B_WHICH;
    if (t.op == MULX) t.imm = (t.imm & ~(15u << ADDEND_WHICH)) | (uint32_t)(rand() % 11) << ADDEND_WHICH;
    t.a = random_word(t.op == FLOATX && rand() % 4 == 0);
    t.b = random_word(0);
    if (t.op == FLOATX && (t.a.scale <= -16000 || t.a.scale >= 16000)) t.imm &= ~(1u << INEXACT);   // (host_float's)
    if (t.op == STEP && t.imm <= ATAN_Q) {                         // (x87 operands: y and x)
        reg80 x = operand();
        t.a = value_word(dividend(x));
        t.b = value_word(x);
    }
    if (t.op == ADDX && rand() % 2) t.b.scale = t.a.scale;
    if (t.op == TABLEX || (t.op == MULX && rand() % 2)) { t.a.fixed = wrap(t.a.fixed, 84); t.a.scale = rand() % 9 - 4; }
    t.rc = rand() & 3;
    t.unmasked = t.op == FLOATX && rand() % 8 == 0 ? (rand() & 1 ? 0x08 : 0x10) : 0;
    return t;
}
static void hex86(char *out, i128 v) { sprintf(out, "%016llx%016llx", (unsigned long long)((u128)v >> 64), (unsigned long long)v); }
// the unit's answer to t (its result word, or FLOATX's value and raised) against the model's or the host's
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
        else if (t.a.fixed != 0) host_float(t.a, t.imm >> INEXACT & 1, t.rc, t.unmasked, want, sw);
        // PE UE OE (the status word's bits 5:3, the raised's exceptions alike), and C1 the round-up when inexact
        want_raised = (sw & 0x38) | ((sw & 0x20) && (sw >> 9 & 1) ? 0x40 : 0);
        int got_raised = (raised & 0x38) | ((raised & 0x20) && (raised & 0x40) ? 0x40 : 0);
        if ((uint64_t)got == want.m && (uint16_t)(got >> 64) == want.se && got_raised == want_raised) return true;
        printf("FLOATX%s a %s scale %d, b's notes %x, rc %d, unmasked %02x: %04x %016llx raised %02x, the host's %04x %016llx %02x\n",
               t.imm >> INEXACT & 1 ? " inexact" : "", a, t.a.scale, t.b.notes, t.rc, t.unmasked, (unsigned)(uint16_t)(got >> 64), (unsigned long long)got,
               got_raised, want.se, (unsigned long long)want.m, want_raised);
        return false;
    }
    word want = model(t.op, t.imm, t.a, t.b, want_raised), got = get(result);
    if (same(got, want) && raised == want_raised) return true;
    hex86(got_text, got.fixed); hex86(want_text, want.fixed);
    printf("op %d imm %05x a (%x %d %s) b (%x %d %s): (%x %d %s) raised %02x, the model's (%x %d %s) %02x\n", t.op,
           t.imm, t.a.notes, t.a.scale, a, t.b.notes, t.b.scale, b, got.notes, got.scale, got_text, raised, want.notes,
           want.scale, want_text, want_raised);
    return false;
}

// ---- the FPATAN flow (docs/notes/m8_flows.md), on the combinational unit: a micro-op an eval ----
static Vx87_flow *unit;
static word run(int op, uint32_t imm, word a, word b, int rc, bool overflow_masked, bool underflow_masked, int &raised) {
    put(unit->a, a); put(unit->b, b);
    unit->operation = op; unit->immediate = imm; unit->rounding = rc;
    unit->overflow_masked = overflow_masked; unit->underflow_masked = underflow_masked;
    unit->clk = 0;
    unit->eval();
    raised = op == STEP ? unit->quick_raised : op == FLOATX ? unit->long_raised : 0;
    return get(op == TABLEX ? unit->table_word : op == MULX || op == FLOATX ? unit->long_result : unit->quick);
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
    word den_n = op(NORMX, 1u << AT_ZERO, den, none), num_n = op(STEP, ATAN_NORM, num, den);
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
// COUNT operand pairs through the flow, checked as x87_transcendental.cpp checks the unit's FPATAN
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

int main(int argc, char **argv) {
    // PIPELINED: the table's word a clock after its micro-op, MULX's and FLOATX's two (the unit built so)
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
    int table_delay = pipelined ? 1 : 0, long_delay = pipelined ? 2 : 0;
    for (long i = 0; i < n + long_delay; i++) {
        const trial &t = trials[i < n ? i : n - 1];
        put(c->a, t.a); put(c->b, t.b);
        c->operation = t.op; c->immediate = t.imm; c->rounding = t.rc;
        c->overflow_masked = !(t.unmasked & 0x08); c->underflow_masked = !(t.unmasked & 0x10);
        c->clk = 0;
        c->eval();
        if (i < n && t.op != TABLEX && t.op != MULX && t.op != FLOATX && !check(t, c->quick, c->quick_raised)) bad++;
        long j = i - table_delay;
        if (j >= 0 && j < n && trials[j].op == TABLEX && !check(trials[j], c->table_word, 0)) bad++;
        j = i - long_delay;
        if (j >= 0 && j < n && (trials[j].op == MULX || trials[j].op == FLOATX) && !check(trials[j], c->long_result, c->long_raised)) bad++;
        if (bad > 10) break;
        c->clk = 1;
        c->eval();
    }
    printf("%ld micro-ops (ADDX %ld, SHIFTX %ld, NORMX %ld, SELECTX %ld, STEP %ld, TABLEX %ld, MULX %ld, FLOATX %ld)%s: "
           "%ld differ\n", n, counts[ADDX], counts[SHIFTX], counts[NORMX], counts[SELECTX], counts[STEP], counts[TABLEX],
           counts[MULX], counts[FLOATX], pipelined ? ", pipelined" : "", bad);
    if (!pipelined) {
        unit = c;
        bad += check_fpatan(n);
    }
    delete c;
    return bad != 0;
}
