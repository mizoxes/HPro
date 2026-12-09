/* fpu.c: the x87 (spec §2). Each x87 instruction runs on the host's
 * own x87: the model's state (an FNSAVE image) is loaded with FRSTOR, the
 * instruction executes with its memory operand in a buffer, and FNSAVE
 * takes the state back. So every result, flag and condition code is the
 * host's, exactly. The model adds what the host can't know: the operand's
 * memory accesses, FIP, FCS, FOP, FDP and FDS, and #NM and #MF.
 *
 * The instruction runs from a small stub written into an executable page:
 *     frstor [rsi]; <the instruction, its memory operand at [rdi]>; fnsave [rsi]; ret
 * (in a 32-bit build, ESI and EDI are first loaded from the stack and saved)
 * A waiting instruction never runs with an unmasked exception pending (the
 * model raises #MF first), so the host never traps. */
#include "internal.h"
#include <string.h>
#include <sys/mman.h>

typedef void (*stub_t)(void *operand, void *image);
static uint8_t *stub_page;

void fpu_reset(fpu_t *f) {
    memset(f, 0, sizeof *f);
    f->control = 0x037F;
    f->tag = 0xFFFF;
}

/* the memory operand's size and direction for an ESC opcode's ModRM.reg
 * (mod != 3): 0 none, positive a read of that many bytes, negative a write;
 * 1 marks an undefined form */
static int operand_bytes(int esc, int reg) {
    static const int table[8][8] = {
        { 4,  4,  4,  4,  4,  4,  4,  4},              /* D8: m32 real arithmetic */
        { 4,  1, -4, -4, 28,  2, -28, -2},             /* D9: FLD FST FSTP m32, FLDENV, FLDCW, FNSTENV, FNSTCW */
        { 4,  4,  4,  4,  4,  4,  4,  4},              /* DA: m32 integer arithmetic */
        { 4,  1, -4, -4,  1, 10,  1, -10},             /* DB: FILD FIST FISTP m32, FLD FSTP m80 */
        { 8,  8,  8,  8,  8,  8,  8,  8},              /* DC: m64 real arithmetic */
        { 8,  1, -8, -8, 108, 1, -108, -2},            /* DD: FLD FST FSTP m64, FRSTOR, FNSAVE, FNSTSW */
        { 2,  2,  2,  2,  2,  2,  2,  2},              /* DE: m16 integer arithmetic */
        { 2,  1, -2, -2, 10,  8, -10, -8},             /* DF: FILD FIST FISTP m16, FBLD, FILD m64, FBSTP, FISTP m64 */
    };
    return table[esc][reg];
}

/* the register forms the i486 defines (mod = 3): the others are #UD */
static int register_form_defined(int esc, int modrm) {
    int reg = (modrm >> 3) & 7, rm = modrm & 7;
    switch (esc) {
    case 0: case 4: return 1;                           /* arithmetic with ST(i) */
    case 1:
        if (reg <= 1) return 1;                         /* FLD ST(i), FXCH */
        if (reg == 2) return rm == 0;                   /* FNOP */
        if (reg == 3) return 0;
        if (reg == 4) return rm == 0 || rm == 1 || rm == 4 || rm == 5;   /* FCHS FABS FTST FXAM */
        return reg != 5 || rm != 7;                     /* the constants; the transcendentals */
    case 2: return modrm == 0xE9;                       /* FUCOMPP */
    case 3: return reg == 4 && rm <= 4;                 /* FENI FDISI (no-ops), FNCLEX, FNINIT, FSETPM */
    case 5: return reg != 1 && reg != 6 && reg != 7;    /* FFREE, FST, FSTP, FUCOM, FUCOMP */
    case 6: return reg != 2 && reg != 3 ? 1 : modrm == 0xD9;   /* the popping forms, FCOMPP */
    default: return modrm == 0xE0;                      /* FNSTSW AX */
    }
}

/* control instructions: no #MF check, and FIP/FOP/FDP stay */
static int is_control(int esc, int modrm, int is_mem) {
    int reg = (modrm >> 3) & 7;
    if (is_mem) return (esc == 1 && reg >= 4) || (esc == 5 && (reg == 4 || reg == 6 || reg == 7));
    return (esc == 3 && reg == 4) || (esc == 7 && modrm == 0xE0);
}

static void run(void *operand, fpu_t *image, int esc, int modrm) {
    if (!stub_page) {
        stub_page = mmap(0, 4096, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        if (stub_page == MAP_FAILED) { stub_page = 0; return; }
    }
    uint8_t *p = stub_page;
#ifndef __x86_64__
    /* (32-bit: the arguments from the stack into EDI and ESI, both saved) */
    static const uint8_t prologue[] = { 0x56, 0x57, 0x8B, 0x7C, 0x24, 0x0C, 0x8B, 0x74, 0x24, 0x10 };
    memcpy(p, prologue, sizeof prologue);
    p += sizeof prologue;
#endif
    *p++ = 0xDD; *p++ = 0x26;                           /* frstor [rsi] */
    *p++ = (uint8_t)(0xD8 + esc);
    *p++ = (modrm >> 6) == 3 ? (uint8_t)modrm : (uint8_t)((modrm & 0x38) | 0x07);   /* (mem: [rdi]) */
    *p++ = 0xDD; *p++ = 0x36;                           /* fnsave [rsi] */
#ifndef __x86_64__
    *p++ = 0x5F; *p++ = 0x5E;                           /* pop edi; pop esi */
#endif
    *p++ = 0xC3;                                        /* ret */
    ((stub_t)(void *)stub_page)(operand, image);
}

/* #MF before a waiting instruction: an unmasked exception is pending (ES) */
void fpu_wait(ctx_t *c) {
    model_t *m = c->m;
    if ((m->cr0 & 0xA) == 0xA) fault(c, V_NM, -1);     /* TS and MP */
    if (m->fpu.status & 0x80) fault(c, V_MF, -1);
}

void fpu_exec(ctx_t *c, int opcode) {
    model_t *m = c->m;
    int esc = opcode - 0xD8;
    if (m->cr0 & 0xC) fault(c, V_NM, -1);               /* EM or TS */
    uint32_t b = fetch(c, 1);
    c->m->eip--;
    int modrm = (int)b, reg = (modrm >> 3) & 7, is_mem = (modrm >> 6) != 3;
    int bytes = 0;
    if (is_mem) {
        bytes = operand_bytes(esc, reg);
        if (bytes == 1) UD(c);
        decode_modrm(c);
    } else {
        fetch(c, 1);
        if (!register_form_defined(esc, modrm)) UD(c);
    }
    int control = is_control(esc, modrm, is_mem);
    if (!control && (m->fpu.status & 0x80)) fault(c, V_MF, -1);

    uint8_t operand[108];
    memset(operand, 0, sizeof operand);
    int n = bytes < 0 ? -bytes : bytes;
    /* the images with a 16-bit operand size: the protected mode 16-bit format (the i486 PRM, figure 15-7):
     * CW, SW, the tag word, the IP offset, the CS selector, the operand offset, the operand selector, a
     * word each (14 bytes), and for FSAVE/FRSTOR the registers' 80 bytes after them (94). The model keeps
     * the 32-bit image (the host's format) and converts at the memory. (The real mode formats come with
     * real mode.) The 16-bit format has no opcode field: FLDENV and FRSTOR clear FOP (our reading; the core
     * loads its word 4, the CS selector alone there). */
    int image16 = (n == 28 || n == 108) && c->i.opsize16;
    int memory_bytes = image16 ? (n == 28 ? 14 : 94) : n;
    uint8_t memory16[94];
    if (bytes > 0 && image16) {
        for (int k = 0; k < memory_bytes; k += 2)
            { uint32_t v = mem_read(c, c->i.mseg, c->i.moffset + (uint32_t)k, 2); memory16[k] = (uint8_t)v; memory16[k + 1] = (uint8_t)(v >> 8); }
        fpu_t expanded;
        memset(&expanded, 0, sizeof expanded);
        expanded.control = (uint16_t)(memory16[0] | memory16[1] << 8);
        expanded.status  = (uint16_t)(memory16[2] | memory16[3] << 8);
        expanded.tag     = (uint16_t)(memory16[4] | memory16[5] << 8);
        expanded.fip     = (uint32_t)(memory16[6] | memory16[7] << 8);
        expanded.fcs     = (uint16_t)(memory16[8] | memory16[9] << 8);
        expanded.fop     = 0;
        expanded.fdp     = (uint32_t)(memory16[10] | memory16[11] << 8);
        expanded.fds     = (uint16_t)(memory16[12] | memory16[13] << 8);
        if (n == 108) memcpy(expanded.st, memory16 + 14, 80);
        memcpy(operand, &expanded, (size_t)n);
    } else if (bytes > 0)
        for (int k = 0; k < n; k += 4)
            { uint32_t v = mem_read(c, c->i.mseg, c->i.moffset + (uint32_t)k, n - k >= 4 ? 4 : n - k); memcpy(operand + k, &v, (size_t)(n - k >= 4 ? 4 : n - k)); }
    /* (a store isn't checked ahead: it writes dword by dword, or word by word for a 16-bit image, and a store
     * that faults keeps the ones before it, HSoC D84; the x87 state is restored with the registers. A store's #PF
     * is a write's, W = 1) */

    fpu_t before = m->fpu, image = m->fpu;
    run(operand, &image, esc, modrm);
    /* the instruction and operand pointers: the host's values replaced by the model's */
    if (control) {
        image.fip = before.fip; image.fcs = before.fcs; image.fop = before.fop;
        image.fdp = before.fdp; image.fds = before.fds;
        if (is_mem && (bytes == 28 || bytes == 108)) {  /* FLDENV, FRSTOR: the pointers come from memory */
            fpu_t loaded;
            memcpy(&loaded, operand, sizeof loaded);
            image.fip = loaded.fip; image.fcs = loaded.fcs; image.fop = loaded.fop & 0x7FF;
            image.fdp = loaded.fdp; image.fds = loaded.fds;
        }
        if (is_mem && (bytes == -28 || bytes == -108)) {   /* FNSTENV, FNSAVE: the model's pointers stored */
            fpu_t stored;
            memcpy(&stored, operand, sizeof stored);
            stored.fip = before.fip; stored.fcs = before.fcs; stored.fop = before.fop;
            stored.fdp = before.fdp; stored.fds = before.fds;
            memcpy(operand, &stored, 28);
        }
        /* FNINIT, and FNSAVE once it has stored the state, clear the pointers with the rest. Intel's i486
         * Programmer's Reference Manual, chapter 26: FINIT/FNINIT's operation is "FEA <- 0; FDS <- 0;
         * FIP <- 0; FOP <- 0; FCS <- 0" ("The error pointers (both instruction and data) are cleared",
         * p. 26-97), and FSAVE/FNSAVE's is "DEST <- FPU state; initialize FPU; (* Equivalent to FNINIT *)"
         * (p. 26-123). (Section 15.1.5 also says the control instructions, FINIT and FSAVE among them,
         * "do not affect the data pointer"; the two instruction entries are the more specific text and
         * are followed here.) */
        if ((!is_mem && esc == 3 && modrm == 0xE3) || (is_mem && bytes == -108)) {
            image.fip = 0; image.fcs = 0; image.fop = 0; image.fdp = 0; image.fds = 0;
        }
    } else {
        image.fip = c->i.start;
        image.fcs = m->seg[CS].selector;
        image.fop = (uint16_t)(((opcode & 7) << 8) | modrm);
        if (is_mem) { image.fdp = c->i.moffset; image.fds = m->seg[c->i.mseg].selector; }
        else { image.fdp = before.fdp; image.fds = before.fds; }
    }
    image.unused0 = image.unused1 = image.unused2 = image.unused3 = 0;
    m->fpu = image;
    /* a data store (FST, FIST, FBSTP and their popping forms) is suppressed by its own unmasked exception
     * other than precision (the x87's rule: the destination is left as it was). The state stores (FNSTSW,
     * FNSTCW, FNSTENV, FNSAVE) don't wait and always store: a handler reads the pending exception with them */
    int suppressed = bytes < 0 && !control && ((image.status & ~image.control & 0x1F) != 0);
    if (bytes < 0 && !suppressed) c->keep_stores = 1;
    if (bytes < 0 && !suppressed && image16) {          /* the 16-bit format from the 32-bit image */
        fpu_t full;
        memcpy(&full, operand, sizeof full);
        uint16_t words[7] = {full.control, full.status, full.tag, (uint16_t)full.fip, full.fcs, (uint16_t)full.fdp, full.fds};
        for (int k = 0; k < 7; k++) mem_write(c, c->i.mseg, c->i.moffset + 2u * (uint32_t)k, 2, words[k]);
        if (n == 108)
            for (int k = 0; k < 80; k += 4) {
                uint32_t v;
                memcpy(&v, full.st[0] + k, 4);
                mem_write(c, c->i.mseg, c->i.moffset + 14u + (uint32_t)k, 4, v);
            }
    } else if (bytes < 0 && !suppressed)
        for (int k = 0; k < n; k += 4) {
            uint32_t v = 0;
            int w = n - k >= 4 ? 4 : n - k;
            memcpy(&v, operand + k, (size_t)w);
            mem_write(c, c->i.mseg, c->i.moffset + (uint32_t)k, w, v);
        }
    if (!is_mem && esc == 7 && modrm == 0xE0) reg_set(m, EAX, 2, m->fpu.status);   /* FNSTSW AX */
}
