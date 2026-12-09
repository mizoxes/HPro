/* exec.c: the model's instruction loop, decoder and integer instructions
 * (spec §2).
 *
 * model_step runs one instruction, or delivers one event. A REP string
 * instruction is one step per element (EIP stays on it until it ends), as
 * an interrupt may come between elements. The time-stamp counter is the
 * caller's: m->tsc is what RDTSC reads (the testbench sets the CPU's). */
#include "internal.h"
#include <string.h>

/* ---- registers ---- */
uint32_t reg_get(model_t *m, int r, int bytes) {
    if (bytes == 1) return r < 4 ? m->reg[r] & 0xFF : (m->reg[r - 4] >> 8) & 0xFF;
    return m->reg[r] & mask_of(bytes);
}

void reg_set(model_t *m, int r, int bytes, uint32_t v) {
    if (bytes == 4) m->reg[r] = v;
    else if (bytes == 2) m->reg[r] = (m->reg[r] & 0xFFFF0000u) | (v & 0xFFFF);
    else if (r < 4) m->reg[r] = (m->reg[r] & ~0xFFu) | (v & 0xFF);
    else m->reg[r - 4] = (m->reg[r - 4] & ~0xFF00u) | ((v & 0xFF) << 8);
}

/* ---- faults ---- */
__attribute__((noreturn)) void fault(ctx_t *c, int vector, int32_t code) {
    c->fault_vector = vector;
    c->fault_has_code = code >= 0;
    c->fault_code = (uint32_t)(code >= 0 ? code : 0);
    longjmp(c->fault_jump, 1);
}

/* ---- the stack (SS is always 32-bit: spec §2) ---- */
void push(ctx_t *c, uint32_t v, int bytes) {
    uint32_t esp = c->m->reg[ESP] - (uint32_t)bytes;
    mem_write(c, SS, esp, bytes, v);
    c->m->reg[ESP] = esp;
}

uint32_t pop(ctx_t *c, int bytes) {
    uint32_t v = mem_read(c, SS, c->m->reg[ESP], bytes);
    c->m->reg[ESP] += (uint32_t)bytes;
    return v;
}

/* ---- decoding ---- */
static int osize(const ctx_t *c) { return c->i.opsize16 ? 2 : 4; }
/* a near transfer's new EIP: with a 16-bit operand size, its low 16 bits (the PRM's JMP, CALL, Jcc and LOOP:
   "IF OperandSize = 16 THEN EIP <- EIP AND 0000FFFFH") */
static uint32_t near_target(uint32_t target, int bytes) { return bytes == 4 ? target : target & 0xFFFF; }

static uint32_t imm(ctx_t *c, int bytes) { return fetch(c, bytes); }
static uint32_t simm8(ctx_t *c) { return (uint32_t)(int32_t)(int8_t)fetch(c, 1); }

/* ModRM and SIB: the r/m operand's register, or its segment and offset */
static void modrm(ctx_t *c) {
    insn_t *i = &c->i;
    model_t *m = c->m;
    uint32_t b = fetch(c, 1);
    i->has_modrm = 1;
    i->mod = (int)(b >> 6); i->reg = (int)((b >> 3) & 7); i->rm = (int)(b & 7);
    i->is_mem = i->mod != 3;
    if (!i->is_mem) return;
    uint32_t offset = 0;
    int base = -1, defseg = DS;
    if (i->rm == 4) {                                   /* SIB */
        uint32_t sib = fetch(c, 1);
        int scale = (int)(sib >> 6), index = (int)((sib >> 3) & 7);
        base = (int)(sib & 7);
        if (index != 4) offset = m->reg[index] << scale;
        if (base == 5 && i->mod == 0) base = -1, offset += fetch(c, 4);
    } else if (i->rm == 5 && i->mod == 0) {
        offset = fetch(c, 4);
    } else {
        base = i->rm;
    }
    if (base >= 0) {
        offset += m->reg[base];
        if (base == ESP || base == EBP) defseg = SS;
    }
    if (i->mod == 1) offset += simm8(c);
    else if (i->mod == 2) offset += fetch(c, 4);
    i->moffset = offset;
    i->mseg = i->seg >= 0 ? i->seg : defseg;
}

void decode_modrm(ctx_t *c) { modrm(c); }

static uint32_t rm_read(ctx_t *c, int bytes) {
    return c->i.is_mem ? mem_read(c, c->i.mseg, c->i.moffset, bytes) : reg_get(c->m, c->i.rm, bytes);
}

static void rm_write(ctx_t *c, int bytes, uint32_t v) {
    if (c->i.is_mem) mem_write(c, c->i.mseg, c->i.moffset, bytes, v);
    else reg_set(c->m, c->i.rm, bytes, v);
}

static int data_seg(const ctx_t *c) { return c->i.seg >= 0 ? c->i.seg : DS; }

static void need_cpl0(ctx_t *c) { if (cpl(c->m) != 0) GP(c, 0); }
static void need_iopl(ctx_t *c) { if ((uint32_t)cpl(c->m) > ((c->m->eflags & F_IOPL) >> 12)) GP(c, 0); }

/* ---- string instructions: one element (spec: REP is a step per element) ---- */
static void string_op(ctx_t *c, int op) {
    model_t *m = c->m;
    int bytes = (op & 1) ? osize(c) : 1;
    int base = op & ~1;
    uint32_t step = (m->eflags & F_DF) ? (uint32_t)-bytes : (uint32_t)bytes;
    if (c->i.rep && m->reg[ECX] == 0) return;           /* nothing to do: the instruction ends */
    switch (base) {
    case 0xA4: mem_write(c, ES, m->reg[EDI], bytes, mem_read(c, data_seg(c), m->reg[ESI], bytes));
               m->reg[ESI] += step; m->reg[EDI] += step; break;                      /* MOVS */
    case 0xA6: alu(m, 7, mem_read(c, data_seg(c), m->reg[ESI], bytes), mem_read(c, ES, m->reg[EDI], bytes), bytes);
               m->reg[ESI] += step; m->reg[EDI] += step; break;                      /* CMPS */
    case 0xAA: mem_write(c, ES, m->reg[EDI], bytes, reg_get(m, EAX, bytes)); m->reg[EDI] += step; break;
    case 0xAC: reg_set(m, EAX, bytes, mem_read(c, data_seg(c), m->reg[ESI], bytes)); m->reg[ESI] += step; break;
    case 0xAE: alu(m, 7, reg_get(m, EAX, bytes), mem_read(c, ES, m->reg[EDI], bytes), bytes);
               m->reg[EDI] += step; break;                                           /* SCAS */
    case 0x6C: need_iopl(c);                                                         /* INS */
               mem_write(c, ES, m->reg[EDI], bytes, m->bus.in(m->bus.context, (uint16_t)m->reg[EDX], bytes));
               m->reg[EDI] += step; break;
    case 0x6E: need_iopl(c);                                                         /* OUTS */
               m->bus.out(m->bus.context, (uint16_t)m->reg[EDX], bytes, mem_read(c, data_seg(c), m->reg[ESI], bytes));
               m->reg[ESI] += step; break;
    }
    if (!c->i.rep) return;
    m->reg[ECX]--;
    int compares = base == 0xA6 || base == 0xAE;
    int stop = m->reg[ECX] == 0
            || (compares && c->i.rep == 0xF3 && !(m->eflags & F_ZF))
            || (compares && c->i.rep == 0xF2 && (m->eflags & F_ZF));
    if (!stop) m->eip = c->i.start;                     /* the next element is the next step */
}

static uint32_t imul2(model_t *m, uint32_t a, uint32_t b, int bytes) {
    int64_t sa = bytes == 4 ? (int32_t)a : (int16_t)a, sb = bytes == 4 ? (int32_t)b : (int16_t)b;
    int64_t r = sa * sb, low = bytes == 4 ? (int32_t)r : (int16_t)r;
    mul_flags(m, (uint32_t)r, bytes, low != r);
    return (uint32_t)r & mask_of(bytes);
}

/* BT, BTS, BTR, BTC: op 0..3; a memory operand is addressed by the full bit offset */
static void bit_test(ctx_t *c, int op, int32_t offset, int from_register) {
    model_t *m = c->m;
    int bytes = osize(c), bits = 8 * bytes;
    uint32_t value, address = 0;
    int bit;
    if (c->i.is_mem) {
        int32_t index = from_register ? (offset >> (bytes == 4 ? 5 : 4)) : 0;
        address = c->i.moffset + (uint32_t)(index * bytes);
        bit = from_register ? (int)(offset & (bits - 1)) : (int)(offset & (bits - 1));
        value = mem_read(c, c->i.mseg, address, bytes);
    } else {
        bit = (int)(offset & (bits - 1));
        value = reg_get(m, c->i.rm, bytes);
    }
    value = bit_op(m, op, value, bit);
    if (op == 0) return;
    if (c->i.is_mem) mem_write(c, c->i.mseg, address, bytes, value);
    else reg_set(m, c->i.rm, bytes, value);
}

/* ---- the 0Fh map ---- */
static void exec_0f(ctx_t *c) {
    model_t *m = c->m;
    int op = (int)fetch(c, 1), bytes = osize(c);
    uint32_t a, b;
    if (op >= 0x80 && op <= 0x8F) {                     /* Jcc rel32 */
        uint32_t d = bytes == 4 ? imm(c, 4) : (uint32_t)(int32_t)(int16_t)imm(c, 2);
        if (condition(m, op & 15)) m->eip = bytes == 4 ? m->eip + d : (m->eip + d) & 0xFFFF;
        return;
    }
    if (op >= 0x90 && op <= 0x9F) { modrm(c); rm_write(c, 1, (uint32_t)condition(m, op & 15)); return; }
    if (op >= 0xC8 && op <= 0xCF) {                     /* BSWAP (the 16-bit form, undefined: the low word cleared, the host's) */
        a = m->reg[op & 7];
        if (bytes == 2) reg_set(m, op & 7, 2, 0);
        else m->reg[op & 7] = (a >> 24) | ((a >> 8) & 0xFF00) | ((a << 8) & 0xFF0000) | (a << 24);
        return;
    }
    switch (op) {
    case 0x00:                                          /* group 6 */
        modrm(c);
        switch (c->i.reg) {
        case 1: rm_write(c, c->i.is_mem ? 2 : bytes, m->tr.selector); return;           /* STR */
        case 3: need_cpl0(c); load_tr(c, (uint16_t)rm_read(c, 2)); return;              /* LTR */
        case 4: case 5: {                                                                /* VERR, VERW */
            int ok = verify(c, (uint16_t)rm_read(c, 2), c->i.reg == 5);
            m->eflags = (m->eflags & ~F_ZF) | (ok ? F_ZF : 0);
            return;
        }
        default: UD(c);                                 /* SLDT, LLDT: no LDT */
        }
    case 0x01:                                          /* group 7 */
        modrm(c);
        switch (c->i.reg) {
        case 0: case 1:                                 /* SGDT, SIDT */
            if (!c->i.is_mem) UD(c);
            c->keep_stores = 1;                         /* (HSoC D84: the limit stays written if the base's store faults) */
            mem_write(c, c->i.mseg, c->i.moffset, 2, c->i.reg ? m->idt_limit : m->gdt_limit);
            mem_write(c, c->i.mseg, c->i.moffset + 2, 4, c->i.reg ? m->idt_base : m->gdt_base);
            return;
        case 2: case 3: {                               /* LGDT, LIDT */
            if (!c->i.is_mem) UD(c);
            need_cpl0(c);
            uint32_t limit = mem_read(c, c->i.mseg, c->i.moffset, 2), base = mem_read(c, c->i.mseg, c->i.moffset + 2, 4);
            if (c->i.reg == 2) { m->gdt_limit = (uint16_t)limit; m->gdt_base = base; }
            else { m->idt_limit = (uint16_t)limit; m->idt_base = base; }
            return;
        }
        case 7:                                         /* INVLPG: the page from both TLBs */
            if (!c->i.is_mem) UD(c);
            need_cpl0(c);
            tlb_drop(m, m->seg[c->i.mseg].base + c->i.moffset);
            return;
        default: UD(c);                                 /* SMSW, LMSW */
        }
    case 0x02: case 0x03: {                             /* LAR, LSL */
        modrm(c);
        int ok;
        uint32_t v = lar_lsl(c, (uint16_t)rm_read(c, 2), op == 3, &ok);
        m->eflags = (m->eflags & ~F_ZF) | (ok ? F_ZF : 0);
        if (ok) reg_set(m, c->i.reg, bytes, v);
        return;
    }
    case 0x06: need_cpl0(c); m->cr0 &= ~8u; return;     /* CLTS */
    case 0x08: case 0x09: need_cpl0(c); return;         /* INVD, WBINVD: no cache in the model */
    case 0x20: case 0x22:                               /* MOV r32, CRn / MOV CRn, r32 */
        modrm(c);
        need_cpl0(c);
        if (c->i.reg == 1 || c->i.reg > 3) UD(c);
        if (op == 0x20) {
            m->reg[c->i.rm] = c->i.reg == 0 ? m->cr0 : c->i.reg == 2 ? m->cr2 : m->cr3;
        } else {
            a = m->reg[c->i.rm];
            if (c->i.reg == 0) {
                /* the implemented bits: PG, CD, NW, WP, TS, EM, MP; PE, ET and NE read 1 (spec §2) */
                if ((a & 0x20000000u) && !(a & 0x40000000u)) GP(c, 0);   /* NW without CD (the i486) */
                m->cr0 = (a & 0xE001000Eu) | 0x31u;
            } else if (c->i.reg == 2) m->cr2 = a;
            else { m->cr3 = a & 0xFFFFF018u; tlb_flush(m); }   /* (a CR3 write flushes both TLBs) */
        }
        return;
    case 0x21: case 0x23: {                             /* MOV r32, DRn / MOV DRn, r32 (PRM 11.2) */
        modrm(c);
        need_cpl0(c);
        /* GD: any access is a debug fault with BD set, and GD cleared for the handler (spec §2) */
        if (m->dr7 & 0x2000u) { c->gd_fault = 1; fault(c, V_DB, -1); }   /* (BD and GD: model_step, after the undo) */
        int n = c->i.reg == 4 ? 6 : c->i.reg == 5 ? 7 : c->i.reg;   /* (DR4, DR5: DR6's and DR7's aliases) */
        if (op == 0x21) m->reg[c->i.rm] = n < 4 ? m->dr[n] : n == 6 ? m->dr6 : m->dr7;
        else if (n < 4) m->dr[n] = m->reg[c->i.rm];
        else if (n == 6) m->dr6 = m->reg[c->i.rm] & 0xE00Fu;        /* B0-B3, BD, BS, BT */
        else m->dr7 = m->reg[c->i.rm] & 0xFFFF23FFu;                /* L/G, LE, GE, GD, R/W and LEN */
        return;
    }
    case 0x24: case 0x26:                               /* MOV r32, TRn / MOV TRn, r32: TR3-TR7 hold what is written */
        modrm(c);
        need_cpl0(c);
        if (c->i.reg < 3) UD(c);
        if (op == 0x24) m->reg[c->i.rm] = m->testreg[c->i.reg];
        else m->testreg[c->i.reg] = m->reg[c->i.rm];
        return;
    case 0x31: m->reg[EAX] = (uint32_t)m->tsc; m->reg[EDX] = (uint32_t)(m->tsc >> 32); return;   /* RDTSC */
    case 0xA2:                                          /* CPUID */
        if (m->reg[EAX] == 0) {
            m->reg[EAX] = 1;
            m->reg[EBX] = 0x436F5348u;                  /* "HSoC" */
            m->reg[EDX] = 0x3638342Du;                  /* "-486" */
            m->reg[ECX] = 0x5550432Du;                  /* "-CPU" */
        } else if (m->reg[EAX] == 1) {
            m->reg[EAX] = 0x480; m->reg[EBX] = 0; m->reg[ECX] = 0; m->reg[EDX] = 0x11;   /* family 4 model 8; FPU, TSC */
        } else {
            m->reg[EAX] = m->reg[EBX] = m->reg[ECX] = m->reg[EDX] = 0;
        }
        return;
    case 0xA0: push(c, m->seg[FS].selector, bytes); return;
    case 0xA8: push(c, m->seg[GS].selector, bytes); return;
    case 0xA1: case 0xA9: {
        uint16_t s = (uint16_t)mem_read(c, SS, m->reg[ESP], bytes);
        load_segment(c, op == 0xA1 ? FS : GS, s);
        m->reg[ESP] += (uint32_t)bytes;
        return;
    }
    case 0xA3: case 0xAB: case 0xB3: case 0xBB:         /* BT BTS BTR BTC r/m, r */
        modrm(c);
        b = reg_get(m, c->i.reg, bytes);
        bit_test(c, op == 0xA3 ? 0 : op == 0xAB ? 1 : op == 0xB3 ? 2 : 3,
                 bytes == 4 ? (int32_t)b : (int16_t)b, 1);
        return;
    case 0xBA:                                          /* group 8: BT* r/m, imm8 */
        modrm(c);
        if (c->i.reg < 4) UD(c);
        bit_test(c, c->i.reg - 4, (int32_t)fetch(c, 1), 0);
        return;
    case 0xA4: case 0xA5: case 0xAC: case 0xAD: {       /* SHLD, SHRD */
        modrm(c);
        unsigned count = (op & 1) ? reg_get(m, ECX, 1) : fetch(c, 1);
        a = rm_read(c, bytes);
        rm_write(c, bytes, double_shift(m, op >= 0xAC, a, reg_get(m, c->i.reg, bytes), count, bytes));
        return;
    }
    case 0xAF: modrm(c); reg_set(m, c->i.reg, bytes, imul2(m, reg_get(m, c->i.reg, bytes), rm_read(c, bytes), bytes)); return;
    case 0xB0: case 0xB1: {                             /* CMPXCHG */
        int w = op == 0xB0 ? 1 : bytes;
        modrm(c);
        a = rm_read(c, w);
        alu(m, 7, reg_get(m, EAX, w), a, w);
        if (m->eflags & F_ZF) rm_write(c, w, reg_get(m, c->i.reg, w));
        else { rm_write(c, w, a); reg_set(m, EAX, w, a); }   /* (the i486 writes the destination back) */
        return;
    }
    case 0xB2: case 0xB4: case 0xB5: {                  /* LSS, LFS, LGS */
        modrm(c);
        if (!c->i.is_mem) UD(c);
        a = mem_read(c, c->i.mseg, c->i.moffset, bytes);
        uint16_t s = (uint16_t)mem_read(c, c->i.mseg, c->i.moffset + (uint32_t)bytes, 2);
        load_segment(c, op == 0xB2 ? SS : op == 0xB4 ? FS : GS, s);
        reg_set(m, c->i.reg, bytes, a);
        return;
    }
    case 0xB6: case 0xB7: case 0xBE: case 0xBF: {       /* MOVZX, MOVSX */
        int from = (op & 1) ? 2 : 1;
        modrm(c);
        a = rm_read(c, from);
        if (op >= 0xBE) a = from == 1 ? (uint32_t)(int32_t)(int8_t)a : (uint32_t)(int32_t)(int16_t)a;
        reg_set(m, c->i.reg, bytes, a);
        return;
    }
    case 0xBC: case 0xBD: {                             /* BSF, BSR: the destination kept for a zero source */
        modrm(c);
        a = rm_read(c, bytes);
        uint32_t k;
        if (bit_scan(m, op == 0xBD, a, &k)) reg_set(m, c->i.reg, bytes, k);
        return;
    }
    case 0xC0: case 0xC1: {                             /* XADD */
        int w = op == 0xC0 ? 1 : bytes;
        modrm(c);
        a = rm_read(c, w); b = reg_get(m, c->i.reg, w);
        uint32_t r = alu(m, 0, a, b, w);
        reg_set(m, c->i.reg, w, a);
        rm_write(c, w, r);
        return;
    }
    default: UD(c);
    }
}

/* ---- the one-byte map ---- */
static void exec_one(ctx_t *c, int op) {
    model_t *m = c->m;
    int bytes = osize(c), w = (op & 1) ? bytes : 1;
    uint32_t a, b, r;

    if (op < 0x40 && (op & 7) < 6) {                    /* the ALU group's six forms */
        int alu_op = op >> 3;
        switch (op & 7) {
        case 0: case 1:
            modrm(c);
            a = rm_read(c, w);
            r = alu(m, alu_op, a, reg_get(m, c->i.reg, w), w);
            if (alu_op != 7) rm_write(c, w, r);
            return;
        case 2: case 3:
            modrm(c);
            r = alu(m, alu_op, reg_get(m, c->i.reg, w), rm_read(c, w), w);
            if (alu_op != 7) reg_set(m, c->i.reg, w, r);
            return;
        default:
            b = imm(c, w);
            r = alu(m, alu_op, reg_get(m, EAX, w), b, w);
            if (alu_op != 7) reg_set(m, EAX, w, r);
            return;
        }
    }
    if (op >= 0x40 && op <= 0x4F) { reg_set(m, op & 7, bytes, inc_dec(m, reg_get(m, op & 7, bytes), bytes, op >= 0x48)); return; }
    if (op >= 0x50 && op <= 0x57) { push(c, reg_get(m, op & 7, bytes), bytes); return; }
    if (op >= 0x58 && op <= 0x5F) { a = pop(c, bytes); reg_set(m, op & 7, bytes, a); return; }
    if (op >= 0x70 && op <= 0x7F) { b = simm8(c); if (condition(m, op & 15)) m->eip = bytes == 4 ? m->eip + b : (m->eip + b) & 0xFFFF; return; }
    if (op >= 0x91 && op <= 0x97) { a = reg_get(m, op & 7, bytes); reg_set(m, op & 7, bytes, reg_get(m, EAX, bytes)); reg_set(m, EAX, bytes, a); return; }
    if (op >= 0xB0 && op <= 0xB7) { reg_set(m, op & 7, 1, imm(c, 1)); return; }
    if (op >= 0xB8 && op <= 0xBF) { reg_set(m, op & 7, bytes, imm(c, bytes)); return; }
    if (op >= 0xD8 && op <= 0xDF) { fpu_exec(c, op); return; }

    switch (op) {
    case 0x06: case 0x0E: case 0x16: case 0x1E: push(c, m->seg[op >> 3].selector, bytes); return;
    case 0x07: case 0x17: case 0x1F: {
        uint16_t s = (uint16_t)mem_read(c, SS, m->reg[ESP], bytes);
        load_segment(c, op >> 3, s);
        m->reg[ESP] += (uint32_t)bytes;
        if (op == 0x17) { m->shadow = 1; m->ss_shadow = 1; }
        return;
    }
    case 0x60: {                                        /* PUSHA */
        uint32_t esp = m->reg[ESP];
        c->keep_stores = 1;                             /* (HSoC D84: the pushes before a faulting one stay written) */
        for (int k = 0; k < 8; k++) push(c, k == ESP ? (esp & mask_of(bytes)) : reg_get(m, k, bytes), bytes);
        return;
    }
    case 0x61:                                          /* POPA: ESP's slot skipped */
        for (int k = 7; k >= 0; k--) { a = pop(c, bytes); if (k != ESP) reg_set(m, k, bytes, a); }
        return;
    case 0x63: {                                        /* ARPL */
        modrm(c);
        a = rm_read(c, 2); b = reg_get(m, c->i.reg, 2);
        if ((a & 3) < (b & 3)) { rm_write(c, 2, (a & ~3u) | (b & 3)); m->eflags |= F_ZF; }
        else m->eflags &= ~F_ZF;
        return;
    }
    case 0x68: push(c, imm(c, bytes), bytes); return;
    case 0x6A: push(c, simm8(c), bytes); return;
    case 0x69: case 0x6B:                               /* IMUL r, r/m, imm */
        modrm(c);
        a = rm_read(c, bytes);
        b = op == 0x69 ? imm(c, bytes) : simm8(c);
        reg_set(m, c->i.reg, bytes, imul2(m, a, b, bytes));
        return;
    case 0x6C: case 0x6D: case 0x6E: case 0x6F:
    case 0xA4: case 0xA5: case 0xA6: case 0xA7: case 0xAA: case 0xAB: case 0xAC: case 0xAD: case 0xAE: case 0xAF:
        string_op(c, op);
        return;
    case 0x80: case 0x81: case 0x82: case 0x83:         /* group 1 */
        modrm(c);
        a = rm_read(c, w);
        b = op == 0x81 ? imm(c, bytes) : op == 0x83 ? simm8(c) : imm(c, 1);
        r = alu(m, c->i.reg, a, b, w);
        if (c->i.reg != 7) rm_write(c, w, r);
        return;
    case 0x84: case 0x85: modrm(c); alu(m, 4, rm_read(c, w), reg_get(m, c->i.reg, w), w); return;
    case 0x86: case 0x87: modrm(c); a = rm_read(c, w); rm_write(c, w, reg_get(m, c->i.reg, w)); reg_set(m, c->i.reg, w, a); return;
    case 0x88: case 0x89: modrm(c); rm_write(c, w, reg_get(m, c->i.reg, w)); return;
    case 0x8A: case 0x8B: modrm(c); reg_set(m, c->i.reg, w, rm_read(c, w)); return;
    case 0x8C:                                          /* MOV r/m, Sreg */
        modrm(c);
        if (c->i.reg > 5) UD(c);
        rm_write(c, c->i.is_mem ? 2 : bytes, m->seg[c->i.reg].selector);
        return;
    case 0x8D: modrm(c); if (!c->i.is_mem) UD(c); reg_set(m, c->i.reg, bytes, c->i.moffset); return;
    case 0x8E:                                          /* MOV Sreg, r/m */
        modrm(c);
        if (c->i.reg > 5 || c->i.reg == CS) UD(c);
        load_segment(c, c->i.reg, (uint16_t)rm_read(c, 2));
        if (c->i.reg == SS) { m->shadow = 1; m->ss_shadow = 1; }
        return;
    case 0x8F: {                                        /* POP r/m: ESP stepped before the address is used */
        a = mem_read(c, SS, m->reg[ESP], bytes);
        m->reg[ESP] += (uint32_t)bytes;
        modrm(c);
        rm_write(c, bytes, a);
        return;
    }
    case 0x90: return;
    case 0x98:                                          /* CWDE, CBW */
        if (bytes == 4) m->reg[EAX] = (uint32_t)(int32_t)(int16_t)m->reg[EAX];
        else reg_set(m, EAX, 2, (uint32_t)(int32_t)(int8_t)m->reg[EAX]);
        return;
    case 0x99: reg_set(m, EDX, bytes, (reg_get(m, EAX, bytes) & sign_of(bytes)) ? 0xFFFFFFFFu : 0); return;
    case 0x9A: {                                        /* CALL ptr16:32 */
        uint32_t offset = imm(c, bytes);
        uint16_t selector = (uint16_t)imm(c, 2);
        far_transfer(c, selector, offset, 1);
        return;
    }
    case 0x9B: fpu_wait(c); return;
    case 0x9C: push(c, m->eflags & ~F_RF & mask_of(bytes), bytes); return;   /* PUSHF (RF cleared in the image; NT, VM, AC are always 0) */
    case 0x9D: {                                        /* POPF: the i486's privilege rules */
        a = pop(c, bytes);
        uint32_t keep = 0x2u, writable = F_STATUS | F_TF | F_DF | F_IF | F_IOPL | F_ID | F_RF;
        c->rf_loaded = 1;                               /* (POPF loads RF: PRM 11.3.1.1) */
        if (cpl(m) != 0) writable &= ~F_IOPL;
        if ((uint32_t)cpl(m) > ((m->eflags & F_IOPL) >> 12)) writable &= ~F_IF;
        if (bytes == 2) writable &= 0xFFFF;
        m->eflags = (m->eflags & ~writable) | (a & writable) | keep;
        return;
    }
    case 0x9E: m->eflags = (m->eflags & ~(F_SF | F_ZF | F_AF | F_PF | F_CF)) | (reg_get(m, 4, 1) & (F_SF | F_ZF | F_AF | F_PF | F_CF)); return;
    case 0x9F: reg_set(m, 4, 1, (m->eflags & 0xD5) | 2); return;
    case 0xA0: case 0xA1: a = imm(c, 4); reg_set(m, EAX, w, mem_read(c, data_seg(c), a, w)); return;
    case 0xA2: case 0xA3: a = imm(c, 4); mem_write(c, data_seg(c), a, w, reg_get(m, EAX, w)); return;
    case 0xA8: case 0xA9: alu(m, 4, reg_get(m, EAX, w), imm(c, w), w); return;
    case 0xC0: case 0xC1: case 0xD0: case 0xD1: case 0xD2: case 0xD3: {   /* shifts and rotates */
        modrm(c);
        a = rm_read(c, w);
        unsigned count = op <= 0xC1 ? fetch(c, 1) : op <= 0xD1 ? 1 : reg_get(m, ECX, 1);
        rm_write(c, w, shift(m, c->i.reg, a, count, w));
        return;
    }
    case 0xC2: case 0xC3: {                             /* RET (imm16) */
        uint16_t extra = op == 0xC2 ? (uint16_t)imm(c, 2) : 0;
        a = pop(c, bytes);
        m->reg[ESP] += extra;
        m->eip = bytes == 4 ? a : a & 0xFFFF;
        return;
    }
    case 0xC4: case 0xC5: {                             /* LES, LDS */
        modrm(c);
        if (!c->i.is_mem) UD(c);
        a = mem_read(c, c->i.mseg, c->i.moffset, bytes);
        uint16_t s = (uint16_t)mem_read(c, c->i.mseg, c->i.moffset + (uint32_t)bytes, 2);
        load_segment(c, op == 0xC4 ? ES : DS, s);
        reg_set(m, c->i.reg, bytes, a);
        return;
    }
    case 0xC6: case 0xC7: modrm(c); rm_write(c, w, imm(c, w)); return;
    case 0xC8: {                                        /* ENTER imm16, imm8 (the i486's) */
        uint32_t size = imm(c, 2), level = imm(c, 1) & 31;
        push(c, reg_get(m, EBP, bytes), bytes);
        uint32_t frame = m->reg[ESP];
        for (uint32_t k = 1; k < level; k++)
            push(c, mem_read(c, SS, m->reg[EBP] - k * (uint32_t)bytes, bytes), bytes);
        if (level > 0) push(c, frame, bytes);
        reg_set(m, EBP, bytes, frame);
        m->reg[ESP] -= size;
        return;
    }
    case 0xC9: m->reg[ESP] = m->reg[EBP]; reg_set(m, EBP, bytes, pop(c, bytes)); return;   /* LEAVE */
    case 0xCA: case 0xCB: far_return(c, op == 0xCA ? (uint16_t)imm(c, 2) : 0); return;
    case 0xCC: interrupt(c, V_BP, 1, 0, 0, 0); return;
    case 0xCD: interrupt(c, (int)imm(c, 1), 1, 0, 0, 0); return;
    case 0xCE: if (m->eflags & F_OF) interrupt(c, V_OF, 1, 0, 0, 0); return;
    case 0xCF: iret(c); return;
    case 0xD7: reg_set(m, EAX, 1, mem_read(c, data_seg(c), m->reg[EBX] + reg_get(m, EAX, 1), 1)); return;   /* XLAT */
    case 0xE0: case 0xE1: case 0xE2: case 0xE3: {       /* LOOPNE LOOPE LOOP JECXZ */
        b = simm8(c);
        int take;
        if (op == 0xE3) take = m->reg[ECX] == 0;
        else {
            m->reg[ECX]--;
            take = m->reg[ECX] != 0 && (op == 0xE2 || (op == 0xE1) == !!(m->eflags & F_ZF));
        }
        if (take) m->eip = near_target(m->eip + b, bytes);
        return;
    }
    case 0xE4: case 0xE5: need_iopl(c); a = imm(c, 1); reg_set(m, EAX, w, m->bus.in(m->bus.context, (uint16_t)a, w)); return;
    case 0xE6: case 0xE7: need_iopl(c); a = imm(c, 1); m->bus.out(m->bus.context, (uint16_t)a, w, reg_get(m, EAX, w)); return;
    case 0xEC: case 0xED: need_iopl(c); reg_set(m, EAX, w, m->bus.in(m->bus.context, (uint16_t)m->reg[EDX], w)); return;
    case 0xEE: case 0xEF: need_iopl(c); m->bus.out(m->bus.context, (uint16_t)m->reg[EDX], w, reg_get(m, EAX, w)); return;
    case 0xE8: b = imm(c, bytes); push(c, m->eip, bytes); m->eip = near_target(m->eip + b, bytes); return;
    case 0xE9: b = imm(c, bytes); m->eip = near_target(m->eip + b, bytes); return;
    case 0xEA: { uint32_t offset = imm(c, bytes); far_transfer(c, (uint16_t)imm(c, 2), offset, 0); return; }
    case 0xEB: b = simm8(c); m->eip = near_target(m->eip + b, bytes); return;
    case 0xF4: need_cpl0(c); m->halted = 1; return;
    case 0xF5: m->eflags ^= F_CF; return;
    case 0xF6: case 0xF7:                               /* group 3 */
        modrm(c);
        a = rm_read(c, w);
        switch (c->i.reg) {
        case 0: case 1: alu(m, 4, a, imm(c, w), w); return;
        case 2: rm_write(c, w, ~a & mask_of(w)); return;
        case 3: rm_write(c, w, alu(m, 5, 0, a, w)); if (a & mask_of(w)) m->eflags |= F_CF; else m->eflags &= ~F_CF; return;
        default: if (mul_div(m, c->i.reg, a, w)) fault(c, V_DE, -1); return;
        }
    case 0xF8: m->eflags &= ~F_CF; return;
    case 0xF9: m->eflags |= F_CF; return;
    case 0xFA: need_iopl(c); m->eflags &= ~F_IF; return;
    case 0xFB: need_iopl(c); if (!(m->eflags & F_IF)) m->shadow = 1; m->eflags |= F_IF; return;
    case 0xFC: m->eflags &= ~F_DF; return;
    case 0xFD: m->eflags |= F_DF; return;
    case 0xFE:                                          /* group 4 */
        modrm(c);
        if (c->i.reg > 1) UD(c);
        rm_write(c, 1, inc_dec(m, rm_read(c, 1), 1, c->i.reg));
        return;
    case 0xFF:                                          /* group 5 */
        modrm(c);
        switch (c->i.reg) {
        case 0: case 1: rm_write(c, bytes, inc_dec(m, rm_read(c, bytes), bytes, c->i.reg)); return;
        case 2: a = rm_read(c, bytes); push(c, m->eip, bytes); m->eip = a; return;
        case 4: m->eip = rm_read(c, bytes); return;
        case 3: case 5: {
            if (!c->i.is_mem) UD(c);
            uint32_t offset = mem_read(c, c->i.mseg, c->i.moffset, bytes);
            uint16_t s = (uint16_t)mem_read(c, c->i.mseg, c->i.moffset + (uint32_t)bytes, 2);
            far_transfer(c, s, offset, c->i.reg == 3);
            return;
        }
        case 6: push(c, rm_read(c, bytes), bytes); return;
        default: UD(c);
        }
    case 0x0F: exec_0f(c); return;
    default: UD(c);   /* BCD, BOUND, 67h, D6, F1, ... */
    }
}

/* ---- one instruction ---- */
static void execute(ctx_t *c) {
    model_t *m = c->m;
    insn_t *i = &c->i;
    memset(i, 0, sizeof *i);
    i->seg = -1;
    i->start = m->eip;
    for (int n = 0;; n++) {
        int b = (int)fetch(c, 1);
        if (n == 14) GP(c, 0);                          /* an instruction over 15 bytes */
        switch (b) {
        case 0x26: i->seg = ES; continue;
        case 0x2E: i->seg = CS; continue;
        case 0x36: i->seg = SS; continue;
        case 0x3E: i->seg = DS; continue;
        case 0x64: i->seg = FS; continue;
        case 0x65: i->seg = GS; continue;
        case 0x66: i->opsize16 = 1; continue;
        case 0xF0: i->lock = 1; continue;
        case 0xF2: case 0xF3: i->rep = b; continue;
        default: exec_one(c, b); return;
        }
    }
}

/* the event classes for #DF (the i486's table) */
static int event_class(int vector) {
    if (vector == V_PF) return 2;
    if (vector == V_DE || (vector >= V_TS && vector <= V_GP)) return 1;
    return 0;
}

/* the breakpoints DR7 enables, locally or globally (L0-L3, G0-G3) */
static unsigned enabled_breakpoints(const model_t *m) {
    unsigned e = 0;
    for (int n = 0; n < 4; n++) if ((m->dr7 >> (2 * n)) & 3) e |= 1u << n;
    return e;
}

static int has_error_code(int vector) {
    return vector == V_DF || (vector >= V_TS && vector <= V_PF) || vector == 17;
}

/* delivers an event (an exception, NMI, INTR) from the state the model is in;
 * a fault during delivery follows the i486's double-fault rules. Every fault raised while an event is
 * delivered has EXT = 1 in its error code, an earlier exception's delivery included (HSoC D80: Intel's later
 * manuals' wording, "during delivery of an event external to the program, such as an interrupt or an
 * earlier exception"; the i486 PRM's 9.8 is ambiguous). INT n's own delivery isn't one: its faults are
 * the instruction's, EXT = 0 */
/* (fault: the event is a fault, so its pushed EFLAGS has RF set, PRM 11.3.1.1; a trap or an interrupt's
 * hasn't; a fault while delivering is a fault) */
static step_t deliver(ctx_t *c, int first_vector, int first_has_code, uint32_t first_code, int fault) {
    model_t *m = c->m;
    volatile int vector = first_vector, has_code = first_has_code;
    volatile uint32_t code = first_code;
    volatile int is_fault = fault;
    for (;;) {
        model_t saved = *m;
        c->logged = 0;
        if (setjmp(c->fault_jump) == 0) {
            c->delivering = 1;
            c->rf_frame = is_fault;
            interrupt(c, vector, 0, has_code, code, 1);
            c->delivering = 0;
            log_commit(c);
            return STEP_EVENT;
        }
        uint32_t cr2 = m->cr2;
        model_t faulted = *m;
        *m = saved;
        m->cr2 = cr2;
        tlb_keep(m, &faulted);
        int next = c->fault_vector;
        if (vector == V_DF) { m->shutdown = 1; m->halted = 1; return STEP_SHUTDOWN; }
        int first = event_class(vector), second = event_class(next);
        if ((first == 1 && second == 1) || (first == 2 && second != 0)) {
            next = V_DF; c->fault_has_code = 1; c->fault_code = 0;
        }
        vector = next;
        has_code = has_error_code(vector) && c->fault_has_code;
        code = c->fault_code;
        is_fault = 1;
    }
}

void model_reset(model_t *m, uint32_t reset_vector) {
    bus_t bus = m->bus;
    memset(m, 0, sizeof *m);
    m->bus = bus;
    for (int s = 0; s < 6; s++) {
        segment_t *g = &m->seg[s];
        g->base = 0; g->limit = 0xFFFFFFFFu; g->dpl = 0; g->s = 1; g->present = 1; g->big = 1;
        g->type = s == CS ? 0xB : 0x3;                  /* execute/read, accessed; read/write, accessed */
    }
    m->eip = reset_vector;
    m->eflags = 0x2;
    m->cr0 = 0x31;                                      /* PE, ET, NE */
    fpu_reset(&m->fpu);
}

step_t model_step(model_t *m) {
    ctx_t c;
    memset(&c, 0, sizeof c);
    c.m = m;
    if (m->shutdown) {
        if (!(m->nmi && !m->nmi_blocked)) return STEP_SHUTDOWN;
        m->shutdown = 0;
    }
    /* events at the boundary: NMI, then INTR with IF (none in a shadow) */
    if (m->nmi && !m->nmi_pending) m->nmi_pending = 1;  /* (the caller pulses nmi for an edge) */
    m->nmi = 0;
    if (!m->shadow) {
        if (m->nmi_pending && !m->nmi_blocked) {
            m->nmi_pending = 0; m->nmi_blocked = 1; m->halted = 0;
            return deliver(&c, V_NMI, 0, 0, 0);
        }
        if (m->intr && (m->eflags & F_IF)) {
            m->halted = 0;
            int vector = m->bus.acknowledge(m->bus.context);
            return deliver(&c, vector, 0, 0, 0);
        }
    }
    m->shadow = 0;
    m->debug_trap = 0;
    if (m->halted) return STEP_HALTED;

    /* an instruction breakpoint: a fault before the instruction, at its first byte (its first prefix), unless
     * RF is set (an IRET back to it) or MOV SS / POP SS's shadow holds debug exceptions (PRM 9.3.4).
     * DR6's B0-B3 take every breakpoint that matches, enabled or not (11.2.3) */
    unsigned code_bp = breakpoints(m, m->seg[CS].base + m->eip, 1, 0);
    if ((code_bp & enabled_breakpoints(m)) && !(m->eflags & F_RF) && !m->ss_shadow) {
        m->dr6 = (m->dr6 & ~0xFu) | code_bp;
        return deliver(&c, V_DB, 0, 0, 1);
    }
    m->ss_shadow = 0;
    model_t saved = *m;
    int trap = (m->eflags & F_TF) != 0;
    if (setjmp(c.fault_jump) == 0) {
        execute(&c);
        log_commit(&c);
        /* the single-step trap: after an instruction that began with TF set, but not after MOV SS or POP SS
         * (PRM 9.3.4: they inhibit single-step traps until the boundary after the next instruction, which
         * traps as usual since TF is still set). A REP string instruction traps after each element (the model
         * steps per element): the manuals say nothing, our reading. */
        /* RF is cleared at every instruction's successful end but IRET's and POPF's, which load it (11.3.1.1) */
        if (!c.rf_loaded) m->eflags &= ~F_RF;
        /* the debug traps after the instruction, one #DB: the single-step trap (BS) and the data breakpoints
         * its accesses matched (B0-B3, enabled or not, when an enabled one did; 11.3.1.2) */
        int step_trap = trap && !m->halted && !m->ss_shadow;
        int data_trap = (c.data_bp & enabled_breakpoints(m)) != 0;
        if (step_trap || data_trap) {
            if (data_trap) m->dr6 = (m->dr6 & ~0xFu) | c.data_bp;
            if (step_trap) m->dr6 |= 0x4000u;            /* BS */
            m->debug_trap = 1;
            return deliver(&c, V_DB, 0, 0, 0);
        }
        return m->halted ? STEP_HALTED : STEP_OK;
    }
    uint32_t cr2 = m->cr2;
    model_t faulted = *m;
    *m = saved;
    m->cr2 = cr2;
    tlb_keep(m, &faulted);                              /* (the TLBs' fills before the fault stay, as on the i486) */
    if (c.keep_stores) log_commit(&c);                  /* (HSoC D84: the stores before the faulting one stay) */
    if (c.gd_fault) { m->dr6 |= 0x2000u; m->dr7 &= ~0x2000u; }   /* (BD set, GD cleared for the handler) */
    return deliver(&c, c.fault_vector, c.fault_has_code, c.fault_code, 1);
}
