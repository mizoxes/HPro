/* predict.c: BTB, gshare and return stack (predict.h).
 *
 * Fetch knows a branch only by its BTB entry, which a branch gets the first
 * time it is taken. Without one, fetch goes on in sequence and the decoder
 * predicts statically: a direct jump or call taken, a conditional branch
 * taken when it goes backward, a return to the return stack's top. A
 * static guess that turns fetch costs a decode redirect; one that is wrong
 * costs a mispredict. */
#include "predict.h"
#include <stdlib.h>

void predictor_init(predictor_t *predictor, int btb_entries, int btb_ways, int history_bits, int local_history,
                    int block_history, int stack_depth) {
    *predictor = (predictor_t){ 0 };
    predictor->btb_ways = btb_ways > 0 ? btb_ways : 1;
    predictor->btb_sets = btb_entries / predictor->btb_ways;
    predictor->btb = calloc((size_t)(predictor->btb_sets * predictor->btb_ways) + 1, sizeof *predictor->btb);
    predictor->history_bits = history_bits;
    predictor->local_history = local_history < 0 ? 0 : local_history > 4 ? 4 : local_history;
    predictor->block_history = block_history;
    predictor->block = ~0u;
    predictor->counters = malloc((size_t)1 << history_bits);
    for (size_t k = 0; k < (size_t)1 << history_bits; k++) predictor->counters[k] = 1;   /* weakly not taken */
    predictor->stack_depth = stack_depth;
    predictor->stack = calloc((size_t)stack_depth + 1, sizeof *predictor->stack);
}

/* a branch's set: by its address, or (block_history) by its block, as HPro's BTB keeps a block's branches in one
 * set, read with the block */
static uint32_t btb_set(const predictor_t *predictor, uint32_t eip) {
    return (predictor->block_history ? eip >> 4 : eip) % (uint32_t)predictor->btb_sets;
}

static btb_entry_t *btb_find(predictor_t *predictor, uint32_t eip) {
    if (!predictor->btb_sets) return 0;
    btb_entry_t *set = &predictor->btb[btb_set(predictor, eip) * (uint32_t)predictor->btb_ways];
    for (int way = 0; way < predictor->btb_ways; way++)
        if (set[way].valid && set[way].eip == eip) { set[way].last_use = ++predictor->btb_uses; return &set[way]; }
    return 0;
}

static void btb_install(predictor_t *predictor, uint32_t eip, uint32_t target) {   /* (as taken) */
    if (!predictor->btb_sets) return;
    btb_entry_t *set = &predictor->btb[btb_set(predictor, eip) * (uint32_t)predictor->btb_ways];
    btb_entry_t *victim = &set[0];
    for (int way = 0; way < predictor->btb_ways; way++) {
        if (!set[way].valid) { victim = &set[way]; break; }
        if (set[way].last_use < victim->last_use) victim = &set[way];
    }
    *victim = (btb_entry_t){ .eip = eip, .target = target, .valid = 1, .counter = 2, .local = 1,
                             .last_use = ++predictor->btb_uses };   /* (as taken) */
    for (int k = 0; k < 16; k++) victim->patterns[k] = 2;
}

static void stack_push(predictor_t *predictor, uint32_t address) {
    if (!predictor->stack_depth) return;
    predictor->stack[predictor->stack_top++ % (unsigned)predictor->stack_depth] = address;
}

static uint32_t stack_pop(predictor_t *predictor) {
    if (!predictor->stack_depth) return 0;
    return predictor->stack[--predictor->stack_top % (unsigned)predictor->stack_depth];
}

prediction_t predict(predictor_t *predictor, branch_kind_t kind, uint32_t eip, int length, uint32_t direct_target,
                     uint32_t next_eip) {
    uint32_t fall_through = eip + (uint32_t)length;
    int taken = next_eip != fall_through;
    btb_entry_t *entry = btb_find(predictor, eip);
    prediction_t outcome;
    predictor->branches++;
    switch (kind) {
    case BRANCH_CONDITIONAL: {
        uint32_t history = predictor->history;
        if (predictor->block_history) {                     /* a block's: from before it, or the block before */
            uint32_t block = eip >> 4;
            if (block != predictor->block || predictor->taken) {
                int in_sequence = !predictor->taken && block == predictor->block + 1;
                predictor->block_index_history = in_sequence ? predictor->block_start : predictor->history;
                predictor->block_start = predictor->history;
                predictor->block = block;
            }
            history = predictor->block_index_history;
        }
        uint32_t index = (eip ^ history) & ((1u << predictor->history_bits) - 1);
        uint8_t *counter = predictor->history_bits ? &predictor->counters[index]
                         : !entry ? 0 : predictor->local_history ? &entry->patterns[entry->local] : &entry->counter;
        if (entry) outcome = (*counter >= 2) == taken ? PREDICT_CORRECT : PREDICT_MISPREDICT;
        else {
            int backward = direct_target < eip;
            outcome = backward != taken ? PREDICT_MISPREDICT : taken ? PREDICT_DECODE_REDIRECT : PREDICT_CORRECT;
        }
        if (counter && taken && *counter < 3) (*counter)++;
        if (counter && !taken && *counter > 0) (*counter)--;
        if (entry && predictor->local_history)
            entry->local = (uint8_t)((entry->local << 1 | taken) & ((1u << predictor->local_history) - 1));
        if (entry || !predictor->block_history)             /* (fetch knows a conditional by its entry) */
            predictor->history = predictor->history << 1 | (uint32_t)taken;
        break;
    }
    case BRANCH_JUMP: case BRANCH_CALL:
        outcome = entry ? PREDICT_CORRECT : PREDICT_DECODE_REDIRECT;
        break;
    case BRANCH_RETURN: {
        uint32_t predicted = stack_pop(predictor);
        outcome = predicted != next_eip ? PREDICT_MISPREDICT : entry ? PREDICT_CORRECT : PREDICT_DECODE_REDIRECT;
        break;
    }
    default:                                                    /* indirect jumps and calls */
        outcome = entry && entry->target == next_eip ? PREDICT_CORRECT : PREDICT_MISPREDICT;
        break;
    }
    predictor->taken = taken;
    if (kind == BRANCH_CALL || kind == BRANCH_CALL_INDIRECT) stack_push(predictor, fall_through);
    if (taken) {
        if (entry) entry->target = next_eip;
        else btb_install(predictor, eip, next_eip);
    }
    if (outcome == PREDICT_DECODE_REDIRECT) predictor->decode_redirects++;
    if (outcome == PREDICT_MISPREDICT) predictor->mispredicts++;
    return outcome;
}
