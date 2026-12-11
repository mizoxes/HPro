/* decode.c: integer instructions as micro-ops (decode.h); the x87 is in
 * decode_x87.c. Every opcode of HSoC's ISA that compiled C uses has its own
 * micro-ops; system and rare instructions are left to microcode
 * (emit_microcode), counted by the decoders, and timed coarsely. */
#include "decode_internal.h"
#include <string.h>

/* ---- the shared builders (decode_internal.h) ---- */

void parse_modrm(const uint8_t *modrm_byte, modrm_t *operand) {
    operand->mod = modrm_byte[0] >> 6;
    operand->reg = (modrm_byte[0] >> 3) & 7;
    operand->rm = modrm_byte[0] & 7;
    operand->is_memory = operand->mod != 3;
    operand->base = operand->index = N;
    if (!operand->is_memory) return;
    if (operand->rm == 4) {                                     /* a SIB byte follows */
        int base = modrm_byte[1] & 7, index = (modrm_byte[1] >> 3) & 7;
        if (index != 4) operand->index = (int8_t)index;
        if (!(base == 5 && operand->mod == 0)) operand->base = (int8_t)base;
    } else if (!(operand->rm == 5 && operand->mod == 0)) {     /* (mod 0, rm 5: an absolute address) */
        operand->base = (int8_t)operand->rm;
    }
}

void emit(insn_t *insn, uop_class_t cls, int source0, int source1, int source2,
          int destination0, int destination1, int destination2) {
    if (insn->uop_count == INSN_MAX_UOPS) return;               /* (no instruction here needs more) */
    uop_t *uop = &insn->uops[insn->uop_count++];
    uop->cls = cls;
    uop->source[0] = (int8_t)source0; uop->source[1] = (int8_t)source1; uop->source[2] = (int8_t)source2;
    uop->destination[0] = (int8_t)destination0; uop->destination[1] = (int8_t)destination1;
    uop->destination[2] = (int8_t)destination2;
}

void emit_load(insn_t *insn, const modrm_t *operand, int destination) {
    emit(insn, UOP_LOAD, operand->base, operand->index, N, destination, N, N);
    insn->has_load = 1;
}

void emit_merging_load(insn_t *insn, const modrm_t *operand, int destination) {
    emit(insn, UOP_LOAD, operand->base, operand->index, destination, destination, N, N);
    insn->has_load = 1;
}

void emit_store(insn_t *insn, const modrm_t *operand, int data) {
    emit(insn, UOP_STORE_ADDRESS, operand->base, operand->index, N, N, N, N);
    emit(insn, UOP_STORE_DATA, data, N, N, N, N, N);
    insn->has_store = 1;
}

void emit_microcode(insn_t *insn, int uops, int serializing) {
    emit(insn, serializing ? UOP_SERIAL : UOP_ALU, N, N, N, N, N, N);
    insn->microcode_uops = uops;
    insn->has_load = insn->has_store = -1;
}

/* ---- integer operations ---- */

/* an operation's register traffic */
typedef struct {
    uop_class_t cls;
    int reads_destination, writes_destination, reads_flags, writes_flags;
} operation_t;

/* ADD OR ADC SBB AND SUB XOR CMP, by the opcode's bits 5:3 */
static const operation_t ARITHMETIC[8] = {
    { UOP_ALU, 1, 1, 0, 1 }, { UOP_ALU, 1, 1, 0, 1 }, { UOP_ALU, 1, 1, 1, 1 }, { UOP_ALU, 1, 1, 1, 1 },
    { UOP_ALU, 1, 1, 0, 1 }, { UOP_ALU, 1, 1, 0, 1 }, { UOP_ALU, 1, 1, 0, 1 }, { UOP_ALU, 1, 0, 0, 1 },
};
static const operation_t MOVE = { UOP_ALU, 0, 1, 0, 0 };
static const operation_t TEST = { UOP_ALU, 1, 0, 0, 1 };

/* a plain move: to or from memory it is the load or the store alone */
static int is_move(operation_t op) {
    return op.cls == UOP_ALU && !op.reads_destination && !op.reads_flags && !op.writes_flags;
}

/* a register by its number at an operand size: AL..BL and AH..BH are parts of EAX..EBX */
static int gpr(int number, int size) { return size == 1 ? (number & 3) : number; }

static modrm_t address_in(int base) {
    modrm_t operand = { 0, 0, 0, 1, (int8_t)base, N };
    return operand;
}

/* an operation between the r/m operand and `other` (a register, or REG_NONE for an immediate): the result
 * to the r/m operand (rm_is_destination) or to the register `other` */
static void operate(insn_t *insn, const modrm_t *rm, int size, int other, int rm_is_destination, operation_t op) {
    int merge = size < 4 && op.writes_destination;              /* a partial write reads the whole register */
    int flags_in = op.reads_flags ? REG_FLAGS : N, flags_out = op.writes_flags ? REG_FLAGS : N;
    if (!rm->is_memory) {
        int rm_reg = gpr(rm->rm, size);
        int destination = rm_is_destination ? rm_reg : other, source = rm_is_destination ? other : rm_reg;
        emit(insn, op.cls, op.reads_destination || merge ? destination : N, source, flags_in,
             op.writes_destination ? destination : N, flags_out, N);
    } else if (rm_is_destination) {
        if (is_move(op)) { emit_store(insn, rm, other); return; }              /* a move to memory */
        emit_load(insn, rm, REG_TEMP0);
        emit(insn, op.cls, REG_TEMP0, other, flags_in, op.writes_destination ? REG_TEMP0 : N, flags_out, N);
        if (op.writes_destination) emit_store(insn, rm, REG_TEMP0);
    } else if (is_move(op)) {                                   /* a load into a register (a narrow one merges) */
        if (merge) emit_merging_load(insn, rm, other);
        else emit_load(insn, rm, other);
    } else {
        emit_load(insn, rm, REG_TEMP0);
        emit(insn, op.cls, op.reads_destination || merge ? other : N, REG_TEMP0, flags_in,
             op.writes_destination ? other : N, flags_out, N);
    }
}

static void push(insn_t *insn, int data) {
    emit(insn, UOP_STORE_ADDRESS, REG_ESP, N, N, N, N, N);
    emit(insn, UOP_STORE_DATA, data, N, N, N, N, N);
    emit(insn, UOP_ALU, REG_ESP, N, N, REG_ESP, N, N);
    insn->has_store = 1;
}

static void pop(insn_t *insn, int destination) {
    modrm_t top = address_in(REG_ESP);
    emit_load(insn, &top, destination);
    emit(insn, UOP_ALU, REG_ESP, N, N, REG_ESP, N, N);
}

static void branch(insn_t *insn, branch_kind_t kind, int source0, int source1) {
    emit(insn, UOP_BRANCH, source0, source1, N, N, N, N);
    insn->branch = kind;
}

/* a direct branch: its displacement is the instruction's last 1 or 4 bytes */
static void direct_branch(insn_t *insn, branch_kind_t kind, int source0, int source1, const uint8_t *end, int size) {
    branch(insn, kind, source0, source1);
    insn->displacement = size == 1 ? (int8_t)end[-1]
                                   : (int32_t)((uint32_t)end[-4] | (uint32_t)end[-3] << 8 | (uint32_t)end[-2] << 16 | (uint32_t)end[-1] << 24);
}

/* one element of a string instruction (A4-AF), and ECX's step under REP */
static void string_element(insn_t *insn, int opcode, int repeated) {
    modrm_t source = address_in(REG_ESI), destination = address_in(REG_EDI);
    switch (opcode & ~1) {
    case 0xA4: emit_load(insn, &source, REG_TEMP0); emit_store(insn, &destination, REG_TEMP0);
               emit(insn, UOP_ALU, REG_ESI, N, N, REG_ESI, N, N); emit(insn, UOP_ALU, REG_EDI, N, N, REG_EDI, N, N); break;
    case 0xA6: emit_load(insn, &source, REG_TEMP0); emit_load(insn, &destination, REG_TEMP1);
               emit(insn, UOP_ALU, REG_TEMP0, REG_TEMP1, N, REG_FLAGS, N, N);
               emit(insn, UOP_ALU, REG_ESI, N, N, REG_ESI, N, N); emit(insn, UOP_ALU, REG_EDI, N, N, REG_EDI, N, N); break;
    case 0xAA: emit_store(insn, &destination, REG_EAX); emit(insn, UOP_ALU, REG_EDI, N, N, REG_EDI, N, N); break;
    case 0xAC: emit_load(insn, &source, REG_TEMP0); emit(insn, UOP_ALU, REG_EAX, REG_TEMP0, N, REG_EAX, N, N);
               emit(insn, UOP_ALU, REG_ESI, N, N, REG_ESI, N, N); break;
    case 0xAE: emit_load(insn, &destination, REG_TEMP0); emit(insn, UOP_ALU, REG_EAX, REG_TEMP0, N, REG_FLAGS, N, N);
               emit(insn, UOP_ALU, REG_EDI, N, N, REG_EDI, N, N); break;
    }
    if (repeated) { emit(insn, UOP_ALU, REG_ECX, N, N, REG_ECX, N, N); insn->repeated = 1; }
}

/* group 3 (F6, F7): TEST, NOT, NEG, MUL, IMUL, DIV, IDIV on r/m */
static void group3(insn_t *insn, const modrm_t *rm, int size) {
    int high = size == 1 ? N : REG_EDX;                         /* (8-bit forms use AX alone) */
    int operand = rm->is_memory ? REG_TEMP0 : gpr(rm->rm, size);
    switch (rm->reg) {
    case 0: case 1: operate(insn, rm, size, N, 1, TEST); return;
    case 2: operate(insn, rm, size, N, 1, (operation_t){ UOP_ALU, 1, 1, 0, 0 }); return;   /* NOT */
    case 3: operate(insn, rm, size, N, 1, ARITHMETIC[5]); return;                        /* NEG */
    }
    if (rm->is_memory) emit_load(insn, rm, REG_TEMP0);
    if (rm->reg <= 5) emit(insn, UOP_IMUL, REG_EAX, operand, N, REG_EAX, high, REG_FLAGS);
    else              emit(insn, UOP_DIV, REG_EAX, high, operand, REG_EAX, high, REG_FLAGS);
}

/* the two-byte opcodes (0F xx) */
static void decode_0f(const uint8_t *opcode, const uint8_t *end, insn_t *insn, int size) {
    int op = opcode[1];
    modrm_t rm;
    parse_modrm(opcode + 2, &rm);
    int reg = gpr(rm.reg, size);
    if (op >= 0x80 && op <= 0x8F) { direct_branch(insn, BRANCH_CONDITIONAL, REG_FLAGS, N, end, 4); return; }   /* Jcc rel32 */
    if (op >= 0x90 && op <= 0x9F) {                                                           /* SETcc */
        if (rm.is_memory) { emit(insn, UOP_ALU, REG_FLAGS, N, N, REG_TEMP0, N, N); emit_store(insn, &rm, REG_TEMP0); }
        else emit(insn, UOP_ALU, REG_FLAGS, gpr(rm.rm, 1), N, gpr(rm.rm, 1), N, N);
        return;
    }
    if (op >= 0xC8) { emit(insn, UOP_ALU, op & 7, N, N, op & 7, N, N); return; }              /* BSWAP */
    switch (op) {
    case 0xAF: operate(insn, &rm, size, reg, 0, (operation_t){ UOP_IMUL, 1, 1, 0, 1 }); return;   /* IMUL r, r/m */
    case 0xB6: case 0xBE: case 0xB7: case 0xBF:                         /* MOVZX, MOVSX: a whole register written */
        if (rm.is_memory) emit_load(insn, &rm, reg);                     /* (the load extends) */
        else emit(insn, UOP_ALU, gpr(rm.rm, (op & 1) ? 2 : 1), N, N, reg, N, N);
        return;
    case 0xA3: case 0xBA: operate(insn, &rm, size, op == 0xBA ? N : reg, 1, TEST); return;      /* BT (and BT* imm) */
    case 0xAB: case 0xB3: case 0xBB:                                                           /* BTS BTR BTC */
        operate(insn, &rm, size, reg, 1, (operation_t){ UOP_ALU, 1, 1, 0, 1 }); return;
    case 0xBC: case 0xBD: operate(insn, &rm, size, reg, 0, (operation_t){ UOP_ALU, 0, 1, 0, 1 }); return;   /* BSF BSR */
    case 0xA4: case 0xAC: operate(insn, &rm, size, reg, 1, (operation_t){ UOP_SHIFT, 1, 1, 0, 1 }); return; /* SHLD/SHRD imm */
    case 0xA5: case 0xAD:                                                                      /* SHLD/SHRD CL */
        if (rm.is_memory) { emit_load(insn, &rm, REG_TEMP0);
                            emit(insn, UOP_SHIFT, REG_TEMP0, reg, REG_ECX, REG_TEMP0, REG_FLAGS, N); emit_store(insn, &rm, REG_TEMP0); }
        else emit(insn, UOP_SHIFT, gpr(rm.rm, size), reg, REG_ECX, gpr(rm.rm, size), REG_FLAGS, N);
        return;
    case 0xB0: case 0xB1: case 0xC0: case 0xC1:                                                /* CMPXCHG, XADD */
        operate(insn, &rm, size, reg, 1, ARITHMETIC[0]); insn->microcode_uops = 4; return;
    case 0x31: emit_microcode(insn, 8, 0); return;                                             /* RDTSC */
    }
    emit_microcode(insn, 16, 1);       /* system: LGDT, MOV CRn/DRn/TRn, INVLPG, CPUID, segment pushes ... */
}

void decode(const uint8_t *bytes, int length, fp_stack_t *stack, int fxch_free, insn_t *insn) {
    memset(insn, 0, sizeof *insn);
    insn->known = 1;
    int k = 0, size = 4, repeated = 0;
    for (; k < length - 1; k++) {                               /* prefixes */
        uint8_t b = bytes[k];
        if (b == 0x66) size = 2;
        else if (b == 0xF2 || b == 0xF3) repeated = 1;
        else if (!(b == 0xF0 || b == 0x26 || b == 0x2E || b == 0x36 || b == 0x3E || b == 0x64 || b == 0x65)) break;
    }
    const uint8_t *opcode = bytes + k, *end = bytes + length;
    int op = opcode[0], byte_size = (op & 1) ? size : 1;        /* (bit 0 picks byte or full size in most groups) */
    modrm_t rm;
    parse_modrm(opcode + 1, &rm);                               /* (meaningful only for opcodes with a ModRM) */
    if (op < 0x40 && (op & 7) < 6) {                            /* ADD OR ADC SBB AND SUB XOR CMP */
        operation_t arithmetic = ARITHMETIC[op >> 3];
        switch (op & 7) {
        case 0: case 1: operate(insn, &rm, byte_size, gpr(rm.reg, byte_size), 1, arithmetic); return;
        case 2: case 3: operate(insn, &rm, byte_size, gpr(rm.reg, byte_size), 0, arithmetic); return;
        default: {                                              /* AL/EAX, immediate */
            modrm_t accumulator = { 3, 0, REG_EAX, 0, N, N };
            operate(insn, &accumulator, byte_size, N, 1, arithmetic); return; }
        }
    }
    if (op >= 0x40 && op <= 0x4F) { emit(insn, UOP_ALU, op & 7, REG_FLAGS, N, op & 7, REG_FLAGS, N); return; }  /* INC/DEC r */
    if (op >= 0x50 && op <= 0x57) { push(insn, op & 7); return; }
    if (op >= 0x58 && op <= 0x5F) { pop(insn, op & 7); return; }
    if (op >= 0x70 && op <= 0x7F) { direct_branch(insn, BRANCH_CONDITIONAL, REG_FLAGS, N, end, 1); return; }
    if (op >= 0x91 && op <= 0x97) {                                                       /* XCHG EAX, r */
        emit(insn, UOP_ALU, REG_EAX, N, N, REG_TEMP0, N, N); emit(insn, UOP_ALU, op & 7, N, N, REG_EAX, N, N);
        emit(insn, UOP_ALU, REG_TEMP0, N, N, op & 7, N, N); return;
    }
    if (op >= 0xB0 && op <= 0xB7) { emit(insn, UOP_ALU, op & 3, N, N, op & 3, N, N); return; }   /* MOV r8, imm (a merge) */
    if (op >= 0xB8 && op <= 0xBF) { emit(insn, UOP_ALU, size < 4 ? (op & 7) : N, N, N, op & 7, N, N); return; }
    if (op >= 0xA4 && op <= 0xAF && op != 0xA8 && op != 0xA9) { string_element(insn, op, repeated); return; }
    if (op >= 0xD8 && op <= 0xDF) { decode_x87(opcode, insn, stack, fxch_free); return; }
    switch (op) {
    case 0x0F: decode_0f(opcode, end, insn, size); return;
    case 0x68: case 0x6A: push(insn, N); return;                                          /* PUSH imm */
    case 0x69: case 0x6B: operate(insn, &rm, size, gpr(rm.reg, size), 0, (operation_t){ UOP_IMUL, 0, 1, 0, 1 }); return;
    case 0x80: case 0x81: case 0x83: operate(insn, &rm, op == 0x80 ? 1 : size, N, 1, ARITHMETIC[rm.reg]); return;
    case 0x84: case 0x85: operate(insn, &rm, byte_size, gpr(rm.reg, byte_size), 1, TEST); return;
    case 0x86: case 0x87:                                                                 /* XCHG r/m, r */
        if (rm.is_memory) { emit_load(insn, &rm, REG_TEMP0); emit_store(insn, &rm, gpr(rm.reg, byte_size));
                            emit(insn, UOP_SERIAL, REG_TEMP0, N, N, gpr(rm.reg, byte_size), N, N); return; }   /* (locked) */
        emit(insn, UOP_ALU, gpr(rm.rm, byte_size), N, N, REG_TEMP0, N, N);
        emit(insn, UOP_ALU, gpr(rm.reg, byte_size), N, N, gpr(rm.rm, byte_size), N, N);
        emit(insn, UOP_ALU, REG_TEMP0, N, N, gpr(rm.reg, byte_size), N, N); return;
    case 0x88: case 0x89: operate(insn, &rm, byte_size, gpr(rm.reg, byte_size), 1, MOVE); return;
    case 0x8A: case 0x8B: operate(insn, &rm, byte_size, gpr(rm.reg, byte_size), 0, MOVE); return;
    case 0x8D: emit(insn, UOP_LEA, rm.base, rm.index, size < 4 ? rm.reg : N, rm.reg, N, N); return;
    case 0x8F: pop(insn, REG_TEMP0); emit_store(insn, &rm, REG_TEMP0); return;            /* POP m */
    case 0x90: emit(insn, UOP_ALU, N, N, N, N, N, N); return;                             /* NOP */
    case 0x98: emit(insn, UOP_ALU, REG_EAX, N, N, REG_EAX, N, N); return;                 /* CWDE */
    case 0x99: emit(insn, UOP_ALU, REG_EAX, N, N, REG_EDX, N, N); return;                 /* CDQ */
    case 0x9B: emit(insn, UOP_ALU, N, N, N, N, N, N); return;                             /* WAIT */
    case 0x9C: push(insn, REG_FLAGS); return;                                             /* PUSHF */
    case 0x9D: pop(insn, REG_TEMP0); emit(insn, UOP_SERIAL, REG_TEMP0, N, N, REG_FLAGS, N, N); return;   /* POPF */
    case 0x9E: emit(insn, UOP_ALU, REG_EAX, REG_FLAGS, N, REG_FLAGS, N, N); return;       /* SAHF */
    case 0x9F: emit(insn, UOP_ALU, REG_EAX, REG_FLAGS, N, REG_EAX, N, N); return;         /* LAHF */
    case 0xA0: case 0xA1: { modrm_t absolute = address_in(N);                             /* MOV AL/EAX, moffs */
        operate(insn, &absolute, byte_size, REG_EAX, 0, MOVE); return; }
    case 0xA2: case 0xA3: { modrm_t absolute = address_in(N); emit_store(insn, &absolute, REG_EAX); return; }
    case 0xA8: case 0xA9: emit(insn, UOP_ALU, REG_EAX, N, N, REG_FLAGS, N, N); return;    /* TEST AL/EAX, imm */
    case 0xC0: case 0xC1: case 0xD0: case 0xD1: case 0xD2: case 0xD3: {                    /* shifts and rotates */
        int by_cl = op >= 0xD2, rotate_through_carry = rm.reg == 2 || rm.reg == 3;
        operate(insn, &rm, byte_size, by_cl ? REG_ECX : N, 1,
                (operation_t){ UOP_SHIFT, 1, 1, by_cl || rotate_through_carry, 1 });     /* (a count of 0 keeps the flags) */
        return; }
    case 0xC2: case 0xC3: pop(insn, REG_TEMP0); branch(insn, BRANCH_RETURN, REG_TEMP0, N); return;     /* RET */
    case 0xC6: case 0xC7: operate(insn, &rm, byte_size, N, 1, MOVE); return;              /* MOV r/m, imm */
    case 0xC9: emit(insn, UOP_ALU, REG_EBP, N, N, REG_ESP, N, N); pop(insn, REG_EBP); return;          /* LEAVE */
    case 0xD7: { modrm_t table = address_in(REG_EBX); table.index = REG_TEMP0;            /* XLAT: AL's index, */
        emit(insn, UOP_ALU, REG_EAX, N, N, REG_TEMP0, N, N);                              /* the load into AL */
        emit_merging_load(insn, &table, REG_EAX); return; }
    case 0xE0: case 0xE1: case 0xE2:                                                      /* LOOPNE, LOOPE, LOOP */
        emit(insn, UOP_ALU, REG_ECX, N, N, REG_ECX, N, N);
        direct_branch(insn, BRANCH_CONDITIONAL, REG_ECX, op == 0xE2 ? N : REG_FLAGS, end, 1); return;
    case 0xE3: direct_branch(insn, BRANCH_CONDITIONAL, REG_ECX, N, end, 1); return;       /* JECXZ */
    case 0xE8: push(insn, N); direct_branch(insn, BRANCH_CALL, N, N, end, 4); return;     /* CALL rel32 */
    case 0xE9: case 0xEB: direct_branch(insn, BRANCH_JUMP, N, N, end, op == 0xE9 ? 4 : 1); return;
    case 0xF5: case 0xF8: case 0xF9: case 0xFC: case 0xFD:                                /* CMC CLC STC CLD STD */
        emit(insn, UOP_ALU, REG_FLAGS, N, N, REG_FLAGS, N, N); return;
    case 0xF6: case 0xF7: group3(insn, &rm, byte_size); return;
    case 0xFE: case 0xFF:
        switch (rm.reg) {
        case 0: case 1: operate(insn, &rm, byte_size, N, 1, (operation_t){ UOP_ALU, 1, 1, 1, 1 }); return;   /* INC/DEC */
        case 2: case 4: {                                                                  /* CALL/JMP r/m */
            int target = rm.is_memory ? REG_TEMP1 : rm.rm;
            if (rm.is_memory) emit_load(insn, &rm, REG_TEMP1);
            if (rm.reg == 2) { push(insn, N); branch(insn, BRANCH_CALL_INDIRECT, target, N); }
            else branch(insn, BRANCH_JUMP_INDIRECT, target, N);
            return; }
        case 6: if (rm.is_memory) { emit_load(insn, &rm, REG_TEMP0); push(insn, REG_TEMP0); }   /* PUSH r/m */
                else push(insn, rm.rm);
                return;
        }
        break;
    case 0xC8: emit_microcode(insn, 12, 0); return;                                       /* ENTER */
    case 0x60: case 0x61: emit_microcode(insn, 10, 0); return;                            /* PUSHA, POPA */
    case 0xE4: case 0xE5: case 0xE6: case 0xE7: case 0xEC: case 0xED: case 0xEE: case 0xEF:   /* IN, OUT */
    case 0x6C: case 0x6D: case 0x6E: case 0x6F:                                          /* INS, OUTS */
    case 0xF4: case 0xFA: case 0xFB:                                                     /* HLT CLI STI */
    case 0x8C: case 0x8E: case 0xCA: case 0xCB: case 0xCC: case 0xCD: case 0xCE: case 0xCF: case 0xEA:
    case 0x06: case 0x07: case 0x0E: case 0x16: case 0x17: case 0x1E: case 0x1F:
        emit_microcode(insn, 16, 1); return;          /* I/O, segment registers, far transfers, interrupts */
    }
    insn->known = 0;
    emit(insn, UOP_ALU, N, N, N, N, N, N);
}

const char *uop_class_name(uop_class_t cls) {
    static const char *names[UOP_CLASS_COUNT] = {
        "alu", "shift", "lea", "branch", "imul", "div", "load", "store_address", "store_data",
        "fp_add", "fp_mul", "fp_div", "fp_move", "fp_convert", "fp_long", "serial" };
    return cls < UOP_CLASS_COUNT ? names[cls] : "?";
}
