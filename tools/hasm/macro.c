#include "asm.h"
#include <ctype.h>
#include <stdlib.h>
#include <string.h>

/*
 * Macros: the text layer between the source reader and the parser, in MASM's forms.
 *
 *   name MACRO p1, p2      a macro: a statement whose mnemonic is `name` is replaced by the lines up
 *     ...                  to ENDM, each parameter by its argument's text. <a, b> is one argument with
 *   ENDM                   a comma in it; `&` beside a parameter joins it to its neighbour (j&cc).
 *   LOCAL a, b             (a macro's first lines) names that are new in every expansion
 *   REPT count ... ENDM    the lines, count times
 *   IF e / ELSEIF e / ELSE / ENDIF
 *                          the lines of the first branch whose value is not 0
 *   IFDEF name / IFNDEF name   the same, by whether the name is defined above (a variable, a macro, a
 *                          label or a constant)
 *   name = e               an assembly-time variable: it may be set again, and from that line on its
 *                          name stands for its value
 *
 * The values of REPT, IF and a variable must be known where they stand: numbers, variables, macro
 * arguments and the EQU constants above whose own values were known where they stood; not labels (their
 * values come with the layout). A `name = e` that is not known there is a constant, as EQU is, and cannot
 * be set twice.
 */

#define NAME_LENGTH   64
#define MAX_PARAMS    16
#define MAX_EXPANSION 32        /* macros and repeats inside one another */
#define MAX_IF_LEVELS 32

typedef struct text_lines { char **line; int count, cap; } text_lines_t;

typedef struct macro {
    char         name[NAME_LENGTH];
    char         param[MAX_PARAMS][NAME_LENGTH];
    int          nparams;
    char         local[MAX_PARAMS][NAME_LENGTH];
    int          nlocals;
    text_lines_t body;
} macro_t;

typedef struct variable { char name[NAME_LENGTH]; u32 value; } variable_t;

/* one IF ... ENDIF: is its current branch assembled, was one before it, is the IF itself in assembled text */
typedef struct if_level { int active, taken, outer_active, else_seen; int file, line; } if_level_t;

enum { COLLECT_NONE = 0, COLLECT_MACRO, COLLECT_REPT };

struct macro_state {
    macro_t     *macro;
    int          nmacros, macro_cap;
    variable_t  *var;
    int          nvars, var_cap;
    variable_t  *constant;              /* the EQU constants whose values were known at their lines */
    int          nconstants, constant_cap;
    int          collecting;            /* a MACRO's or REPT's lines are being kept, not assembled */
    int          collect_inner;         /* MACRO / REPT opened inside them, still open             */
    int          collect_macro;         /* COLLECT_MACRO: the macro                                */
    text_lines_t rept_body;             /* COLLECT_REPT: its lines and count                       */
    u32          rept_count;
    int          collect_file, collect_line;
    if_level_t   level[MAX_IF_LEVELS];
    int          nlevels;
    u32          unique;                /* LOCAL names made so far */
};

static void process_line(asm_ctx_t *a, const char *line, int file, int lineno, int depth);

/* ------------------------------------------------------------------ */
/* Text helpers                                                        */
/* ------------------------------------------------------------------ */

static struct macro_state *state_of(asm_ctx_t *a) {
    if (!a->macros) a->macros = (struct macro_state *)xalloc(sizeof(struct macro_state));
    return a->macros;
}

static void lines_add(text_lines_t *l, const char *text) {
    if (l->count == l->cap) {
        char **n;
        l->cap = l->cap ? l->cap * 2 : 16;
        n = (char **)xalloc(sizeof(char *) * (size_t)l->cap);
        if (l->count) memcpy(n, l->line, sizeof(char *) * (size_t)l->count);
        l->line = n;
    }
    l->line[l->count++] = str_dup(text);
}

static const char *skip_blanks(const char *p) {
    while (*p == ' ' || *p == '\t') p++;
    return p;
}

/* the identifier at p (after blanks) into word, "" if there is none; returns the text behind it */
static const char *read_word(const char *p, char *word) {
    int n = 0;
    p = skip_blanks(p);
    if (lex_ident_start((unsigned char)*p))
        while (lex_ident_char((unsigned char)*p)) {
            if (n < NAME_LENGTH - 1) word[n++] = *p;
            p++;
        }
    word[n] = 0;
    return p;
}

/* the end of the quoted string that starts at p (a doubled quote is a quote inside it) */
static const char *string_end(const char *p) {
    char quote = *p++;
    while (*p) {
        if (*p == quote) {
            if (p[1] != quote) return p + 1;
            p++;
        }
        p++;
    }
    return p;
}

/* Copies a line, replacing each identifier for which `replace` returns a text (outside strings and the
   comment); `&` beside a replaced identifier is dropped. Returns 0 if the result is too long. */
typedef const char *(*replace_fn)(void *context, const char *name);

static int substitute(const char *in, char *out, replace_fn replace, void *context) {
    size_t n = 0;
    while (*in && *in != ';') {
        const char *start = in, *text = 0;
        size_t len;
        if (*in == '\'' || *in == '"') in = string_end(in);
        else if (isdigit((unsigned char)*in)) { while (isalnum((unsigned char)*in)) in++; }
        else if (lex_ident_start((unsigned char)*in)) {
            char name[NAME_LENGTH];
            in = read_word(in, name);
            if ((size_t)(in - start) < NAME_LENGTH) text = replace(context, name);
        } else in++;
        if (text) {
            if (n && out[n - 1] == '&') n--;
            if (*in == '&') in++;
            len = strlen(text);
        } else {
            text = start;
            len = (size_t)(in - start);
        }
        if (n + len >= MAX_LINE - 1) return 0;
        memcpy(out + n, text, len);
        n += len;
    }
    if (n + strlen(in) >= MAX_LINE - 1) return 0;
    strcpy(out + n, in);
    return 1;
}

/* ------------------------------------------------------------------ */
/* Variables and values known at this line                             */
/* ------------------------------------------------------------------ */

/* a table of named values (the variables, the known constants): find one, set one */
static int find_value(const variable_t *table, int count, const char *name) {
    int i;
    for (i = 0; i < count; i++) if (str_ieq(table[i].name, name)) return i;
    return -1;
}

static void set_value(variable_t **table, int *count, int *cap, const char *name, u32 value) {
    int i = find_value(*table, *count, name);
    if (i < 0) {
        if (*count == *cap) {
            variable_t *n;
            *cap = *cap ? *cap * 2 : 16;
            n = (variable_t *)xalloc(sizeof(variable_t) * (size_t)*cap);
            if (*count) memcpy(n, *table, sizeof(variable_t) * (size_t)*count);
            *table = n;
        }
        i = (*count)++;
        strcpy((*table)[i].name, name);
    }
    (*table)[i].value = value;
}

static int find_variable(const struct macro_state *st, const char *name) {
    return find_value(st->var, st->nvars, name);
}

static void set_variable(struct macro_state *st, const char *name, u32 value) {
    set_value(&st->var, &st->nvars, &st->var_cap, name, value);
}

/* a variable's name stands for its value (written in decimal) */
typedef struct variable_text { const struct macro_state *st; char digits[16]; } variable_text_t;

static const char *replace_variable(void *context, const char *name) {
    variable_text_t *v = (variable_text_t *)context;
    int i = find_variable(v->st, name);
    if (i < 0) return 0;
    sprintf(v->digits, "%u", v->st->var[i].value);
    return v->digits;
}

static int with_variables(asm_ctx_t *a, const char *in, char *out, int file, int lineno) {
    variable_text_t v;
    v.st = state_of(a);
    if (substitute(in, out, replace_variable, &v)) return 1;
    asm_error(a, file, lineno, "line longer than %d characters with its variables' values", MAX_LINE - 2);
    return 0;
}

static int is_operator(const char *word) {
    static const char *const names[] = { "OR", "XOR", "AND", "NOT", "MOD", "SHL", "SHR",
                                         "EQ", "NE", "LT", "LE", "GT", "GE", 0 };
    int i;
    for (i = 0; names[i]; i++) if (str_ieq(word, names[i])) return 1;
    return 0;
}

/* a known constant's name stands for its value where a value is computed (not in the program's text) */
static const char *replace_constant(void *context, const char *name) {
    variable_text_t *v = (variable_text_t *)context;
    int i = find_value(v->st->constant, v->st->nconstants, name);
    if (i < 0) return 0;
    sprintf(v->digits, "%u", v->st->constant[i].value);
    return v->digits;
}

/* the value of an expression of numbers and known constants (its variables already replaced); 0 with err
   if it has none */
static int value_here(asm_ctx_t *a, const char *expression, u32 *value, char *err) {
    token_t t[MAX_TOK];
    char text[MAX_LINE];
    variable_text_t constants;
    expr_t *e;
    int i, pos = 0, n;
    constants.st = state_of(a);
    if (!substitute(expression, text, replace_constant, &constants)) { strcpy(err, "expression too long"); return 0; }
    n = lex_line(text, t, MAX_TOK, err);
    if (n < 0) return 0;
    for (i = 0; i < n; i++)
        if (t[i].kind == T_IDENT && !is_operator(t[i].text)) {
            sprintf(err, "'%.100s' has no value here (numbers, variables, macro arguments and constants above do)", t[i].text);
            return 0;
        }
    e = expr_parse(a, t, &pos, 0, err);
    if (!e) return 0;
    if (t[pos].kind != T_EOL) { sprintf(err, "unexpected '%.100s' in expression", t[pos].text); return 0; }
    if (!expr_eval(a, e, value)) { strcpy(err, "expression has no value"); return 0; }
    return 1;
}

/* ------------------------------------------------------------------ */
/* Macro definitions and expansion                                     */
/* ------------------------------------------------------------------ */

static int find_macro(const struct macro_state *st, const char *name) {
    int i;
    for (i = 0; i < st->nmacros; i++) if (str_ieq(st->macro[i].name, name)) return i;
    return -1;
}

/* a comma-separated list of names (a macro's parameters or LOCAL names), appended to names[] */
static void read_names(asm_ctx_t *a, const char *p, char names[][NAME_LENGTH], int *count, int file, int lineno) {
    for (;;) {
        char name[NAME_LENGTH];
        p = skip_blanks(read_word(p, name));
        if (!name[0]) {
            if (*p && *p != ';') asm_error(a, file, lineno, "a name is expected at '%.20s'", p);
            return;
        }
        if (*count == MAX_PARAMS) { asm_error(a, file, lineno, "more than %d names", MAX_PARAMS); return; }
        strcpy(names[(*count)++], name);
        if (*p != ',') {
            if (*p && *p != ';') asm_error(a, file, lineno, "',' is expected at '%.20s'", p);
            return;
        }
        p++;
    }
}

static void begin_macro(asm_ctx_t *a, const char *name, const char *params, int file, int lineno) {
    struct macro_state *st = state_of(a);
    macro_t *m;
    int size;
    if (find_macro(st, name) >= 0) asm_error(a, file, lineno, "macro '%s' already defined", name);
    else if (isa_lookup(name) >= 0 || reg_lookup(name, &size) >= 0)
        asm_error(a, file, lineno, "'%s' is reserved and cannot be a macro", name);
    if (st->nmacros == st->macro_cap) {
        macro_t *n;
        st->macro_cap = st->macro_cap ? st->macro_cap * 2 : 16;
        n = (macro_t *)xalloc(sizeof(macro_t) * (size_t)st->macro_cap);
        if (st->nmacros) memcpy(n, st->macro, sizeof(macro_t) * (size_t)st->nmacros);
        st->macro = n;
    }
    m = &st->macro[st->nmacros];
    memset(m, 0, sizeof(*m));
    strcpy(m->name, name);
    read_names(a, params, m->param, &m->nparams, file, lineno);
    st->collecting = COLLECT_MACRO;
    st->collect_macro = st->nmacros++;
    st->collect_inner = 0;
    st->collect_file = file;
    st->collect_line = lineno;
}

/* an expansion: the macro, its arguments' texts, its LOCAL names' texts */
typedef struct expansion {
    const macro_t *m;
    char           arg[MAX_PARAMS][MAX_LINE];
    char           local[MAX_PARAMS][16];
} expansion_t;

static const char *replace_parameter(void *context, const char *name) {
    expansion_t *x = (expansion_t *)context;
    int i;
    for (i = 0; i < x->m->nparams; i++) if (str_ieq(x->m->param[i], name)) return x->arg[i];
    for (i = 0; i < x->m->nlocals; i++) if (str_ieq(x->m->local[i], name)) return x->local[i];
    return 0;
}

/* the arguments of a macro's use: split at the commas outside brackets, <...> and strings */
static void read_arguments(asm_ctx_t *a, const char *p, expansion_t *x, int file, int lineno) {
    int count = 0;
    p = skip_blanks(p);
    while (*p && *p != ';') {
        const char *start = p, *end;
        int nested = 0, angled = *p == '<';
        size_t len;
        while (*p && *p != ';' && !(*p == ',' && !nested)) {
            if (*p == '\'' || *p == '"') { p = string_end(p); continue; }
            if (*p == '(' || *p == '[' || *p == '<') nested++;
            else if ((*p == ')' || *p == ']' || *p == '>') && nested) nested--;
            p++;
        }
        end = p;
        while (end > start && (end[-1] == ' ' || end[-1] == '\t')) end--;
        if (angled && end > start + 1 && end[-1] == '>') { start++; end--; }
        len = (size_t)(end - start);
        if (count == x->m->nparams) {
            asm_error(a, file, lineno, "macro '%s' takes %d argument(s)", x->m->name, x->m->nparams);
            return;
        }
        memcpy(x->arg[count], start, len);
        x->arg[count++][len] = 0;
        if (*p == ',') p = skip_blanks(p + 1);
    }
}

static void expand_lines(asm_ctx_t *a, const text_lines_t *body, expansion_t *x, int file, int lineno, int depth) {
    struct macro_state *st = state_of(a);
    int i, levels = st->nlevels;
    if (depth >= MAX_EXPANSION) { asm_error(a, file, lineno, "macros nested too deeply"); return; }
    for (i = 0; i < body->count; i++) {
        char line[MAX_LINE];
        if (!x) process_line(a, body->line[i], file, lineno, depth + 1);
        else if (substitute(body->line[i], line, replace_parameter, x)) process_line(a, line, file, lineno, depth + 1);
        else asm_error(a, file, lineno, "line longer than %d characters with its arguments", MAX_LINE - 2);
    }
    if (st->nlevels != levels) {
        asm_error(a, file, lineno, "IF without ENDIF (or ENDIF without IF) inside a macro or REPT");
        st->nlevels = levels;
    }
}

static void expand_macro(asm_ctx_t *a, int index, const char *arguments, int file, int lineno, int depth) {
    struct macro_state *st = state_of(a);
    expansion_t *x = (expansion_t *)xalloc(sizeof(expansion_t));
    text_lines_t body;
    int i;
    x->m = &st->macro[index];
    body = x->m->body;
    read_arguments(a, arguments, x, file, lineno);
    for (i = 0; i < x->m->nlocals; i++) sprintf(x->local[i], "??%04X", st->unique++);
    {   /* (the macro table may move while its lines define macros: keep a copy of this one) */
        macro_t copy = *x->m;
        x->m = &copy;
        expand_lines(a, &body, x, file, lineno, depth);
    }
    free(x);
}

/* ------------------------------------------------------------------ */
/* MACRO and REPT bodies                                               */
/* ------------------------------------------------------------------ */

static void collect_line(asm_ctx_t *a, const char *line, int file, int lineno, int depth) {
    struct macro_state *st = state_of(a);
    char first[NAME_LENGTH], second[NAME_LENGTH];
    const char *rest = read_word(line, first);
    read_word(rest, second);
    if (str_ieq(second, "MACRO") || str_ieq(first, "REPT")) st->collect_inner++;
    else if (str_ieq(first, "ENDM")) {
        if (st->collect_inner) st->collect_inner--;
        else {
            int kind = st->collecting;
            text_lines_t body = st->rept_body;
            u32 n, count = st->rept_count;
            st->collecting = COLLECT_NONE;
            memset(&st->rept_body, 0, sizeof(st->rept_body));
            if (kind == COLLECT_REPT)
                for (n = 0; n < count; n++) expand_lines(a, &body, 0, file, lineno, depth);
            return;
        }
    }
    if (st->collecting == COLLECT_MACRO) {
        macro_t *m = &st->macro[st->collect_macro];
        if (str_ieq(first, "LOCAL") && !st->collect_inner && !m->body.count)
            read_names(a, rest, m->local, &m->nlocals, file, lineno);
        else lines_add(&m->body, line);
    } else lines_add(&st->rept_body, line);
}

/* ------------------------------------------------------------------ */
/* IF                                                                  */
/* ------------------------------------------------------------------ */

static int condition(asm_ctx_t *a, const char *text, int file, int lineno) {
    char line[MAX_LINE], err[256];
    u32 value = 0;
    if (!with_variables(a, text, line, file, lineno)) return 0;
    if (!value_here(a, line, &value, err)) { asm_error(a, file, lineno, "IF: %s", err); return 0; }
    return value != 0;
}

/* IFDEF's test: is the name a variable, a macro, or a label or constant defined above this line */
static int is_defined(asm_ctx_t *a, const char *text, int file, int lineno) {
    const struct macro_state *st = state_of(a);
    char name[NAME_LENGTH];
    int symbol;
    read_word(text, name);
    if (!name[0]) { asm_error(a, file, lineno, "IFDEF and IFNDEF take a name"); return 0; }
    if (find_variable(st, name) >= 0 || find_macro(st, name) >= 0) return 1;
    symbol = sym_lookup(a, name, 0);
    return symbol >= 0 && a->sym[symbol].line != 0;
}

/* Handles a line of IF's family, or any line inside a branch that isn't assembled. Returns 0 for a line
   that is to be assembled. */
static int conditional_line(asm_ctx_t *a, const char *first, const char *rest, int file, int lineno) {
    struct macro_state *st = state_of(a);
    if_level_t *top = st->nlevels ? &st->level[st->nlevels - 1] : 0;
    int skipping = top && !top->active;
    if (str_ieq(first, "IF") || str_ieq(first, "IFDEF") || str_ieq(first, "IFNDEF")) {
        int holds = 0;
        if (st->nlevels == MAX_IF_LEVELS) { asm_error(a, file, lineno, "IF nested too deeply"); return 1; }
        if (skipping) holds = 0;
        else if (str_ieq(first, "IF")) holds = condition(a, rest, file, lineno);
        else holds = is_defined(a, rest, file, lineno) == str_ieq(first, "IFDEF");
        top = &st->level[st->nlevels++];
        memset(top, 0, sizeof(*top));
        top->outer_active = !skipping;
        top->file = file;
        top->line = lineno;
        top->active = top->taken = holds;
        return 1;
    }
    if (str_ieq(first, "ELSEIF") || str_ieq(first, "ELSE")) {
        if (!top || top->else_seen) { asm_error(a, file, lineno, "%s without IF", first); return 1; }
        top->else_seen = str_ieq(first, "ELSE");
        top->active = top->outer_active && !top->taken && (top->else_seen || condition(a, rest, file, lineno));
        top->taken = top->taken || top->active;
        return 1;
    }
    if (str_ieq(first, "ENDIF")) {
        if (!top) asm_error(a, file, lineno, "ENDIF without IF");
        else st->nlevels--;
        return 1;
    }
    return skipping;
}

/* ------------------------------------------------------------------ */
/* One line                                                            */
/* ------------------------------------------------------------------ */

/* `name = e`: sets a variable if e is known here; returns 0 for a constant that the parser takes */
static int variable_line(asm_ctx_t *a, const char *name, const char *expression, int file, int lineno) {
    struct macro_state *st = state_of(a);
    char line[MAX_LINE], err[256];
    u32 value;
    if (!with_variables(a, expression, line, file, lineno)) return 1;
    if (value_here(a, line, &value, err)) { set_variable(st, name, value); return 1; }
    if (find_variable(st, name) < 0) return 0;
    asm_error(a, file, lineno, "variable '%s': %s", name, err);
    return 1;
}

static void process_line(asm_ctx_t *a, const char *line, int file, int lineno, int depth) {
    struct macro_state *st = state_of(a);
    char first[NAME_LENGTH], second[NAME_LENGTH], text[MAX_LINE], err[256];
    const char *rest, *after;
    token_t t[4];
    int index;

    if (st->collecting) { collect_line(a, line, file, lineno, depth); return; }
    rest = read_word(line, first);
    if (conditional_line(a, first, rest, file, lineno)) return;

    after = skip_blanks(rest);
    if (first[0] && *after == '=' && variable_line(a, first, after + 1, file, lineno)) return;
    if (first[0] && *after == '=') { parse_line(a, line, file, lineno); return; }   /* (a constant) */
    if (!with_variables(a, line, text, file, lineno)) return;

    rest = read_word(text, first);
    after = read_word(rest, second);
    if (str_ieq(second, "MACRO")) { begin_macro(a, first, after, file, lineno); return; }
    if (str_ieq(second, "EQU")) {                       /* (a constant whose value is known here is kept for IF) */
        u32 value;
        if (value_here(a, after, &value, err)) set_value(&st->constant, &st->nconstants, &st->constant_cap, first, value);
    }
    if (str_ieq(first, "REPT")) {
        if (!value_here(a, rest, &st->rept_count, err)) { asm_error(a, file, lineno, "REPT: %s", err); st->rept_count = 0; }
        st->collecting = COLLECT_REPT;
        st->collect_inner = 0;
        st->collect_file = file;
        st->collect_line = lineno;
        return;
    }
    if (str_ieq(first, "ENDM")) { asm_error(a, file, lineno, "ENDM without MACRO or REPT"); return; }
    if (str_ieq(first, "LOCAL")) { asm_error(a, file, lineno, "LOCAL belongs at the start of a macro"); return; }
    if (lex_line(text, t, 4, err) >= 2 && t[0].kind == T_IDENT && str_ieq(t[0].text, "INCLUDE")) {
        asm_include(a, &t[1], file, lineno);
        return;
    }
    index = find_macro(st, first);
    if (index >= 0) { expand_macro(a, index, rest, file, lineno, depth); return; }
    if (*skip_blanks(rest) == ':') {                    /* label: MACRO_NAME ... */
        after = read_word(skip_blanks(rest) + 1, second);
        index = find_macro(st, second);
        if (index >= 0) {
            sprintf(err, "%s:", first);
            parse_line(a, err, file, lineno);
            expand_macro(a, index, after, file, lineno, depth);
            return;
        }
    }
    parse_line(a, text, file, lineno);
}

void macro_line(asm_ctx_t *a, const char *line, int file, int lineno) {
    process_line(a, line, file, lineno, 0);
}

/* the end of the source: what is still open */
void macro_finish(asm_ctx_t *a) {
    struct macro_state *st = state_of(a);
    if (st->collecting)
        asm_error(a, st->collect_file, st->collect_line, "%s without ENDM",
                  st->collecting == COLLECT_MACRO ? "MACRO" : "REPT");
    if (st->nlevels) asm_error(a, st->level[st->nlevels - 1].file, st->level[st->nlevels - 1].line, "IF without ENDIF");
}
