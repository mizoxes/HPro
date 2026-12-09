/* mem.c: memory accesses through segmentation and paging (spec §2), and
 * the instruction's write log (internal.h). */
#include "internal.h"
#include <string.h>

int cpl(const model_t *m) { return m->seg[CS].selector & 3; }

/* ---- paging: the two-level i486 walk; A and D are set when the whole
 * translation succeeds (a faulting walk changes nothing). The TLBs in front
 * of it (~/HSoC/docs/notes/paging.md): the main TLB, 32 entries 4-way by linear
 * 14:12 with the i486's pseudo-LRU, and the 4-entry code TLB (HSoC D16), true LRU,
 * refilled from the main TLB, else a walk that fills both ---- */
static int plru_victim(uint8_t b) { return (b & 1) ? ((b & 4) ? 3 : 2) : ((b & 2) ? 1 : 0); }
static void plru_touch(uint8_t *b, int w) {
    if (w < 2) { *b |= 1; *b = (uint8_t)(w == 0 ? (*b | 2) : (*b & ~2)); }
    else       { *b &= (uint8_t)~1; *b = (uint8_t)(w == 2 ? (*b | 4) : (*b & ~4)); }
}
tlb_entry_t *tlb_lookup(model_t *m, uint32_t linear) {
    int s = (int)((linear >> 12) & 7);
    for (int w = 0; w < 4; w++) {
        tlb_entry_t *e = &m->tlb[s * 4 + w];
        if (e->valid && e->tag == linear >> 15) { plru_touch(&m->tlb_plru[s], w); return e; }
    }
    return 0;
}
tlb_entry_t *tlb_insert(model_t *m, uint32_t linear) {
    int s = (int)((linear >> 12) & 7), w = -1;
    for (int k = 0; k < 4 && w < 0; k++) if (m->tlb[s * 4 + k].valid && m->tlb[s * 4 + k].tag == linear >> 15) w = k;
    for (int k = 0; k < 4 && w < 0; k++) if (!m->tlb[s * 4 + k].valid) w = k;
    if (w < 0) w = plru_victim(m->tlb_plru[s]);
    plru_touch(&m->tlb_plru[s], w);
    tlb_entry_t *e = &m->tlb[s * 4 + w];
    e->valid = 1; e->tag = linear >> 15;
    return e;
}
static void code_tlb_fill(model_t *m, uint32_t linear, uint32_t frame, int u) {
    int v = 0;
    for (int k = 0; k < 4; k++) if (!m->code_tlb[k].valid) { v = k; break; } else if (m->code_tlb[k].age > m->code_tlb[v].age) v = k;
    // true LRU: the entries younger than the one replaced age by one (an invalid one counts as oldest), so the
    // valid entries' ages stay distinct
    int old = m->code_tlb[v].valid ? m->code_tlb[v].age : 4;
    for (int k = 0; k < 4; k++) if (m->code_tlb[k].valid && m->code_tlb[k].age < old) m->code_tlb[k].age++;
    m->code_tlb[v] = (code_tlb_entry_t){linear >> 12, frame, 1, (uint8_t)u, 0};
}
void tlb_flush(model_t *m) { memset(m->tlb, 0, sizeof m->tlb); memset(m->tlb_plru, 0, sizeof m->tlb_plru); memset(m->code_tlb, 0, sizeof m->code_tlb); }
void tlb_keep(model_t *dst, const model_t *src) {
    memcpy(dst->tlb, src->tlb, sizeof dst->tlb); memcpy(dst->tlb_plru, src->tlb_plru, sizeof dst->tlb_plru);
    memcpy(dst->code_tlb, src->code_tlb, sizeof dst->code_tlb);
}
void tlb_drop(model_t *m, uint32_t linear) {
    int s = (int)((linear >> 12) & 7);
    for (int w = 0; w < 4; w++) if (m->tlb[s * 4 + w].tag == linear >> 15) m->tlb[s * 4 + w].valid = 0;
    for (int k = 0; k < 4; k++) if (m->code_tlb[k].page == linear >> 12) m->code_tlb[k].valid = 0;
}

/* the walk: the frame and the combined rights; #PF as the i486 for a not-present entry or a rights failure */
static uint32_t walk(ctx_t *c, uint32_t linear, int write, int user, int *u, int *w, int *d) {
    model_t *m = c->m;
    uint32_t pde_address = (m->cr3 & ~0xFFFu) + ((linear >> 22) << 2);
    uint32_t pde = m->bus.read(m->bus.context, pde_address, 4);
    uint32_t code = (write ? 2u : 0u) | (user ? 4u : 0u);
    if (!(pde & 1)) { m->cr2 = linear; fault(c, V_PF, (int32_t)code); }
    uint32_t pte_address = (pde & ~0xFFFu) + (((linear >> 12) & 0x3FF) << 2);
    uint32_t pte = m->bus.read(m->bus.context, pte_address, 4);
    if (!(pte & 1)) { m->cr2 = linear; fault(c, V_PF, (int32_t)code); }
    /* rights: both levels' U/S and R/W must allow it (the i486) */
    int user_ok = (pde & pte & 4) != 0, write_ok = (pde & pte & 2) != 0;
    if ((user && !user_ok) || (write && !write_ok && (user || (m->cr0 & 0x10000u)))) {
        m->cr2 = linear;
        fault(c, V_PF, (int32_t)(code | 1));
    }
    if (!(pde & 0x20)) m->bus.write(m->bus.context, pde_address, 4, pde | 0x20);
    uint32_t pte_new = pte | 0x20 | (write ? 0x40u : 0u);
    if (pte_new != pte) m->bus.write(m->bus.context, pte_address, 4, pte_new);
    *u = user_ok; *w = write_ok; *d = (int)((pte_new >> 6) & 1);
    return pte & ~0xFFFu;
}

static uint32_t translate(ctx_t *c, uint32_t linear, int access, int supervisor) {
    model_t *m = c->m;
    if (!(m->cr0 & 0x80000000u)) return linear;
    int user = cpl(m) == 3 && !supervisor, write = access == ACC_WRITE, u, w, d;
    uint32_t offset = linear & 0xFFF;
    if (access == ACC_FETCH) {
        for (int k = 0; k < 4; k++) {
            code_tlb_entry_t *e = &m->code_tlb[k];
            if (e->valid && e->page == linear >> 12) {
                if (user && !e->u) { m->cr2 = linear; fault(c, V_PF, 4 | 1); }   /* (U checked at every use) */
                for (int j = 0; j < 4; j++) if (m->code_tlb[j].age < e->age) m->code_tlb[j].age++;
                e->age = 0;
                return e->frame | offset;
            }
        }
        tlb_entry_t *e = tlb_lookup(m, linear);
        uint32_t frame;
        if (e) {
            if (user && !e->u) { m->cr2 = linear; fault(c, V_PF, 4 | 1); }
            frame = e->frame; u = e->u;
        } else {
            frame = walk(c, linear, 0, user, &u, &w, &d);
            tlb_entry_t *f = tlb_insert(m, linear);
            f->frame = frame; f->u = (uint8_t)u; f->w = (uint8_t)w; f->d = (uint8_t)d;
        }
        code_tlb_fill(m, linear, frame, u);
        return frame | offset;
    }
    tlb_entry_t *e = tlb_lookup(m, linear);
    if (e) {
        uint32_t code = (write ? 2u : 0u) | (user ? 4u : 0u) | 1u;
        if ((user && !e->u) || (write && !e->w && (user || (m->cr0 & 0x10000u)))) { m->cr2 = linear; fault(c, V_PF, (int32_t)code); }
        if (!(write && !e->d)) return e->frame | offset;
        /* (a write to an entry with D = 0 walks again: the walk sets D) */
    }
    uint32_t frame = walk(c, linear, write, user, &u, &w, &d);
    tlb_entry_t *f = e ? e : tlb_insert(m, linear);
    f->frame = frame; f->u = (uint8_t)u; f->w = (uint8_t)w; f->d = (uint8_t)d;
    return frame | offset;
}

/* ---- the write log ---- */
static int logged_byte(ctx_t *c, uint32_t physical, uint8_t *value) {
    for (int k = c->logged - 1; k >= 0; k--)
        if (c->log[k].address == physical) { *value = c->log[k].value; return 1; }
    return 0;
}

void log_commit(ctx_t *c) {
    model_t *m = c->m;
    /* (runs of consecutive bytes go out as one access, at most a dword: a
     * device register sees the width the instruction wrote) */
    for (int k = 0; k < c->logged;) {
        int n = 1;
        while (k + n < c->logged && n < 4 && c->log[k + n].address == c->log[k].address + (uint32_t)n
               && ((c->log[k].address + (uint32_t)n) & 3) != 0)
            n++;
        uint32_t v = 0;
        for (int j = 0; j < n; j++) v |= (uint32_t)c->log[k + j].value << (8 * j);
        m->bus.write(m->bus.context, c->log[k].address, n, v);
        k += n;
    }
    c->logged = 0;
}

/* ---- linear accesses: byte by byte across a page boundary ---- */
static uint32_t read_linear(ctx_t *c, uint32_t linear, int bytes, int access, int supervisor) {
    model_t *m = c->m;
    uint32_t first = translate(c, linear, access, supervisor);
    if (((linear & 0xFFF) + (uint32_t)bytes <= 0x1000) && c->logged == 0)
        return m->bus.read(m->bus.context, first, bytes);
    uint32_t v = 0;
    for (int k = 0; k < bytes; k++) {
        uint32_t physical = k == 0 ? first : translate(c, linear + (uint32_t)k, access, supervisor);
        uint8_t byte;
        if (!logged_byte(c, physical, &byte)) byte = (uint8_t)m->bus.read(m->bus.context, physical, 1);
        v |= (uint32_t)byte << (8 * k);
    }
    return v;
}

static void write_linear(ctx_t *c, uint32_t linear, int bytes, uint32_t value, int supervisor) {
    uint32_t physical[4];
    for (int k = 0; k < bytes; k++)          /* every page translated before anything is logged */
        physical[k] = translate(c, linear + (uint32_t)k, ACC_WRITE, supervisor);
    for (int k = 0; k < bytes; k++) {
        if (c->logged == LOG_MAX) { c->m->shutdown = 1; return; }   /* (no instruction writes this much) */
        c->log[c->logged].address = physical[k];
        c->log[c->logged].value = (uint8_t)(value >> (8 * k));
        c->logged++;
    }
}

uint32_t linear_read(ctx_t *c, uint32_t linear, int bytes, int supervisor) {
    return read_linear(c, linear, bytes, ACC_READ, supervisor);
}
void linear_write(ctx_t *c, uint32_t linear, int bytes, uint32_t value, int supervisor) {
    write_linear(c, linear, bytes, value, supervisor);
}
/* a locked read-modify-write's write (an accessed bit): on the i486 it is a bus cycle done at once, so it
 * stays whatever faults after it in the instruction or the delivery (HSoC D84's reasoning): written to memory
 * now, not logged; a logged byte at the same address takes the value too, so the log can't undo it */
void linear_write_now(ctx_t *c, uint32_t linear, int bytes, uint32_t value, int supervisor) {
    uint32_t physical[4];
    for (int k = 0; k < bytes; k++)
        physical[k] = translate(c, linear + (uint32_t)k, ACC_WRITE, supervisor);
    for (int k = 0; k < bytes; k++) {
        uint8_t byte = (uint8_t)(value >> (8 * k));
        c->m->bus.write(c->m->bus.context, physical[k], 1, byte);
        for (int j = 0; j < c->logged; j++) if (c->log[j].address == physical[k]) c->log[j].value = byte;
    }
}

/* ---- segment checks (the i486's) ---- */
static uint32_t check(ctx_t *c, int sreg, uint32_t offset, int bytes, int access) {
    const segment_t *s = &c->m->seg[sreg];
    int vector = sreg == SS ? V_SS : V_GP;
    if (!s->present) GP(c, 0);                                  /* a null DS, ES, FS or GS */
    int code = (s->type & 8) != 0;
    if (access == ACC_WRITE && (code || !(s->type & 2))) fault(c, vector, 0);
    if (access == ACC_READ && code && !(s->type & 2)) fault(c, vector, 0);
    uint64_t last = (uint64_t)offset + (uint64_t)bytes - 1;
    if (!code && (s->type & 4)) {                               /* expand-down */
        uint64_t top = s->big ? 0xFFFFFFFFull : 0xFFFFull;
        if (offset <= s->limit || last > top) fault(c, vector, 0);
    } else if (last > s->limit) {
        fault(c, vector, 0);
    }
    return s->base + offset;
}

/* ---- the debug breakpoints (PRM 11.2): the B bits of DR0-DR3 whose condition matches an access of
 * `bytes` at `linear`, enabled or not. kind: 0 an instruction's first byte, 1 a data write, 3 a data
 * read (R/W 11 matches reads and writes, 01 writes only). LEN 00/01/11 is 1/2/4 bytes, aligned by
 * masking the address's low bits (11.2.4); a data breakpoint matches if any byte of the access is in
 * its range. (LEN 10, undefined, is taken as 4 bytes: our reading.) ---- */
unsigned breakpoints(const model_t *m, uint32_t linear, int bytes, int kind) {
    unsigned hit = 0;
    for (int n = 0; n < 4; n++) {
        unsigned rw = (m->dr7 >> (16 + 4 * n)) & 3, len = (m->dr7 >> (18 + 4 * n)) & 3;
        uint32_t size = len == 0 ? 1 : len == 1 ? 2 : 4, base = m->dr[n] & ~(size - 1);
        if (kind == 0) { if (rw == 0 && linear == base) hit |= 1u << n; continue; }
        if (!(rw == 3 || (rw == 1 && kind == 1))) continue;
        uint64_t first = linear, last = (uint64_t)linear + (uint64_t)bytes - 1;
        if (first <= (uint64_t)base + size - 1 && last >= base) hit |= 1u << n;
    }
    return hit;
}

uint32_t mem_read(ctx_t *c, int sreg, uint32_t offset, int bytes) {
    uint32_t linear = check(c, sreg, offset, bytes, ACC_READ);
    c->data_bp |= breakpoints(c->m, linear, bytes, 3);
    return read_linear(c, linear, bytes, ACC_READ, 0);
}

void mem_write(ctx_t *c, int sreg, uint32_t offset, int bytes, uint32_t value) {
    uint32_t linear = check(c, sreg, offset, bytes, ACC_WRITE);
    c->data_bp |= breakpoints(c->m, linear, bytes, 1);
    write_linear(c, linear, bytes, value, 0);
}

/* the instruction stream: CS's limit, then paging as a fetch */
uint32_t fetch(ctx_t *c, int bytes) {
    model_t *m = c->m;
    uint32_t v = 0;
    for (int k = 0; k < bytes; k++) {
        if (m->eip > m->seg[CS].limit) GP(c, 0);
        uint32_t physical = translate(c, m->seg[CS].base + m->eip, ACC_FETCH, 0);
        m->fetching = 1;
        v |= (m->bus.read(m->bus.context, physical, 1) & 0xFF) << (8 * k);
        m->fetching = 0;
        m->eip++;
    }
    return v;
}
