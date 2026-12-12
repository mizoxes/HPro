/* decode.h: one traced x86 instruction as micro-ops, for the performance
 * model (docs/notes/perf_model.md).
 *
 * The split follows the Pentium Pro's (D3: Agner Fog's table until 242816
 * arrives): a load, the operation, a store address and a store data
 * micro-op where the instruction has them. Registers are renamed whole:
 * a write to AL, AH or AX also reads the old EAX (a merge), and the status
 * flags are one register (INC and DEC, which keep CF, read it). The x87
 * stack is renamed: the decoder keeps which of eight value names each
 * stack slot holds, so FXCH only swaps two names and can cost no
 * micro-op. Addresses are not decoded: the trace gives each access. */
#ifndef DECODE_H
#define DECODE_H
#include <stdint.h>

/* the renamed registers: what a micro-op reads and writes */
enum {
    REG_EAX, REG_ECX, REG_EDX, REG_EBX, REG_ESP, REG_EBP, REG_ESI, REG_EDI,
    REG_FLAGS,                      /* the status flags, one register */
    REG_FP_VALUE0,                  /* the eight x87 value names (REG_FP_VALUE0 + 0..7) */
    REG_FP_STATUS = REG_FP_VALUE0 + 8,   /* the condition codes FCOM writes and FNSTSW reads */
    REG_FP_CONTROL,                 /* the control word (rounding and precision) */
    REG_TEMP0,                      /* temporaries between one instruction's micro-ops */
    REG_TEMP1,
    REG_COUNT,
    REG_NONE = -1
};

/* what a micro-op does: picks its port and latency (config.h) */
typedef enum {
    UOP_ALU,                        /* add, logic, move, compare, set, extend */
    UOP_SHIFT,                      /* shifts and rotates */
    UOP_LEA,                        /* address arithmetic into a register */
    UOP_BRANCH,                     /* every jump, call and return */
    UOP_IMUL,                       /* integer multiply */
    UOP_DIV,                        /* integer divide (not pipelined) */
    UOP_LOAD,                       /* a load: the instruction's read accesses */
    UOP_STORE_ADDRESS,              /* a store's address: the instruction's write accesses */
    UOP_STORE_DATA,                 /* a store's data */
    UOP_FP_ADD,                     /* FADD, FSUB, FCOM and other adder work */
    UOP_FP_MUL,                     /* FMUL */
    UOP_FP_DIV,                     /* FDIV, FSQRT (not pipelined) */
    UOP_FP_MOVE,                    /* FLD ST(i), FST ST(i), constants, FXCH when not free */
    UOP_FP_CONVERT,                 /* integer to real and back (FILD, FIST) */
    UOP_FP_LONG,                    /* transcendentals, FPREM, FRNDINT, FSCALE: microcode loops */
    UOP_SERIAL,                     /* waits for everything older to retire (I/O, system) */
    UOP_CLASS_COUNT
} uop_class_t;

typedef enum {
    BRANCH_NONE,
    BRANCH_CONDITIONAL,             /* Jcc, JECXZ, LOOP */
    BRANCH_JUMP,                    /* JMP to a target in the instruction */
    BRANCH_JUMP_INDIRECT,           /* JMP r/m */
    BRANCH_CALL,                    /* CALL to a target in the instruction */
    BRANCH_CALL_INDIRECT,           /* CALL r/m */
    BRANCH_RETURN,                  /* RET */
} branch_kind_t;

enum { UOP_SOURCES = 3, UOP_DESTINATIONS = 3, INSN_MAX_UOPS = 12 };

typedef struct {
    uop_class_t cls;
    int8_t      source[UOP_SOURCES];             /* REG_* or REG_NONE */
    int8_t      destination[UOP_DESTINATIONS];
} uop_t;

typedef struct {
    uop_t         uops[INSN_MAX_UOPS];
    int           uop_count;
    int           microcode_uops;   /* the micro-op count the decoders see (more than uop_count for
                                       rare instructions modelled by fewer micro-ops; 0: uop_count) */
    branch_kind_t branch;
    int32_t       displacement;     /* a direct branch's target, from the next instruction's address */
    int           repeated;         /* a REP string element */
    int           has_load, has_store;   /* the decoder's expectation, checked against the trace
                                            (-1: not checked, a microcoded instruction) */
    int           known;            /* 0: an opcode the decoder doesn't know (one ALU micro-op) */
    int           reads_x87_status; /* FNSTSW: reads the status word, whose exception flags older x87
                                       instructions set as they retire (config's status_waits) */
} insn_t;

/* the x87 stack's renaming state, carried from instruction to instruction */
typedef struct {
    int top;                        /* the stack top, 0..7 */
    int slot_value[8];              /* the value name each physical slot holds (0..7) */
} fp_stack_t;

void fp_stack_reset(fp_stack_t *stack);

/* decodes an instruction (its bytes from the trace); fxch_free: FXCH costs no micro-op */
void decode(const uint8_t *bytes, int length, fp_stack_t *stack, int fxch_free, insn_t *insn);

const char *uop_class_name(uop_class_t cls);

#endif
