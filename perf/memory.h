/* memory.h: the bus and the SDRAM behind HSoC's MC, in core clocks. One
 * bus, booked clock by clock (calendar.h), moving bus_bytes a transfer. A line
 * fill holds it from its request to its last transfer, one fill at a time
 * (the i486's bus: fills_in_flight 1); a pipelined bus (the P6's:
 * fills_in_flight > 1) is held only for a fill's transfers, the latencies of
 * up to that many fills overlapping. A posted write or an uncached access
 * holds it for its own clocks. The SDRAM keeps one open row per bank, so a
 * fill's first transfer is quicker on a row hit. */
#ifndef MEMORY_H
#define MEMORY_H
#include "calendar.h"
#include "config.h"

enum { MEMORY_MAX_FILLS = 8 };      /* fills_in_flight's largest */

typedef struct {
    const config_t *config;
    calendar_t      bus;
    int64_t         open_row[16];   /* by bank; -1: closed */
    uint64_t        fill_free[MEMORY_MAX_FILLS];   /* a pipelined bus: the clock each fill's place is free */
    uint64_t        line_fills, row_hits, writes, uncached;
    uint64_t        busy_clocks;    /* the bus's booked clocks */
} memory_t;

typedef struct {
    uint64_t first;                 /* the clock the requested dword arrives (critical word first) */
    uint64_t last;                  /* the clock the whole line has arrived */
} fill_t;

void memory_init(memory_t *memory, const config_t *config);
/* a line fill from the SDRAM for `address`, requested at `earliest` */
fill_t memory_fill(memory_t *memory, uint32_t address, int line_bytes, uint64_t earliest);
/* a line over the bus, its first transfer `latency` clocks after its request (memory_fill's, or an L2's
 * on the bus: l2_on_bus) */
fill_t memory_transfer(memory_t *memory, int latency, int line_bytes, uint64_t earliest);
/* `dwords` posted writes from `earliest`; returns the clock the bus has taken the last */
uint64_t memory_write(memory_t *memory, int dwords, uint64_t earliest);
/* a single uncached read or write; returns the clock it is done */
uint64_t memory_uncached(memory_t *memory, uint64_t earliest);
/* forgets bus clocks before `floor` (the oldest clock still bookable) */
void memory_advance(memory_t *memory, uint64_t floor);

#endif
