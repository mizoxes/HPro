#include "asm.h"
#include <ctype.h>
#include <string.h>

/*
 * Lexer: one source line -> tokens.
 *   identifiers  letters, digits, _ @ $ ? .  (not starting with a digit)
 *   numbers      MASM style: 123, 123d, 0FFh, 1010b, 17o / 17q;
 *                also 0x7F for convenience
 *   strings      '...' or "..." (doubled quote = literal quote)
 *   comments     ; to end of line
 */

int lex_ident_start(int c) { return isalpha(c) || c == '_' || c == '@' || c == '$' || c == '?' || c == '.'; }
int lex_ident_char(int c) { return isalnum(c) || c == '_' || c == '@' || c == '$' || c == '?' || c == '.'; }

static int digit_val(int c) {
    if (c >= '0' && c <= '9') return c - '0';
    c = tolower(c);
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    return 99;
}

static int parse_number(const char *s, int n, u32 *out, char *err) {
    int base = 10, i, end = n;
    u32 v = 0;
    if (n > 2 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) {
        base = 16; i = 2;
    } else {
        int last = tolower((unsigned char)s[n - 1]);
        i = 0;
        if (last == 'h') { base = 16; end = n - 1; }
        else if (last == 'b') { base = 2; end = n - 1; }
        else if (last == 'o' || last == 'q') { base = 8; end = n - 1; }
        else if (last == 'd') { base = 10; end = n - 1; }
    }
    if (i >= end) { strcpy(err, "malformed number"); return 0; }
    for (; i < end; i++) {
        int d = digit_val((unsigned char)s[i]);
        if (d >= base) { sprintf(err, "invalid digit in number '%.*s'", n, s); return 0; }
        v = v * (u32)base + (u32)d;
    }
    *out = v;
    return 1;
}

int lex_line(const char *line, token_t *toks, int max, char *err) {
    int n = 0;
    const char *p = line;
    err[0] = 0;
    for (;;) {
        token_t *t;
        while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
        if (*p == 0 || *p == ';') break;
        if (n >= max - 1) { strcpy(err, "line too long"); return -1; }
        t = &toks[n];
        memset(t, 0, sizeof(*t));
        if (isdigit((unsigned char)*p)) {
            const char *s = p;
            while (isalnum((unsigned char)*p)) p++;
            t->kind = T_NUM;
            if (!parse_number(s, (int)(p - s), &t->num, err)) return -1;
            sprintf(t->text, "%.*s", (int)(p - s) < MAX_TEXT - 1 ? (int)(p - s) : MAX_TEXT - 1, s);
        } else if (lex_ident_start((unsigned char)*p)) {
            const char *s = p;
            while (lex_ident_char((unsigned char)*p)) p++;
            if (p - s >= MAX_TEXT) { strcpy(err, "identifier too long"); return -1; }
            t->kind = T_IDENT;
            memcpy(t->text, s, (size_t)(p - s));
            t->text[p - s] = 0;
        } else if (*p == '\'' || *p == '"') {
            int q = *p++, k = 0;
            t->kind = T_STR;
            for (;;) {
                if (*p == 0 || *p == '\n' || *p == '\r') { strcpy(err, "unterminated string"); return -1; }
                if (*p == q) {
                    if (p[1] == q) { p += 2; if (k < MAX_TEXT - 1) t->text[k++] = (char)q; continue; }
                    p++;
                    break;
                }
                if (k >= MAX_TEXT - 1) { strcpy(err, "string too long"); return -1; }
                t->text[k++] = *p++;
            }
            t->text[k] = 0;
            t->num = (u32)k;            /* length */
        } else {
            t->kind = T_PUNCT;
            t->punct = *p++;
            t->text[0] = (char)t->punct;
        }
        n++;
    }
    memset(&toks[n], 0, sizeof(token_t));
    toks[n].kind = T_EOL;
    return n;
}
