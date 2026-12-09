/* internal.h: the model's shared definitions (not for its callers).
 *
 * Precise faults by construction: an instruction's memory writes go to a
 * log and reach the bus only when the instruction completes; its register
 * writes are undone from a copy taken at its start. A fault anywhere
 * (fault() longjmps back to model_step) therefore leaves the state as it was
 * before the instruction, and the event is delivered from there. */
#ifndef INTERNAL_H
#define INTERNAL_H
#include "model.h"
#include <setjmp.h>

/* exception vectors */
enum { V_DE = 0, V_DB = 1, V_NMI = 2, V_BP = 3, V_OF = 4, V_UD = 6, V_NM = 7, V_DF = 8,
       V_TS = 10, V_NP = 11, V_SS = 12, V_GP = 13, V_PF = 14, V_MF = 16 };

/* the instruction being executed */
typedef struct {
    uint32_t start;              /* EIP of its first byte (its first prefix) */
    int      opsize16;           /* a 66h prefix */
    int      seg;                /* the segment override, or -1 */
    int      rep;                /* 0, 0xF3 (REP / REPE) or 0xF2 (REPNE) */
    int      lock;
    /* ModRM */
    int      has_modrm, mod, reg, rm;
    int      is_mem;             /* the r/m operand is in memory ... */
    int      mseg;               /* ... in this segment (the default or the override) ... */
    uint32_t moffset;            /* ... at this offset */
} insn_t;

/* the instruction's write log: an instruction's (or an event delivery's) stores, committed at its end, discarded
 * at a fault (the registers are restored too, PRM 9.2), with two exceptions (HSoC D84): an instruction that sets
 * keep_stores (PUSHA, SGDT/SIDT, the x87's multi-dword stores and images) commits the stores before the faulting
 * one, and a descriptor's accessed-bit write, a locked read-modify-write, bypasses the log (linear_write_now) */
#define LOG_MAX 128      /* bytes an instruction may write: FNSAVE's image is 108 */
typedef struct { uint32_t address; uint8_t value; } log_entry_t;

typedef struct {
    model_t    *m;
    insn_t      i;
    jmp_buf     fault_jump;
    int         fault_vector, fault_has_code;
    uint32_t    fault_code;
    log_entry_t log[LOG_MAX];
    int         logged;
    int         delivering;      /* 0, or the class of the event being delivered (for #DF) */
    int         rf_frame;        /* the event delivered is a fault: RF set in its pushed EFLAGS (PRM 11.3.1.1) */
    int         rf_loaded;       /* IRET or POPF loaded RF: it isn't cleared at this instruction's end */
    unsigned    data_bp;         /* the data breakpoints this instruction's accesses matched (B0-B3) */
    int         gd_fault;        /* a debug register access with GD set: BD set and GD cleared survive the fault */
    int         keep_stores;     /* HSoC D84: a fault keeps the stores made before it (PUSHA, SGDT/SIDT, the x87's
                                    multi-dword stores and images); registers are still restored */
} ctx_t;

/* faults: vector, error code (or -1 for none) */
__attribute__((noreturn)) void fault(ctx_t *c, int vector, int32_t code);
#define GP(c, code) fault((c), V_GP, (code))
#define UD(c) fault((c), V_UD, -1)

/* memory (mem.c): every access through a segment and paging */
enum { ACC_READ, ACC_WRITE, ACC_FETCH };
uint32_t mem_read(ctx_t *c, int seg, uint32_t offset, int bytes);
void     mem_write(ctx_t *c, int seg, uint32_t offset, int bytes, uint32_t value);
uint32_t fetch(ctx_t *c, int bytes);                          /* at CS:EIP, moves EIP */
uint32_t linear_read(ctx_t *c, uint32_t linear, int bytes, int supervisor);   /* tables: no segment */
unsigned breakpoints(const model_t *m, uint32_t linear, int bytes, int kind);  /* kind 0 code, 1 write, 3 read */
tlb_entry_t *tlb_lookup(model_t *m, uint32_t linear);         /* the main TLB: a hit (its tree touched), or 0 */
tlb_entry_t *tlb_insert(model_t *m, uint32_t linear);         /* the main TLB: the entry a walk fills (touched) */
void     tlb_flush(model_t *m);                               /* a CR3 write: both TLBs */
void     tlb_drop(model_t *m, uint32_t linear);               /* INVLPG: the page from both TLBs */
void     tlb_keep(model_t *dst, const model_t *src);          /* a fault's undo keeps the TLBs as they are */
void     linear_write(ctx_t *c, uint32_t linear, int bytes, uint32_t value, int supervisor);
void     linear_write_now(ctx_t *c, uint32_t linear, int bytes, uint32_t value, int supervisor);
void     log_commit(ctx_t *c);
int      cpl(const model_t *m);

/* operands (exec.c) */
uint32_t reg_get(model_t *m, int r, int bytes);               /* bytes 1: AL..BH by number */
void     reg_set(model_t *m, int r, int bytes, uint32_t v);

/* ALU (alu.c): the result and the status flags */
uint32_t alu(model_t *m, int op, uint32_t a, uint32_t b, int bytes);   /* op: ADD OR ADC SBB AND SUB XOR CMP */
uint32_t shift(model_t *m, int op, uint32_t a, unsigned count, int bytes);   /* op: ROL ROR RCL RCR SHL SHR SAL SAR */
uint32_t inc_dec(model_t *m, uint32_t a, int bytes, int dec);
int      mul_div(model_t *m, int op, uint32_t src, int bytes);   /* MUL IMUL DIV IDIV: 1 for #DE */
uint32_t bit_op(model_t *m, int op, uint32_t value, int bit);   /* BT BTS BTR BTC */
int      bit_scan(model_t *m, int reverse, uint32_t source, uint32_t *index);   /* BSF BSR */
void     mul_flags(model_t *m, uint32_t r, int bytes, int overflow);
uint32_t double_shift(model_t *m, int right, uint32_t a, uint32_t b, unsigned count, int bytes);   /* SHLD, SHRD */
void     set_szp(model_t *m, uint32_t r, int bytes);
uint32_t mask_of(int bytes);
uint32_t sign_of(int bytes);
int      condition(const model_t *m, int cc);

/* the system (system.c) */
void load_segment(ctx_t *c, int sreg, uint16_t selector);
void far_transfer(ctx_t *c, uint16_t selector, uint32_t offset, int call);
void far_return(ctx_t *c, uint16_t pop_bytes);
void interrupt(ctx_t *c, int vector, int software, int has_code, uint32_t code, int external);
void iret(ctx_t *c);
void load_tr(ctx_t *c, uint16_t selector);
uint32_t lar_lsl(ctx_t *c, uint16_t selector, int lsl, int *ok);
int  verify(ctx_t *c, uint16_t selector, int write);
void push(ctx_t *c, uint32_t v, int bytes);
uint32_t pop(ctx_t *c, int bytes);

/* the decoder's ModRM and SIB (exec.c), for the x87's memory forms */
void decode_modrm(ctx_t *c);

/* the x87 (fpu.c): an ESC instruction */
void fpu_exec(ctx_t *c, int opcode);
void fpu_wait(ctx_t *c);
void fpu_reset(fpu_t *f);

#endif
