/* model.h: HSoC's architectural model, HPro's reference (D1; spec §6): the ISA of spec §2, one
 * instruction at a time. It defines what each instruction does; it knows
 * nothing about clocks or the pipeline. The CPU's RTL is checked against it
 * instruction by instruction, and it is checked against the host x86.
 *
 * Memory and ports are the caller's: the model calls `read`, `write`, `in`
 * and `out` with physical addresses (after segmentation and paging). */
#ifndef MODEL_H
#define MODEL_H
#include <stdint.h>

enum { EAX, ECX, EDX, EBX, ESP, EBP, ESI, EDI };
enum { ES, CS, SS, DS, FS, GS };

/* EFLAGS bits */
#define F_CF   0x0001u
#define F_PF   0x0004u
#define F_AF   0x0010u
#define F_ZF   0x0040u
#define F_SF   0x0080u
#define F_TF   0x0100u
#define F_RF   0x10000u
#define F_IF   0x0200u
#define F_DF   0x0400u
#define F_OF   0x0800u
#define F_IOPL 0x3000u
#define F_ID   0x200000u
#define F_STATUS (F_CF | F_PF | F_AF | F_ZF | F_SF | F_OF)

typedef struct {
    uint16_t selector;
    uint32_t base, limit;           /* the limit in bytes (G applied) */
    uint8_t  type, dpl;             /* the descriptor's type (4 bits) and DPL */
    uint8_t  s, present, big;       /* S, P, D/B */
} segment_t;

/* the x87's whole state, as FNSAVE stores it in 32-bit protected mode
 * (108 bytes): the model runs each x87 instruction on the host from it */
typedef struct __attribute__((packed)) {
    uint16_t control, unused0, status, unused1, tag, unused2;
    uint32_t fip;
    uint16_t fcs, fop;              /* (FOP: the low 11 bits) */
    uint32_t fdp;
    uint16_t fds, unused3;
    uint8_t  st[8][10];             /* ST(0) .. ST(7), 80-bit extended */
} fpu_t;

/* the TLBs (~/HSoC/docs/notes/paging.md: the visible behaviour the RTL shares) */
typedef struct { uint32_t tag, frame; uint8_t valid, u, w, d; } tlb_entry_t;      /* the main TLB's */
typedef struct { uint32_t page, frame; uint8_t valid, u, age; } code_tlb_entry_t; /* the code TLB's */
typedef struct model model_t;
typedef struct {
    void    *context;
    uint32_t (*read)(void *context, uint32_t address, int bytes);          /* bytes: 1, 2 or 4 */
    void     (*write)(void *context, uint32_t address, int bytes, uint32_t value);
    uint32_t (*in)(void *context, uint16_t port, int bytes);
    void     (*out)(void *context, uint16_t port, int bytes, uint32_t value);
    int      (*acknowledge)(void *context);   /* INTR's vector (the two INTA cycles) */
} bus_t;

struct model {
    uint32_t reg[8], eip, eflags;
    segment_t seg[6], tr;
    uint32_t gdt_base, idt_base;
    uint16_t gdt_limit, idt_limit;
    uint32_t cr0, cr2, cr3;
    fpu_t    fpu;
    uint64_t tsc;                   /* the time-stamp counter: instructions retired */
    int      halted, shutdown;
    int      debug_trap;     /* the last step ended in the debug trap after its instruction (single step, data breakpoint) */
    int      intr, nmi;             /* the pins (the caller sets them) */
    int      nmi_pending, nmi_blocked;
    int      shadow;                /* the STI / MOV SS shadow: no event at the next boundary */
    int      ss_shadow;             /* MOV SS / POP SS (not LSS, not STI): no single-step trap at the next
                                       boundary either (PRM 9.3.4) */
    bus_t    bus;
    uint32_t dr[4], dr6, dr7;       /* the debug registers (spec §2, HSoC D66; DR4 and DR5 alias DR6 and DR7) */
    uint32_t testreg[8];            /* the test registers: TR3-TR7 hold what is written (spec §2) */
    tlb_entry_t      tlb[32];       /* 8 sets (linear 14:12) x 4 ways */
    uint8_t          tlb_plru[8];   /* the i486's pseudo-LRU tree, a set */
    code_tlb_entry_t code_tlb[4];   /* true LRU (age 0 the newest) */
    int      fetching;              /* set while the model reads instruction bytes (for a caller's statistics:
                                       tools/cachesim tells code reads from data reads by it) */
};

/* the instruction's outcome, for the trace */
typedef enum { STEP_OK, STEP_EVENT, STEP_HALTED, STEP_SHUTDOWN } step_t;

void   model_reset(model_t *m, uint32_t reset_vector);
step_t model_step(model_t *m);     /* one instruction, or one event's delivery */

#endif
