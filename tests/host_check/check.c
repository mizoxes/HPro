/* check.c: the model against the host processor (spec §6). A 32-bit
 * program: random instruction sequences run natively (native.S) and in the
 * model, from the same registers, flags and memory; the registers, EFLAGS's
 * status bits and DF, memory and any fault must agree.
 *
 * Both run at CPL 3 with IOPL 0, flat, at the same addresses: the data
 * region and the code page sit at fixed addresses, and the model's memory is
 * a copy of them. Instructions a user program can't run (system ones) are
 * checked by the self-checking test programs instead.
 *
 * usage: check [SEED [COUNT]] */
#define _GNU_SOURCE
#include "../../model/model.h"
#include <setjmp.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

#define DATA      0x40000000u      /* the data region: operands, the stack */
#define DATA_SIZE 0x10000u
#define CODE      0x50000000u
#define CODE_SIZE 0x1000u

uint32_t native_in[9], native_out[9];   /* EAX..EDI, EFLAGS */
fpu_t native_fpu_in, native_fpu_out;    /* the x87's state (FNSAVE's image) */
uint32_t native_code;
extern void run_native(void), native_back(void);

static uint8_t *data, *code;                       /* the host's (native) memory */
static uint8_t model_data[DATA_SIZE], model_code[CODE_SIZE];
static int model_bad_access;

/* ---- the model's bus: its memory, a copy of the regions ---- */
static uint8_t *model_byte(uint32_t a) {
    if (a - DATA < DATA_SIZE) return &model_data[a - DATA];
    if (a - CODE < CODE_SIZE) return &model_code[a - CODE];
    model_bad_access = 1;
    static uint8_t junk;
    return &junk;
}
static uint32_t bus_read(void *ctx, uint32_t a, int bytes) {
    uint32_t v = 0;
    (void)ctx;
    for (int k = 0; k < bytes; k++) v |= (uint32_t)*model_byte(a + (uint32_t)k) << (8 * k);
    return v;
}
static void bus_write(void *ctx, uint32_t a, int bytes, uint32_t v) {
    (void)ctx;
    for (int k = 0; k < bytes; k++) *model_byte(a + (uint32_t)k) = (uint8_t)(v >> (8 * k));
}
static uint32_t bus_in(void *ctx, uint16_t p, int b) { (void)ctx; (void)p; (void)b; return 0; }
static void bus_out(void *ctx, uint16_t p, int b, uint32_t v) { (void)ctx; (void)p; (void)b; (void)v; }
static int bus_ack(void *ctx) { (void)ctx; return 32; }

/* ---- faults in the native run ---- */
static sigjmp_buf native_fault;
static volatile int native_signal;
static void on_signal(int s, siginfo_t *si, void *uc) {
    (void)si; (void)uc;
    native_signal = s;
    siglongjmp(native_fault, 1);
}

/* ---- the random sequences ---- */
static uint32_t rng;
static uint32_t rnd(void) { rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5; return rng; }
static uint32_t pick(uint32_t n) { return rnd() % n; }

static uint8_t *out;
static void emit(uint32_t b) { *out++ = (uint8_t)b; }
static void emit_imm(int bytes) { for (int k = 0; k < bytes; k++) emit(rnd()); }

/* a ModRM: a register, or memory at EBX, ESI or EDI + disp8 (they point
 * into the data region) */
static void emit_modrm(int reg, int allow_mem) {
    static const int base[3] = {3, 6, 7};
    if (allow_mem && pick(2)) { emit(0x40 | (uint32_t)(reg << 3) | (uint32_t)base[pick(3)]); emit(pick(64) - 32); }
    else emit(0xC0 | (uint32_t)(reg << 3) | pick(8));
}

/* one x87 instruction: the register forms the i486 defines, and the
 * memory forms but the environment's and state's (FLDENV FNSTENV FRSTOR
 * FNSAVE: the pointers they store are the host's) */
static void one_x87(void) {
    static const int base[3] = {3, 6, 7};
    for (;;) {
        int esc = (int)pick(8), reg = (int)pick(8), rm = (int)pick(8);
        if (pick(2)) {                             /* memory */
            static const char undefined[8][8] = {
                {0}, {0, 1, 0, 0, 1, 0, 1, 0}, {0}, {0, 1, 0, 0, 1, 0, 1, 0},
                {0}, {0, 1, 0, 0, 1, 1, 1, 0}, {0}, {0, 1, 0, 0, 0, 0, 0, 0}};
            if (undefined[esc][reg]) continue;
            emit(0xD8 + (uint32_t)esc);
            emit(0x40 | (uint32_t)(reg << 3) | (uint32_t)base[pick(3)]);
            emit(pick(64) - 32);
            return;
        }
        int modrm = 0xC0 | reg << 3 | rm, ok;
        switch (esc) {                             /* (the model's table: fpu.c) */
        case 0: case 4: ok = 1; break;
        case 1: ok = reg <= 1 || (reg == 2 && rm == 0) || (reg == 4 && (rm <= 1 || rm == 4 || rm == 5))
                  || (reg == 5 && rm != 7) || reg >= 6; break;
        case 2: ok = modrm == 0xE9; break;
        case 3: ok = reg == 4 && (rm == 2 || rm == 3); break;   /* FNCLEX, FNINIT */
        case 5: ok = reg != 1 && reg != 6 && reg != 7; break;
        case 6: ok = (reg != 2 && reg != 3) || modrm == 0xD9; break;
        default: ok = modrm == 0xE0; break;        /* FNSTSW AX */
        }
        if (!ok) continue;
        emit(0xD8 + (uint32_t)esc);
        emit((uint32_t)modrm);
        return;
    }
}

/* a random 80-bit value: normal numbers mostly, the special classes sometimes */
static void random_extended(uint8_t *x) {
    uint64_t mantissa = ((uint64_t)rnd() << 32) | rnd();
    uint32_t exponent = 0x3FFF - 40 + pick(80), sign = pick(2);
    switch (pick(12)) {
    case 0: exponent = 0; mantissa = 0; break;                          /* zero */
    case 1: exponent = 0x7FFF; mantissa = 1ull << 63; break;            /* infinity */
    case 2: exponent = 0x7FFF; mantissa |= 1ull << 63; break;           /* NaN */
    case 3: exponent = 0; mantissa &= ~(1ull << 63); break;             /* denormal */
    case 4: exponent = pick(0x8000); break;                             /* any exponent, any J bit */
    default: mantissa |= 1ull << 63; break;
    }
    memcpy(x, &mantissa, 8);
    uint16_t top = (uint16_t)(exponent | (sign << 15));
    memcpy(x + 8, &top, 2);
}

/* a random x87 state: registers, TOP, tags, the control word (exceptions
 * mostly masked); no exception pending (ES 0) */
static void random_fpu(fpu_t *f) {
    memset(f, 0, sizeof *f);
    f->control = (uint16_t)(0x0040 | (pick(4) ? 0x3F : rnd() & 0x3F) | (rnd() & 0xF00));
    unsigned top = pick(8);
    f->status = (uint16_t)((top << 11) | (rnd() & 0x4700));            /* C0-C3 random */
    uint16_t tag = 0;
    for (int k = 0; k < 8; k++) {
        random_extended(f->st[k]);
        int empty = pick(5) == 0;
        /* the tag of physical register (top + k) & 7: valid 00, zero 01, special 10, empty 11 */
        uint16_t exponent = (uint16_t)((f->st[k][9] << 8 | f->st[k][8]) & 0x7FFF);
        uint64_t mantissa;
        memcpy(&mantissa, f->st[k], 8);
        int t2 = empty ? 3 : (exponent == 0 && mantissa == 0) ? 1 : (exponent == 0 || exponent == 0x7FFF || !(mantissa >> 63)) ? 2 : 0;
        tag |= (uint16_t)(t2 << (2 * ((top + (unsigned)k) & 7)));
    }
    f->tag = tag;
}

/* one random instruction of the user-mode integer set */
static void one_instruction(void) {
    int wide = pick(4) != 0;                       /* else a 66h operand-size prefix */
    if (!wide) emit(0x66);
    int imm = wide ? 4 : 2;
    switch (pick(30)) {
    case 27: case 28: case 29: one_x87(); break;
    case 24: {                                     /* the stack: PUSH, POP, PUSHA, POPA, PUSHF, POPF, ENTER, LEAVE */
        int k = (int)pick(10);
        if (k == 0) emit(0x50 + pick(8));
        else if (k == 1) emit(0x58 + (uint32_t)(int)(pick(2) ? 0 : 1) + 2 * pick(2));   /* (POP EAX ECX EDX EBX) */
        else if (k == 2) emit(0x60);
        else if (k == 3) emit(0x61);
        else if (k == 4) emit(0x9C);
        else if (k == 5) emit(0x9D);
        else if (k == 6) { emit(0xC8); emit_imm(1); emit(pick(64)); emit(pick(4)); }      /* ENTER imm16 (small), level 0-3 */
        else if (k == 7) emit(0xC9);
        else if (k == 8) { if (pick(2)) { emit(0x68); emit_imm(imm); } else { emit(0x6A); emit(rnd()); } }
        else { emit(0xFF); emit(0x70 | (uint32_t)(pick(2) ? 6 : 7)); emit(pick(64) - 32); }   /* PUSH [ESI/EDI+d8] */
        break;
    }
    case 25:                                       /* LOOP, LOOPE, LOOPNE, JECXZ +0; CALL +0 */
        if (!wide) out--;
        if (pick(5)) { emit(0xE0 + pick(4)); emit(0); }
        else { emit(0xE8); emit(0); emit(0); emit(0); emit(0); }
        break;
    case 26: emit(0xD7); break;                    /* XLAT (EBX points into the data region) */
    case 0: {                                      /* the ALU group: r/m,r  r,r/m  A,imm */
        int op = (int)pick(8), form = (int)pick(6);
        emit((uint32_t)(op << 3 | form));
        if (form < 4) emit_modrm((int)pick(8), 1);
        else emit_imm(form == 4 ? 1 : imm);
        break;
    }
    case 1: {                                      /* group 1: 80 81 82 83 */
        int op = (int)pick(4);
        emit(0x80 + (uint32_t)op);
        emit_modrm((int)pick(8), 1);
        emit_imm(op == 1 ? imm : 1);
        break;
    }
    case 2: emit(0x40 + pick(16)); break;                                       /* INC, DEC r */
    case 3: emit(0xFE + pick(2)); emit_modrm((int)pick(2), 1); break;           /* INC, DEC r/m */
    case 4: {                                      /* TEST imm, NOT, NEG */
        int w = (int)pick(2), op = (int)pick(4);
        if (op == 1) op = 0;
        emit(0xF6 + (uint32_t)w); emit_modrm(op, 1);
        if (op == 0) emit_imm(w ? imm : 1);
        break;
    }
    case 5: emit(0xF6 + pick(2)); emit_modrm(4 + (int)pick(4), 1); break;       /* MUL IMUL DIV IDIV */
    case 6: emit(0x0F); emit(0xAF); emit_modrm((int)pick(8), 1); break;         /* IMUL r, r/m */
    case 7: if (pick(2)) { emit(0x69); emit_modrm((int)pick(8), 1); emit_imm(imm); }   /* IMUL r, r/m, imm */
            else { emit(0x6B); emit_modrm((int)pick(8), 1); emit_imm(1); }
            break;
    case 8: {                                      /* shifts and rotates: by imm8, by 1, by CL */
        int form = (int)pick(3), w = (int)pick(2);
        emit((form == 0 ? 0xC0 : form == 1 ? 0xD0 : 0xD2) + (uint32_t)w);
        emit_modrm((int)pick(8), 1);
        if (form == 0) emit(pick(40));
        break;
    }
    case 9: {                                      /* SHLD, SHRD: by imm8 or by CL */
        int right = (int)pick(2), by_cl = (int)pick(2);
        emit(0x0F); emit((right ? 0xAC : 0xA4) + (uint32_t)by_cl); emit_modrm((int)pick(8), 1);
        if (!by_cl) emit(pick(40));
        break;
    }
    case 10: emit(0x0F); emit(0xA3 + 8 * pick(4)); emit_modrm((int)pick(8), 0); break;   /* BT BTS BTR BTC r, r */
    case 11: emit(0x0F); emit(0xBA); emit_modrm(4 + (int)pick(4), 1); emit(rnd()); break;  /* ... r/m, imm8 */
    case 12: emit(0x0F); emit(0xBC + pick(2)); emit_modrm((int)pick(8), 1); break;         /* BSF, BSR */
    case 13: emit(0x88 + pick(4)); emit_modrm((int)pick(8), 1); break;                     /* MOV */
    case 14: emit(0x0F); emit(0xB6 + pick(2) + (pick(2) ? 8 : 0)); emit_modrm((int)pick(8), 1); break;  /* MOVZX, MOVSX */
    case 15: emit(0x86 + pick(2)); emit_modrm((int)pick(8), 1); break;                     /* XCHG */
    case 16: emit(0x0F); emit(0xC0 + pick(2)); emit_modrm((int)pick(8), 1); break;         /* XADD */
    case 17: emit(0x0F); emit(0xB0 + pick(2)); emit_modrm((int)pick(8), 1); break;         /* CMPXCHG */
    case 18: { static const uint8_t ops[] = {0x98, 0x99, 0xF5, 0xF8, 0xF9, 0xFC, 0xFD, 0x9E, 0x9F, 0x90};
               emit(ops[pick(sizeof ops)]); break; }
    case 19: emit(0x0F); emit(0x90 + pick(16)); emit_modrm(0, 1); break;                    /* SETcc */
    case 20: emit(0x0F); emit(0xC8 + pick(8)); break;                                       /* BSWAP */
    case 21: { static const int base[3] = {3, 6, 7};                                        /* LEA */
               emit(0x8D); emit(0x40 | (uint32_t)(pick(8) << 3) | (uint32_t)base[pick(3)]); emit(rnd()); break; }
    case 22: {                                     /* string instructions, with or without REP */
        static const uint8_t ops[] = {0xA4, 0xA5, 0xA6, 0xA7, 0xAA, 0xAB, 0xAC, 0xAD, 0xAE, 0xAF};
        if (pick(2)) emit(pick(2) ? 0xF3 : 0xF2);
        emit(ops[pick(sizeof ops)]);
        break;
    }
    default:                                       /* Jcc +0 (no 66h: a 16-bit EIP leaves the code page) */
        if (!wide) out--;
        emit(0x70 + pick(16)); emit(0); break;
    }
}

/* ---- what the i486 leaves undefined (the Programmer's Reference Manual,
 * each instruction's flags): those flags, and results, aren't compared.
 * Hosts differ there: this machine's two core types disagree on them. ---- */
typedef struct { uint32_t flags; int result; } undefined_t;

static undefined_t undefined_of(const uint8_t *p, const uint32_t *in) {
    undefined_t u = {0, 0};
    int size16 = 0;
    while (*p == 0x66 || *p == 0xF2 || *p == 0xF3) size16 |= *p++ == 0x66;
    int op = *p, modrm = p[1], reg = (modrm >> 3) & 7;
    int bits = (op & 1) ? (size16 ? 16 : 32) : 8;
    unsigned cl = in[1] & 31;
    if (op == 0x0F) {
        int op2 = p[1], reg2 = (p[2] >> 3) & 7;
        if (op2 == 0xAF) u.flags = F_SF | F_ZF | F_AF | F_PF;                         /* IMUL r, r/m */
        if (op2 == 0xBC || op2 == 0xBD) u.flags = F_CF | F_OF | F_SF | F_AF | F_PF;  /* BSF, BSR */
        if (op2 == 0xA3 || op2 == 0xAB || op2 == 0xB3 || op2 == 0xBB || (op2 == 0xBA && reg2 >= 4))
            u.flags = F_OF | F_SF | F_AF | F_PF;                                      /* BT* */
        if ((op2 & 0xF6) == 0xA4) {                                                   /* SHLD, SHRD */
            const uint8_t *q = p + 3 + ((p[2] >> 6) == 1 ? 1 : 0) + ((p[2] & 7) == 4 && (p[2] >> 6) != 3 ? 1 : 0);
            unsigned n = (op2 & 1) ? cl : (*q & 31u);
            if (n > 1) u.flags |= F_OF | F_AF;
            if (n == 1) u.flags |= F_AF;
            if (size16 && n > 16) { u.flags = F_STATUS; u.result = 1; }
        }
        if (op2 >= 0xC8 && size16) u.result = 1;                                      /* BSWAP r16 */
        return u;
    }
    if ((op & 0xFE) == 0xF6 && reg >= 4) u.flags = reg >= 6 ? F_STATUS : F_SF | F_ZF | F_AF | F_PF;   /* MUL..IDIV */
    if (op == 0x69 || op == 0x6B) u.flags = F_SF | F_ZF | F_AF | F_PF;              /* IMUL r, r/m, imm */
    if (op < 0x40 && ((op >> 3) == 1 || (op >> 3) == 4 || (op >> 3) == 6) && (op & 7) < 6) u.flags = F_AF;   /* OR AND XOR */
    if ((op & 0xFC) == 0x80 && (reg == 1 || reg == 4 || reg == 6)) u.flags = F_AF;
    if (op == 0x84 || op == 0x85 || op == 0xA8 || op == 0xA9 || ((op & 0xFE) == 0xF6 && reg == 0)) u.flags = F_AF;   /* TEST */
    if ((op & 0xFE) == 0xC0 || (op & 0xFC) == 0xD0) {                               /* shifts and rotates */
        const uint8_t *q = p + 2 + ((modrm >> 6) == 1 ? 1 : 0);
        unsigned n = (op & 0xFE) == 0xC0 ? (*q & 31u) : (op & 0xFE) == 0xD0 ? 1 : cl;
        if (n > 1) u.flags |= F_OF;
        if (n && reg >= 4) u.flags |= F_AF;
        (void)bits;
    }
    return u;
}

/* ---- one test ---- */
static int failures;

static void report(const char *what, uint32_t native, uint32_t model) {
    printf("  %s: host %08X, model %08X\n", what, native, model);
}

/* a given instruction and registers (check -x HEX EAX ECX EDX EBX ESP EBP ESI EDI EFLAGS), instead of random ones */
static const char *given_code;
static uint32_t given_in[9];

static int run_one(unsigned seed) {
    /* the code, then a jump back to native.S */
    static uint32_t back_slot;
    back_slot = (uint32_t)(uintptr_t)native_back;
    out = code;
    if (given_code) for (const char *h = given_code; h[0] && h[1]; h += 2) { unsigned v; sscanf(h, "%2x", &v); emit(v); }
    else one_instruction();
    uint32_t length = (uint32_t)(out - code);
    emit(0xFF); emit(0x25);                        /* jmp *back_slot */
    uint32_t slot = (uint32_t)(uintptr_t)&back_slot;
    for (int k = 0; k < 4; k++) emit(slot >> (8 * k));

    /* the registers: the pointers into the data region, the rest random */
    uint32_t in[9];
    for (int r = 0; r < 8; r++) in[r] = rnd();
    for (int r = 0; r < 8; r++) if (pick(4) == 0) in[r] &= 0xFF;   /* small values, sometimes */
    in[3] = DATA + 0x2000 + pick(0x1000);           /* EBX */
    in[6] = DATA + 0x4000 + pick(0x1000);           /* ESI */
    in[7] = DATA + 0x6000 + pick(0x1000);           /* EDI */
    in[4] = DATA + 0xF000;                           /* ESP */
    in[5] = DATA + 0x8000 + pick(0x1000);           /* EBP */
    in[1] &= 15;                                     /* ECX: a REP's count, a shift's */
    if (pick(2)) in[1] = rnd();
    for (uint32_t k = 0; k < length; k++) if (code[k] == 0xF3 || code[k] == 0xF2) in[1] &= 15;   /* a REP's count */
    in[8] = 0x202 | (rnd() & (F_STATUS | F_DF));    /* IF, the status flags and DF random */
    if (given_code) memcpy(in, given_in, sizeof in);
    random_fpu(&native_fpu_in);
    for (uint32_t k = 0; k < DATA_SIZE; k += 4) { uint32_t v = rnd(); memcpy(data + k, &v, 4); }
    data[0xF001] &= (uint8_t)~1u;                     /* (what POPF pops: no TF (a trace trap), */
    data[0xF002] &= (uint8_t)~4u;                     /*  no AC (alignment faults in user mode)) */
    memcpy(model_data, data, DATA_SIZE);
    memcpy(model_code, code, CODE_SIZE);

    /* natively */
    memcpy(native_in, in, sizeof in);
    native_code = CODE;
    native_signal = 0;
    if (sigsetjmp(native_fault, 1) == 0) run_native();

    /* in the model */
    model_t m;
    memset(&m, 0, sizeof m);
    m.bus = (bus_t){0, bus_read, bus_write, bus_in, bus_out, bus_ack};
    model_reset(&m, CODE);
    for (int s = 0; s < 6; s++) { m.seg[s].dpl = 3; m.seg[s].selector = 3; }   /* CPL 3, flat */
    for (int r = 0; r < 8; r++) m.reg[r] = in[r];
    m.eflags = in[8];
    m.fpu = native_fpu_in;
    model_bad_access = 0;
    int model_faulted = 0;
    for (int steps = 0; steps < 100 && m.eip != CODE + length; steps++) {
        step_t s = model_step(&m);
        if (s != STEP_OK) { model_faulted = 1; break; }
    }

    /* compare */
    int bad = 0;
    if (native_signal || model_faulted) {
        if (!(native_signal && model_faulted)) {
            printf("seed %u: fault: host signal %d, model %s\n", seed, native_signal, model_faulted ? "faulted" : "ran");
            bad = 1;
        }
    } else {
        const char *name[8] = {"EAX", "ECX", "EDX", "EBX", "ESP", "EBP", "ESI", "EDI"};
        for (int r = 0; r < 8; r++)
            if (native_out[r] != m.reg[r]) { if (!bad) printf("seed %u:\n", seed); bad = 1; report(name[r], native_out[r], m.reg[r]); }
        undefined_t u = undefined_of(code, in);
        uint32_t mask = (F_STATUS | F_DF) & ~u.flags;
        if (u.result) { memcpy(native_out, m.reg, 32); memcpy(data, model_data, DATA_SIZE); }   /* (an undefined result) */
        if ((native_out[8] & mask) != (m.eflags & mask)) { if (!bad) printf("seed %u:\n", seed); bad = 1; report("EFLAGS", native_out[8] & mask, m.eflags & mask); }
        if (memcmp(data, model_data, DATA_SIZE)) {
            if (!bad) printf("seed %u:\n", seed);
            bad = 1;
            for (uint32_t k = 0; k < DATA_SIZE; k++)
                if (data[k] != model_data[k]) { printf("  memory %08X: host %02X, model %02X\n", DATA + k, data[k], model_data[k]); break; }
        }
        /* the x87: the control word, status, tags, registers, and FIP (an
         * offset: the same flat addresses); not FCS and FDS (selectors), nor
         * FOP and FDP (this host keeps them only on an exception) */
        fpu_t *h = &native_fpu_out, *x = &m.fpu;
        uint16_t smask = 0xFFFF;
        if (h->control != x->control) { if (!bad) printf("seed %u:\n", seed); bad = 1; report("FPU control", h->control, x->control); }
        if ((h->status & smask) != (x->status & smask)) { if (!bad) printf("seed %u:\n", seed); bad = 1; report("FPU status", h->status, x->status); }
        if (h->tag != x->tag) { if (!bad) printf("seed %u:\n", seed); bad = 1; report("FPU tag", h->tag, x->tag); }
        if (memcmp(h->st, x->st, sizeof h->st)) {
            if (!bad) printf("seed %u:\n", seed);
            bad = 1;
            for (int k = 0; k < 8; k++) if (memcmp(h->st[k], x->st[k], 10)) { printf("  ST(%d) differs\n", k); break; }
        }
        if (h->fip != x->fip) { if (!bad) printf("seed %u:\n", seed); bad = 1; report("FIP", h->fip, x->fip); }
        if (model_bad_access) { if (!bad) printf("seed %u:\n", seed); bad = 1; printf("  the model accessed memory outside the regions\n"); }
    }
    if (given_code) {
        printf("host :"); for (int r = 0; r < 9; r++) printf(" %08X", native_out[r]); printf("  signal %d\n", native_signal);
        printf("model:"); for (int r = 0; r < 8; r++) printf(" %08X", m.reg[r]); printf(" %08X  %s\n", m.eflags, model_faulted ? "faulted" : "");
    }
    if (bad) {
        printf("  code:");
        for (uint32_t k = 0; k < length; k++) printf(" %02X", code[k]);
        printf("\n  in:");
        for (int r = 0; r < 9; r++) printf(" %08X", in[r]);
        printf("\n");
    }
    return bad;
}

int main(int argc, char **argv) {
    unsigned first = 1, count = 100000;
    if (argc > 11 && !strcmp(argv[1], "-x")) {
        given_code = argv[2];
        for (int r = 0; r < 9; r++) given_in[r] = (uint32_t)strtoul(argv[3 + r], 0, 16);
        count = 1;
    } else {
        if (argc > 1) first = (unsigned)strtoul(argv[1], 0, 10);
        if (argc > 2) count = (unsigned)strtoul(argv[2], 0, 10);
    }
    data = mmap((void *)(uintptr_t)DATA, DATA_SIZE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0);
    code = mmap((void *)(uintptr_t)CODE, CODE_SIZE, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0);
    if (data == MAP_FAILED || code == MAP_FAILED) { perror("mmap"); return 2; }
    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_sigaction = on_signal;
    sa.sa_flags = SA_SIGINFO | SA_NODEFER;
    sigaction(SIGFPE, &sa, 0);
    sigaction(SIGSEGV, &sa, 0);
    sigaction(SIGBUS, &sa, 0);
    sigaction(SIGILL, &sa, 0);
    for (unsigned s = first; s < first + count; s++) {
        rng = s * 2654435761u + 1;
        failures += run_one(s);
        if (failures >= 20) break;
    }
    printf("host_check: %u sequences, %d differ\n", count, failures);
    return failures != 0;
}
