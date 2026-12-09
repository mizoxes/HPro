/* cache.h: a set-associative cache with LRU replacement, for the timing
 * model. It holds tags only (the trace has the data). Each line keeps the
 * clock its fill completes, so an access to a line still arriving waits
 * for it, and whether it is dirty (a write-back cache). */
#ifndef CACHE_H
#define CACHE_H
#include <stdint.h>

typedef struct {
    uint32_t tag;                   /* the line's address / line size */
    int      valid, dirty;
    uint64_t ready;                 /* the clock its data is all there */
    uint64_t last_use;              /* for LRU */
} cache_line_t;

typedef struct {
    int           sets, ways, line_shift;
    cache_line_t *lines;            /* sets x ways */
    uint64_t      uses;             /* the LRU clock: counts accesses */
    uint64_t      accesses, misses;
} cache_t;

/* bytes = 0 makes a cache that holds nothing (every access misses) */
void cache_init(cache_t *cache, int bytes, int ways, int line_bytes);
/* the line holding `address`, or 0; a hit counts as a use */
cache_line_t *cache_lookup(cache_t *cache, uint32_t address);
/* installs `address`'s line in its set's least recently used way and returns it; *evicted gets the
 * line it replaced (valid = 0 if none) */
cache_line_t *cache_install(cache_t *cache, uint32_t address, cache_line_t *evicted);

#endif
