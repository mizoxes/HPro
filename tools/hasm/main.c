/*
 * HASM: the H86 assembler.
 *   hasm input.asm [-o out.bin] [-l out.lst] [-m out.map] [-I dir]...
 */
#include "asm.h"
#include <stdlib.h>
#include <string.h>

int asm_assemble(asm_ctx_t *a, u8 **out, u32 *out_size, u32 *origin, FILE *lst);
void asm_write_map(asm_ctx_t *a, FILE *f);

static void usage(void) {
    fprintf(stderr,
        "HASM - assembler for the H86 CPU\n"
        "usage: hasm input.asm [-o out.bin] [-l out.lst] [-m out.map] [-I dir]...\n"
        "  -o  flat binary (default: input name with .bin)\n"
        "  -l  listing: address, bytes, source\n"
        "  -m  symbol map\n"
        "  -I  a directory INCLUDE looks in, after the including file's own (up to 8)\n");
}

int main(int argc, char **argv) {
    asm_ctx_t a;
    const char *in = 0, *outp = 0, *lstp = 0, *mapp = 0;
    char defout[MAX_LINE];
    FILE *lst = 0, *f;
    u8 *img = 0;
    u32 size = 0, origin = 0;
    int i, ok;

    memset(&a, 0, sizeof(a));
    for (i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-o") && i + 1 < argc) outp = argv[++i];
        else if (!strcmp(argv[i], "-I") && i + 1 < argc && a.ninclude_dirs < 8) a.include_dir[a.ninclude_dirs++] = argv[++i];
        else if (!strcmp(argv[i], "-l") && i + 1 < argc) lstp = argv[++i];
        else if (!strcmp(argv[i], "-m") && i + 1 < argc) mapp = argv[++i];
        else if (argv[i][0] == '-') { usage(); return 2; }
        else if (!in) in = argv[i];
        else { usage(); return 2; }
    }
    if (!in) { usage(); return 2; }
    if (!outp) {
        const char *dot = strrchr(in, '.'), *slash = strrchr(in, '/');
        int base = (dot && (!slash || dot > slash)) ? (int)(dot - in) : (int)strlen(in);
        sprintf(defout, "%.*s.bin", base < MAX_LINE - 5 ? base : MAX_LINE - 5, in);
        outp = defout;
    }

    if (asm_load(&a, in, -1, 0)) macro_finish(&a);
    if (a.errors) { fprintf(stderr, "hasm: %d error(s)\n", a.errors); return 1; }

    if (lstp && !(lst = fopen(lstp, "w"))) { fprintf(stderr, "hasm: cannot write '%s'\n", lstp); return 2; }
    ok = asm_assemble(&a, &img, &size, &origin, lst);
    if (lst) fclose(lst);
    if (!ok) { fprintf(stderr, "hasm: %d error(s)\n", a.errors); return 1; }

    if (!(f = fopen(outp, "wb"))) { fprintf(stderr, "hasm: cannot write '%s'\n", outp); return 2; }
    if (size) fwrite(img, 1, size, f);
    fclose(f);
    if (mapp) {
        if (!(f = fopen(mapp, "w"))) { fprintf(stderr, "hasm: cannot write '%s'\n", mapp); return 2; }
        asm_write_map(&a, f);
        fclose(f);
    }
    free(img);
    return 0;
}
