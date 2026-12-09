/* system.c: segmentation, far transfers, interrupts and the TSS (spec §2:
 * the i486's rules, without the LDT, gates other than 32-bit interrupt and
 * trap gates, task switching or 16-bit segments).
 *
 * A transfer's target EIP is not checked against the new CS's limit at the
 * transfer: the fetch checks it (mem.c), so #GP(0) is reported with the
 * target's CS:EIP saved, after the transfer's own stack writes (spec §2,
 * a deviation from the i486, which faults at the transfer). */
#include "internal.h"

typedef struct { uint32_t low, high; } descriptor_t;

static segment_t decode(uint16_t selector, descriptor_t d) {
    segment_t s;
    s.selector = selector;
    s.base = (d.high & 0xFF000000u) | ((d.high & 0xFF) << 16) | (d.low >> 16);
    s.limit = (d.high & 0xF0000u) | (d.low & 0xFFFF);
    if (d.high & 0x800000u) s.limit = (s.limit << 12) | 0xFFF;
    s.type = (uint8_t)((d.high >> 8) & 15);
    s.s = (uint8_t)((d.high >> 12) & 1);
    s.dpl = (uint8_t)((d.high >> 13) & 3);
    s.present = (uint8_t)((d.high >> 15) & 1);
    s.big = (uint8_t)((d.high >> 22) & 1);
    return s;
}

/* the GDT entry of a selector; 0 if TI = 1 or past the GDT's limit */
static int read_descriptor(ctx_t *c, uint16_t selector, descriptor_t *d) {
    model_t *m = c->m;
    uint32_t offset = selector & 0xFFF8u;
    if ((selector & 4) || offset + 7 > m->gdt_limit) return 0;
    d->low = linear_read(c, m->gdt_base + offset, 4, 1);
    d->high = linear_read(c, m->gdt_base + offset + 4, 4, 1);
    return 1;
}

/* sets the descriptor's accessed bit (a locked read-modify-write on the i486). Intel doesn't give the
 * access's width; HSoC's form is the descriptor's second dword, read and written whole, as the core's
 * micro-code does: under paging the fault's CR2 is that dword's address */
static void set_accessed(ctx_t *c, uint16_t selector, descriptor_t d) {
    if (!(d.high & 0x100))
        linear_write_now(c, c->m->gdt_base + (selector & 0xFFF8u) + 4, 4, d.high | 0x100, 1);
}

static int is_code(segment_t s) { return s.s && (s.type & 8); }
static int is_writable_data(segment_t s) { return s.s && !(s.type & 8) && (s.type & 2); }

/* the null selector, for DS, ES, FS, GS */
static segment_t null_segment(uint16_t selector) {
    segment_t s = {0};
    s.selector = selector;
    return s;
}

/* an SS load's checks for a target level (vector: #GP for an instruction, #TS from a TSS) */
static segment_t stack_segment(ctx_t *c, uint16_t selector, int level, int vector, int ext) {
    descriptor_t d;
    uint32_t code = (selector & 0xFFFCu) | (uint32_t)ext;
    if ((selector & 0xFFFC) == 0) fault(c, vector, (int32_t)ext);
    if (!read_descriptor(c, selector, &d)) fault(c, vector, (int32_t)code);
    segment_t s = decode(selector, d);
    if ((selector & 3) != level || s.dpl != level || !is_writable_data(s) || !s.big) fault(c, vector, (int32_t)code);
    if (!s.present) fault(c, V_SS, (int32_t)code);
    set_accessed(c, selector, d);
    return s;
}

void load_segment(ctx_t *c, int sreg, uint16_t selector) {
    model_t *m = c->m;
    if (sreg == SS) { m->seg[SS] = stack_segment(c, selector, cpl(m), V_GP, 0); return; }
    if ((selector & 0xFFFC) == 0) { m->seg[sreg] = null_segment(selector); return; }
    descriptor_t d;
    int32_t code = selector & 0xFFFC;
    if (!read_descriptor(c, selector, &d)) GP(c, code);
    segment_t s = decode(selector, d);
    int readable = s.s && (!(s.type & 8) || (s.type & 2));
    int conforming = is_code(s) && (s.type & 4);
    int level = cpl(m) > (selector & 3) ? cpl(m) : (selector & 3);
    if (!readable || (!conforming && s.dpl < level)) GP(c, code);
    if (!s.present) fault(c, V_NP, code);
    set_accessed(c, selector, d);
    m->seg[sreg] = s;
}

/* a code segment for CS: its checks for a far JMP / CALL (to CPL), a
 * return (to RPL) or an interrupt gate's target (DPL <= CPL) */
enum { FOR_TRANSFER, FOR_RETURN, FOR_INTERRUPT };
static segment_t code_segment(ctx_t *c, uint16_t selector, int purpose, int ext) {
    model_t *m = c->m;
    descriptor_t d;
    uint32_t code = (selector & 0xFFFCu) | (uint32_t)ext;
    if ((selector & 0xFFFC) == 0) GP(c, ext);
    if (!read_descriptor(c, selector, &d)) GP(c, (int32_t)code);
    segment_t s = decode(selector, d);
    if (!is_code(s) || !s.big) GP(c, (int32_t)code);   /* (no gates, TSS targets or 16-bit code) */
    int conforming = (s.type & 4) != 0, rpl = selector & 3, now = cpl(m);
    int ok = purpose == FOR_TRANSFER ? (conforming ? s.dpl <= now : (rpl <= now && s.dpl == now))
           : purpose == FOR_RETURN   ? (conforming ? s.dpl <= rpl : s.dpl == rpl)
           :                           s.dpl <= now;
    if (!ok) GP(c, (int32_t)code);
    if (!s.present) fault(c, V_NP, (int32_t)code);
    set_accessed(c, selector, d);
    return s;
}

void far_transfer(ctx_t *c, uint16_t selector, uint32_t offset, int call) {
    model_t *m = c->m;
    int bytes = c->i.opsize16 ? 2 : 4;
    segment_t s = code_segment(c, selector, FOR_TRANSFER, 0);
    if (bytes == 2) offset &= 0xFFFF;
    /* (no limit check here: an EIP past CS's limit faults at the target's fetch, spec §2) */
    if (call) {
        push(c, m->seg[CS].selector, bytes);
        push(c, m->eip, bytes);
    }
    s.selector = (uint16_t)((selector & ~3u) | (uint32_t)cpl(m));
    m->seg[CS] = s;
    m->eip = offset;
}

/* DS, ES, FS, GS that the new (outer) level may not use become null (the i486's) */
static void null_inner(model_t *m) {
    int level = cpl(m);
    for (int r = 0; r < 6; r++) {
        if (r == CS || r == SS) continue;
        segment_t *s = &m->seg[r];
        int conforming_code = is_code(*s) && (s->type & 4);
        if (s->present && !conforming_code && s->dpl < level) *s = null_segment(0);
    }
}

void far_return(ctx_t *c, uint16_t pop_bytes) {
    model_t *m = c->m;
    int bytes = c->i.opsize16 ? 2 : 4, old = cpl(m);
    uint32_t esp = m->reg[ESP];
    uint32_t offset = mem_read(c, SS, esp, bytes);
    uint16_t selector = (uint16_t)mem_read(c, SS, esp + (uint32_t)bytes, 2);
    int rpl = selector & 3;
    if (rpl < old) GP(c, selector & 0xFFFC);
    segment_t s = code_segment(c, selector, FOR_RETURN, 0);
    /* (no limit check here: an EIP past CS's limit faults at the target's fetch, spec §2) */
    if (rpl == old) {
        m->reg[ESP] = esp + 2u * (uint32_t)bytes + pop_bytes;
    } else {                                            /* to an outer level: its stack too */
        uint32_t at = esp + 2u * (uint32_t)bytes + pop_bytes;
        uint32_t new_esp = mem_read(c, SS, at, bytes);
        uint16_t new_ss = (uint16_t)mem_read(c, SS, at + (uint32_t)bytes, 2);
        m->seg[SS] = stack_segment(c, new_ss, rpl, V_GP, 0);
        m->reg[ESP] = new_esp + pop_bytes;
    }
    m->seg[CS] = s;
    m->eip = offset;
    if (rpl > old) null_inner(m);
}

void interrupt(ctx_t *c, int vector, int software, int has_code, uint32_t code, int external) {
    model_t *m = c->m;
    uint32_t ext = (uint32_t)(external != 0);
    uint32_t gate_code = ((uint32_t)vector << 3) | 2u | ext;
    if (((uint32_t)vector << 3) + 7 > m->idt_limit) GP(c, (int32_t)gate_code);
    uint32_t low = linear_read(c, m->idt_base + ((uint32_t)vector << 3), 4, 1);
    uint32_t high = linear_read(c, m->idt_base + ((uint32_t)vector << 3) + 4, 4, 1);
    int type = (int)((high >> 8) & 31);                 /* S (bit 4) and the type */
    if (type != 14 && type != 15) GP(c, (int32_t)gate_code);
    if (software && (uint32_t)cpl(m) > ((high >> 13) & 3)) GP(c, (int32_t)(((uint32_t)vector << 3) | 2u));
    if (!(high & 0x8000)) fault(c, V_NP, (int32_t)gate_code);
    uint16_t selector = (uint16_t)(low >> 16);
    uint32_t offset = (high & 0xFFFF0000u) | (low & 0xFFFF);
    segment_t target = code_segment(c, selector, FOR_INTERRUPT, (int)ext);
    /* (no limit check here: the handler's fetch checks CS's limit, spec §2) */

    uint32_t old_eflags = m->eflags, old_eip = m->eip, old_esp = m->reg[ESP];
    uint16_t old_cs = m->seg[CS].selector, old_ss = m->seg[SS].selector;
    int conforming = (target.type & 4) != 0;
    int level = conforming ? cpl(m) : target.dpl;
    if (level < cpl(m)) {                               /* a ring change: the stack from the TSS */
        if (!m->tr.present) fault(c, V_TS, (int32_t)((m->tr.selector & 0xFFFC) | ext));
        uint32_t field = 4u + 8u * (uint32_t)level;
        if (field + 5 > m->tr.limit) fault(c, V_TS, (int32_t)((m->tr.selector & 0xFFFC) | ext));
        uint32_t new_esp = linear_read(c, m->tr.base + field, 4, 1);
        uint16_t new_ss = (uint16_t)linear_read(c, m->tr.base + field + 4, 2, 1);
        segment_t ss = stack_segment(c, new_ss, level, V_TS, (int)ext);
        /* the whole frame's room on the new stack, checked once: a fault is
         * #SS with the new SS's selector (the i486's; protection.md §2) */
        uint32_t frame = 20u + (has_code ? 4u : 0u);
        uint32_t low = new_esp - frame, high = new_esp - 1;
        int down = !(ss.type & 8) && (ss.type & 4);
        int room = down ? (low > ss.limit && high <= (ss.big ? 0xFFFFFFFFu : 0xFFFFu) && low <= high)
                        : (high <= ss.limit && low <= high);
        if (!room) fault(c, V_SS, (int32_t)((new_ss & 0xFFFC) | ext));
        m->seg[SS] = ss;
        m->reg[ESP] = new_esp;
        target.selector = (uint16_t)((selector & ~3u) | (uint32_t)level);
        m->seg[CS] = target;                            /* (the pushes are the new level's) */
        push(c, old_ss, 4);
        push(c, old_esp, 4);
    } else {
        target.selector = (uint16_t)((selector & ~3u) | (uint32_t)level);
        m->seg[CS] = target;
    }
    push(c, old_eflags | (c->rf_frame ? F_RF : 0), 4);   /* (a fault's frame has RF set: PRM 11.3.1.1) */
    push(c, old_cs, 4);
    push(c, old_eip, 4);
    if (has_code) push(c, code, 4);
    m->eflags &= ~(F_TF | F_RF);                         /* (the handler runs without TF and RF) */
    if (type == 14) m->eflags &= ~F_IF;
    m->eip = offset;
}

void iret(ctx_t *c) {
    model_t *m = c->m;
    int bytes = c->i.opsize16 ? 2 : 4, old = cpl(m);
    uint32_t esp = m->reg[ESP];
    uint32_t offset = mem_read(c, SS, esp, bytes);
    uint16_t selector = (uint16_t)mem_read(c, SS, esp + (uint32_t)bytes, 2);
    uint32_t flags = mem_read(c, SS, esp + 2u * (uint32_t)bytes, bytes);
    int rpl = selector & 3;
    if (rpl < old) GP(c, selector & 0xFFFC);
    segment_t s = code_segment(c, selector, FOR_RETURN, 0);
    /* (no limit check here: an EIP past CS's limit faults at the target's fetch, spec §2) */
    if (rpl > old) {
        uint32_t at = esp + 3u * (uint32_t)bytes;
        uint32_t new_esp = mem_read(c, SS, at, bytes);
        uint16_t new_ss = (uint16_t)mem_read(c, SS, at + (uint32_t)bytes, 2);
        m->seg[SS] = stack_segment(c, new_ss, rpl, V_GP, 0);
        m->reg[ESP] = new_esp;
    } else {
        m->reg[ESP] = esp + 3u * (uint32_t)bytes;
    }
    /* EFLAGS by POPF's rules, at the level IRET ran at */
    uint32_t writable = F_STATUS | F_TF | F_DF | F_IF | F_IOPL | F_ID | F_RF;
    c->rf_loaded = 1;                                   /* (IRET loads RF: PRM 11.3.1.1) */
    if (old != 0) writable &= ~F_IOPL;
    if ((uint32_t)old > ((m->eflags & F_IOPL) >> 12)) writable &= ~F_IF;
    if (bytes == 2) writable &= 0xFFFF;
    m->eflags = (m->eflags & ~writable) | (flags & writable) | 2u;
    m->seg[CS] = s;
    m->eip = offset;
    m->nmi_blocked = 0;
    if (rpl > old) null_inner(m);
}

void load_tr(ctx_t *c, uint16_t selector) {
    model_t *m = c->m;
    descriptor_t d;
    int32_t code = selector & 0xFFFC;
    if ((selector & 0xFFFC) == 0) GP(c, 0);
    if (!read_descriptor(c, selector, &d)) GP(c, code);
    segment_t s = decode(selector, d);
    if (s.s || s.type != 9) GP(c, code);                /* an available 32-bit TSS */
    if (!s.present) fault(c, V_NP, code);
    linear_write(c, m->gdt_base + (selector & 0xFFF8u) + 4, 4, d.high | 0x200, 1);   /* busy (the second dword whole, as set_accessed) */
    s.type = 11;
    m->tr = s;
}

/* LAR / LSL: a code or data segment, or a TSS, visible at CPL and RPL */
uint32_t lar_lsl(ctx_t *c, uint16_t selector, int lsl, int *ok) {
    model_t *m = c->m;
    descriptor_t d;
    *ok = 0;
    if ((selector & 0xFFFC) == 0 || !read_descriptor(c, selector, &d)) return 0;
    segment_t s = decode(selector, d);
    int tss = !s.s && (s.type == 9 || s.type == 11);
    if (!s.s && !tss) return 0;
    int conforming = is_code(s) && (s.type & 4);
    int level = cpl(m) > (selector & 3) ? cpl(m) : (selector & 3);
    if (!conforming && s.dpl < level) return 0;
    *ok = 1;
    return lsl ? s.limit : d.high & 0x00F0FF00u;
}

int verify(ctx_t *c, uint16_t selector, int write) {
    model_t *m = c->m;
    descriptor_t d;
    if ((selector & 0xFFFC) == 0 || !read_descriptor(c, selector, &d)) return 0;
    segment_t s = decode(selector, d);
    if (!s.s) return 0;
    int conforming = is_code(s) && (s.type & 4);
    int level = cpl(m) > (selector & 3) ? cpl(m) : (selector & 3);
    if (!conforming && s.dpl < level) return 0;
    return write ? is_writable_data(s) : (!is_code(s) || (s.type & 2));
}
