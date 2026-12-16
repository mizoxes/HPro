/* predict.h: the branch predictor the front end consults as it fetches a
 * branch: a BTB (the target, and that it is a branch), a gshare direction
 * table of 2-bit counters indexed by the address and the global history
 * (with no history bits: each BTB entry's own counter, HPro M4a3's; or,
 * with local history bits, the Pentium Pro's two levels: each entry its own
 * history of its last outcomes, indexing its own table of counters), and a
 * return stack. Updated in program order with the trace's outcome,
 * as if at once (no delay between prediction and update). */
#ifndef PREDICT_H
#define PREDICT_H
#include "decode.h"
#include <stdint.h>

typedef enum {
    PREDICT_CORRECT,                /* fetch went on along the right path */
    PREDICT_DECODE_REDIRECT,        /* a direct branch's target was unknown (BTB miss) or its direction wrongly
                                       not-taken by a BTB miss: the decoder redirects fetch */
    PREDICT_MISPREDICT,             /* the wrong direction or target: found when the branch executes */
} prediction_t;

typedef struct {
    uint32_t eip, target;
    int      valid;
    uint8_t  counter;               /* (no history) a conditional's 2-bit counter, taken from 2 */
    uint8_t  local;                 /* (local history) its last outcomes, the latest in bit 0 */
    uint8_t  patterns[16];          /* ... and a 2-bit counter for each history */
    uint64_t last_use;
} btb_entry_t;

typedef struct {
    int          btb_sets, btb_ways;
    btb_entry_t *btb;
    uint64_t     btb_uses;
    int          history_bits;
    int          local_history;     /* the bits of each BTB entry's own history (0: none; at most 4) */
    uint32_t     history;
    int          block_history;     /* (config.h) */
    uint32_t     block, block_start; /* the fetch block of the last conditional, the history as it began */
    uint32_t     block_index_history;  /* the history its conditionals are indexed with */
    int          taken;             /* the last branch was taken (the next block is a target) */
    uint8_t     *counters;          /* 2^history_bits 2-bit counters */
    int          stack_depth;       /* the return stack: a ring */
    unsigned     stack_top;         /* pushes less pops (wraps: an underflow reads a stale entry) */
    uint32_t    *stack;
    uint64_t     branches, decode_redirects, mispredicts;
} predictor_t;

void predictor_init(predictor_t *predictor, int btb_entries, int btb_ways, int history_bits, int local_history,
                    int block_history, int stack_depth);
/* predicts the branch at `eip` (`length` bytes; a direct branch's target `direct_target`), then learns
 * where it went: `next_eip` */
prediction_t predict(predictor_t *predictor, branch_kind_t kind, uint32_t eip, int length, uint32_t direct_target,
                     uint32_t next_eip);

#endif
