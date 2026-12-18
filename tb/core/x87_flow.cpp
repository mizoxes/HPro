// x87_flow (the microcoded x87's fixed-point micro-ops, step4_plan.md M8b) against a C model and the host's x87:
// random words (fixed points of every size and sign, scales near and far, notes) through each micro-op and its
// forms. ADDX, SHIFTX, NORMX, SELECTX, TABLEX and MULX are integer arithmetic, compared bit for bit with the
// model below (its tables and constants read from x87_tables.svh, the unit's own); FLOATX's rounding is the
// host's x87 (FLD m80, FADD or FSCALE under RC at 64 bits, FNSAVE: no wait, so no trap): its result, PE, UE,
// OE and C1 compared. Built combinational (PIPELINED 0), or pipelined and clocked: each result at its stage.
// usage: Vx87_flow COUNT TABLES.svh [pipelined]
#include "Vx87_flow.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>
#include <vector>

typedef __int128 i128;
typedef unsigned __int128 u128;
enum { ADDX, SHIFTX, NORMX, SELECTX, TABLEX, MULX, FLOATX };          // hpro_pkg's x87_flow_t
enum { SUBTRACTS = 0, AT_ZERO = 0, COMPLEMENT = 0, HALVED = 1, CONSTANT_B = 2, CONSTANT_ADDEND = 3, B_WHICH = 4,
       B_NEGATED = 8, ADDEND_WHICH = 9, ADDEND_NEGATED = 13, SPECIAL = 3 };
static const char *CONSTANT_NAMES[] = {nullptr, nullptr, "ONE_HALF", "ONE_THIRD", "ONE_FIFTH", "ONE_SIXTH",
                                       "ONE_24TH", "ONE_120TH", "ONE_720TH", "LN2", "HALF_PI_FIXED"};
static i128 constants[16];                     // flow_constant_t's, 84 bits (the lsb 2^-82)
static std::vector<uint32_t> reciprocal;       // RECIPROCAL_TABLE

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
static word model(int op, uint32_t imm, word a, word b) {
    word r = a;
    switch (op) {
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
    case TABLEX:
        r.scale = 0;
        r.fixed = (i128)reciprocal[(int)(a.fixed >> 69) & 0x1FFF] << 68;
        break;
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
struct reg80 { uint64_t m; uint16_t se; } __attribute__((packed));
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
// each exact, half the exponent in each (FMUL rounds as the unit's x87_round does, C1 too; FSCALE's C1 differs)
static void host_float(word a, int rc, int unmasked, reg80 &r, int &sw) {
    int sign = a.fixed < 0;
    u128 m = sign ? (u128)-a.fixed : (u128)a.fixed;
    uint16_t cw = (uint16_t)((0x007F & ~unmasked) | 3 << 8 | rc << 10), s;
    uint8_t image[108];
    if (a.scale > -16000 && a.scale < 16000) {
        reg80 high = exact(sign, m >> 22, 22 + a.scale - 82), low = exact(sign, m & ((1u << 22) - 1), a.scale - 82);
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
    bool in_reciprocal = false;
    while (fgets(line, sizeof line, f)) {
        if (strstr(line, "RECIPROCAL_TABLE [")) { in_reciprocal = !strstr(line, "LOG_RECIPROCAL"); continue; }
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
    return true;
}

// a micro-op and what it must give
struct trial { int op; uint32_t imm; word a, b; int rc, unmasked; };
static trial random_trial() {
    trial t;
    t.op = rand() % 7;
    t.imm = (uint32_t)rand() & 0x3FFF;
    if (t.op == SHIFTX) t.imm = (uint32_t)(rand() % 300 - 150) & 0x3FFFF;
    if (t.op == MULX && t.imm >> CONSTANT_B & 1) t.imm = (t.imm & ~(15u << B_WHICH)) | (uint32_t)(rand() % 11) << B_WHICH;
    if (t.op == MULX) t.imm = (t.imm & ~(15u << ADDEND_WHICH)) | (uint32_t)(rand() % 11) << ADDEND_WHICH;
    t.a = random_word(t.op == FLOATX && rand() % 4 == 0);
    t.b = random_word(0);
    if (t.op == ADDX && rand() % 2) t.b.scale = t.a.scale;
    if (t.op == TABLEX || (t.op == MULX && rand() % 2)) { t.a.fixed = wrap(t.a.fixed, 84); t.a.scale = rand() % 9 - 4; }
    t.rc = rand() & 3;
    t.unmasked = t.op == FLOATX && rand() % 8 == 0 ? (rand() & 1 ? 0x08 : 0x10) : 0;
    return t;
}
static void hex86(char *out, i128 v) { sprintf(out, "%016llx%016llx", (unsigned long long)((u128)v >> 64), (unsigned long long)v); }
// the unit's answer to t (its result word, or FLOATX's value and raised) against the model's or the host's
static bool check(const trial &t, const VlWide<4> &result, int raised) {
    char a[40], b[40], got_text[40], want_text[40];
    hex86(a, t.a.fixed); hex86(b, t.b.fixed);
    if (t.op == FLOATX) {
        u128 got = 0;
        for (int k = 3; k >= 0; k--) got = got << 32 | result[k];
        reg80 want = {0, 0};
        int sw = 0;
        if (t.b.notes >> SPECIAL & 1) { want.m = (uint64_t)t.b.fixed; want.se = (uint16_t)((u128)t.b.fixed >> 64); }
        else if (t.a.fixed != 0) host_float(t.a, t.rc, t.unmasked, want, sw);
        // PE UE OE (the status word's bits 5:3, the raised's exceptions alike), and C1 the round-up when inexact
        int want_raised = (sw & 0x38) | ((sw & 0x20) && (sw >> 9 & 1) ? 0x40 : 0);
        int got_raised = (raised & 0x38) | ((raised & 0x20) && (raised & 0x40) ? 0x40 : 0);
        if ((uint64_t)got == want.m && (uint16_t)(got >> 64) == want.se && got_raised == want_raised) return true;
        printf("FLOATX a %s scale %d, b's notes %x, rc %d, unmasked %02x: %04x %016llx raised %02x, the host's %04x %016llx %02x\n",
               a, t.a.scale, t.b.notes, t.rc, t.unmasked, (unsigned)(uint16_t)(got >> 64), (unsigned long long)got,
               got_raised, want.se, (unsigned long long)want.m, want_raised);
        return false;
    }
    word want = model(t.op, t.imm, t.a, t.b), got = get(result);
    if (same(got, want)) return true;
    hex86(got_text, got.fixed); hex86(want_text, want.fixed);
    printf("op %d imm %05x a (%x %d %s) b (%x %d %s): (%x %d %s), the model's (%x %d %s)\n", t.op, t.imm, t.a.notes,
           t.a.scale, a, t.b.notes, t.b.scale, b, got.notes, got.scale, got_text, want.notes, want.scale, want_text);
    return false;
}

int main(int argc, char **argv) {
    // PIPELINED: the table's word a clock after its micro-op, MULX's and FLOATX's two (the unit built so)
    bool pipelined = argc == 4 && !strcmp(argv[3], "pipelined");
    if ((argc != 3 && !pipelined) || !read_tables(argv[2])) {
        fprintf(stderr, "usage: %s COUNT TABLES.svh [pipelined]\n", argv[0]);
        return 2;
    }
    long n = atol(argv[1]), bad = 0, counts[7] = {0};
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
        if (i < n && t.op != TABLEX && t.op != MULX && t.op != FLOATX && !check(t, c->quick, 0)) bad++;
        long j = i - table_delay;
        if (j >= 0 && j < n && trials[j].op == TABLEX && !check(trials[j], c->table_word, 0)) bad++;
        j = i - long_delay;
        if (j >= 0 && j < n && (trials[j].op == MULX || trials[j].op == FLOATX) && !check(trials[j], c->long_result, c->long_raised)) bad++;
        if (bad > 10) break;
        c->clk = 1;
        c->eval();
    }
    printf("%ld micro-ops (ADDX %ld, SHIFTX %ld, NORMX %ld, SELECTX %ld, TABLEX %ld, MULX %ld, FLOATX %ld)%s: %ld differ\n",
           n, counts[0], counts[1], counts[2], counts[3], counts[4], counts[5], counts[6], pipelined ? ", pipelined" : "", bad);
    delete c;
    return bad != 0;
}
