/* config.h: the machine the performance model times, as named numbers. Every
 * field can be set on the command line as name=value (config_set), so a
 * study is a set of runs.
 *
 * The defaults are the starting shape of the design overview. Latencies
 * are the Pentium Pro's from Agner Fog's table (to be checked against
 * 242816, D3); the memory is HSoC's MC: a line fill in 8-1-1-1 bus clocks
 * on a page miss, 6-1-1-1 on a page hit, with the bus at the core's clock. */
#ifndef CONFIG_H
#define CONFIG_H
#include "decode.h"
#include <stdio.h>

typedef struct {
    /* front end */
    int fetch_bytes;                /* bytes fetched a clock (one aligned block) */
    int decode_width;               /* instructions decoded a clock */
    int complex_decoders;           /* of them, how many take an instruction of 2 to 4 micro-ops */
    int microcode_uops;             /* micro-ops a clock from the microcode sequencer (longer instructions) */
    int uop_queue;                  /* micro-ops between the decoders and rename */
    int front_end_depth;            /* clocks from decode to rename */
    int mispredict_penalty;         /* clocks from a mispredict's recovery to its target's fetch */
    int recovery;                   /* where a mispredict is recovered: 0 at the branch (its execution), 1 at its
                                       retirement (HPro M4a), 2 fetch at the branch, rename after its retirement */
    int fxch_free;                  /* FXCH costs no micro-op (renamed away) */
    int rep_end_mispredicts;        /* a REP string's last element costs a mispredict (the P6's) */

    /* branch prediction */
    int btb_entries, btb_ways;
    int history_bits;               /* gshare: the global history's length; the table has 2^bits counters (0: each
                                       BTB entry's own counter) */
    int local_history;              /* with no gshare: each BTB entry's own history of this many outcomes (at most
                                       4: the Pentium Pro's), indexing its own 2-bit counters (0: one counter) */
    int block_history;              /* 0: each conditional indexed with the history just before it (the model's);
                                       1: a fetch block's with the history from before it, and a block reached in
                                       sequence from before the block before (HPro M4b: a row read a block, asked
                                       for as the block before arrives); the history only of conditionals with a
                                       BTB entry (the ones fetch knows); a BTB set a block's (fetch reads it with
                                       the block) */
    int return_stack;               /* the return stack's depth */

    /* the out-of-order core */
    int rename_width;               /* micro-ops renamed (allocated) a clock */
    int rob_entries;
    int scheduler_entries;          /* one unified reservation station, an entry freed at issue */
    int integer_queue, memory_queue, fp_queue;   /* > 0: split schedulers instead, by class (integer,
                                       loads and stores, x87), each with this many entries */
    int wakeup_extra;               /* clocks a result wakes its consumers after its latency: 0 is a one-clock
                                       wakeup/select loop (dependent one-clock micro-ops back to back) */
    int retire_width;
    int load_queue, store_queue;    /* a load's entry is freed at retirement, a store's when it is written */
    int alu_ports;                  /* integer ALUs, each with a multiplier; the first also shifts and does LEA,
                                       the last also branches and divides */
    int fp_ports;                   /* x87 issue ports: 1 (adder and multiplier share it) or 2 (one each) */
    int p6_ports;                   /* 1: the Pentium Pro's binding: multiplies, divides and every x87 micro-op
                                       on the first ALU's port (no x87 port of its own: fp_ports unused) */
    int issue_width;                /* 0: micro-ops issue out of order; else in program order, this many a clock at
                                       most (a micro-op waits for its operands and the ones before it, never for an
                                       older one's result it doesn't read: a load's miss stalls its first use) */
    int memory_disambiguation;      /* 1: a load passes older stores whose addresses aren't known yet
                                       (perfect prediction); 0: it waits for them */
    int latency[UOP_CLASS_COUNT];   /* clocks from issue to a dependent micro-op's issue */
    int unpipelined[UOP_CLASS_COUNT];   /* 1: the unit is busy for the whole latency */

    /* caches (sizes in bytes) */
    int line_bytes;                 /* the data cache's and the L2's lines */
    int code_line_bytes;            /* the code cache's (0: line_bytes) */
    int icache_bytes, icache_ways;
    int dcache_bytes, dcache_ways;
    int dcache_write_back;          /* 0: write-through, no allocation on a write miss (HSoC's) */
    int write_buffer;               /* write-through: stores waiting for the bus */
    int l2_bytes, l2_ways, l2_latency;   /* l2_bytes = 0: no L2 */
    int l2_on_bus;                  /* 1: the L2 is on the bus (the board's, HPro's): a hit is a transfer over it,
                                       l2_latency to its first; 0: on a bus of its own (the P6's back side) */
    int bus_bytes;                  /* bytes a bus transfer: 4 (the i486's) or 8 (the P6's) */
    int fills_in_flight;            /* 1: a fill holds the bus to its end (the i486's); more: a pipelined bus */
    int forward_latency;            /* a load taken from an older store in the store queue */

    /* the bus and memory, in core clocks */
    int memory_first;               /* a line's first dword, from the request, on a page miss */
    int memory_first_page_hit;      /* the same on an open row */
    int memory_next;                /* each further dword of the line */
    int memory_page_bytes;          /* one row of one bank */
    int memory_banks;
    int uncached_access;            /* a single uncached read or write (video memory, I/O) */
    int write_bus;                  /* clocks a dword write holds the bus */
    int status_waits;               /* 1: FNSTSW waits for every older instruction to retire (the exception
                                       flags read in program order; an upper bound on waiting for the older
                                       x87 instructions alone) */
} config_t;

void config_defaults(config_t *config);
/* sets one field from "name=value" (latency.<class>=, unpipelined.<class>=); 0 if unknown or malformed */
int config_set(config_t *config, const char *assignment);
void config_print(const config_t *config, FILE *out);

#endif
