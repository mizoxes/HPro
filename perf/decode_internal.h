/* decode_internal.h: what decode.c (integer instructions) and decode_x87.c
 * (the x87) share: the ModRM operand and the micro-op builders. */
#ifndef DECODE_INTERNAL_H
#define DECODE_INTERNAL_H
#include "decode.h"

#define N REG_NONE

/* a ModRM byte's operand: a register, or memory with its address registers */
typedef struct {
    int    mod, reg, rm;            /* the three fields */
    int    is_memory;               /* mod != 3 */
    int8_t base, index;             /* the address's registers (REG_NONE where absent) */
} modrm_t;

void parse_modrm(const uint8_t *modrm_byte, modrm_t *operand);

/* appends a micro-op */
void emit(insn_t *insn, uop_class_t cls, int source0, int source1, int source2,
          int destination0, int destination1, int destination2);
/* a load of the operand's memory into a register */
void emit_load(insn_t *insn, const modrm_t *operand, int destination);
/* a load into a register narrower than a dword: it merges into the register's old value (HPro's), so the
 * register is also a source */
void emit_merging_load(insn_t *insn, const modrm_t *operand, int destination);
/* a store of a register to the operand's memory (address, then data) */
void emit_store(insn_t *insn, const modrm_t *operand, int data);
/* an instruction left to microcode: one micro-op stands for it; the decoders see `uops` */
void emit_microcode(insn_t *insn, int uops, int serializing);

void decode_x87(const uint8_t *opcode, insn_t *insn, fp_stack_t *stack, int fxch_free);

#endif
