/* alu.c: arithmetic, logic and shifts, with the i486's flags (spec §2).
 * Undefined flags take the values the host's processor gives, so that the
 * model can be checked against it (tests/host_check). */
#include "internal.h"

uint32_t mask_of(int bytes) { return bytes == 4 ? 0xFFFFFFFFu : bytes == 2 ? 0xFFFFu : 0xFFu; }
uint32_t sign_of(int bytes) { return 1u << (8 * bytes - 1); }

static int parity(uint32_t r) {
    r &= 0xFF;
    r ^= r >> 4; r ^= r >> 2; r ^= r >> 1;
    return !(r & 1);
}

void set_szp(model_t *m, uint32_t r, int bytes) {
    r &= mask_of(bytes);
    m->eflags &= ~(F_SF | F_ZF | F_PF);
    if (r & sign_of(bytes)) m->eflags |= F_SF;
    if (r == 0) m->eflags |= F_ZF;
    if (parity(r)) m->eflags |= F_PF;
}

/* op: 0 ADD, 1 OR, 2 ADC, 3 SBB, 4 AND, 5 SUB, 6 XOR, 7 CMP (the ModRM.reg order) */
uint32_t alu(model_t *m, int op, uint32_t a, uint32_t b, int bytes) {
    uint32_t mask = mask_of(bytes), sign = sign_of(bytes), r, carry_in = 0;
    uint64_t wide;
    a &= mask; b &= mask;
    switch (op) {
    case 1: case 4: case 6:
        r = op == 1 ? a | b : op == 4 ? a & b : a ^ b;
        m->eflags &= ~(F_CF | F_OF | F_AF);
        set_szp(m, r, bytes);
        return r;
    case 2: case 3:
        carry_in = m->eflags & F_CF;
        /* fall through */
    default:
        break;
    }
    int subtract = op == 3 || op == 5 || op == 7;
    if (subtract) {
        wide = (uint64_t)a - b - carry_in;
        r = (uint32_t)wide & mask;
        m->eflags &= ~(F_CF | F_OF | F_AF);
        if ((uint64_t)a < (uint64_t)b + carry_in) m->eflags |= F_CF;
        if ((a ^ b) & (a ^ r) & sign) m->eflags |= F_OF;
    } else {
        wide = (uint64_t)a + b + carry_in;
        r = (uint32_t)wide & mask;
        m->eflags &= ~(F_CF | F_OF | F_AF);
        if (wide > mask) m->eflags |= F_CF;
        if (~(a ^ b) & (a ^ r) & sign) m->eflags |= F_OF;
    }
    if ((a ^ b ^ r) & 0x10) m->eflags |= F_AF;
    set_szp(m, r, bytes);
    return r;
}

uint32_t inc_dec(model_t *m, uint32_t a, int bytes, int dec) {
    uint32_t cf = m->eflags & F_CF;
    uint32_t r = alu(m, dec ? 5 : 0, a, 1, bytes);
    m->eflags = (m->eflags & ~F_CF) | cf;     /* INC and DEC keep CF */
    return r;
}

/* op: 0 ROL, 1 ROR, 2 RCL, 3 RCR, 4 SHL, 5 SHR, 6 SAL (= SHL), 7 SAR.
 * The count is masked to 5 bits (the i486); a count of 0 changes nothing.
 * OF is defined for a count of 1. For any count the model gives the count-1
 * formula on the original operand (HSoC D21: undefined, so the simplest for the
 * hardware; the host agrees but for ROL and ROR of a register by an
 * immediate, which keep OF). RCL and RCR by a multiple of the width + 1
 * change no flag. The shifts clear AF; the rotates keep it. */
uint32_t shift(model_t *m, int op, uint32_t a, unsigned count, int bytes) {
    unsigned width = 8u * (unsigned)bytes;
    uint32_t mask = mask_of(bytes), sign = sign_of(bytes), r = a & mask;
    int msb = (r & sign) != 0, next = (r & (sign >> 1)) != 0, lsb = r & 1, cf_in = (m->eflags & F_CF) != 0;
    count &= 31;
    if (count == 0) return r;
    int carry, overflow;
    switch (op) {
    case 0: case 1: {                                   /* ROL, ROR */
        unsigned n = count % width;
        if (n) r = op == 0 ? ((r << n) | (r >> (width - n))) & mask : ((r >> n) | (r << (width - n))) & mask;
        carry = op == 0 ? (r & 1) : (r & sign) != 0;
        overflow = op == 0 ? msb ^ next : lsb ^ msb;
        m->eflags = (m->eflags & ~(F_CF | F_OF)) | (carry ? F_CF : 0) | (overflow ? F_OF : 0);
        return r;
    }
    case 2: case 3: {                                   /* RCL, RCR: width + 1 bits, CF:value */
        unsigned n = count % (width + 1);
        if (n == 0) return r;
        uint64_t wide = ((uint64_t)cf_in << width) | r, all = (1ull << (width + 1)) - 1;
        for (unsigned k = 0; k < n; k++)
            wide = op == 2 ? ((wide << 1) | (wide >> width)) & all : ((wide >> 1) | ((wide & 1) << width)) & all;
        r = (uint32_t)wide & mask;
        carry = (int)(wide >> width);
        overflow = op == 2 ? msb ^ next : cf_in ^ msb;
        m->eflags = (m->eflags & ~(F_CF | F_OF)) | (carry ? F_CF : 0) | (overflow ? F_OF : 0);
        return r;
    }
    default: {                                          /* SHL, SHR, SAR */
        if (op == 4 || op == 6) {
            carry = count <= width ? (int)(((uint64_t)r >> (width - count)) & 1) : 0;
            r = count < width ? (r << count) & mask : 0;
            overflow = msb ^ next;
        } else if (op == 5) {
            carry = count <= width ? (int)((r >> (count - 1)) & 1) : 0;
            r = count < width ? r >> count : 0;
            overflow = msb;
        } else {
            int32_t s = (int32_t)(r << (32 - width)) >> (32 - width);   /* sign-extended */
            carry = (int)((uint32_t)(s >> (count < width ? count - 1 : width - 1)) & 1);
            r = (uint32_t)(s >> (count < width ? count : width - 1)) & mask;
            overflow = 0;
        }
        m->eflags = (m->eflags & ~(F_CF | F_OF | F_AF)) | (carry ? F_CF : 0) | (overflow ? F_OF : 0);
        set_szp(m, r, bytes);
        return r;
    }
    }
}

/* SHLD / SHRD: a count of 0 changes nothing. OF by the count-1 formula on
 * the original operand (the host's for every count), AF cleared */
uint32_t double_shift(model_t *m, int right, uint32_t a, uint32_t b, unsigned count, int bytes) {
    uint32_t mask = mask_of(bytes), sign = sign_of(bytes);
    count &= 31;
    if (count == 0) return a & mask;
    uint64_t r;
    uint32_t carry;
    if (bytes == 2) {   /* the 16-bit form shifts the 48 bits a:b:a (past 16, undefined: the host's) */
        uint64_t x = ((uint64_t)(a & 0xFFFF) << 32) | ((uint64_t)(b & 0xFFFF) << 16) | (a & 0xFFFF);
        if (right) { r = x >> count; carry = (uint32_t)(x >> (count - 1)) & 1; }
        else { r = (x << count) >> 32; carry = (uint32_t)((x << (count - 1)) >> 47) & 1; }
    } else if (right) {
        uint64_t wide = ((uint64_t)b << 32) | a;
        r = wide >> count; carry = (uint32_t)(wide >> (count - 1)) & 1;
    } else {
        uint64_t wide = ((uint64_t)a << 32) | b;
        r = (wide << count) >> 32; carry = (uint32_t)((wide << (count - 1)) >> 63) & 1;
    }
    uint32_t res = (uint32_t)r & mask;
    int msb = (a & sign) != 0, next = (a & (sign >> 1)) != 0;
    int overflow = right ? (int)(b & 1) ^ msb : msb ^ next;
    m->eflags = (m->eflags & ~(F_CF | F_OF | F_AF)) | (carry ? F_CF : 0) | (overflow ? F_OF : 0);
    set_szp(m, res, bytes);
    return res;
}

/* ---- multiply and divide (op: ModRM.reg 4 MUL, 5 IMUL, 6 DIV, 7 IDIV), on
 * EAX/EDX by the size; returns 1 for #DE (nothing written then) ---- */
/* a multiply's flags: CF and OF; SF and PF from the result, ZF and AF
 * cleared (undefined on the i486: the host's) */
void mul_flags(model_t *m, uint32_t r, int bytes, int overflow) {
    set_szp(m, r, bytes);
    m->eflags &= ~(F_CF | F_OF | F_ZF | F_AF);
    if (overflow) m->eflags |= F_CF | F_OF;
}
int mul_div(model_t *m, int op, uint32_t src, int bytes) {
    uint32_t mask = mask_of(bytes);
    int bits = 8 * bytes;
    if (op == 4 || op == 5) {                           /* MUL, IMUL (one operand) */
        uint64_t a = reg_get(m, EAX, bytes), r;
        int overflow;
        if (op == 4) { r = a * src; overflow = (r >> bits) != 0; }
        else {
            int64_t sa = bytes == 4 ? (int32_t)a : bytes == 2 ? (int16_t)a : (int8_t)a;
            int64_t sb = bytes == 4 ? (int32_t)src : bytes == 2 ? (int16_t)src : (int8_t)src;
            int64_t sr = sa * sb;
            r = (uint64_t)sr;
            int64_t low = bytes == 4 ? (int32_t)sr : bytes == 2 ? (int16_t)sr : (int8_t)sr;
            overflow = low != sr;
        }
        if (bytes == 1) reg_set(m, EAX, 2, (uint32_t)r);
        else { reg_set(m, EAX, bytes, (uint32_t)r); reg_set(m, EDX, bytes, (uint32_t)(r >> bits)); }
        mul_flags(m, (uint32_t)r, bytes, overflow);
        return 0;
    }
    if (src == 0) return 1;
    uint64_t dividend = bytes == 1 ? reg_get(m, EAX, 2)
                      : ((uint64_t)reg_get(m, EDX, bytes) << bits) | reg_get(m, EAX, bytes);
    uint64_t q, rem;
    if (op == 6) {                                      /* DIV */
        q = dividend / src; rem = dividend % src;
        if (q > mask) return 1;
    } else {                                            /* IDIV */
        int64_t sd = bytes == 4 ? (int64_t)dividend : bytes == 2 ? (int32_t)dividend : (int16_t)dividend;
        int64_t ss = bytes == 4 ? (int32_t)src : bytes == 2 ? (int16_t)src : (int8_t)src;
        if (bytes == 4 && sd == INT64_MIN) return 1;
        int64_t sq = sd / ss, sr = sd % ss;
        int64_t lo = -(1ll << (bits - 1)), hi = (1ll << (bits - 1)) - 1;
        if (sq < lo || sq > hi) return 1;
        q = (uint64_t)sq; rem = (uint64_t)sr;
    }
    if (bytes == 1) reg_set(m, EAX, 2, ((uint32_t)(rem & 0xFF) << 8) | (uint32_t)(q & 0xFF));
    else { reg_set(m, EAX, bytes, (uint32_t)q); reg_set(m, EDX, bytes, (uint32_t)rem); }
    return 0;
}


/* BT, BTS, BTR, BTC (op 0..3) on a value: CF the bit, the value changed */
uint32_t bit_op(model_t *m, int op, uint32_t value, int bit) {
    m->eflags = (m->eflags & ~F_CF) | ((value >> bit) & 1);
    uint32_t b = 1u << bit;
    return op == 0 ? value : op == 1 ? value | b : op == 2 ? value & ~b : value ^ b;
}

/* BSF, BSR: 0 for a zero source (ZF set, the destination kept), else 1 and
 * the index. The other flags, undefined on the i486, as for the index found
 * (the host's; 0 for a zero source) */
int bit_scan(model_t *m, int reverse, uint32_t source, uint32_t *index) {
    int k = source == 0 ? 0 : !reverse ? __builtin_ctz(source) : 31 - __builtin_clz(source);
    set_szp(m, (uint32_t)k, 1);
    m->eflags &= ~(F_CF | F_OF | F_AF | F_ZF);
    if (source == 0) { m->eflags |= F_ZF; return 0; }
    *index = (uint32_t)k;
    return 1;
}

/* the Jcc / SETcc condition, cc 0..15 (O NO B NB Z NZ BE NBE S NS P NP L NL LE NLE) */
int condition(const model_t *m, int cc) {
    uint32_t f = m->eflags;
    int cf = !!(f & F_CF), zf = !!(f & F_ZF), sf = !!(f & F_SF), of = !!(f & F_OF), pf = !!(f & F_PF), r;
    switch (cc >> 1) {
    case 0: r = of; break;
    case 1: r = cf; break;
    case 2: r = zf; break;
    case 3: r = cf || zf; break;
    case 4: r = sf; break;
    case 5: r = pf; break;
    case 6: r = sf != of; break;
    default: r = zf || (sf != of); break;
    }
    return (cc & 1) ? !r : r;
}
