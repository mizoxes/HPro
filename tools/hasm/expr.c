#include "asm.h"
#include <string.h>

/*
 * Expressions, MASM precedence (low to high):
 *   OR XOR  <  AND  <  NOT  <  EQ NE LT LE GT GE  <  + -  <  * / MOD SHL SHR  <  unary + -
 * Primaries: numbers, 'c' character constants (up to 4 chars), symbols,
 * $ (address of the current statement), @B / @F (nearest @@ label
 * before / after), ( expr ), OFFSET primary. Inside [ ] a register name
 * becomes an E_REG leaf (the parser splits it out of the address).
 */

static expr_t *node(int op, expr_t *l, expr_t *r) {
    expr_t *e = (expr_t *)xalloc(sizeof(expr_t));
    e->op = op; e->l = l; e->r = r;
    return e;
}

static int is_kw(const token_t *t, const char *kw) {
    return t->kind == T_IDENT && str_ieq(t->text, kw);
}
static int is_p(const token_t *t, int c) {
    return t->kind == T_PUNCT && t->punct == c;
}

typedef struct pstate { asm_ctx_t *a; token_t *t; int *pos; int br; char *err; } pstate_t;

static expr_t *p_or(pstate_t *s);

static expr_t *p_primary(pstate_t *s) {
    token_t *t = &s->t[*s->pos];
    expr_t *e;
    if (t->kind == T_NUM) { (*s->pos)++; e = node(E_NUM, 0, 0); e->val = t->num; return e; }
    if (t->kind == T_STR) {
        u32 v = 0, i;
        if (t->num < 1 || t->num > 4) { strcpy(s->err, "character constant must be 1 to 4 characters"); return 0; }
        for (i = 0; i < t->num; i++) v = (v << 8) | (u8)t->text[i];
        (*s->pos)++;
        e = node(E_NUM, 0, 0); e->val = v;
        return e;
    }
    if (is_p(t, '(')) {
        (*s->pos)++;
        e = p_or(s);
        if (!e) return 0;
        if (!is_p(&s->t[*s->pos], ')')) { strcpy(s->err, "missing ')'"); return 0; }
        (*s->pos)++;
        return e;
    }
    if (t->kind == T_IDENT) {
        int size, r;
        if (is_kw(t, "OFFSET")) { (*s->pos)++; return p_primary(s); }
        if (str_ieq(t->text, "$")) { (*s->pos)++; return node(E_PC, 0, 0); }
        if (str_ieq(t->text, "@B")) { (*s->pos)++; return node(E_LOCAL_B, 0, 0); }
        if (str_ieq(t->text, "@F")) { (*s->pos)++; return node(E_LOCAL_F, 0, 0); }
        r = reg_lookup(t->text, &size);
        if (r >= 0) {
            if (!s->br) { sprintf(s->err, "register '%.100s' not allowed in an expression", t->text); return 0; }
            if (size != 4) { sprintf(s->err, "address registers must be 32-bit (got '%.100s')", t->text); return 0; }
            (*s->pos)++;
            e = node(E_REG, 0, 0); e->val = (u32)r;
            return e;
        }
        if (cr_lookup(t->text) >= 0 || dr_lookup(t->text) >= 0 || tr_lookup(t->text) >= 0) { sprintf(s->err, "'%.100s' not allowed in an expression", t->text); return 0; }
        (*s->pos)++;
        e = node(E_SYM, 0, 0);
        e->sym = sym_lookup(s->a, t->text, 1);
        return e;
    }
    if (t->kind == T_EOL) strcpy(s->err, "expression expected");
    else sprintf(s->err, "unexpected '%.100s' in expression", t->text);
    return 0;
}

static expr_t *p_unary(pstate_t *s) {
    token_t *t = &s->t[*s->pos];
    expr_t *e;
    if (is_p(t, '-')) { (*s->pos)++; e = p_unary(s); return e ? node(E_NEG, e, 0) : 0; }
    if (is_p(t, '+')) { (*s->pos)++; e = p_unary(s); return e ? node(E_POS, e, 0) : 0; }
    return p_primary(s);
}

static expr_t *p_mul(pstate_t *s) {
    expr_t *l = p_unary(s), *r;
    while (l) {
        token_t *t = &s->t[*s->pos];
        int op;
        if (is_p(t, '*')) op = E_MUL;
        else if (is_p(t, '/')) op = E_DIV;
        else if (is_kw(t, "MOD")) op = E_MOD;
        else if (is_kw(t, "SHL")) op = E_SHL;
        else if (is_kw(t, "SHR")) op = E_SHR;
        else break;
        (*s->pos)++;
        r = p_unary(s);
        if (!r) return 0;
        l = node(op, l, r);
    }
    return l;
}

static expr_t *p_add(pstate_t *s) {
    expr_t *l = p_mul(s), *r;
    while (l) {
        token_t *t = &s->t[*s->pos];
        int op;
        if (is_p(t, '+')) op = E_ADD;
        else if (is_p(t, '-')) op = E_SUB;
        else break;
        (*s->pos)++;
        r = p_mul(s);
        if (!r) return 0;
        l = node(op, l, r);
    }
    return l;
}

static expr_t *p_relation(pstate_t *s) {
    static const char *const names[] = { "EQ", "NE", "LT", "LE", "GT", "GE" };
    expr_t *l = p_add(s), *r;
    while (l) {
        int i;
        for (i = 0; i < 6 && !is_kw(&s->t[*s->pos], names[i]); i++) ;
        if (i == 6) break;
        (*s->pos)++;
        r = p_add(s);
        if (!r) return 0;
        l = node(E_EQ + i, l, r);
    }
    return l;
}

static expr_t *p_not(pstate_t *s) {
    if (is_kw(&s->t[*s->pos], "NOT")) {
        expr_t *e;
        (*s->pos)++;
        e = p_not(s);
        return e ? node(E_NOT, e, 0) : 0;
    }
    return p_relation(s);
}

static expr_t *p_and(pstate_t *s) {
    expr_t *l = p_not(s), *r;
    while (l && is_kw(&s->t[*s->pos], "AND")) {
        (*s->pos)++;
        r = p_not(s);
        if (!r) return 0;
        l = node(E_AND, l, r);
    }
    return l;
}

static expr_t *p_or(pstate_t *s) {
    expr_t *l = p_and(s), *r;
    while (l) {
        int op;
        if (is_kw(&s->t[*s->pos], "OR")) op = E_OR;
        else if (is_kw(&s->t[*s->pos], "XOR")) op = E_XOR;
        else break;
        (*s->pos)++;
        r = p_and(s);
        if (!r) return 0;
        l = node(op, l, r);
    }
    return l;
}

expr_t *expr_parse(asm_ctx_t *a, token_t *t, int *pos, int in_brackets, char *err) {
    pstate_t s;
    s.a = a; s.t = t; s.pos = pos; s.br = in_brackets; s.err = err;
    err[0] = 0;
    return p_or(&s);
}

int expr_has_reg(const expr_t *e) {
    if (!e) return 0;
    if (e->op == E_REG) return 1;
    return expr_has_reg(e->l) || expr_has_reg(e->r);
}

/* How many addresses an expression adds up: a label, $, @B and @F are one each; a constant counts as its
   own expression does. `finish - start` is a number (0), `table + 4` an address (1). An address inside
   any other operation is taken as one. */
static int address_weight(asm_ctx_t *a, const expr_t *e, int depth) {
    int l, r;
    if (!e || depth > 16) return 0;
    switch (e->op) {
    case E_NUM: case E_REG: return 0;
    case E_PC: case E_LOCAL_B: case E_LOCAL_F: return 1;
    case E_SYM: return a->sym[e->sym].is_equ ? address_weight(a, a->sym[e->sym].equ_value, depth + 1) : 1;
    case E_ADD: return address_weight(a, e->l, depth) + address_weight(a, e->r, depth);
    case E_SUB: return address_weight(a, e->l, depth) - address_weight(a, e->r, depth);
    case E_NEG: return -address_weight(a, e->l, depth);
    case E_POS: return address_weight(a, e->l, depth);
    default:
        l = address_weight(a, e->l, depth);
        r = address_weight(a, e->r, depth);
        return (l || r) ? 1 : 0;
    }
}

/* An operand that is an address takes its full-size form (a 32-bit immediate or displacement) whatever its
   value, as in MASM and GNU as, where an address is a linker's to place; a number takes the shortest. */
int expr_is_address(asm_ctx_t *a, const expr_t *e) {
    return address_weight(a, e, 0) != 0;
}

int expr_eval(asm_ctx_t *a, const expr_t *e, u32 *val) {
    u32 l = 0, r = 0;
    int dl = 1, dr = 1;
    const stmt_t *st = a->st ? &a->st[a->cur_stmt] : 0;   /* (none yet for the macro layer's values) */
    switch (e->op) {
    case E_NUM: *val = e->val; return 1;
    case E_PC:  *val = a->pc; return 1;
    case E_SYM:
        *val = a->sym[e->sym].value;
        return a->sym[e->sym].defined;
    case E_LOCAL_B: {
        int idx;
        if (!st) { *val = 0; return 0; }
        idx = st->local_label ? st->local_index : st->local_index - 1;
        if (idx < 0) { *val = 0; return 0; }
        *val = a->local_addr[idx];
        return 1;
    }
    case E_LOCAL_F: {
        int idx;
        if (!st) { *val = 0; return 0; }
        idx = st->local_label ? st->local_index + 1 : st->local_index;
        if (idx >= a->nlocal) { *val = 0; return 0; }
        *val = a->local_addr[idx];
        return a->pass > 1;
    }
    case E_REG: *val = 0; return 0;
    default: break;
    }
    if (e->l) dl = expr_eval(a, e->l, &l);
    if (e->r) dr = expr_eval(a, e->r, &r);
    switch (e->op) {
    case E_NEG: *val = 0u - l; break;
    case E_POS: *val = l; break;
    case E_NOT: *val = ~l; break;
    case E_ADD: *val = l + r; break;
    case E_SUB: *val = l - r; break;
    case E_MUL: *val = l * r; break;
    case E_DIV: *val = r ? l / r : 0; if (!r && dr) dl = 0; break;
    case E_MOD: *val = r ? l % r : 0; if (!r && dr) dl = 0; break;
    case E_SHL: *val = r < 32 ? l << r : 0; break;
    case E_SHR: *val = r < 32 ? l >> r : 0; break;
    case E_AND: *val = l & r; break;
    case E_OR:  *val = l | r; break;
    case E_XOR: *val = l ^ r; break;
    case E_EQ:  *val = l == r ? 0xFFFFFFFFu : 0; break;
    case E_NE:  *val = l != r ? 0xFFFFFFFFu : 0; break;
    case E_LT:  *val = (s32)l <  (s32)r ? 0xFFFFFFFFu : 0; break;
    case E_LE:  *val = (s32)l <= (s32)r ? 0xFFFFFFFFu : 0; break;
    case E_GT:  *val = (s32)l >  (s32)r ? 0xFFFFFFFFu : 0; break;
    case E_GE:  *val = (s32)l >= (s32)r ? 0xFFFFFFFFu : 0; break;
    default:    *val = 0; return 0;
    }
    return dl && dr;
}
