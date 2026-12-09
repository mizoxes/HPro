#include "asm.h"
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

/* ------------------------------------------------------------------ */
/* Utilities                                                           */
/* ------------------------------------------------------------------ */

void *xalloc(size_t n) {
    void *p = calloc(n ? n : 1, 1);
    if (!p) { fprintf(stderr, "hasm: out of memory\n"); exit(2); }
    return p;
}

char *str_dup(const char *s) {
    char *d = (char *)xalloc(strlen(s) + 1);
    strcpy(d, s);
    return d;
}

int str_ieq(const char *x, const char *y) {
    while (*x && *y) {
        if (toupper((unsigned char)*x) != toupper((unsigned char)*y)) return 0;
        x++; y++;
    }
    return *x == *y;
}

void asm_error(asm_ctx_t *a, int file, int line, const char *fmt, ...) {
    va_list ap;
    a->errors++;
    if (a->errors > MAX_ERRORS) return;
    fprintf(stderr, "%s:%d: error: ", file >= 0 && file < a->nfiles ? a->files[file] : "?", line);
    va_start(ap, fmt);
    vfprintf(stderr, fmt, ap);
    va_end(ap);
    fprintf(stderr, "\n");
    if (a->errors == MAX_ERRORS) fprintf(stderr, "hasm: too many errors, stopping output\n");
}

/* ------------------------------------------------------------------ */
/* Symbols (case-insensitive, as MASM by default)                      */
/* ------------------------------------------------------------------ */

int sym_lookup(asm_ctx_t *a, const char *name, int create) {
    int i;
    for (i = 0; i < a->nsym; i++) if (str_ieq(a->sym[i].name, name)) return i;
    if (!create) return -1;
    if (a->nsym == a->symcap) {
        symbol_t *n;
        a->symcap = a->symcap ? a->symcap * 2 : 128;
        n = (symbol_t *)xalloc(sizeof(symbol_t) * (size_t)a->symcap);
        if (a->nsym) memcpy(n, a->sym, sizeof(symbol_t) * (size_t)a->nsym);
        a->sym = n;
    }
    memset(&a->sym[a->nsym], 0, sizeof(symbol_t));
    sprintf(a->sym[a->nsym].name, "%.63s", name);
    return a->nsym++;
}

/* ------------------------------------------------------------------ */
/* Source loading (INCLUDE)                                            */
/* ------------------------------------------------------------------ */

static int add_file(asm_ctx_t *a, const char *path) {
    char **n = (char **)xalloc(sizeof(char *) * (size_t)(a->nfiles + 1));
    if (a->nfiles) memcpy(n, a->files, sizeof(char *) * (size_t)a->nfiles);
    a->files = n;
    a->files[a->nfiles] = str_dup(path);
    return a->nfiles++;
}

int asm_load(asm_ctx_t *a, const char *path, int from_file, int from_line) {
    FILE *f;
    char line[MAX_LINE];
    int file, lineno = 0;

    if (a->include_depth > 16) { asm_error(a, from_file, from_line, "INCLUDE nested too deeply"); return 0; }
    f = fopen(path, "r");
    if (!f) {
        if (from_file < 0) fprintf(stderr, "hasm: cannot open '%s'\n", path);
        else asm_error(a, from_file, from_line, "cannot open include file '%s'", path);
        a->errors++;
        return 0;
    }
    file = add_file(a, path);
    while (fgets(line, sizeof(line), f)) {
        size_t len = strlen(line);
        lineno++;
        if (len && line[len - 1] != '\n' && !feof(f)) {
            asm_error(a, file, lineno, "line longer than %d characters", MAX_LINE - 2);
            continue;
        }
        while (len && (line[len - 1] == '\n' || line[len - 1] == '\r')) line[--len] = 0;

        macro_line(a, line, file, lineno);      /* (macros, IF, INCLUDE; then the parser) */
    }
    fclose(f);
    return 1;
}

/* INCLUDE "file" on a line of file `file` (a path relative to the including file) */
static int file_exists(const char *path) {
    FILE *f = fopen(path, "r");
    if (f) fclose(f);
    return f != 0;
}

void asm_include(asm_ctx_t *a, const token_t *name, int file, int lineno) {
    char inc[MAX_LINE];
    const char *path = a->files[file], *slash = strrchr(path, '/');
    const char *text = name->kind == T_STR || name->kind == T_IDENT ? name->text : "";
    int k;
    if (name->kind == T_STR && text[0] != '/' && slash)
        sprintf(inc, "%.*s/%.*s", (int)(slash - path), path, MAX_TEXT, text);
    else
        sprintf(inc, "%.*s", MAX_TEXT, text);
    /* (not beside the including file: the -I directories, in their order) */
    for (k = 0; !file_exists(inc) && text[0] != '/' && k < a->ninclude_dirs; k++)
        sprintf(inc, "%.500s/%.*s", a->include_dir[k], MAX_TEXT, text);
    a->include_depth++;
    asm_load(a, inc, file, lineno);
    a->include_depth--;
}

/* ------------------------------------------------------------------ */
/* Passes                                                              */
/* ------------------------------------------------------------------ */

typedef struct image {
    u8  *buf;
    u32  origin, size, cap;
    int  started;
} image_t;

static void img_put(asm_ctx_t *a, image_t *im, const stmt_t *s, u32 addr, u8 b) {
    if (!im->started) { im->origin = addr; im->started = 1; }
    if (addr < im->origin) {
        asm_error(a, s->file, s->line, "code at 0x%X is below the start of the image (0x%X)", addr, im->origin);
        return;
    }
    addr -= im->origin;
    if (addr >= 0x10000000u) { asm_error(a, s->file, s->line, "image larger than 256 MB"); return; }
    if (addr >= im->cap) {
        u32 nc = im->cap ? im->cap : 4096;
        u8 *nb;
        while (nc <= addr) nc *= 2;
        nb = (u8 *)xalloc(nc);
        if (im->size) memcpy(nb, im->buf, im->size);
        free(im->buf);
        im->buf = nb;
        im->cap = nc;
    }
    im->buf[addr] = b;
    if (addr + 1 > im->size) im->size = addr + 1;
}

/* listing line: address, up to 8 bytes, source */
static void list_stmt(FILE *lst, const stmt_t *s, const u8 *b, int n) {
    int i, k;
    if (!lst) return;
    if (n == 0) { fprintf(lst, "%-8s  %-24s  %s\n", "", "", s->src); return; }
    for (i = 0; i < n || i == 0; i += 8) {
        char hex[32] = "";
        for (k = i; k < n && k < i + 8; k++) sprintf(hex + 3 * (k - i), "%02X ", b[k]);
        if (i == 0) fprintf(lst, "%08X  %-24s  %s\n", s->addr, hex, s->src);
        else if (i < 32) fprintf(lst, "%08X  %-24s\n", s->addr + (u32)i, hex);
        else { fprintf(lst, "%-8s  ... (%d bytes)\n", "", n); break; }
    }
}

static int data_unit(int dir) { return dir == D_DB ? 1 : dir == D_DW ? 2 : 4; }

/* One pass over all statements. In the final pass bytes go to the image
 * and the listing. Returns nothing; sets a->changed. */

/* The sections (.CODE, the one a source starts in, and .DATA): each keeps its own address, so data written
   between routines is placed in the data's own range. .DATA's address is set by an ORG inside it. */
enum { SECTION_CODE = 0, SECTION_DATA, SECTIONS };
typedef struct section {
    u32 pc;             /* where its next statement goes (while another section is the current one) */
    u32 low, top;       /* the range it has filled in this pass */
    int used, placed;   /* it holds bytes; an ORG gave it an address */
} section_t;

/* a statement of `size` bytes was placed at `addr` in the section */
static void section_fill(asm_ctx_t *a, section_t *sec, int is_data, const stmt_t *s, u32 addr, int size) {
    if (!size) return;
    if (is_data && !sec->placed && a->final)
        asm_error(a, s->file, s->line, "the .DATA section has no address: ORG belongs before its first bytes");
    if (!sec->used || addr < sec->low) sec->low = addr;
    if (!sec->used || addr + (u32)size > sec->top) sec->top = addr + (u32)size;
    sec->used = 1;
}

static void run_pass(asm_ctx_t *a, image_t *im, FILE *lst) {
    int i, user = 0, ended = 0, current = SECTION_CODE;
    section_t section[SECTIONS];
    u8 buf[32];
    a->pc = 0;
    a->changed = 0;
    memset(section, 0, sizeof(section));

    for (i = 0; i < a->nst; i++) {
        stmt_t *s = &a->st[i];
        int size = 0, k;
        u32 v;
        a->cur_stmt = i;
        if (ended) break;

        if (s->addr != a->pc) a->changed = 1;
        s->addr = a->pc;
        s->user = user;
        if (s->local_label) a->local_addr[s->local_index] = a->pc;
        if (s->label >= 0 && !(s->kind == S_DIR && s->dir == D_EQU)) {
            symbol_t *y = &a->sym[s->label];
            if (y->value != a->pc || !y->defined) a->changed = 1;
            y->value = a->pc;
            y->defined = a->pass;
        }

        if (s->kind == S_INSN) {
            size = encode(a, s, buf);
            if (a->final) {
                for (k = 0; k < size; k++) img_put(a, im, s, s->addr + (u32)k, buf[k]);
                list_stmt(lst, s, buf, size);
            }
        } else if (s->kind == S_DIR) {
            switch (s->dir) {
            case D_ORG:
                if (!expr_eval(a, s->arg, &v)) {
                    if (a->final) asm_error(a, s->file, s->line, "ORG needs a defined value");
                } else {
                    if (a->final && section[current].used && v < section[current].top)
                        asm_error(a, s->file, s->line, "ORG 0x%X moves backwards over emitted code", v);
                    a->pc = v;
                    section[current].placed = 1;
                }
                if (a->final) list_stmt(lst, s, buf, 0);
                break;
            case D_ALIGN:
                if (!expr_eval(a, s->arg, &v) || v == 0 || (v & (v - 1))) {
                    if (a->final) asm_error(a, s->file, s->line, "ALIGN needs a defined power of two");
                } else {
                    size = (int)((v - (a->pc % v)) % v);
                    if (a->final) {
                        for (k = 0; k < size; k++)       /* (code is filled with NOPs, data with zeros) */
                            img_put(a, im, s, s->addr + (u32)k, current == SECTION_DATA ? 0x00 : 0x90);
                        list_stmt(lst, s, buf, 0);
                    }
                }
                break;
            case D_EQU: {
                symbol_t *y = &a->sym[s->label];
                int d = expr_eval(a, s->arg, &v);
                if (d) {
                    if (y->value != v || !y->defined) a->changed = 1;
                    y->value = v;
                    y->defined = a->pass;
                } else if (a->final) {
                    asm_error(a, s->file, s->line, "EQU value is undefined");
                }
                if (a->final && lst) fprintf(lst, "%-8s  = %08X                %s\n", "", v, s->src);
                break;
            }
            case D_DB: case D_DW: case D_DD: {
                int unit = data_unit(s->dir), j;
                u32 off = 0;
                u8 lb[32];
                int ln = 0;
                for (j = 0; j < s->nitems; j++) {
                    ditem_t *it = &s->items[j];
                    u32 rep = 1, r;
                    if (it->dup) {
                        if (!expr_eval(a, it->dup, &rep)) {
                            if (a->final) asm_error(a, s->file, s->line, "DUP count is undefined");
                            rep = 0;
                        }
                    }
                    for (r = 0; r < rep; r++) {
                        if (it->kind == 1) {
                            for (k = 0; k < it->len; k++) {
                                if (a->final) { img_put(a, im, s, s->addr + off, (u8)it->str[k]); if (ln < 32) lb[ln++] = (u8)it->str[k]; }
                                off++;
                            }
                        } else {
                            u32 val = 0;
                            if (it->kind == 0 && !expr_eval(a, it->e, &val) && a->final)
                                asm_error(a, s->file, s->line, "undefined symbol in data");
                            if (a->final && unit < 4) {
                                s32 x = (s32)val;
                                if ((unit == 1 && (x < -128 || x > 255)) || (unit == 2 && (x < -32768 || x > 65535)))
                                    asm_error(a, s->file, s->line, "value 0x%X does not fit in %s", val, unit == 1 ? "a byte" : "a word");
                            }
                            for (k = 0; k < unit; k++) {
                                u8 byte = (u8)(val >> (8 * k));
                                if (a->final) { img_put(a, im, s, s->addr + off, byte); if (ln < 32) lb[ln++] = byte; }
                                off++;
                            }
                        }
                    }
                }
                size = (int)off;
                if (a->final) list_stmt(lst, s, lb, ln < size ? ln : size);
                break;
            }
            case D_KERNEL: user = 0; if (a->final) list_stmt(lst, s, buf, 0); break;
            case D_USER:   user = 1; if (a->final) list_stmt(lst, s, buf, 0); break;
            case D_END:    ended = 1; if (a->final) list_stmt(lst, s, buf, 0); break;
            case D_CODE: case D_DATA:
                section[current].pc = a->pc;
                current = s->dir == D_DATA ? SECTION_DATA : SECTION_CODE;
                a->pc = section[current].pc;
                if (a->final) list_stmt(lst, s, buf, 0);
                break;
            default:       if (a->final) list_stmt(lst, s, buf, 0); break;
            }
        } else if (a->final) {
            list_stmt(lst, s, buf, 0);
        }

        if (size != s->size) a->changed = 1;
        s->size = size;
        section_fill(a, &section[current], current == SECTION_DATA, s, a->pc, size);
        a->pc += (u32)size;
    }
    if (a->final && section[SECTION_CODE].used && section[SECTION_DATA].used &&
        section[SECTION_CODE].low < section[SECTION_DATA].top && section[SECTION_DATA].low < section[SECTION_CODE].top)
        asm_error(a, 0, 0, "the code (0x%X to 0x%X) and the .DATA section (0x%X to 0x%X) overlap",
                  section[SECTION_CODE].low, section[SECTION_CODE].top, section[SECTION_DATA].low, section[SECTION_DATA].top);
}

int asm_assemble(asm_ctx_t *a, u8 **out, u32 *out_size, u32 *origin, FILE *lst) {
    image_t im;
    memset(&im, 0, sizeof(im));
    a->local_addr = (u32 *)xalloc(sizeof(u32) * (size_t)(a->nlocal + 1));

    /* layout passes: repeat until no address/size/symbol changes */
    for (a->pass = 1; a->pass <= 64; a->pass++) {
        a->final = 0;
        run_pass(a, &im, 0);
        if (!a->changed && a->pass > 1) break;
    }
    if (a->pass > 64) { fprintf(stderr, "hasm: layout did not converge\n"); return 0; }

    /* final pass: emit */
    a->pass++;
    a->final = 1;
    run_pass(a, &im, lst);

    *out = im.buf;
    *out_size = im.size;
    *origin = im.origin;
    return a->errors == 0;
}

void asm_write_map(asm_ctx_t *a, FILE *f) {
    int i, j, *order = (int *)xalloc(sizeof(int) * (size_t)(a->nsym + 1));
    for (i = 0; i < a->nsym; i++) order[i] = i;
    for (i = 1; i < a->nsym; i++)                         /* insertion sort by value */
        for (j = i; j > 0 && a->sym[order[j]].value < a->sym[order[j - 1]].value; j--) {
            int t = order[j]; order[j] = order[j - 1]; order[j - 1] = t;
        }
    for (i = 0; i < a->nsym; i++) {
        const symbol_t *y = &a->sym[order[i]];
        if (!y->line) continue;
        fprintf(f, "%08X  %-5s %s\n", y->value, y->is_equ ? "equ" : "label", y->name);
    }
    free(order);
}
