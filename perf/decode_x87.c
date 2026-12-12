/* decode_x87.c: the x87's instructions as micro-ops (decode.h), with the
 * stack renamed. Each physical slot holds one of eight value names; ST(i)
 * is the name in slot (top + i) mod 8. A push moves the top down and
 * writes the new top's name, a pop moves it up, and FXCH swaps two slots'
 * names, so the value follows its name and FXCH needs no data movement.
 * Arithmetic reads the control word (rounding, precision), so FLDCW
 * orders what follows it. */
#include "decode_internal.h"

void fp_stack_reset(fp_stack_t *stack) {
    stack->top = 0;
    for (int slot = 0; slot < 8; slot++) stack->slot_value[slot] = slot;
}

/* the register holding ST(i) */
static int st(const fp_stack_t *stack, int i) {
    return REG_FP_VALUE0 + stack->slot_value[(stack->top + i) & 7];
}
/* a push: the register of the new ST(0) */
static int push(fp_stack_t *stack) {
    stack->top = (stack->top - 1) & 7;
    return st(stack, 0);
}
static void pop(fp_stack_t *stack) { stack->top = (stack->top + 1) & 7; }

/* the arithmetic by a ModRM's reg field: FADD FMUL FCOM FCOMP FSUB FSUBR FDIV FDIVR */
static uop_class_t arithmetic_class(int reg) {
    return reg == 1 ? UOP_FP_MUL : reg >= 6 ? UOP_FP_DIV : UOP_FP_ADD;
}
static int is_compare(int reg) { return reg == 2 || reg == 3; }

/* destination = destination op source (a compare writes the status word instead) */
static void arithmetic(insn_t *insn, int reg, int destination, int source) {
    emit(insn, arithmetic_class(reg), destination, source, REG_FP_CONTROL,
         is_compare(reg) ? REG_FP_STATUS : destination, N, N);
}

/* the memory forms (ModRM mod != 3), by the escape byte (0 for D8 to 7 for DF) */
static void memory_form(insn_t *insn, int escape, const modrm_t *rm, fp_stack_t *stack) {
    int reg = rm->reg;
    switch (escape) {
    case 0: case 4:                                             /* real m32, m64: ST(0) op m */
        emit_load(insn, rm, REG_TEMP0);
        arithmetic(insn, reg, st(stack, 0), REG_TEMP0);
        if (reg == 3) pop(stack);
        return;
    case 2: case 6:                                             /* integer m32, m16: converted first */
        emit_load(insn, rm, REG_TEMP0);
        emit(insn, UOP_FP_CONVERT, REG_TEMP0, N, N, REG_TEMP0, N, N);
        arithmetic(insn, reg, st(stack, 0), REG_TEMP0);
        if (reg == 3) pop(stack);
        return;
    }
    /* D9, DB, DD, DF: loads, stores and the environment */
    switch (escape * 8 + reg) {
    case 1*8+0: case 5*8+0: case 3*8+5:                         /* FLD m32, m64, m80 */
        emit_load(insn, rm, REG_TEMP0);
        emit(insn, UOP_FP_MOVE, REG_TEMP0, N, N, push(stack), N, N);
        return;
    case 3*8+0: case 7*8+0: case 7*8+5:                         /* FILD m32, m16, m64 */
        emit_load(insn, rm, REG_TEMP0);
        emit(insn, UOP_FP_CONVERT, REG_TEMP0, N, N, push(stack), N, N);
        return;
    case 1*8+2: case 1*8+3: case 5*8+2: case 5*8+3: case 3*8+7:   /* FST(P) m32, m64, FSTP m80 */
        emit_store(insn, rm, st(stack, 0));
        if (reg != 2) pop(stack);
        return;
    case 3*8+2: case 3*8+3: case 7*8+2: case 7*8+3: case 7*8+7:   /* FIST(P) m32, m16, FISTP m64 */
        emit(insn, UOP_FP_CONVERT, st(stack, 0), REG_FP_CONTROL, N, REG_TEMP0, N, N);
        emit_store(insn, rm, REG_TEMP0);
        if (reg != 2) pop(stack);
        return;
    case 1*8+5:                                                 /* FLDCW */
        emit_load(insn, rm, REG_TEMP0);
        emit(insn, UOP_FP_MOVE, REG_TEMP0, N, N, REG_FP_CONTROL, N, N);
        return;
    case 1*8+7: emit_store(insn, rm, REG_FP_CONTROL); return;   /* FNSTCW */
    case 5*8+7: insn->reads_x87_status = 1; emit_store(insn, rm, REG_FP_STATUS); return;   /* FNSTSW m16 */
    }
    emit_microcode(insn, 40, 1);       /* FLDENV FNSTENV FRSTOR FNSAVE FBLD FBSTP: whole-state images */
}

/* the register forms (mod == 3) */
static void register_form(insn_t *insn, int escape, int reg, int i, fp_stack_t *stack, int fxch_free) {
    switch (escape) {
    case 0:                                                     /* ST(0) = ST(0) op ST(i) */
        arithmetic(insn, reg, st(stack, 0), st(stack, i));
        if (reg == 3) pop(stack);
        return;
    case 4: case 6:                                             /* ST(i) = ST(i) op ST(0), DE pops */
        if (escape == 6 && reg == 3 && i == 1) {                /* FCOMPP */
            arithmetic(insn, 2, st(stack, 0), st(stack, 1)); pop(stack); pop(stack); return;
        }
        arithmetic(insn, reg, st(stack, i), st(stack, 0));
        if (escape == 6 || reg == 3) pop(stack);
        return;
    case 1:
        if (reg == 0) { int source = st(stack, i);              /* FLD ST(i) */
                        emit(insn, UOP_FP_MOVE, source, N, N, push(stack), N, N); return; }
        if (reg == 1) {                                         /* FXCH ST(i): swap the names */
            int top = stack->top & 7, other = (stack->top + i) & 7, name = stack->slot_value[top];
            stack->slot_value[top] = stack->slot_value[other];
            stack->slot_value[other] = name;
            if (!fxch_free) emit(insn, UOP_FP_MOVE, st(stack, 0), st(stack, i), N, st(stack, 0), st(stack, i), N);
            return;
        }
        if (reg == 2) { emit(insn, UOP_ALU, N, N, N, N, N, N); return; }       /* FNOP */
        if (reg == 4) {                                         /* FCHS FABS FTST FXAM */
            if (i <= 1) emit(insn, UOP_FP_MOVE, st(stack, 0), N, N, st(stack, 0), N, N);
            else emit(insn, UOP_FP_ADD, st(stack, 0), N, N, REG_FP_STATUS, N, N);
            return;
        }
        if (reg == 5) { emit(insn, UOP_FP_MOVE, N, N, N, push(stack), N, N); return; }   /* the constants */
        if (reg == 7 && i == 2) {                               /* FSQRT */
            emit(insn, UOP_FP_DIV, st(stack, 0), REG_FP_CONTROL, N, st(stack, 0), N, N); return;
        }
        /* D9 F0-FF: F2XM1 FYL2X FPTAN FPATAN FXTRACT FPREM1 FDECSTP FINCSTP FPREM FYL2XP1 FSINCOS FRNDINT
           FSCALE FSIN FCOS: a long microcode loop on ST(0) and ST(1) */
        {
            int pops = reg == 6 ? (i == 1 || i == 3 || i == 7) : (reg == 7 && i == 1);
            int pushes = reg == 6 ? (i == 2 || i == 4 || i == 6) : (reg == 7 && i == 3);
            int source0 = st(stack, 0), source1 = st(stack, 1);
            if (pops) pop(stack);
            int destination = pushes ? push(stack) : st(stack, 0);
            emit(insn, UOP_FP_LONG, source0, source1, REG_FP_CONTROL, destination, pushes ? st(stack, 1) : N, N);
            return;
        }
    case 5:
        if (reg == 2 || reg == 3) {                             /* FST(P) ST(i) */
            emit(insn, UOP_FP_MOVE, st(stack, 0), N, N, st(stack, i), N, N);
            if (reg == 3) pop(stack);
            return;
        }
        if (reg == 4 || reg == 5) {                             /* FUCOM(P) */
            arithmetic(insn, 2, st(stack, 0), st(stack, i));
            if (reg == 5) pop(stack);
            return;
        }
        emit(insn, UOP_ALU, N, N, N, N, N, N);                  /* FFREE */
        return;
    case 2:
        if (reg == 5 && i == 1) {                               /* FUCOMPP */
            arithmetic(insn, 2, st(stack, 0), st(stack, 1)); pop(stack); pop(stack); return;
        }
        break;
    case 3:
        if (reg == 4 && i == 3) { fp_stack_reset(stack); emit_microcode(insn, 12, 0); return; }   /* FNINIT */
        if (reg == 4 && i == 2) { emit(insn, UOP_ALU, N, N, N, REG_FP_STATUS, N, N); return; }   /* FNCLEX */
        break;
    case 7:
        if (reg == 4 && i == 0) {                               /* FNSTSW AX */
            insn->reads_x87_status = 1;
            emit(insn, UOP_ALU, REG_FP_STATUS, REG_EAX, N, REG_EAX, N, N); return;
        }
        break;
    }
    insn->known = 0;
    emit(insn, UOP_FP_MOVE, N, N, N, N, N, N);
}

void decode_x87(const uint8_t *opcode, insn_t *insn, fp_stack_t *stack, int fxch_free) {
    modrm_t rm;
    parse_modrm(opcode + 1, &rm);
    int escape = opcode[0] - 0xD8;
    if (rm.is_memory) memory_form(insn, escape, &rm, stack);
    else register_form(insn, escape, rm.reg, rm.rm, stack, fxch_free);
}
