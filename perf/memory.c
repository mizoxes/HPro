/* memory.c: the bus and SDRAM timing (memory.h). */
#include "memory.h"

void memory_init(memory_t *memory, const config_t *config) {
    *memory = (memory_t){ .config = config };
    calendar_init(&memory->bus, 1);
    for (int bank = 0; bank < 16; bank++) memory->open_row[bank] = -1;
}

static uint64_t book(memory_t *memory, uint64_t earliest, int clocks) {
    uint64_t start = calendar_find(&memory->bus, earliest, clocks);
    calendar_book(&memory->bus, start, clocks);
    memory->busy_clocks += (uint64_t)clocks;
    return start;
}

fill_t memory_fill(memory_t *memory, uint32_t address, int line_bytes, uint64_t earliest) {
    const config_t *config = memory->config;
    int64_t row = address / (uint32_t)config->memory_page_bytes;
    int bank = (int)(row % config->memory_banks);
    int row_hit = memory->open_row[bank] == row;
    memory->open_row[bank] = row;
    memory->line_fills++;
    memory->row_hits += (uint64_t)row_hit;
    return memory_transfer(memory, row_hit ? config->memory_first_page_hit : config->memory_first, line_bytes,
                           earliest);
}

fill_t memory_transfer(memory_t *memory, int latency, int line_bytes, uint64_t earliest) {
    const config_t *config = memory->config;
    int rest = (line_bytes / config->bus_bytes - 1) * config->memory_next;   /* clocks after the first transfer */
    if (config->fills_in_flight <= 1) {
        uint64_t start = book(memory, earliest, latency + rest);
        return (fill_t){ start + (uint64_t)latency, start + (uint64_t)(latency + rest) };
    }
    int slots = config->fills_in_flight < MEMORY_MAX_FILLS ? config->fills_in_flight : MEMORY_MAX_FILLS, slot = 0;
    for (int k = 1; k < slots; k++)
        if (memory->fill_free[k] < memory->fill_free[slot]) slot = k;
    uint64_t start = earliest > memory->fill_free[slot] ? earliest : memory->fill_free[slot];
    uint64_t first = book(memory, start + (uint64_t)latency, rest + 1);
    memory->fill_free[slot] = first + (uint64_t)rest + 1;
    return (fill_t){ first, first + (uint64_t)rest };
}

uint64_t memory_write(memory_t *memory, int dwords, uint64_t earliest) {
    int clocks = dwords * memory->config->write_bus;
    memory->writes += (uint64_t)dwords;
    return book(memory, earliest, clocks) + (uint64_t)clocks;
}

uint64_t memory_uncached(memory_t *memory, uint64_t earliest) {
    memory->uncached++;
    return book(memory, earliest, memory->config->uncached_access) + (uint64_t)memory->config->uncached_access;
}

void memory_advance(memory_t *memory, uint64_t floor) { calendar_advance(&memory->bus, floor); }
