#include "asm.h"
#include <string.h>

/*
 * HASM instruction table + encoder: the H86 instruction set (spec 4.2).
 * Only instructions H86 implements exist here; anything else is unknown.
 *
 * Encoding choices follow GNU as wherever x86 offers alternatives
 * (reg,reg uses the "r/m, reg" opcode; shortest immediate form; AL/eAX
 * short forms; MOV moffs for absolute accumulator loads/stores), so the
 * output can be compared byte for byte against GNU as.
 *
 * Variable-size fields (branch displacement, address displacement,
 * imm8-vs-imm32 forms) start short and only grow (stmt->relax), so the
 * layout passes always converge.
 */

enum {
    G_ALU = 1, G_TEST, G_MOV, G_INCDEC, G_GRP3, G_IMUL, G_SHIFT, G_SHXD, G_BT, G_BSX,
    G_MOVX, G_SETCC, G_JCC, G_JMP, G_CALL, G_RET, G_LOOP, G_PUSH, G_POP, G_FIX,
    G_STR, G_INT, G_ENTER, G_XCHG, G_CMPXADD, G_GRP7, G_BSWAP, G_IN, G_OUT, G_LEA, G_FPU,
    G_LSEG, G_RETF, G_GRP6, G_LARLSL, G_ARPL
};

/* x87 (G_FPU): op = form, ext = ModRM reg field (or the fixed second byte) */
enum { X_ARITH = 1, X_ARITHP, X_IARITH, X_LD, X_ST, X_STP, X_ILD, X_IST, X_ISTP, X_XCH, X_UCOM, X_FREE,
       X_MEM9, X_MEMD, X_STSW, X_COMPP, X_UCOMPP, X_BCD };
#define X_FIX 0x80u        /* op = 0x80 | escape (0-7), ext = second byte */

#define F_PRIV 1u      /* kernel-only (CPL 0) */
#define F_16   2u      /* G_FIX/G_STR, the x87's state images: 16-bit form (66h prefix) */
#define F_0F   4u      /* G_FIX: two-byte opcode 0F xx */
#define F_WT   8u      /* G_FPU: wait form, FWAIT (9B) first */

typedef struct idef { const char *name; u8 group, op, ext, flags; } idef_t;

static const idef_t isa[] = {
    /* arithmetic / logic */
    { "ADD", G_ALU, 0, 0, 0 }, { "OR", G_ALU, 0, 1, 0 }, { "ADC", G_ALU, 0, 2, 0 }, { "SBB", G_ALU, 0, 3, 0 },
    { "AND", G_ALU, 0, 4, 0 }, { "SUB", G_ALU, 0, 5, 0 }, { "XOR", G_ALU, 0, 6, 0 }, { "CMP", G_ALU, 0, 7, 0 },
    { "TEST", G_TEST, 0, 0, 0 }, { "MOV", G_MOV, 0, 0, 0 }, { "LEA", G_LEA, 0, 0, 0 },
    { "INC", G_INCDEC, 0, 0, 0 }, { "DEC", G_INCDEC, 0, 1, 0 },
    { "NOT", G_GRP3, 0, 2, 0 }, { "NEG", G_GRP3, 0, 3, 0 }, { "MUL", G_GRP3, 0, 4, 0 },
    { "DIV", G_GRP3, 0, 6, 0 }, { "IDIV", G_GRP3, 0, 7, 0 }, { "IMUL", G_IMUL, 0, 5, 0 },
    { "ROL", G_SHIFT, 0, 0, 0 }, { "ROR", G_SHIFT, 0, 1, 0 }, { "RCL", G_SHIFT, 0, 2, 0 }, { "RCR", G_SHIFT, 0, 3, 0 },
    { "SHL", G_SHIFT, 0, 4, 0 }, { "SAL", G_SHIFT, 0, 4, 0 }, { "SHR", G_SHIFT, 0, 5, 0 }, { "SAR", G_SHIFT, 0, 7, 0 },
    { "SHLD", G_SHXD, 0xA4, 0, 0 }, { "SHRD", G_SHXD, 0xAC, 0, 0 },
    { "BT", G_BT, 0xA3, 4, 0 }, { "BTS", G_BT, 0xAB, 5, 0 }, { "BTR", G_BT, 0xB3, 6, 0 }, { "BTC", G_BT, 0xBB, 7, 0 },
    { "BSF", G_BSX, 0xBC, 0, 0 }, { "BSR", G_BSX, 0xBD, 0, 0 },
    { "MOVZX", G_MOVX, 0xB6, 0, 0 }, { "MOVSX", G_MOVX, 0xBE, 0, 0 },
    { "BSWAP", G_BSWAP, 0, 0, 0 }, { "XCHG", G_XCHG, 0, 0, 0 },
    { "CMPXCHG", G_CMPXADD, 0xB0, 0, 0 }, { "XADD", G_CMPXADD, 0xC0, 0, 0 },
    /* conditions: SETcc / Jcc (op = condition code) */
    { "SETO", G_SETCC, 0, 0, 0 }, { "SETNO", G_SETCC, 1, 0, 0 }, { "SETB", G_SETCC, 2, 0, 0 }, { "SETNAE", G_SETCC, 2, 0, 0 },
    { "SETC", G_SETCC, 2, 0, 0 }, { "SETNB", G_SETCC, 3, 0, 0 }, { "SETAE", G_SETCC, 3, 0, 0 }, { "SETNC", G_SETCC, 3, 0, 0 },
    { "SETE", G_SETCC, 4, 0, 0 }, { "SETZ", G_SETCC, 4, 0, 0 }, { "SETNE", G_SETCC, 5, 0, 0 }, { "SETNZ", G_SETCC, 5, 0, 0 },
    { "SETBE", G_SETCC, 6, 0, 0 }, { "SETNA", G_SETCC, 6, 0, 0 }, { "SETA", G_SETCC, 7, 0, 0 }, { "SETNBE", G_SETCC, 7, 0, 0 },
    { "SETS", G_SETCC, 8, 0, 0 }, { "SETNS", G_SETCC, 9, 0, 0 }, { "SETP", G_SETCC, 10, 0, 0 }, { "SETPE", G_SETCC, 10, 0, 0 },
    { "SETNP", G_SETCC, 11, 0, 0 }, { "SETPO", G_SETCC, 11, 0, 0 }, { "SETL", G_SETCC, 12, 0, 0 }, { "SETNGE", G_SETCC, 12, 0, 0 },
    { "SETGE", G_SETCC, 13, 0, 0 }, { "SETNL", G_SETCC, 13, 0, 0 }, { "SETLE", G_SETCC, 14, 0, 0 }, { "SETNG", G_SETCC, 14, 0, 0 },
    { "SETG", G_SETCC, 15, 0, 0 }, { "SETNLE", G_SETCC, 15, 0, 0 },
    { "JO", G_JCC, 0, 0, 0 }, { "JNO", G_JCC, 1, 0, 0 }, { "JB", G_JCC, 2, 0, 0 }, { "JNAE", G_JCC, 2, 0, 0 },
    { "JC", G_JCC, 2, 0, 0 }, { "JNB", G_JCC, 3, 0, 0 }, { "JAE", G_JCC, 3, 0, 0 }, { "JNC", G_JCC, 3, 0, 0 },
    { "JE", G_JCC, 4, 0, 0 }, { "JZ", G_JCC, 4, 0, 0 }, { "JNE", G_JCC, 5, 0, 0 }, { "JNZ", G_JCC, 5, 0, 0 },
    { "JBE", G_JCC, 6, 0, 0 }, { "JNA", G_JCC, 6, 0, 0 }, { "JA", G_JCC, 7, 0, 0 }, { "JNBE", G_JCC, 7, 0, 0 },
    { "JS", G_JCC, 8, 0, 0 }, { "JNS", G_JCC, 9, 0, 0 }, { "JP", G_JCC, 10, 0, 0 }, { "JPE", G_JCC, 10, 0, 0 },
    { "JNP", G_JCC, 11, 0, 0 }, { "JPO", G_JCC, 11, 0, 0 }, { "JL", G_JCC, 12, 0, 0 }, { "JNGE", G_JCC, 12, 0, 0 },
    { "JGE", G_JCC, 13, 0, 0 }, { "JNL", G_JCC, 13, 0, 0 }, { "JLE", G_JCC, 14, 0, 0 }, { "JNG", G_JCC, 14, 0, 0 },
    { "JG", G_JCC, 15, 0, 0 }, { "JNLE", G_JCC, 15, 0, 0 },
    /* control transfer */
    { "JMP", G_JMP, 0, 0, 0 }, { "CALL", G_CALL, 0, 0, 0 }, { "RET", G_RET, 0, 0, 0 }, { "RETN", G_RET, 0, 0, 0 },
    { "LOOP", G_LOOP, 0xE2, 0, 0 }, { "LOOPE", G_LOOP, 0xE1, 0, 0 }, { "LOOPZ", G_LOOP, 0xE1, 0, 0 },
    { "LOOPNE", G_LOOP, 0xE0, 0, 0 }, { "LOOPNZ", G_LOOP, 0xE0, 0, 0 }, { "JECXZ", G_LOOP, 0xE3, 0, 0 },
    { "INT", G_INT, 0, 0, 0 }, { "INT3", G_FIX, 0xCC, 0, 0 }, { "INTO", G_FIX, 0xCE, 0, 0 },
    { "IRET", G_FIX, 0xCF, 0, F_PRIV }, { "IRETD", G_FIX, 0xCF, 0, F_PRIV }, { "IRETW", G_FIX, 0xCF, 0, F_PRIV | F_16 },
    { "UD2", G_FIX, 0x0B, 0, F_0F },
    /* stack */
    { "PUSH", G_PUSH, 0, 0, 0 }, { "POP", G_POP, 0, 0, 0 },
    { "PUSHAD", G_FIX, 0x60, 0, 0 }, { "POPAD", G_FIX, 0x61, 0, 0 },
    { "PUSHFD", G_FIX, 0x9C, 0, 0 }, { "POPFD", G_FIX, 0x9D, 0, 0 },
    { "PUSHFW", G_FIX, 0x9C, 0, F_16 }, { "POPFW", G_FIX, 0x9D, 0, F_16 },
    { "PUSHAW", G_FIX, 0x60, 0, F_16 }, { "POPAW", G_FIX, 0x61, 0, F_16 },
    { "ENTER", G_ENTER, 0, 0, 0 }, { "LEAVE", G_FIX, 0xC9, 0, 0 },
    /* misc */
    { "NOP", G_FIX, 0x90, 0, 0 }, { "HLT", G_FIX, 0xF4, 0, F_PRIV },
    { "CLC", G_FIX, 0xF8, 0, 0 }, { "STC", G_FIX, 0xF9, 0, 0 }, { "CMC", G_FIX, 0xF5, 0, 0 },
    { "CLD", G_FIX, 0xFC, 0, 0 }, { "STD", G_FIX, 0xFD, 0, 0 },
    { "CLI", G_FIX, 0xFA, 0, F_PRIV }, { "STI", G_FIX, 0xFB, 0, F_PRIV },
    { "CBW", G_FIX, 0x98, 0, F_16 }, { "CWDE", G_FIX, 0x98, 0, 0 }, { "CWD", G_FIX, 0x99, 0, F_16 }, { "CDQ", G_FIX, 0x99, 0, 0 },
    { "LAHF", G_FIX, 0x9F, 0, 0 }, { "SAHF", G_FIX, 0x9E, 0, 0 }, { "XLAT", G_FIX, 0xD7, 0, 0 }, { "XLATB", G_FIX, 0xD7, 0, 0 },
    { "CPUID", G_FIX, 0xA2, 0, F_0F }, { "RDTSC", G_FIX, 0x31, 0, F_0F },
    { "INVD", G_FIX, 0x08, 0, F_0F | F_PRIV }, { "WBINVD", G_FIX, 0x09, 0, F_0F | F_PRIV },
    { "LIDT", G_GRP7, 0, 3, F_PRIV }, { "INVLPG", G_GRP7, 0, 7, F_PRIV },
    /* segmentation (spec 3.3-3.6) */
    { "LGDT", G_GRP7, 0, 2, F_PRIV }, { "SGDT", G_GRP7, 0, 0, 0 }, { "SIDT", G_GRP7, 0, 1, 0 },
    { "LTR", G_GRP6, 0, 3, F_PRIV }, { "STR", G_GRP6, 0, 1, 0 }, { "VERR", G_GRP6, 0, 4, 0 }, { "VERW", G_GRP6, 0, 5, 0 },
    { "LAR", G_LARLSL, 0x02, 0, 0 }, { "LSL", G_LARLSL, 0x03, 0, 0 }, { "ARPL", G_ARPL, 0, 0, 0 },
    { "LDS", G_LSEG, 0xC5, 0, 0 }, { "LES", G_LSEG, 0xC4, 0, 0 },
    { "LSS", G_LSEG, 0xB2, 0, F_0F }, { "LFS", G_LSEG, 0xB4, 0, F_0F }, { "LGS", G_LSEG, 0xB5, 0, F_0F },
    { "RETF", G_RETF, 0, 0, 0 }, { "CLTS", G_FIX, 0x06, 0, F_0F | F_PRIV },
    /* strings (op = byte opcode, ext = operand size) */
    { "MOVSB", G_STR, 0xA4, 1, 0 }, { "MOVSW", G_STR, 0xA4, 2, 0 }, { "MOVSD", G_STR, 0xA4, 4, 0 },
    { "CMPSB", G_STR, 0xA6, 1, 0 }, { "CMPSW", G_STR, 0xA6, 2, 0 }, { "CMPSD", G_STR, 0xA6, 4, 0 },
    { "STOSB", G_STR, 0xAA, 1, 0 }, { "STOSW", G_STR, 0xAA, 2, 0 }, { "STOSD", G_STR, 0xAA, 4, 0 },
    { "LODSB", G_STR, 0xAC, 1, 0 }, { "LODSW", G_STR, 0xAC, 2, 0 }, { "LODSD", G_STR, 0xAC, 4, 0 },
    { "SCASB", G_STR, 0xAE, 1, 0 }, { "SCASW", G_STR, 0xAE, 2, 0 }, { "SCASD", G_STR, 0xAE, 4, 0 },
    { "INSB", G_STR, 0x6C, 1, F_PRIV }, { "INSW", G_STR, 0x6C, 2, F_PRIV }, { "INSD", G_STR, 0x6C, 4, F_PRIV },
    { "OUTSB", G_STR, 0x6E, 1, F_PRIV }, { "OUTSW", G_STR, 0x6E, 2, F_PRIV }, { "OUTSD", G_STR, 0x6E, 4, F_PRIV },
    /* port I/O */
    { "IN", G_IN, 0, 0, F_PRIV }, { "OUT", G_OUT, 0, 0, F_PRIV },
    /* x87 */
    { "FADD", G_FPU, X_ARITH, 0, 0 }, { "FMUL", G_FPU, X_ARITH, 1, 0 }, { "FCOM", G_FPU, X_ARITH, 2, 0 },
    { "FCOMP", G_FPU, X_ARITH, 3, 0 }, { "FSUB", G_FPU, X_ARITH, 4, 0 }, { "FSUBR", G_FPU, X_ARITH, 5, 0 },
    { "FDIV", G_FPU, X_ARITH, 6, 0 }, { "FDIVR", G_FPU, X_ARITH, 7, 0 },
    { "FADDP", G_FPU, X_ARITHP, 0, 0 }, { "FMULP", G_FPU, X_ARITHP, 1, 0 }, { "FSUBP", G_FPU, X_ARITHP, 4, 0 },
    { "FSUBRP", G_FPU, X_ARITHP, 5, 0 }, { "FDIVP", G_FPU, X_ARITHP, 6, 0 }, { "FDIVRP", G_FPU, X_ARITHP, 7, 0 },
    { "FIADD", G_FPU, X_IARITH, 0, 0 }, { "FIMUL", G_FPU, X_IARITH, 1, 0 }, { "FICOM", G_FPU, X_IARITH, 2, 0 },
    { "FICOMP", G_FPU, X_IARITH, 3, 0 }, { "FISUB", G_FPU, X_IARITH, 4, 0 }, { "FISUBR", G_FPU, X_IARITH, 5, 0 },
    { "FIDIV", G_FPU, X_IARITH, 6, 0 }, { "FIDIVR", G_FPU, X_IARITH, 7, 0 },
    { "FLD", G_FPU, X_LD, 0, 0 }, { "FST", G_FPU, X_ST, 0, 0 }, { "FSTP", G_FPU, X_STP, 0, 0 },
    { "FILD", G_FPU, X_ILD, 0, 0 }, { "FIST", G_FPU, X_IST, 0, 0 }, { "FISTP", G_FPU, X_ISTP, 0, 0 },
    { "FXCH", G_FPU, X_XCH, 0, 0 }, { "FUCOM", G_FPU, X_UCOM, 4, 0 }, { "FUCOMP", G_FPU, X_UCOM, 5, 0 },
    { "FFREE", G_FPU, X_FREE, 0, 0 }, { "FCOMPP", G_FPU, X_COMPP, 0, 0 }, { "FUCOMPP", G_FPU, X_UCOMPP, 0, 0 },
    { "FLDCW", G_FPU, X_MEM9, 5, 0 }, { "FNSTCW", G_FPU, X_MEM9, 7, 0 }, { "FSTCW", G_FPU, X_MEM9, 7, F_WT },
    { "FLDENV", G_FPU, X_MEM9, 4, 0 }, { "FNSTENV", G_FPU, X_MEM9, 6, 0 }, { "FSTENV", G_FPU, X_MEM9, 6, F_WT },
    { "FRSTOR", G_FPU, X_MEMD, 4, 0 }, { "FNSAVE", G_FPU, X_MEMD, 6, 0 }, { "FSAVE", G_FPU, X_MEMD, 6, F_WT },
    /* the state images in their 16-bit layout (the operand-size prefix): MASM's W forms; D names the plain ones */
    { "FLDENVW", G_FPU, X_MEM9, 4, F_16 }, { "FNSTENVW", G_FPU, X_MEM9, 6, F_16 }, { "FSTENVW", G_FPU, X_MEM9, 6, F_WT | F_16 },
    { "FRSTORW", G_FPU, X_MEMD, 4, F_16 }, { "FNSAVEW", G_FPU, X_MEMD, 6, F_16 }, { "FSAVEW", G_FPU, X_MEMD, 6, F_WT | F_16 },
    { "FLDENVD", G_FPU, X_MEM9, 4, 0 }, { "FNSTENVD", G_FPU, X_MEM9, 6, 0 }, { "FSTENVD", G_FPU, X_MEM9, 6, F_WT },
    { "FRSTORD", G_FPU, X_MEMD, 4, 0 }, { "FNSAVED", G_FPU, X_MEMD, 6, 0 }, { "FSAVED", G_FPU, X_MEMD, 6, F_WT },
    { "FNSTSW", G_FPU, X_STSW, 0, 0 }, { "FSTSW", G_FPU, X_STSW, 0, F_WT },
    { "FNOP", G_FPU, X_FIX | 1, 0xD0, 0 }, { "FCHS", G_FPU, X_FIX | 1, 0xE0, 0 }, { "FABS", G_FPU, X_FIX | 1, 0xE1, 0 },
    { "FTST", G_FPU, X_FIX | 1, 0xE4, 0 }, { "FXAM", G_FPU, X_FIX | 1, 0xE5, 0 }, { "FLD1", G_FPU, X_FIX | 1, 0xE8, 0 },
    { "FLDL2T", G_FPU, X_FIX | 1, 0xE9, 0 }, { "FLDL2E", G_FPU, X_FIX | 1, 0xEA, 0 }, { "FLDPI", G_FPU, X_FIX | 1, 0xEB, 0 },
    { "FLDLG2", G_FPU, X_FIX | 1, 0xEC, 0 }, { "FLDLN2", G_FPU, X_FIX | 1, 0xED, 0 }, { "FLDZ", G_FPU, X_FIX | 1, 0xEE, 0 },
    { "FXTRACT", G_FPU, X_FIX | 1, 0xF4, 0 }, { "FDECSTP", G_FPU, X_FIX | 1, 0xF6, 0 }, { "FINCSTP", G_FPU, X_FIX | 1, 0xF7, 0 },
    { "FPREM", G_FPU, X_FIX | 1, 0xF8, 0 }, { "FSQRT", G_FPU, X_FIX | 1, 0xFA, 0 }, { "FRNDINT", G_FPU, X_FIX | 1, 0xFC, 0 },
    { "FSCALE", G_FPU, X_FIX | 1, 0xFD, 0 },
    { "F2XM1", G_FPU, X_FIX | 1, 0xF0, 0 }, { "FYL2X", G_FPU, X_FIX | 1, 0xF1, 0 }, { "FPTAN", G_FPU, X_FIX | 1, 0xF2, 0 },
    { "FPATAN", G_FPU, X_FIX | 1, 0xF3, 0 }, { "FPREM1", G_FPU, X_FIX | 1, 0xF5, 0 }, { "FYL2XP1", G_FPU, X_FIX | 1, 0xF9, 0 },
    { "FSINCOS", G_FPU, X_FIX | 1, 0xFB, 0 }, { "FSIN", G_FPU, X_FIX | 1, 0xFE, 0 }, { "FCOS", G_FPU, X_FIX | 1, 0xFF, 0 },
    { "FBLD", G_FPU, X_BCD, 4, 0 }, { "FBSTP", G_FPU, X_BCD, 6, 0 },
    { "FNCLEX", G_FPU, X_FIX | 3, 0xE2, 0 }, { "FCLEX", G_FPU, X_FIX | 3, 0xE2, F_WT },
    { "FNINIT", G_FPU, X_FIX | 3, 0xE3, 0 }, { "FINIT", G_FPU, X_FIX | 3, 0xE3, F_WT },
    { "FWAIT", G_FIX, 0x9B, 0, 0 }, { "WAIT", G_FIX, 0x9B, 0, 0 }
};

#define NISA ((int)(sizeof(isa) / sizeof(isa[0])))

int isa_lookup(const char *mnem) {
    int i;
    for (i = 0; i < NISA; i++) if (str_ieq(mnem, isa[i].name)) return i;
    return -1;
}

static const int fsub_swap[8] = { 0, 1, 2, 3, 5, 4, 7, 6 };   /* DC/DE register forms: SUB<->SUBR, DIV<->DIVR */

/* ------------------------------------------------------------------ */
/* Emission helpers                                                    */
/* ------------------------------------------------------------------ */

typedef struct enc {
    asm_ctx_t *a;
    stmt_t    *s;
    u8        *out;
    int        n;
    int        bad;
} enc_t;

static void e8(enc_t *e, u32 v)  { e->out[e->n++] = (u8)v; }
static void e16(enc_t *e, u32 v) { e8(e, v); e8(e, v >> 8); }
static void e32(enc_t *e, u32 v) { e16(e, v); e16(e, v >> 16); }
static void eimm(enc_t *e, u32 v, int size) { if (size == 1) e8(e, v); else if (size == 2) e16(e, v); else e32(e, v); }

static void err(enc_t *e, const char *msg) {
    if (e->a->final && !e->bad) asm_error(e->a, e->s->file, e->s->line, "%s: %s", e->s->mnem, msg);
    e->bad = 1;
}

static int fits8(u32 v) { s32 x = (s32)v; return x >= -128 && x <= 127; }

/* value as a signed number of the given size fits in imm8 */
static int fits8_sized(u32 v, int size) {
    if (size == 2) v = (u32)(s32)(short)(v & 0xFFFFu);
    else if (size == 1) return 1;
    return fits8(v);
}

static int imm_in_range(u32 v, int size) {
    s32 x = (s32)v;
    if (size == 1) return x >= -128 && x <= 255;
    if (size == 2) return x >= -32768 && x <= 65535;
    return 1;
}

static u32 eval(enc_t *e, const expr_t *x, int *defined) {
    u32 v = 0;
    int d = x ? expr_eval(e->a, x, &v) : 1;
    if (!d && e->a->final) err(e, "undefined symbol in expression");
    if (defined) *defined = d;
    return v;
}

static void opsize(enc_t *e, int size) { if (size == 2) e8(e, 0x66); }

/* ModRM (+SIB, +disp) for reg field 'r' and r/m operand 'o' */
static void modrm(enc_t *e, int r, const operand_t *o) {
    stmt_t *s = e->s;
    if (o->kind == OP_REG) { e8(e, 0xC0u | ((u32)r << 3) | (u32)o->reg); return; }
    {
        int defined;
        u32 d = eval(e, o->disp, &defined);
        int dsz;
        if (o->base == R_NONE && o->index == R_NONE) {            /* [disp32] */
            e8(e, 0x05u | ((u32)r << 3));
            e32(e, d);
            return;
        }
        if (o->base == R_NONE) {                                    /* [index*scale + disp32] */
            u32 ss = o->scale == 1 ? 0 : o->scale == 2 ? 1 : o->scale == 4 ? 2 : 3;
            e8(e, 0x04u | ((u32)r << 3));
            e8(e, (ss << 6) | ((u32)o->index << 3) | 5u);
            e32(e, d);
            return;
        }
        /* displacement size: 0, 8 or 32 (only grows across passes) */
        if (s->relax & LONG_DISP32) dsz = 4;
        else if (o->disp == 0 && o->base != 5 && !(s->relax & LONG_DISP8)) dsz = 0;
        else if (expr_is_address(e->a, o->disp)) dsz = 4;        /* (an address: its full size) */
        else if (defined && d == 0 && o->base != 5 && !(s->relax & LONG_DISP8)) dsz = 0;
        else if (!defined || fits8(d)) dsz = 1;
        else dsz = 4;
        if (!e->a->final) {
            if (dsz == 1) s->relax |= LONG_DISP8;
            if (dsz == 4) s->relax |= LONG_DISP32;
        }
        {
            u32 mod = dsz == 0 ? 0u : dsz == 1 ? 1u : 2u;
            if (o->index != R_NONE || o->base == 4) {
                u32 ss = o->scale == 1 ? 0 : o->scale == 2 ? 1 : o->scale == 4 ? 2 : 3;
                u32 idx = o->index == R_NONE ? 4u : (u32)o->index;
                e8(e, (mod << 6) | ((u32)r << 3) | 4u);
                e8(e, (ss << 6) | (idx << 3) | (u32)o->base);
            } else {
                e8(e, (mod << 6) | ((u32)r << 3) | (u32)o->base);
            }
            if (dsz == 1) e8(e, d);
            if (dsz == 4) e32(e, d);
        }
    }
}

/* Operand size of a 2-operand instruction (register sizes must agree) */
static int pair_size(enc_t *e, const operand_t *d, const operand_t *s) {
    int sz = d->size ? d->size : s->kind != OP_IMM ? s->size : 0;
    if (d->kind == OP_MEM && s->kind == OP_MEM) { err(e, "memory to memory is not encodable"); return 0; }
    if (d->size && s->kind == OP_REG && s->size != d->size) { err(e, "operand sizes do not match"); return 0; }
    if (!sz) { err(e, "operand size unknown: use BYTE/WORD/DWORD PTR"); return 0; }
    return sz;
}

static int is_rm(const operand_t *o) { return o->kind == OP_REG || o->kind == OP_MEM; }
static int is_abs(const operand_t *o) { return o->kind == OP_MEM && o->base == R_NONE && o->index == R_NONE; }

/* Relative branch: short (rel8) or near (rel32) form */
static void branch(enc_t *e, const operand_t *t, u32 sop, u32 nop1, u32 nop2, int near_len) {
    stmt_t *s = e->s;
    int defined;
    u32 target = eval(e, t->imm, &defined);
    s32 rel8 = (s32)(target - (s->addr + 2u));
    int use_short = !(s->relax & LONG_BRANCH) && (!defined || (rel8 >= -128 && rel8 <= 127));
    if (t->is_short) use_short = 1;
    if (use_short) {
        if (e->a->final && defined && (rel8 < -128 || rel8 > 127)) err(e, "SHORT branch target out of range");
        e8(e, sop);
        e8(e, (u32)rel8);
    } else {
        if (!e->a->final) s->relax |= LONG_BRANCH;
        e8(e, nop1);
        if (nop2) e8(e, nop2);
        e32(e, target - (s->addr + (u32)near_len));
    }
}

/* ------------------------------------------------------------------ */

static void enc_alu(enc_t *e, int n) {
    operand_t *d = &e->s->op[0], *s = &e->s->op[1];
    int sz;
    if (e->s->nops != 2 || !is_rm(d)) { err(e, "needs r/m, reg|r/m|imm"); return; }
    sz = pair_size(e, d, s);
    if (!sz) return;
    if (s->kind == OP_REG) {                              /* r/m, reg */
        opsize(e, sz);
        e8(e, (u32)n * 8u + (sz == 1 ? 0u : 1u));
        modrm(e, s->reg, d);
    } else if (s->kind == OP_MEM) {                       /* reg, mem */
        if (d->kind != OP_REG) { err(e, "memory to memory is not encodable"); return; }
        opsize(e, sz);
        e8(e, (u32)n * 8u + (sz == 1 ? 2u : 3u));
        modrm(e, d->reg, s);
    } else if (s->kind == OP_IMM) {
        int defined;
        u32 v = eval(e, s->imm, &defined);
        if (e->a->final && !imm_in_range(v, sz)) err(e, "immediate out of range");
        opsize(e, sz);
        if (sz == 1) {
            if (d->kind == OP_REG && d->reg == 0) { e8(e, (u32)n * 8u + 4u); e8(e, v); }
            else { e8(e, 0x80); modrm(e, n, d); e8(e, v); }
        } else if (!(e->s->relax & LONG_IMM) && (!defined || fits8_sized(v, sz)) && !expr_is_address(e->a, s->imm)) {
            e8(e, 0x83); modrm(e, n, d); e8(e, v);
        } else {
            if (!e->a->final) e->s->relax |= LONG_IMM;
            if (d->kind == OP_REG && d->reg == 0) e8(e, (u32)n * 8u + 5u);
            else { e8(e, 0x81); modrm(e, n, d); }
            eimm(e, v, sz);
        }
    } else err(e, "invalid operand");
}

static void enc_test(enc_t *e) {
    operand_t *d = &e->s->op[0], *s = &e->s->op[1];
    int sz;
    if (e->s->nops != 2 || !is_rm(d)) { err(e, "needs r/m, reg|imm"); return; }
    sz = pair_size(e, d, s);
    if (!sz) return;
    opsize(e, sz);
    if (s->kind == OP_REG) { e8(e, sz == 1 ? 0x84 : 0x85); modrm(e, s->reg, d); }
    else if (s->kind == OP_MEM && d->kind == OP_REG) { e8(e, sz == 1 ? 0x84 : 0x85); modrm(e, d->reg, s); }
    else if (s->kind == OP_IMM) {
        u32 v = eval(e, s->imm, 0);
        if (e->a->final && !imm_in_range(v, sz)) err(e, "immediate out of range");
        if (d->kind == OP_REG && d->reg == 0) e8(e, sz == 1 ? 0xA8 : 0xA9);
        else { e8(e, sz == 1 ? 0xF6 : 0xF7); modrm(e, 0, d); }
        eimm(e, v, sz);
    } else err(e, "invalid operand");
}

static void enc_mov(enc_t *e) {
    operand_t *d = &e->s->op[0], *s = &e->s->op[1];
    int sz;
    if (e->s->nops != 2) { err(e, "needs 2 operands"); return; }
    if (d->kind == OP_CR || s->kind == OP_CR) {           /* MOV CRn <-> r32 */
        const operand_t *cr = d->kind == OP_CR ? d : s, *r = d->kind == OP_CR ? s : d;
        if (r->kind != OP_REG || r->size != 4) { err(e, "control registers move to/from 32-bit registers only"); return; }
        if (cr->reg == 1 || cr->reg == 4 || cr->reg == 7) { err(e, "CR1, CR4 and CR7 do not exist on H86"); return; }
        if (e->a->final && e->s->user) err(e, "privileged instruction in .USER code");
        e8(e, 0x0F);
        e8(e, d->kind == OP_CR ? 0x22 : 0x20);
        e8(e, 0xC0u | ((u32)cr->reg << 3) | (u32)r->reg);
        return;
    }
    if (d->kind == OP_DR || s->kind == OP_DR || d->kind == OP_TR || s->kind == OP_TR) {
        /* MOV DRn / TRn <-> r32: 0F 21 / 0F 24 from the register, 0F 23 / 0F 26 to it */
        int to = d->kind == OP_DR || d->kind == OP_TR;
        const operand_t *x = to ? d : s, *r = to ? s : d;
        if (r->kind != OP_REG || r->size != 4) { err(e, "debug and test registers move to/from 32-bit registers only"); return; }
        if (e->a->final && e->s->user) err(e, "privileged instruction in .USER code");
        e8(e, 0x0F);
        e8(e, (x->kind == OP_DR ? 0x21u : 0x24u) | (to ? 2u : 0u));
        e8(e, 0xC0u | ((u32)x->reg << 3) | (u32)r->reg);
        return;
    }
    if (d->kind == OP_SREG || s->kind == OP_SREG) {       /* MOV Sreg <-> r/m (GNU as's forms) */
        const operand_t *sr = d->kind == OP_SREG ? d : s, *o = d->kind == OP_SREG ? s : d;
        if (d->kind == OP_SREG && s->kind == OP_SREG) { err(e, "segment register to segment register is not encodable"); return; }
        if (!is_rm(o) || (o->kind == OP_REG && o->size == 1) || (o->kind == OP_MEM && o->size && o->size != 2)) {
            err(e, "needs a 16/32-bit register or WORD memory"); return;
        }
        if (d->kind == OP_SREG && sr->reg == 1) { err(e, "CS cannot be loaded by MOV"); return; }
        if (d->kind != OP_SREG && o->kind == OP_REG && o->size == 2) e8(e, 0x66);   /* MOV r16, Sreg */
        e8(e, d->kind == OP_SREG ? 0x8E : 0x8C);
        modrm(e, sr->reg, o);
        return;
    }
    if (!is_rm(d)) { err(e, "destination must be a register or memory"); return; }
    sz = pair_size(e, d, s);
    if (!sz) return;
    if (s->kind == OP_REG) {
        opsize(e, sz);
        if (is_abs(d) && s->reg == 0) { e8(e, sz == 1 ? 0xA2 : 0xA3); e32(e, eval(e, d->disp, 0)); }
        else { e8(e, sz == 1 ? 0x88 : 0x89); modrm(e, s->reg, d); }
    } else if (s->kind == OP_MEM) {
        if (d->kind != OP_REG) { err(e, "memory to memory is not encodable"); return; }
        opsize(e, sz);
        if (is_abs(s) && d->reg == 0) { e8(e, sz == 1 ? 0xA0 : 0xA1); e32(e, eval(e, s->disp, 0)); }
        else { e8(e, sz == 1 ? 0x8A : 0x8B); modrm(e, d->reg, s); }
    } else if (s->kind == OP_IMM) {
        u32 v = eval(e, s->imm, 0);
        if (e->a->final && !imm_in_range(v, sz)) err(e, "immediate out of range");
        opsize(e, sz);
        if (d->kind == OP_REG) e8(e, (sz == 1 ? 0xB0u : 0xB8u) + (u32)d->reg);
        else { e8(e, sz == 1 ? 0xC6 : 0xC7); modrm(e, 0, d); }
        eimm(e, v, sz);
    } else err(e, "invalid operand");
}

static int one_rm_size(enc_t *e, const operand_t *o) {
    if (!is_rm(o)) { err(e, "needs a register or memory operand"); return 0; }
    if (!o->size) { err(e, "operand size unknown: use BYTE/WORD/DWORD PTR"); return 0; }
    return o->size;
}

static void enc_incdec(enc_t *e, int ext) {
    operand_t *o = &e->s->op[0];
    int sz;
    if (e->s->nops != 1) { err(e, "needs 1 operand"); return; }
    sz = one_rm_size(e, o);
    if (!sz) return;
    opsize(e, sz);
    if (o->kind == OP_REG && sz != 1) e8(e, (ext ? 0x48u : 0x40u) + (u32)o->reg);
    else { e8(e, sz == 1 ? 0xFE : 0xFF); modrm(e, ext, o); }
}

static void enc_grp3(enc_t *e, int ext) {
    int sz;
    if (e->s->nops != 1) { err(e, "needs 1 operand"); return; }
    sz = one_rm_size(e, &e->s->op[0]);
    if (!sz) return;
    opsize(e, sz);
    e8(e, sz == 1 ? 0xF6 : 0xF7);
    modrm(e, ext, &e->s->op[0]);
}

static void enc_imul(enc_t *e) {
    stmt_t *s = e->s;
    operand_t *d = &s->op[0];
    if (s->nops == 1) { enc_grp3(e, 5); return; }
    if (d->kind != OP_REG || d->size == 1) { err(e, "destination must be a 16/32-bit register"); return; }
    if (s->nops == 2 && is_rm(&s->op[1])) {
        if (s->op[1].kind == OP_REG && s->op[1].size != d->size) { err(e, "operand sizes do not match"); return; }
        opsize(e, d->size); e8(e, 0x0F); e8(e, 0xAF); modrm(e, d->reg, &s->op[1]);
        return;
    }
    {
        const operand_t *src = s->nops == 3 ? &s->op[1] : d;
        const operand_t *im = s->nops == 3 ? &s->op[2] : &s->op[1];
        int defined;
        u32 v;
        if (!is_rm(src) || im->kind != OP_IMM) { err(e, "needs reg, r/m, imm"); return; }
        v = eval(e, im->imm, &defined);
        opsize(e, d->size);
        if (!(s->relax & LONG_IMM) && (!defined || fits8_sized(v, d->size)) && !expr_is_address(e->a, im->imm)) {
            e8(e, 0x6B); modrm(e, d->reg, src); e8(e, v);
        } else {
            if (!e->a->final) s->relax |= LONG_IMM;
            e8(e, 0x69); modrm(e, d->reg, src); eimm(e, v, d->size);
        }
    }
}

static void enc_shift(enc_t *e, int ext) {
    operand_t *d = &e->s->op[0], *c = &e->s->op[1];
    int sz;
    if (e->s->nops != 2) { err(e, "needs r/m, 1|CL|imm8"); return; }
    sz = one_rm_size(e, d);
    if (!sz) return;
    opsize(e, sz);
    if (c->kind == OP_REG && c->size == 1 && c->reg == 1) { e8(e, sz == 1 ? 0xD2 : 0xD3); modrm(e, ext, d); }
    else if (c->kind == OP_IMM) {
        int defined;
        u32 v = eval(e, c->imm, &defined);
        if (defined && v == 1) { e8(e, sz == 1 ? 0xD0 : 0xD1); modrm(e, ext, d); }
        else { e8(e, sz == 1 ? 0xC0 : 0xC1); modrm(e, ext, d); e8(e, v); }
    } else err(e, "count must be 1, CL or an imm8");
}

static void enc_shxd(enc_t *e, int op) {
    stmt_t *s = e->s;
    if (s->nops != 3 || !is_rm(&s->op[0]) || s->op[1].kind != OP_REG || s->op[1].size == 1) { err(e, "needs r/m, reg16/32, CL|imm8"); return; }
    opsize(e, s->op[1].size);
    e8(e, 0x0F);
    if (s->op[2].kind == OP_REG && s->op[2].reg == 1 && s->op[2].size == 1) { e8(e, (u32)op + 1u); modrm(e, s->op[1].reg, &s->op[0]); }
    else if (s->op[2].kind == OP_IMM) { e8(e, (u32)op); modrm(e, s->op[1].reg, &s->op[0]); e8(e, eval(e, s->op[2].imm, 0)); }
    else err(e, "count must be CL or an imm8");
}

static void enc_bt(enc_t *e, const idef_t *d) {
    stmt_t *s = e->s;
    int sz;
    if (s->nops != 2 || !is_rm(&s->op[0])) { err(e, "needs r/m, reg|imm8"); return; }
    sz = s->op[0].size ? s->op[0].size : s->op[1].kind == OP_REG ? s->op[1].size : 0;
    if (!sz || sz == 1) { err(e, "operand must be 16 or 32 bits"); return; }
    opsize(e, sz);
    e8(e, 0x0F);
    if (s->op[1].kind == OP_REG) { e8(e, d->op); modrm(e, s->op[1].reg, &s->op[0]); }
    else if (s->op[1].kind == OP_IMM) { e8(e, 0xBA); modrm(e, d->ext, &s->op[0]); e8(e, eval(e, s->op[1].imm, 0)); }
    else err(e, "invalid operand");
}

static void enc_bsx(enc_t *e, int op) {
    stmt_t *s = e->s;
    if (s->nops != 2 || s->op[0].kind != OP_REG || s->op[0].size == 1 || !is_rm(&s->op[1])) { err(e, "needs reg16/32, r/m"); return; }
    opsize(e, s->op[0].size);
    e8(e, 0x0F); e8(e, (u32)op); modrm(e, s->op[0].reg, &s->op[1]);
}

static void enc_movx(enc_t *e, int op) {
    stmt_t *s = e->s;
    int ssz;
    if (s->nops != 2 || s->op[0].kind != OP_REG || s->op[0].size == 1 || !is_rm(&s->op[1])) { err(e, "needs reg16/32, r/m8/16"); return; }
    ssz = s->op[1].size;
    if (!ssz) { err(e, "source size unknown: use BYTE/WORD PTR"); return; }
    if (ssz >= s->op[0].size) { err(e, "source must be smaller than the destination"); return; }
    opsize(e, s->op[0].size);
    e8(e, 0x0F); e8(e, (u32)op + (ssz == 2 ? 1u : 0u)); modrm(e, s->op[0].reg, &s->op[1]);
}

static void enc_push_pop(enc_t *e, int push) {
    operand_t *o = &e->s->op[0];
    if (e->s->nops != 1) { err(e, "needs 1 operand"); return; }
    if (o->kind == OP_SREG) {                         /* ES 06/07 CS 0E SS 16/17 DS 1E/1F FS 0F A0/A1 GS 0F A8/A9 */
        if (!push && o->reg == 1) { err(e, "CS cannot be popped"); return; }
        if (o->reg >= 4) { e8(e, 0x0F); e8(e, (o->reg == 4 ? 0xA0u : 0xA8u) + (push ? 0u : 1u)); }
        else e8(e, (u32)o->reg * 8u + (push ? 6u : 7u));
        return;
    }
    if (o->kind == OP_REG) {
        if (o->size == 1) { err(e, "8-bit registers cannot be pushed or popped"); return; }
        opsize(e, o->size);
        e8(e, (push ? 0x50u : 0x58u) + (u32)o->reg);
    } else if (o->kind == OP_MEM) {
        int sz = o->size ? o->size : 4;
        if (sz == 1) { err(e, "8-bit memory cannot be pushed or popped"); return; }
        opsize(e, sz);
        if (push) { e8(e, 0xFF); modrm(e, 6, o); } else { e8(e, 0x8F); modrm(e, 0, o); }
    } else if (o->kind == OP_IMM && push) {
        int defined;
        u32 v = eval(e, o->imm, &defined);
        if (!(e->s->relax & LONG_IMM) && (!defined || fits8(v)) && !expr_is_address(e->a, o->imm)) { e8(e, 0x6A); e8(e, v); }
        else { if (!e->a->final) e->s->relax |= LONG_IMM; e8(e, 0x68); e32(e, v); }
    } else err(e, "invalid operand");
}

static void enc_xchg(enc_t *e) {
    operand_t *a = &e->s->op[0], *b = &e->s->op[1];
    int sz;
    if (e->s->nops != 2 || !is_rm(a) || !is_rm(b)) { err(e, "needs r/m, r/m"); return; }
    if (a->kind == OP_MEM && b->kind == OP_MEM) { err(e, "memory to memory is not encodable"); return; }
    sz = pair_size(e, a, b);
    if (!sz) return;
    opsize(e, sz);
    if (a->kind == OP_REG && b->kind == OP_REG && sz != 1 && (a->reg == 0 || b->reg == 0)) {
        e8(e, 0x90u + (u32)(a->reg == 0 ? b->reg : a->reg));
        return;
    }
    e8(e, sz == 1 ? 0x86 : 0x87);
    if (b->kind == OP_REG) modrm(e, b->reg, a); else modrm(e, a->reg, b);
}

static void enc_cmpxadd(enc_t *e, int op) {
    operand_t *d = &e->s->op[0], *s = &e->s->op[1];
    int sz;
    if (e->s->nops != 2 || !is_rm(d) || s->kind != OP_REG) { err(e, "needs r/m, reg"); return; }
    sz = pair_size(e, d, s);
    if (!sz) return;
    opsize(e, sz);
    e8(e, 0x0F); e8(e, (u32)op + (sz == 1 ? 0u : 1u)); modrm(e, s->reg, d);
}

static void enc_in_out(enc_t *e, int out) {
    operand_t *acc = &e->s->op[out ? 1 : 0], *port = &e->s->op[out ? 0 : 1];
    if (e->s->nops != 2 || acc->kind != OP_REG || acc->reg != 0) { err(e, out ? "needs OUT imm8|DX, AL|AX|EAX" : "needs IN AL|AX|EAX, imm8|DX"); return; }
    opsize(e, acc->size);
    if (port->kind == OP_REG && port->size == 2 && port->reg == 2) e8(e, (out ? 0xEEu : 0xECu) + (acc->size == 1 ? 0u : 1u));
    else if (port->kind == OP_IMM) {
        u32 v = eval(e, port->imm, 0);
        if (e->a->final && v > 255) err(e, "port number must be 0-255 (use DX for larger ports)");
        e8(e, (out ? 0xE6u : 0xE4u) + (acc->size == 1 ? 0u : 1u));
        e8(e, v);
    } else err(e, "port must be an imm8 or DX");
}

static int lock_ok(const stmt_t *s, const idef_t *d) {
    if (s->nops < 1 || s->op[0].kind != OP_MEM) return 0;
    switch (d->group) {
    case G_ALU:    return d->ext != 7;                      /* not CMP */
    case G_INCDEC: case G_XCHG: case G_CMPXADD: return 1;
    case G_GRP3:   return d->ext == 2 || d->ext == 3;       /* NOT, NEG */
    case G_BT:     return d->ext != 4;                      /* not BT  */
    default:       return 0;
    }
}

/* x87 instructions */
static void enc_fpu(enc_t *e, const idef_t *d) {
    stmt_t *s = e->s;
    const operand_t *o0 = &s->op[0], *o1 = &s->op[1];
    int r = d->ext;
    if (d->flags & F_WT) e8(e, 0x9B);
    if (d->op & X_FIX) {
        if (s->nops) { err(e, "takes no operands"); return; }
        e8(e, 0xD8u | (d->op & 7u)); e8(e, d->ext);
        return;
    }
    switch (d->op) {
    case X_ARITH:
        if (s->nops == 1 && o0->kind == OP_MEM && (o0->size == 4 || o0->size == 8)) {
            e8(e, o0->size == 4 ? 0xD8 : 0xDC); modrm(e, r, o0);
        } else if ((r == 2 || r == 3) && s->nops <= 1 && (s->nops == 0 || o0->kind == OP_ST)) {
            e8(e, 0xD8); e8(e, 0xC0u + (u32)r * 8u + (u32)(s->nops ? o0->reg : 1));
        } else if (s->nops == 2 && o0->kind == OP_ST && o1->kind == OP_ST && o0->reg == 0) {
            e8(e, 0xD8); e8(e, 0xC0u + (u32)r * 8u + (u32)o1->reg);
        } else if (s->nops == 2 && o0->kind == OP_ST && o1->kind == OP_ST && o1->reg == 0 && r != 2 && r != 3) {
            e8(e, 0xDC); e8(e, 0xC0u + (u32)fsub_swap[r] * 8u + (u32)o0->reg);
        } else err(e, "needs DWORD/QWORD PTR memory, or ST, ST(i) / ST(i), ST");
        break;
    case X_ARITHP:
        if (s->nops == 0) { e8(e, 0xDE); e8(e, 0xC0u + (u32)fsub_swap[r] * 8u + 1u); }
        else if (s->nops == 2 && o0->kind == OP_ST && o1->kind == OP_ST && o1->reg == 0) {
            e8(e, 0xDE); e8(e, 0xC0u + (u32)fsub_swap[r] * 8u + (u32)o0->reg);
        } else err(e, "needs ST(i), ST");
        break;
    case X_IARITH:
        if (s->nops == 1 && o0->kind == OP_MEM && (o0->size == 2 || o0->size == 4)) {
            e8(e, o0->size == 4 ? 0xDA : 0xDE); modrm(e, r, o0);
        } else err(e, "needs WORD/DWORD PTR memory");
        break;
    case X_LD: case X_ST: case X_STP:
        if (s->nops == 1 && o0->kind == OP_ST) {
            if (d->op == X_LD) { e8(e, 0xD9); e8(e, 0xC0u + (u32)o0->reg); }
            else { e8(e, 0xDD); e8(e, (d->op == X_ST ? 0xD0u : 0xD8u) + (u32)o0->reg); }
        } else if (s->nops == 1 && o0->kind == OP_MEM && (o0->size == 4 || o0->size == 8)) {
            e8(e, o0->size == 4 ? 0xD9 : 0xDD); modrm(e, d->op == X_LD ? 0 : d->op == X_ST ? 2 : 3, o0);
        } else if (s->nops == 1 && o0->kind == OP_MEM && o0->size == 10 && d->op != X_ST) {
            e8(e, 0xDB); modrm(e, d->op == X_LD ? 5 : 7, o0);
        } else err(e, "needs ST(i) or DWORD/QWORD/TBYTE PTR memory");
        break;
    case X_ILD: case X_IST: case X_ISTP:
        if (s->nops != 1 || o0->kind != OP_MEM) { err(e, "needs WORD/DWORD/QWORD PTR memory"); break; }
        if (o0->size == 2) { e8(e, 0xDF); modrm(e, d->op == X_ILD ? 0 : d->op == X_IST ? 2 : 3, o0); }
        else if (o0->size == 4) { e8(e, 0xDB); modrm(e, d->op == X_ILD ? 0 : d->op == X_IST ? 2 : 3, o0); }
        else if (o0->size == 8 && d->op != X_IST) { e8(e, 0xDF); modrm(e, d->op == X_ILD ? 5 : 7, o0); }
        else err(e, "needs WORD/DWORD (FIST) or WORD/DWORD/QWORD PTR memory");
        break;
    case X_XCH: case X_UCOM: case X_FREE: {
        int i = s->nops ? o0->reg : 1;
        if (s->nops > 1 || (s->nops && o0->kind != OP_ST) || (d->op == X_FREE && !s->nops)) { err(e, "needs ST(i)"); break; }
        if (d->op == X_XCH) { e8(e, 0xD9); e8(e, 0xC8u + (u32)i); }
        else if (d->op == X_FREE) { e8(e, 0xDD); e8(e, 0xC0u + (u32)i); }
        else { e8(e, 0xDD); e8(e, 0xC0u + (u32)r * 8u + (u32)i); }
        break;
    }
    case X_COMPP:  if (s->nops) err(e, "takes no operands"); else { e8(e, 0xDE); e8(e, 0xD9); } break;
    case X_UCOMPP: if (s->nops) err(e, "takes no operands"); else { e8(e, 0xDA); e8(e, 0xE9); } break;
    case X_BCD:                                         /* FBLD / FBSTP m80 (DF /4, /6) */
        if (s->nops != 1 || o0->kind != OP_MEM || (o0->size && o0->size != 10)) { err(e, "needs a TBYTE PTR memory operand"); break; }
        e8(e, 0xDF); modrm(e, r, o0);
        break;
    case X_MEM9: case X_MEMD:
        if (s->nops != 1 || o0->kind != OP_MEM) { err(e, "needs a memory operand"); break; }
        if (d->flags & F_16) e8(e, 0x66);
        e8(e, d->op == X_MEM9 ? 0xD9 : 0xDD); modrm(e, r, o0);
        break;
    case X_STSW:
        if (s->nops == 1 && o0->kind == OP_REG && o0->reg == 0 && o0->size == 2) { e8(e, 0xDF); e8(e, 0xE0); }
        else if (s->nops == 1 && o0->kind == OP_MEM && (o0->size == 2 || !o0->size)) { e8(e, 0xDD); modrm(e, 7, o0); }
        else err(e, "needs AX or WORD PTR memory");
        break;
    default:
        err(e, "internal: x87 form");
        break;
    }
}

int encode(asm_ctx_t *a, stmt_t *s, u8 *out) {
    enc_t e;
    const idef_t *d = &isa[s->def];
    e.a = a; e.s = s; e.out = out; e.n = 0; e.bad = 0;

    if ((d->flags & F_PRIV) && s->user && a->final) err(&e, "privileged instruction in .USER code");
    if (s->lock && !lock_ok(s, d)) err(&e, "LOCK needs a read-modify-write instruction with a memory destination");
    /* REPNE on MOVS/STOS/LODS/INS/OUTS: the i486 runs it as REP, so it is accepted */
    if (s->rep && d->group != G_STR) err(&e, "REP prefixes apply to string instructions only");

    switch (d->group) {
    case G_ALU:    enc_alu(&e, d->ext); break;
    case G_TEST:   enc_test(&e); break;
    case G_MOV:    enc_mov(&e); break;
    case G_LEA:
        if (s->nops != 2 || s->op[0].kind != OP_REG || s->op[0].size == 1 || s->op[1].kind != OP_MEM) { err(&e, "needs reg16/32, [address]"); break; }
        opsize(&e, s->op[0].size); e8(&e, 0x8D); modrm(&e, s->op[0].reg, &s->op[1]);
        break;
    case G_INCDEC: enc_incdec(&e, d->ext); break;
    case G_GRP3:   enc_grp3(&e, d->ext); break;
    case G_IMUL:   enc_imul(&e); break;
    case G_SHIFT:  enc_shift(&e, d->ext); break;
    case G_SHXD:   enc_shxd(&e, d->op); break;
    case G_BT:     enc_bt(&e, d); break;
    case G_BSX:    enc_bsx(&e, d->op); break;
    case G_MOVX:   enc_movx(&e, d->op); break;
    case G_BSWAP:
        if (s->nops != 1 || s->op[0].kind != OP_REG || s->op[0].size != 4) { err(&e, "needs a 32-bit register"); break; }
        e8(&e, 0x0F); e8(&e, 0xC8u + (u32)s->op[0].reg);
        break;
    case G_XCHG:   enc_xchg(&e); break;
    case G_CMPXADD: enc_cmpxadd(&e, d->op); break;
    case G_SETCC:
        if (s->nops != 1 || !is_rm(&s->op[0]) || (s->op[0].size && s->op[0].size != 1)) { err(&e, "needs r/m8"); break; }
        e8(&e, 0x0F); e8(&e, 0x90u + d->op); modrm(&e, 0, &s->op[0]);
        break;
    case G_JCC:
        if (s->nops != 1 || s->op[0].kind != OP_IMM) { err(&e, "needs a target label"); break; }
        branch(&e, &s->op[0], 0x70u + d->op, 0x0F, 0x80u + d->op, 6);
        break;
    case G_JMP:
    case G_CALL:
        if (s->nops != 1) { err(&e, "needs 1 operand"); break; }
        if (s->op[0].kind == OP_FAR) {                  /* far direct: EA / 9A offset32 selector16 */
            e8(&e, d->group == G_JMP ? 0xEA : 0x9A);
            e32(&e, eval(&e, s->op[0].imm, 0)); e16(&e, eval(&e, s->op[0].sel, 0));
            break;
        }
        if (s->op[0].kind == OP_MEM && s->op[0].size == 6) {   /* far indirect: FF /5, FF /3 (FWORD PTR) */
            e8(&e, 0xFF); modrm(&e, d->group == G_JMP ? 5 : 3, &s->op[0]);
            break;
        }
        if (s->op[0].kind == OP_IMM) {
            if (d->group == G_JMP) branch(&e, &s->op[0], 0xEB, 0xE9, 0, 5);
            else { e8(&e, 0xE8); e32(&e, eval(&e, s->op[0].imm, 0) - (s->addr + 5u)); }
        } else if (is_rm(&s->op[0]) && (s->op[0].size == 4 || (s->op[0].kind == OP_MEM && !s->op[0].size))) {
            e8(&e, 0xFF); modrm(&e, d->group == G_JMP ? 4 : 2, &s->op[0]);
        } else err(&e, "indirect target must be a 32-bit register or memory");
        break;
    case G_RET:
        if (s->nops == 0) e8(&e, 0xC3);
        else if (s->nops == 1 && s->op[0].kind == OP_IMM) { e8(&e, 0xC2); e16(&e, eval(&e, s->op[0].imm, 0)); }
        else err(&e, "needs no operand or an imm16");
        break;
    case G_RETF:
        if (s->nops == 0) e8(&e, 0xCB);
        else if (s->nops == 1 && s->op[0].kind == OP_IMM) { e8(&e, 0xCA); e16(&e, eval(&e, s->op[0].imm, 0)); }
        else err(&e, "needs no operand or an imm16");
        break;
    case G_LSEG:                                        /* LDS / LES / LFS / LGS / LSS r32, m48 */
        if (s->nops != 2 || s->op[0].kind != OP_REG || s->op[0].size == 1 || s->op[1].kind != OP_MEM ||
            (s->op[1].size && s->op[1].size != 6)) { err(&e, "needs reg16/32, FWORD memory"); break; }
        opsize(&e, s->op[0].size);
        if (d->flags & F_0F) e8(&e, 0x0F);
        e8(&e, d->op); modrm(&e, s->op[0].reg, &s->op[1]);
        break;
    case G_GRP6:                                        /* LTR / STR / VERR / VERW r/m16 (0F 00 /ext) */
        if (s->nops != 1 || !is_rm(&s->op[0]) || (s->op[0].kind == OP_REG && s->op[0].size == 1) ||
            (s->op[0].kind == OP_MEM && s->op[0].size && s->op[0].size != 2)) { err(&e, "needs a 16/32-bit register or WORD memory"); break; }
        if (d->ext == 1 && s->op[0].kind == OP_REG && s->op[0].size == 2) e8(&e, 0x66);   /* STR r16 */
        e8(&e, 0x0F); e8(&e, 0x00); modrm(&e, d->ext, &s->op[0]);
        break;
    case G_LARLSL:                                      /* LAR / LSL reg, r/m16 (0F 02 / 0F 03) */
        if (s->nops != 2 || s->op[0].kind != OP_REG || s->op[0].size == 1 || !is_rm(&s->op[1]) ||
            (s->op[1].kind == OP_REG && s->op[1].size == 1)) { err(&e, "needs reg16/32, r/m16"); break; }
        opsize(&e, s->op[0].size);
        e8(&e, 0x0F); e8(&e, d->op); modrm(&e, s->op[0].reg, &s->op[1]);
        break;
    case G_ARPL:                                        /* ARPL r/m16, r16 (63 /r) */
        if (s->nops != 2 || !is_rm(&s->op[0]) || s->op[1].kind != OP_REG || s->op[1].size == 1) { err(&e, "needs r/m16, r16"); break; }
        e8(&e, 0x63); modrm(&e, s->op[1].reg, &s->op[0]);
        break;
    case G_LOOP: {
        int defined;
        u32 t;
        s32 rel;
        if (s->nops != 1 || s->op[0].kind != OP_IMM) { err(&e, "needs a target label"); break; }
        t = eval(&e, s->op[0].imm, &defined);
        rel = (s32)(t - (s->addr + 2u));
        if (a->final && (rel < -128 || rel > 127)) err(&e, "target out of range (-128..127 bytes)");
        e8(&e, d->op); e8(&e, (u32)rel);
        break;
    }
    case G_INT: {
        u32 v;
        if (s->nops != 1 || s->op[0].kind != OP_IMM) { err(&e, "needs a vector number"); break; }
        v = eval(&e, s->op[0].imm, 0);
        if (a->final && v > 255) err(&e, "vector must be 0-255");
        if (v == 3) e8(&e, 0xCC); else { e8(&e, 0xCD); e8(&e, v); }
        break;
    }
    case G_ENTER:
        if (s->nops != 2 || s->op[0].kind != OP_IMM || s->op[1].kind != OP_IMM) { err(&e, "needs imm16, imm8"); break; }
        if (a->final && (eval(&e, s->op[0].imm, 0) > 0xFFFF || eval(&e, s->op[1].imm, 0) > 0xFF))
            err(&e, "needs a 16-bit frame size and an 8-bit nesting level");
        e8(&e, 0xC8); e16(&e, eval(&e, s->op[0].imm, 0)); e8(&e, eval(&e, s->op[1].imm, 0));
        break;
    case G_PUSH:   enc_push_pop(&e, 1); break;
    case G_POP:    enc_push_pop(&e, 0); break;
    case G_GRP7:
        if (s->nops != 1 || s->op[0].kind != OP_MEM) { err(&e, "needs a memory operand"); break; }
        e8(&e, 0x0F); e8(&e, 0x01); modrm(&e, d->ext, &s->op[0]);
        break;
    case G_IN:     enc_in_out(&e, 0); break;
    case G_OUT:    enc_in_out(&e, 1); break;
    case G_STR:
        if (s->nops) { err(&e, "string instructions take no operands (use the B/W/D forms)"); break; }
        opsize(&e, d->ext);
        e8(&e, (u32)d->op + (d->ext == 1 ? 0u : 1u));
        break;
    case G_FPU:    enc_fpu(&e, d); break;
    case G_FIX:
        if (s->nops) { err(&e, "takes no operands"); break; }
        if (d->flags & F_16) e8(&e, 0x66);
        if (d->flags & F_0F) e8(&e, 0x0F);
        e8(&e, d->op);
        break;
    default:
        err(&e, "internal: unhandled instruction group");
        break;
    }
    /* the prefixes, in GNU as's order: the segment override, the operand
       size, then LOCK / REP (a WAIT form's FWAIT stays in front: it is an
       instruction of its own). An override naming the operand's default
       segment is dropped, as GNU as drops it. */
    {
        int segp = s->seg, k, at = 0, n = e.n;
        u8 body[32];
        static const u8 seg_byte[6] = { 0x26, 0x2E, 0x36, 0x3E, 0x64, 0x65 };
        for (k = 0; k < s->nops; k++)
            if (s->op[k].kind == OP_MEM && s->op[k].seg >= 0) {
                int def = (s->op[k].base == 4 || s->op[k].base == 5) ? 2 : 3;   /* SS for ESP / EBP, else DS */
                if (s->op[k].seg != def) segp = s->op[k].seg;
            }
        if (n > (int)sizeof(body)) n = (int)sizeof(body);
        memcpy(body, out, (size_t)n);
        e.n = 0;
        if (d->group == G_FPU && (d->flags & F_WT) && n && body[0] == 0x9B) { e8(&e, 0x9B); at = 1; }
        if (segp >= 0) e8(&e, seg_byte[segp]);
        if (at < n && body[at] == 0x66) { e8(&e, 0x66); at++; }
        if (s->lock) e8(&e, 0xF0);
        if (s->rep) e8(&e, (u32)s->rep);
        for (; at < n; at++) e8(&e, body[at]);
    }
    return e.bad && a->final ? 0 : e.n;
}
