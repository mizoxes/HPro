#ifndef HASM_ASM_H
#define HASM_ASM_H

/*
 * HASM: MASM-style assembler for the H86 CPU (flat 32-bit i486 subset).
 * Pipeline: lex -> parse (statements) -> layout passes with relaxation
 *           -> encode -> binary / listing / symbol map.
 */

#include <stdio.h>

typedef unsigned char      u8;
typedef unsigned int       u32;   /* 32-bit on every supported host */
typedef int                s32;

#define MAX_TOK      96
#define MAX_TEXT     256
#define MAX_LINE     1024
#define MAX_ERRORS   50

/* ------------------------------------------------------------------ */
/* Tokens                                                              */
/* ------------------------------------------------------------------ */

typedef enum { T_EOL = 0, T_IDENT, T_NUM, T_STR, T_PUNCT } tok_kind_t;

typedef struct token {
    tok_kind_t kind;
    char       text[MAX_TEXT];   /* identifier (original case) or string */
    u32        num;
    int        punct;            /* character for T_PUNCT */
} token_t;

int lex_line(const char *line, token_t *toks, int max, char *err);
int lex_ident_start(int c);         /* may c begin an identifier */
int lex_ident_char(int c);          /* ... or continue one       */

/* ------------------------------------------------------------------ */
/* Expressions                                                         */
/* ------------------------------------------------------------------ */

enum {
    E_NUM, E_SYM, E_PC, E_REG,          /* leaves (E_REG only inside [ ]) */
    E_LOCAL_B, E_LOCAL_F,               /* @B / @F                         */
    E_NEG, E_NOT, E_POS,
    E_ADD, E_SUB, E_MUL, E_DIV, E_MOD, E_SHL, E_SHR, E_AND, E_OR, E_XOR,
    E_EQ, E_NE, E_LT, E_LE, E_GT, E_GE  /* relations (signed): 0FFFFFFFFh if true, else 0 */
};

typedef struct expr {
    int          op;
    u32          val;        /* E_NUM value, E_REG register code     */
    int          sym;        /* E_SYM symbol index                   */
    struct expr *l, *r;
} expr_t;

/* ------------------------------------------------------------------ */
/* Operands and statements                                             */
/* ------------------------------------------------------------------ */

#define R_NONE (-1)

enum { OP_NONE = 0, OP_REG, OP_MEM, OP_IMM, OP_CR, OP_ST, OP_SREG, OP_FAR, OP_DR, OP_TR };   /* OP_ST: x87 ST(i), reg = i;
                                                     OP_SREG: ES CS SS DS FS GS = 0..5; OP_FAR: sel:offset */

typedef struct operand {
    int     kind;
    int     reg;        /* OP_REG / OP_CR / OP_DR / OP_TR: register number 0..7 */
    int     size;       /* 1/2/4 (6 FWORD, 8 QWORD, 10 TBYTE); 0 = unknown */
    int     base, index, scale;    /* OP_MEM                             */
    int     seg;        /* OP_MEM: the override's register (0..5), or -1 */
    expr_t *disp;       /* OP_MEM displacement (NULL = 0)                */
    expr_t *imm;        /* OP_IMM; OP_FAR: the offset                    */
    expr_t *sel;        /* OP_FAR: the selector                          */
    int     is_short;   /* SHORT label                                   */
} operand_t;

enum { S_EMPTY = 0, S_INSN, S_DIR };
enum { D_ORG = 1, D_ALIGN, D_EQU, D_DB, D_DW, D_DD, D_KERNEL, D_USER, D_END, D_PROC, D_ENDP, D_CODE, D_DATA };

typedef struct ditem {          /* DB/DW/DD item */
    int     kind;               /* 0 = expr, 1 = string, 2 = '?' */
    expr_t *e;
    char   *str;
    int     len;
    expr_t *dup;                /* repeat count (NULL = 1) */
} ditem_t;

/* relaxation flags: set once a field had to use its long form */
#define LONG_BRANCH 1u
#define LONG_DISP8  2u          /* at least disp8 (not mod=00)          */
#define LONG_DISP32 4u
#define LONG_IMM    8u          /* imm32 form instead of imm8 form      */

typedef struct stmt {
    int        file, line;
    char      *src;             /* source text for the listing          */
    int        label;           /* symbol defined here, or -1           */
    int        local_label;     /* @@: defined here                     */
    int        local_index;     /* number of @@ labels before this one  */
    int        kind;
    /* instruction */
    char       mnem[16];
    int        def;             /* index into the instruction table     */
    int        lock, rep;       /* prefixes: rep 0/0xF3/0xF2            */
    int        seg;             /* a standalone segment prefix (0..5), or -1 */
    int        nops;
    operand_t  op[3];
    /* directive */
    int        dir;
    expr_t    *arg;
    ditem_t   *items;
    int        nitems;
    /* layout */
    int        user;            /* inside a .USER region                */
    u32        addr;
    int        size;
    unsigned   relax;
} stmt_t;

/* ------------------------------------------------------------------ */
/* Symbols and assembler context                                       */
/* ------------------------------------------------------------------ */

typedef struct symbol {
    char name[64];
    u32  value;
    int  defined;               /* defined in the current pass          */
    int  is_equ;
    const struct expr *equ_value;   /* is_equ: the constant's expression (is it an address? expr_is_address) */
    int  file, line;
} symbol_t;

typedef struct asm_ctx {
    stmt_t   *st;
    int       nst, cap;
    symbol_t *sym;
    int       nsym, symcap;
    char    **files;
    int       nfiles;
    u32      *local_addr;       /* address of each @@ label (this pass) */
    int       nlocal;
    int       local_defined;    /* how many @@ have been placed so far  */
    int       pass, final;
    u32       pc;
    int       cur_stmt;
    int       errors;
    int       changed;          /* a size changed during this pass      */
    struct macro_state *macros; /* macro.c's: macros, variables, IF levels */
    int       include_depth;    /* INCLUDE files open inside one another */
    const char *include_dir[8]; /* -I directories: where an INCLUDE is looked for after the including file's own */
    int       ninclude_dirs;
} asm_ctx_t;

/* errors */
void asm_error(asm_ctx_t *a, int file, int line, const char *fmt, ...);

/* symbols */
int  sym_lookup(asm_ctx_t *a, const char *name, int create);

/* expressions */
expr_t *expr_parse(asm_ctx_t *a, token_t *t, int *pos, int in_brackets, char *err);
int     expr_eval(asm_ctx_t *a, const expr_t *e, u32 *val);   /* 1 = fully defined */
int     expr_has_reg(const expr_t *e);
int     expr_is_address(asm_ctx_t *a, const expr_t *e);     /* a label's address (or one plus a number), not a number */

/* registers */
int reg_lookup(const char *name, int *size);   /* returns number or -1 */
int cr_lookup(const char *name);
int dr_lookup(const char *name);     /* DRn: the debug registers */
int tr_lookup(const char *name);     /* TRn: the test registers  */
int sreg_lookup(const char *name);             /* ES CS SS DS FS GS = 0..5, or -1 */

/* source loading (asm.c) and the macro layer in front of the parser (macro.c) */
int  asm_load(asm_ctx_t *a, const char *path, int from_file, int from_line);
void asm_include(asm_ctx_t *a, const token_t *name, int file, int lineno);
void macro_line(asm_ctx_t *a, const char *line, int file, int lineno);
void macro_finish(asm_ctx_t *a);

/* parser */
int  parse_line(asm_ctx_t *a, const char *line, int file, int lineno);

/* encoder */
int  isa_lookup(const char *mnem);
int  encode(asm_ctx_t *a, stmt_t *s, u8 *out);    /* returns length */

/* utilities */
int   str_ieq(const char *x, const char *y);
char *str_dup(const char *s);
void *xalloc(size_t n);

#endif /* HASM_ASM_H */
