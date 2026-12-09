/* cache.c: a tags-only set-associative LRU cache (cache.h). */
#include "cache.h"
#include <stdlib.h>

void cache_init(cache_t *cache, int bytes, int ways, int line_bytes) {
    cache->line_shift = __builtin_ctz((unsigned)line_bytes);
    cache->ways = ways > 0 ? ways : 1;
    cache->sets = bytes / line_bytes / cache->ways;
    cache->lines = cache->sets ? calloc((size_t)(cache->sets * cache->ways), sizeof *cache->lines) : 0;
    cache->uses = cache->accesses = cache->misses = 0;
}

static cache_line_t *set_of(cache_t *cache, uint32_t tag) {
    return &cache->lines[(tag % (uint32_t)cache->sets) * (uint32_t)cache->ways];
}

cache_line_t *cache_lookup(cache_t *cache, uint32_t address) {
    cache->accesses++;
    uint32_t tag = address >> cache->line_shift;
    if (cache->sets) {
        cache_line_t *set = set_of(cache, tag);
        for (int way = 0; way < cache->ways; way++)
            if (set[way].valid && set[way].tag == tag) { set[way].last_use = ++cache->uses; return &set[way]; }
    }
    cache->misses++;
    return 0;
}

cache_line_t *cache_install(cache_t *cache, uint32_t address, cache_line_t *evicted) {
    static cache_line_t nowhere;                                /* (the line of a cache that holds nothing) */
    evicted->valid = 0;
    if (!cache->sets) { nowhere = (cache_line_t){ 0 }; return &nowhere; }
    uint32_t tag = address >> cache->line_shift;
    cache_line_t *set = set_of(cache, tag), *victim = &set[0];
    for (int way = 0; way < cache->ways; way++) {
        if (!set[way].valid) { victim = &set[way]; break; }
        if (set[way].last_use < victim->last_use) victim = &set[way];
    }
    *evicted = *victim;
    *victim = (cache_line_t){ .tag = tag, .valid = 1, .last_use = ++cache->uses };
    return victim;
}
