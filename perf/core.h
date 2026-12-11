/* core.h: the out-of-order timing model (docs/notes/perf_model.md).
 *
 * The trace's instructions are taken one at a time, in program order, and
 * each micro-op is given the clocks of its life: fetched, decoded,
 * renamed (an ROB, scheduler and queue entry), issued (its sources ready
 * and a port free), done, retired, and for a store written to the cache.
 * Each clock depends only on older micro-ops' clocks and on the shared
 * resources (ports, the bus) booked so far, so one pass gives the time a
 * machine with these sizes would take. What it doesn't model: wrong-path
 * work (a mispredict only delays the next fetch), and caches and the
 * predictor see the accesses in program order. */
#ifndef CORE_H
#define CORE_H
#include "../tools/trace/trace.h"
#include "cache.h"
#include "calendar.h"
#include "config.h"
#include "memory.h"
#include "predict.h"

/* what held rename: the clocks it moved on by are charged to one of these */
typedef enum {
    WAIT_FRONT_END,                 /* the micro-op not decoded yet (fetch, decode, mispredicts) */
    WAIT_ROB, WAIT_SCHEDULER, WAIT_LOAD_QUEUE, WAIT_STORE_QUEUE,
    WAIT_RENAME_WIDTH,
    WAIT_COUNT
} wait_cause_t;

/* an in-order stage that takes `width` items a clock */
typedef struct {
    uint64_t clock;
    int      used;                  /* items taken in `clock` */
} stage_t;

/* the last `size` times of an in-order resource (when each entry was freed) */
typedef struct {
    uint64_t *times;
    int       size;
    uint64_t  count;
} ring_t;

/* a scheduler: its entries are freed at issue, not in order, so it is a min-heap of their issue clocks */
typedef struct {
    uint64_t *heap;
    int       count, capacity;
} scheduler_t;

/* a store in the store queue, for forwarding to younger loads */
typedef struct {
    uint32_t address;
    int      bytes;
    uint64_t data_ready;            /* its data micro-op's result */
    uint64_t written;               /* the clock it leaves the queue for the cache */
} queued_store_t;

typedef struct {
    config_t     config;
    fp_stack_t   fp_stack;
    predictor_t  predictor;
    cache_t      icache, dcache, l2;
    memory_t     memory;

    /* the front end */
    uint32_t     fetch_block;       /* the aligned block fetched at fetch_clock (~0: none) */
    uint64_t     fetch_clock;
    uint64_t     redirect;          /* the next instruction is fetched no earlier (a taken branch, a mispredict) */
    uint64_t     rename_after;      /* the next micro-op is renamed no earlier (recovery 2: a mispredict's retirement) */
    stage_t      decode;
    int          complex_used;      /* complex decoders taken in decode.clock */
    uint32_t     repeating_eip;     /* a REP string whose elements come from microcode (~0: none) */

    /* the out-of-order core */
    stage_t      rename, retire, write;
    stage_t      issue;          /* in order (config.issue_width): the last micro-op's issue clock */
    ring_t       uop_queue, rob, load_queue, store_queue, write_buffer;
    queued_store_t *stores;         /* the store queue's entries, by store number mod store_queue */
    scheduler_t  scheduler[3];      /* one unified, or split: integer, memory, x87 (scheduler_of) */
    uint64_t     ready[REG_COUNT];  /* when each register's newest value is ready */
    uint64_t     store_addresses_known;   /* the latest clock an older store's address was known */
    uint64_t     last_retire;
    calendar_t  *alu, load_port, store_address_port, store_data_port, *fp, divider;

    /* counters */
    uint64_t     instructions, uops, fetch_blocks, loads, load_misses, forwarded;
    uint64_t     wait_clocks[WAIT_COUNT];   /* rename's clocks, by cause */
    uint64_t     issued[UOP_CLASS_COUNT];
} core_t;

void core_init(core_t *core, const config_t *config);
/* times one traced instruction; next_eip is where execution went after it */
void core_step(core_t *core, const trace_record_t *record, uint32_t next_eip);
/* the clock by which everything stepped so far has retired */
uint64_t core_clock(const core_t *core);
/* zeroes the counters (the core's, the predictor's, the caches' and the bus's), to count from here */
void core_reset_counters(core_t *core);
/* the counters since the last reset, over `clocks` */
void core_report(const core_t *core, uint64_t clocks, FILE *out);

#endif
