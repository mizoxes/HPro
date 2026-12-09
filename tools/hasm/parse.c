#include "asm.h"
#include <string.h>

/*
 * Parser: one source line -> one statement.
 *
 *   [label:] [prefix...] mnemonic [operand [, operand [, operand]]]
 *   [label:] directive args
 *   name EQU expr | name = expr | name PROC | name ENDP | name DB/DW/DD ...
 *   @@:                         (anonymous local label, see @B / @F)
 *
 * Operands:  register | CRn | DRn | TRn | Sreg | [address] | size PTR [address] |
 *            Sreg:[address] | Sreg:expr (absolute memory) | expr[address] |
 *            expr | SHORT expr | expr:expr (a far pointer, selector:offset)
 * Brackets always mean memory; a bare symbol is its address (immediate).
 */

static const struct { const char *name; int num, size; } regs[] = {
    { "EAX", 0, 4 }, { "ECX", 1, 4 }, { "EDX", 2, 4 }, { "EBX", 3, 4 },
    { "ESP", 4, 4 }, { "EBP", 5, 4 }, { "ESI", 6, 4 }, { "EDI", 7, 4 },
    { "AX", 0, 2 },  { "CX", 1, 2 },  { "DX", 2, 2 },  { "BX", 3, 2 },
    { "SP", 4, 2 },  { "BP", 5, 2 },  { "SI", 6, 2 },  { "DI", 7, 2 },
    { "AL", 0, 1 },  { "CL", 1, 1 },  { "DL", 2, 1 },  { "BL", 3, 1 },
    { "AH", 4, 1 },  { "CH", 5, 1 },  { "DH", 6, 1 },  { "BH", 7, 1 }
};

int reg_lookup(const char *name, int *size) {
    int i;
    for (i = 0; i < (int)(sizeof(regs) / sizeof(regs[0])); i++)
        if (str_ieq(name, regs[i].name)) { *size = regs[i].size; return regs[i].num; }
    return -1;
}

int sreg_lookup(const char *name) {
    static const char *const sr[6] = { "ES", "CS", "SS", "DS", "FS", "GS" };
    int i;
    for (i = 0; i < 6; i++) if (str_ieq(name, sr[i])) return i;
    return -1;
}

/* the number of a register named by a letter, 'R' and a digit 0..7 (CRn, DRn, TRn), or -1 */
static int numbered_lookup(const char *name, int letter) {
    if ((name[0] == letter || name[0] == letter + ('a' - 'A')) && (name[1] == 'r' || name[1] == 'R') &&
        name[2] >= '0' && name[2] <= '7' && name[3] == 0)
        return name[2] - '0';
    return -1;
}
int cr_lookup(const char *name) { return numbered_lookup(name, 'C'); }
int dr_lookup(const char *name) { return numbered_lookup(name, 'D'); }
int tr_lookup(const char *name) { return numbered_lookup(name, 'T'); }

static int is_p(const token_t *t, int c) { return t->kind == T_PUNCT && t->punct == c; }
static int is_kw(const token_t *t, const char *k) { return t->kind == T_IDENT && str_ieq(t->text, k); }

static stmt_t *new_stmt(asm_ctx_t *a, int file, int line, const char *src) {
    stmt_t *s;
    if (a->nst == a->cap) {
        stmt_t *n;
        a->cap = a->cap ? a->cap * 2 : 256;
        n = (stmt_t *)xalloc(sizeof(stmt_t) * (size_t)a->cap);
        if (a->nst) memcpy(n, a->st, sizeof(stmt_t) * (size_t)a->nst);
        a->st = n;
    }
    s = &a->st[a->nst++];
    memset(s, 0, sizeof(*s));
    s->file = file; s->line = line; s->label = -1; s->seg = -1;
    s->src = str_dup(src);
    return s;
}

/* ---- memory address: split an expression into base, index*scale, disp ---- */

/* a register term: `scaled` if it was written with a scale (reg*n, also reg*1), which makes it the index */
typedef struct mterm { int reg, scale, scaled; } mterm_t;

static int collect(const expr_t *e, int neg, mterm_t *regs, int *nreg, expr_t **disp, char *err) {
    if (!e) return 1;
    switch (e->op) {
    case E_ADD: return collect(e->l, neg, regs, nreg, disp, err) && collect(e->r, neg, regs, nreg, disp, err);
    case E_SUB: return collect(e->l, neg, regs, nreg, disp, err) && collect(e->r, !neg, regs, nreg, disp, err);
    case E_POS: return collect(e->l, neg, regs, nreg, disp, err);
    case E_REG:
        if (neg) { strcpy(err, "a register cannot be subtracted in an address"); return 0; }
        if (*nreg >= 2) { strcpy(err, "too many registers in address"); return 0; }
        regs[*nreg].reg = (int)e->val; regs[*nreg].scale = 1; regs[*nreg].scaled = 0; (*nreg)++;
        return 1;
    case E_MUL:
        if ((e->l->op == E_REG && e->r->op == E_NUM) || (e->r->op == E_REG && e->l->op == E_NUM)) {
            const expr_t *rg = e->l->op == E_REG ? e->l : e->r, *sc = e->l->op == E_REG ? e->r : e->l;
            if (neg) { strcpy(err, "a register cannot be subtracted in an address"); return 0; }
            if (sc->val != 1 && sc->val != 2 && sc->val != 4 && sc->val != 8) { strcpy(err, "scale must be 1, 2, 4 or 8"); return 0; }
            if (*nreg >= 2) { strcpy(err, "too many registers in address"); return 0; }
            regs[*nreg].reg = (int)rg->val; regs[*nreg].scale = (int)sc->val; regs[*nreg].scaled = 1; (*nreg)++;
            return 1;
        }
        break;
    default: break;
    }
    if (expr_has_reg(e)) { strcpy(err, "invalid address expression"); return 0; }
    {
        expr_t *t = (expr_t *)e, *n;
        if (neg) { n = (expr_t *)xalloc(sizeof(expr_t)); n->op = E_NEG; n->l = t; t = n; }
        if (*disp) { n = (expr_t *)xalloc(sizeof(expr_t)); n->op = E_ADD; n->l = *disp; n->r = t; t = n; }
        *disp = t;
    }
    return 1;
}

static int make_mem(operand_t *o, const expr_t *e, char *err) {
    mterm_t r[2];
    int nreg = 0;
    expr_t *disp = 0;
    if (!collect(e, 0, r, &nreg, &disp, err)) return 0;
    o->kind = OP_MEM;
    o->base = o->index = R_NONE;
    o->scale = 1;
    o->disp = disp;
    /* (a register written with a scale is the index, [eax*1 + 8] too: the form with a SIB byte, as in MASM
       and GNU as; of two plain registers the first is the base) */
    if (nreg == 1) {
        if (!r[0].scaled) o->base = r[0].reg;
        else { o->index = r[0].reg; o->scale = r[0].scale; }
    } else if (nreg == 2) {
        if (r[0].scaled && r[1].scaled) { strcpy(err, "only one register can be scaled"); return 0; }
        if (r[0].scaled) { o->index = r[0].reg; o->scale = r[0].scale; o->base = r[1].reg; }
        else if (r[1].scaled) { o->index = r[1].reg; o->scale = r[1].scale; o->base = r[0].reg; }
        else { o->base = r[0].reg; o->index = r[1].reg; }
        if (o->index == 4 && !r[0].scaled && !r[1].scaled && o->base != 4) { int t = o->base; o->base = o->index; o->index = t; }
    }
    if (o->index == 4) { strcpy(err, "ESP cannot be an index register"); return 0; }
    return 1;
}

static int parse_operand(asm_ctx_t *a, token_t *t, int *pos, operand_t *o, char *err) {
    expr_t *sum = 0, *e;
    int size;
    memset(o, 0, sizeof(*o));
    o->base = o->index = R_NONE;
    o->seg = -1;

    /* size PTR / SHORT */
    if ((is_kw(&t[*pos], "BYTE") || is_kw(&t[*pos], "WORD") || is_kw(&t[*pos], "DWORD") ||
         is_kw(&t[*pos], "FWORD") || is_kw(&t[*pos], "QWORD") || is_kw(&t[*pos], "TBYTE")) && is_kw(&t[*pos + 1], "PTR")) {
        o->size = is_kw(&t[*pos], "BYTE") ? 1 : is_kw(&t[*pos], "WORD") ? 2 : is_kw(&t[*pos], "DWORD") ? 4 :
                  is_kw(&t[*pos], "FWORD") ? 6 : is_kw(&t[*pos], "QWORD") ? 8 : 10;
        *pos += 2;
    } else if (is_kw(&t[*pos], "SHORT")) {
        o->is_short = 1;
        (*pos)++;
    }

    if (t[*pos].kind == T_IDENT && is_kw(&t[*pos], "ST") && !o->size) {    /* x87 ST or ST(i) */
        o->kind = OP_ST; o->reg = 0;
        (*pos)++;
        if (is_p(&t[*pos], '(')) {
            if (t[*pos + 1].kind != T_NUM || t[*pos + 1].num > 7 || !is_p(&t[*pos + 2], ')')) { strcpy(err, "ST(i) needs i = 0..7"); return 0; }
            o->reg = (int)t[*pos + 1].num;
            *pos += 3;
        }
        return 1;
    }
    if (t[*pos].kind == T_IDENT) {
        if (cr_lookup(t[*pos].text) >= 0 && !o->size) {
            o->kind = OP_CR; o->reg = cr_lookup(t[*pos].text); o->size = 4;
            (*pos)++;
            return 1;
        }
        if (dr_lookup(t[*pos].text) >= 0 && !o->size) {
            o->kind = OP_DR; o->reg = dr_lookup(t[*pos].text); o->size = 4;
            (*pos)++;
            return 1;
        }
        if (tr_lookup(t[*pos].text) >= 0 && !o->size) {
            o->kind = OP_TR; o->reg = tr_lookup(t[*pos].text); o->size = 4;
            (*pos)++;
            return 1;
        }
        if (reg_lookup(t[*pos].text, &size) >= 0 && !o->size) {
            o->kind = OP_REG; o->reg = reg_lookup(t[*pos].text, &size); o->size = size;
            (*pos)++;
            return 1;
        }
        if (sreg_lookup(t[*pos].text) >= 0) {
            int sr = sreg_lookup(t[*pos].text);
            if (is_p(&t[*pos + 1], ':')) {            /* Sreg: override on a memory operand */
                o->seg = sr;
                *pos += 2;
                if (!is_p(&t[*pos], '[')) {           /* Sreg:expr: absolute memory */
                    e = expr_parse(a, t, pos, 0, err);
                    if (!e) return 0;
                    if (!is_p(&t[*pos], '[')) { int sg = o->seg; if (!make_mem(o, e, err)) return 0; o->seg = sg; return 1; }
                    sum = e;
                }
            } else if (!o->size) {
                o->kind = OP_SREG; o->reg = sr; o->size = 2;
                (*pos)++;
                return 1;
            }
        }
    }

    /* leading expression (immediate, the table part of table[reg], or a
       far pointer's selector) */
    if (!sum && !is_p(&t[*pos], '[')) {
        e = expr_parse(a, t, pos, 0, err);
        if (!e) return 0;
        if (is_p(&t[*pos], ':') && o->seg < 0) {     /* selector:offset */
            if (o->size) { strcpy(err, "a far pointer takes no PTR"); return 0; }
            (*pos)++;
            o->kind = OP_FAR;
            o->sel = e;
            o->imm = expr_parse(a, t, pos, 0, err);
            return o->imm != 0;
        }
        if (!is_p(&t[*pos], '[')) {
            if (o->size) { strcpy(err, "PTR needs a memory operand in [ ]"); return 0; }
            o->kind = OP_IMM;
            o->imm = e;
            return 1;
        }
        sum = e;
    }
    /* one or more [ ... ] groups */
    while (is_p(&t[*pos], '[')) {
        (*pos)++;
        e = expr_parse(a, t, pos, 1, err);
        if (!e) return 0;
        if (!is_p(&t[*pos], ']')) { strcpy(err, "missing ']'"); return 0; }
        (*pos)++;
        if (sum) { expr_t *n = (expr_t *)xalloc(sizeof(expr_t)); n->op = E_ADD; n->l = sum; n->r = e; sum = n; }
        else sum = e;
    }
    {
        int sg = o->seg;
        if (!make_mem(o, sum, err)) return 0;
        o->seg = sg;
    }
    return 1;
}

/* ---- data items: DB/DW/DD ---- */

static int parse_data(asm_ctx_t *a, stmt_t *s, token_t *t, int *pos, char *err) {
    ditem_t items[256];
    int n = 0;
    for (;;) {
        ditem_t *it;
        if (n >= 256) { strcpy(err, "too many data items on one line"); return 0; }
        it = &items[n];
        memset(it, 0, sizeof(*it));
        if (t[*pos].kind == T_STR && (s->dir == D_DB || t[*pos].num > 4)) {
            if (s->dir != D_DB) { strcpy(err, "strings longer than 4 characters need DB"); return 0; }
            it->kind = 1;
            it->len = (int)t[*pos].num;
            it->str = (char *)xalloc((size_t)it->len + 1);
            memcpy(it->str, t[*pos].text, (size_t)it->len);
            (*pos)++;
        } else if (t[*pos].kind == T_IDENT && str_ieq(t[*pos].text, "?")) {
            it->kind = 2;
            (*pos)++;
        } else {
            it->e = expr_parse(a, t, pos, 0, err);
            if (!it->e) return 0;
            if (is_kw(&t[*pos], "DUP")) {
                (*pos)++;
                it->dup = it->e;
                it->e = 0;
                if (!is_p(&t[*pos], '(')) { strcpy(err, "DUP needs ( value )"); return 0; }
                (*pos)++;
                if (t[*pos].kind == T_IDENT && str_ieq(t[*pos].text, "?")) { it->kind = 2; (*pos)++; }
                else { it->e = expr_parse(a, t, pos, 0, err); if (!it->e) return 0; }
                if (!is_p(&t[*pos], ')')) { strcpy(err, "missing ')' after DUP value"); return 0; }
                (*pos)++;
            }
        }
        n++;
        if (!is_p(&t[*pos], ',')) break;
        (*pos)++;
    }
    s->items = (ditem_t *)xalloc(sizeof(ditem_t) * (size_t)n);
    memcpy(s->items, items, sizeof(ditem_t) * (size_t)n);
    s->nitems = n;
    return 1;
}

static int data_dir(const token_t *t) {
    if (is_kw(t, "DB")) return D_DB;
    if (is_kw(t, "DW")) return D_DW;
    if (is_kw(t, "DD")) return D_DD;
    return 0;
}

static int define_label(asm_ctx_t *a, stmt_t *s, const char *name, char *err) {
    int i = sym_lookup(a, name, 1);
    if (a->sym[i].line) {
        sprintf(err, "'%.100s' already defined at %s:%d", name, a->files[a->sym[i].file], a->sym[i].line);
        return 0;
    }
    a->sym[i].file = s->file;
    a->sym[i].line = s->line;
    s->label = i;
    return 1;
}

int parse_line(asm_ctx_t *a, const char *line, int file, int lineno) {
    token_t t[MAX_TOK];
    char err[256];
    int n, pos = 0;
    stmt_t *s;

    n = lex_line(line, t, MAX_TOK, err);
    s = new_stmt(a, file, lineno, line);
    s->local_index = a->nlocal;
    if (n < 0) goto fail;
    if (n == 0) return 1;

    /* labels */
    if (t[0].kind == T_IDENT && is_p(&t[1], ':')) {
        if (str_ieq(t[0].text, "@@")) { s->local_label = 1; a->nlocal++; }
        else if (reg_lookup(t[0].text, &n) >= 0 || isa_lookup(t[0].text) >= 0 || sreg_lookup(t[0].text) >= 0) {
            sprintf(err, "'%.100s' is reserved and cannot be a label", t[0].text); goto fail;
        } else if (!define_label(a, s, t[0].text, err)) goto fail;
        pos = 2;
    } else if (t[0].kind == T_IDENT && t[1].kind == T_IDENT) {
        /* name EQU / PROC / ENDP / DB ... */
        if (is_kw(&t[1], "EQU")) {
            int i = sym_lookup(a, t[0].text, 1);
            if (a->sym[i].line && !a->sym[i].is_equ) { sprintf(err, "'%.100s' already defined", t[0].text); goto fail; }
            a->sym[i].is_equ = 1; a->sym[i].file = file; a->sym[i].line = lineno;
            s->kind = S_DIR; s->dir = D_EQU; s->label = i;
            pos = 2;
            s->arg = expr_parse(a, t, &pos, 0, err);
            if (!s->arg) goto fail;
            a->sym[i].equ_value = s->arg;
            goto end;
        }
        if (is_kw(&t[1], "PROC")) {
            if (!define_label(a, s, t[0].text, err)) goto fail;
            s->kind = S_DIR; s->dir = D_PROC; pos = 2;
            goto end;
        }
        if (is_kw(&t[1], "ENDP")) { s->kind = S_DIR; s->dir = D_ENDP; pos = 2; goto end; }
        if (data_dir(&t[1])) {
            if (!define_label(a, s, t[0].text, err)) goto fail;
            pos = 1;
        }
    } else if (t[0].kind == T_IDENT && is_p(&t[1], '=')) {
        int i = sym_lookup(a, t[0].text, 1);
        a->sym[i].is_equ = 1; a->sym[i].file = file; a->sym[i].line = lineno;
        s->kind = S_DIR; s->dir = D_EQU; s->label = i;
        pos = 2;
        s->arg = expr_parse(a, t, &pos, 0, err);
        if (!s->arg) goto fail;
        a->sym[i].equ_value = s->arg;
        goto end;
    }
    if (t[pos].kind == T_EOL) return 1;
    if (t[pos].kind != T_IDENT) { sprintf(err, "unexpected '%.100s'", t[pos].text); goto fail; }

    /* directives */
    if (data_dir(&t[pos])) {
        s->kind = S_DIR; s->dir = data_dir(&t[pos]); pos++;
        if (!parse_data(a, s, t, &pos, err)) goto fail;
        goto end;
    }
    if (is_kw(&t[pos], "ORG") || is_kw(&t[pos], "ALIGN")) {
        s->kind = S_DIR; s->dir = is_kw(&t[pos], "ORG") ? D_ORG : D_ALIGN; pos++;
        s->arg = expr_parse(a, t, &pos, 0, err);
        if (!s->arg) goto fail;
        goto end;
    }
    if (is_kw(&t[pos], ".KERNEL")) { s->kind = S_DIR; s->dir = D_KERNEL; pos++; goto end; }
    if (is_kw(&t[pos], ".USER"))   { s->kind = S_DIR; s->dir = D_USER;   pos++; goto end; }
    if (is_kw(&t[pos], "END"))     { s->kind = S_DIR; s->dir = D_END;    pos++; goto end; }
    if (is_kw(&t[pos], ".CODE"))   { s->kind = S_DIR; s->dir = D_CODE;   pos++; goto end; }
    if (is_kw(&t[pos], ".DATA"))   { s->kind = S_DIR; s->dir = D_DATA;   pos++; goto end; }
    if (t[pos].text[0] == '.') {
        sprintf(err, "unknown directive '%.100s'", t[pos].text);
        goto fail;
    }

    /* prefixes */
    for (;;) {
        if (is_kw(&t[pos], "LOCK")) { s->lock = 1; pos++; continue; }
        if (sreg_lookup(t[pos].text) >= 0 && t[pos + 1].kind == T_IDENT) {   /* a standalone segment prefix: fs lodsb */
            s->seg = sreg_lookup(t[pos].text); pos++; continue;
        }
        if (is_kw(&t[pos], "REP") || is_kw(&t[pos], "REPE") || is_kw(&t[pos], "REPZ")) { s->rep = 0xF3; pos++; continue; }
        if (is_kw(&t[pos], "REPNE") || is_kw(&t[pos], "REPNZ")) { s->rep = 0xF2; pos++; continue; }
        break;
    }
    if (t[pos].kind != T_IDENT) { strcpy(err, "instruction expected after prefix"); goto fail; }

    /* instruction */
    s->kind = S_INSN;
    sprintf(s->mnem, "%.15s", t[pos].text);
    s->def = isa_lookup(t[pos].text);
    if (s->def < 0) { sprintf(err, "unknown instruction '%.100s'", t[pos].text); goto fail; }
    pos++;
    while (t[pos].kind != T_EOL) {
        if (s->nops == 3) { strcpy(err, "too many operands"); goto fail; }
        if (!parse_operand(a, t, &pos, &s->op[s->nops], err)) goto fail;
        s->nops++;
        if (t[pos].kind == T_EOL) break;
        if (!is_p(&t[pos], ',')) { sprintf(err, "expected ',' before '%.100s'", t[pos].text); goto fail; }
        pos++;
        if (t[pos].kind == T_EOL) { strcpy(err, "operand expected after ','"); goto fail; }
    }

end:
    if (t[pos].kind != T_EOL) { sprintf(err, "unexpected '%.100s' at end of line", t[pos].text); goto fail; }
    return 1;

fail:
    asm_error(a, file, lineno, "%s", err);
    s->kind = S_EMPTY;
    return 0;
}
