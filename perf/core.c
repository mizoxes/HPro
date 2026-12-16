/* core.c: the out-of-order timing model (core.h). */
#include "core.h"
#include <stdlib.h>

enum {
    CACHEABLE_LIMIT = 64 << 20,     /* qtrace's RAM; above it (video memory) KEN# is inactive */
    PREFETCH_BLOCKS = 2,            /* fetch runs at most this many blocks ahead of decode */
};

static uint64_t max64(uint64_t a, uint64_t b) { return a > b ? a : b; }

/* ---- small in-order structures ---- */

/* the clock an in-order stage of `width` a clock takes an item ready at `earliest` */
static uint64_t stage_take(stage_t *stage, uint64_t earliest, int width) {
    if (earliest > stage->clock) { stage->clock = earliest; stage->used = 0; }
    if (stage->used == width) { stage->clock++; stage->used = 0; }
    stage->used++;
    return stage->clock;
}

static void ring_init(ring_t *ring, int size) {
    ring->size = size > 0 ? size : 1;
    ring->times = calloc((size_t)ring->size, sizeof *ring->times);
    ring->count = 0;
}
/* the clock the entry for the item `ahead` places after the next one was freed (0: never used) */
static uint64_t ring_freed(const ring_t *ring, int ahead) {
    if (ahead >= ring->size) ahead = ring->size - 1;
    uint64_t item = ring->count + (uint64_t)ahead;
    return item < (uint64_t)ring->size ? 0 : ring->times[item % (uint64_t)ring->size];
}
static void ring_push(ring_t *ring, uint64_t freed) { ring->times[ring->count++ % (uint64_t)ring->size] = freed; }

/* ---- the schedulers: entries freed at issue, not in order ---- */

static void heap_push(scheduler_t *scheduler, uint64_t clock) {
    uint64_t *heap = scheduler->heap;
    int k = scheduler->count++;
    for (; k > 0 && heap[(k - 1) / 2] > clock; k = (k - 1) / 2) heap[k] = heap[(k - 1) / 2];
    heap[k] = clock;
}
static uint64_t heap_pop(scheduler_t *scheduler) {
    uint64_t *heap = scheduler->heap, top = heap[0], last = heap[--scheduler->count];
    int k = 0, n = scheduler->count;
    for (;;) {
        int child = 2 * k + 1;
        if (child >= n) break;
        if (child + 1 < n && heap[child + 1] < heap[child]) child++;
        if (heap[child] >= last) break;
        heap[k] = heap[child];
        k = child;
    }
    heap[k] = last;
    return top;
}

/* the scheduler a micro-op class waits in */
static scheduler_t *scheduler_of(core_t *core, uop_class_t cls) {
    if (!core->config.integer_queue) return &core->scheduler[0];
    switch (cls) {
    case UOP_LOAD: case UOP_STORE_ADDRESS: case UOP_STORE_DATA: return &core->scheduler[1];
    case UOP_FP_ADD: case UOP_FP_MUL: case UOP_FP_DIV: case UOP_FP_MOVE: case UOP_FP_CONVERT: case UOP_FP_LONG:
        return &core->scheduler[2];
    default: return &core->scheduler[0];
    }
}

/* the first clock >= earliest with an entry free in the scheduler */
static uint64_t scheduler_entry(scheduler_t *scheduler, uint64_t earliest) {
    while (scheduler->count && scheduler->heap[0] < earliest) heap_pop(scheduler);
    while (scheduler->count >= scheduler->capacity) earliest = max64(earliest, heap_pop(scheduler) + 1);
    return earliest;
}

/* ---- caches and memory ---- */

static int code_line_bytes(const config_t *config) {
    return config->code_line_bytes ? config->code_line_bytes : config->line_bytes;
}

/* installs a line arriving at `ready`; a dirty line it evicts is written back */
static cache_line_t *install(core_t *core, cache_t *cache, uint32_t address, uint64_t ready) {
    cache_line_t evicted, *line = cache_install(cache, address, &evicted);
    line->ready = ready;
    if (evicted.valid && evicted.dirty)
        memory_write(&core->memory, core->config.line_bytes / 4, ready);
    return line;
}

/* a line of line_bytes missing from a first-level cache, requested at `earliest`: from the L2 or memory;
 * returns when the requested word is there, *line_ready when the whole line is */
static uint64_t fill(core_t *core, uint32_t address, int line_bytes, uint64_t earliest, uint64_t *line_ready) {
    if (core->config.l2_bytes) {
        cache_line_t *line = cache_lookup(&core->l2, address);
        if (line && !core->config.l2_on_bus)
            return *line_ready = max64(earliest + (uint64_t)core->config.l2_latency, line->ready);
        if (line) {
            fill_t hit = memory_transfer(&core->memory, core->config.l2_latency, line_bytes, max64(earliest, line->ready));
            *line_ready = hit.last;
            return hit.first;
        }
    }
    fill_t arrival = memory_fill(&core->memory, address, line_bytes, earliest);
    if (core->config.l2_bytes) install(core, &core->l2, address, arrival.last);
    *line_ready = arrival.last;
    return arrival.first;
}

/* the clock the code line at `address` is in the code cache, asked at `clock` */
static uint64_t fetch_line(core_t *core, uint32_t address, uint64_t clock) {
    cache_line_t *line = cache_lookup(&core->icache, address);
    if (line) return max64(clock, line->ready);
    uint64_t line_ready;
    fill(core, address, code_line_bytes(&core->config), clock, &line_ready);
    install(core, &core->icache, address, line_ready);
    return line_ready;
}

/* when a load's bytes [address, address + bytes) are ready, issued at `issue` */
static uint64_t load_data(core_t *core, uint32_t address, int bytes, uint64_t issue) {
    uint64_t hit = issue + (uint64_t)core->config.latency[UOP_LOAD];
    core->loads++;
    if (address >= CACHEABLE_LIMIT) return memory_uncached(&core->memory, max64(issue, core->last_retire));
    for (uint64_t k = 0; k < core->store_queue.count && k < (uint64_t)core->config.store_queue; k++) {
        const queued_store_t *store = &core->stores[(core->store_queue.count - 1 - k) % (uint64_t)core->config.store_queue];
        if (store->written <= issue) break;                     /* (written in order: the older ones are too) */
        if (address + (uint32_t)bytes <= store->address || store->address + (uint32_t)store->bytes <= address) continue;
        if (store->address <= address && address + (uint32_t)bytes <= store->address + (uint32_t)store->bytes) {
            core->forwarded++;
            return max64(issue, store->data_ready) + (uint64_t)core->config.forward_latency;
        }
        return max64(hit, store->written + (uint64_t)core->config.latency[UOP_LOAD]);   /* partly: after it's written */
    }
    cache_line_t *line = cache_lookup(&core->dcache, address);
    if (line) return max64(hit, line->ready);
    core->load_misses++;
    uint64_t line_ready, word = fill(core, address, core->config.line_bytes, hit, &line_ready);
    install(core, &core->dcache, address, line_ready);
    return word;
}

/* a retired store written to the cache (and through it to the bus); returns the clock it leaves the queue */
static uint64_t write_store(core_t *core, uint32_t address, int dwords, uint64_t retired) {
    uint64_t clock = stage_take(&core->write, retired + 1, 1);
    int cacheable = address < CACHEABLE_LIMIT;
    if (cacheable && core->config.dcache_write_back) {
        cache_line_t *line = cache_lookup(&core->dcache, address);
        if (!line) {                                            /* allocate: read the line first */
            uint64_t line_ready;
            fill(core, address, core->config.line_bytes, clock, &line_ready);
            line = install(core, &core->dcache, address, line_ready);
        }
        clock = max64(clock, line->ready);
        line->dirty = 1;
    } else {                                                    /* through the write buffer to the bus */
        if (cacheable) cache_lookup(&core->dcache, address);    /* (a hit updates the line; a miss allocates nothing) */
        clock = max64(clock, ring_freed(&core->write_buffer, 0));
        ring_push(&core->write_buffer, cacheable ? memory_write(&core->memory, dwords, clock)
                                                 : memory_uncached(&core->memory, clock));
    }
    if (clock > core->write.clock) { core->write.clock = clock; core->write.used = 1; }
    return clock;
}

/* ---- the front end ---- */

/* the earliest clock fetch may take a block: within PREFETCH_BLOCKS of decode. Every booking from here on
 * (a fill for fetch, any micro-op) comes no earlier, so the calendars can forget the clocks before it. */
static uint64_t prefetch_bound(const core_t *core) {
    return core->decode.clock + 1 > PREFETCH_BLOCKS ? core->decode.clock + 1 - PREFETCH_BLOCKS : 0;
}

/* the clock the instruction's last byte has been fetched */
static uint64_t fetch(core_t *core, uint32_t eip, int length) {
    uint32_t block_mask = ~(uint32_t)(core->config.fetch_bytes - 1);
    uint32_t first = eip & block_mask, last = (eip + (uint32_t)length - 1) & block_mask;
    for (uint32_t block = first; ; block += (uint32_t)core->config.fetch_bytes) {
        if (block != core->fetch_block) {
            uint64_t clock = max64(max64(core->fetch_clock + 1, core->redirect), prefetch_bound(core));
            for (uint32_t line = block; line < block + (uint32_t)core->config.fetch_bytes; line += (uint32_t)code_line_bytes(&core->config))
                clock = fetch_line(core, line, clock);
            core->fetch_block = block;
            core->fetch_clock = clock;
            core->fetch_blocks++;
        }
        if (block == last) break;
    }
    return core->fetch_clock;
}

/* the clock the instruction is decoded (its micro-ops enter the queue), fetched at `fetched` */
static uint64_t decode_clock(core_t *core, const insn_t *insn, uint64_t fetched, int from_microcode) {
    const config_t *config = &core->config;
    int uops = insn->microcode_uops ? insn->microcode_uops : insn->uop_count;
    uint64_t earliest = fetched + 1;
    if (insn->uop_count) earliest = max64(earliest, ring_freed(&core->uop_queue, insn->uop_count - 1));   /* queue room */
    stage_t *decode = &core->decode;
    if (from_microcode || uops > 4) {                           /* the sequencer: whole clocks to itself */
        uint64_t start = max64(earliest, decode->used ? decode->clock + 1 : decode->clock);
        decode->clock = start + (uint64_t)((uops + config->microcode_uops - 1) / config->microcode_uops) - 1;
        decode->used = config->decode_width;
        return decode->clock;
    }
    int complex = uops > 1;
    if (earliest > decode->clock) { decode->clock = earliest; decode->used = core->complex_used = 0; }
    if (decode->used >= config->decode_width || (complex && core->complex_used >= config->complex_decoders)) {
        decode->clock++;
        decode->used = core->complex_used = 0;
    }
    decode->used++;
    core->complex_used += complex;
    return decode->clock;
}

/* ---- the out-of-order core ---- */

/* the ports a micro-op class can issue to: *count calendars from the one returned */
static calendar_t *ports(core_t *core, uop_class_t cls, int *count) {
    int p6 = core->config.p6_ports;
    *count = 1;
    switch (cls) {
    case UOP_ALU:           *count = core->config.alu_ports; return core->alu;
    case UOP_IMUL:          if (!p6) *count = core->config.alu_ports; return core->alu;   /* (a multiplier each) */
    case UOP_BRANCH:        return &core->alu[core->config.alu_ports - 1];
    case UOP_DIV:           return p6 ? core->alu : &core->alu[core->config.alu_ports - 1];
    case UOP_LOAD:          return &core->load_port;
    case UOP_STORE_ADDRESS: return &core->store_address_port;
    case UOP_STORE_DATA:    return &core->store_data_port;
    case UOP_FP_MUL: case UOP_FP_DIV: return p6 ? core->alu : &core->fp[core->config.fp_ports - 1];
    case UOP_FP_ADD: case UOP_FP_MOVE: case UOP_FP_CONVERT: case UOP_FP_LONG: return p6 ? core->alu : core->fp;
    default:                return core->alu;                   /* shifts, LEA, serial */
    }
}

/* books a port (and the divider, for an unpipelined class) at the first clock >= earliest */
static uint64_t issue(core_t *core, uop_class_t cls, uint64_t earliest) {
    int count, latency = core->config.latency[cls];
    calendar_t *port = ports(core, cls, &count);
    for (;;) {
        calendar_t *best = port;
        uint64_t clock = calendar_find(port, earliest, 1);
        for (int k = 1; k < count; k++) {
            uint64_t other = calendar_find(&port[k], earliest, 1);
            if (other < clock) { clock = other; best = &port[k]; }
        }
        if (core->config.unpipelined[cls]) {
            uint64_t divider = calendar_find(&core->divider, clock, latency);
            if (divider != clock) { earliest = divider; continue; }
            calendar_book(&core->divider, clock, latency);
        }
        calendar_book(best, clock, 1);
        core->issued[cls]++;
        return clock;
    }
}

/* the clock a micro-op decoded at `decoded` is renamed, its entries taken. The clocks rename moves on
 * by are charged to what held this micro-op, so the charges add up to the run's clocks. */
static uint64_t rename_clock(core_t *core, uop_class_t cls, uint64_t decoded) {
    const config_t *config = &core->config;
    uint64_t candidate[WAIT_COUNT] = { 0 };
    candidate[WAIT_FRONT_END] = max64(decoded + (uint64_t)config->front_end_depth, core->rename_after);
    candidate[WAIT_ROB] = ring_freed(&core->rob, 0) + 1;
    if (cls == UOP_LOAD) candidate[WAIT_LOAD_QUEUE] = ring_freed(&core->load_queue, 0) + 1;
    if (cls == UOP_STORE_ADDRESS) candidate[WAIT_STORE_QUEUE] = ring_freed(&core->store_queue, 0) + 1;
    uint64_t earliest = 0;
    int cause = WAIT_FRONT_END;
    for (int k = 0; k < WAIT_COUNT; k++)
        if (candidate[k] > earliest) { earliest = candidate[k]; cause = k; }
    uint64_t with_entry = scheduler_entry(scheduler_of(core, cls), earliest);
    if (with_entry > earliest) { earliest = with_entry; cause = WAIT_SCHEDULER; }
    uint64_t previous = core->rename.clock, clock = stage_take(&core->rename, earliest, config->rename_width);
    if (clock > earliest) cause = WAIT_RENAME_WIDTH;
    if (clock > previous) core->wait_clocks[cause] += clock - previous;
    return clock;
}

/* the memory accesses of one micro-op: of `total` accesses for `uops` micro-ops, the `index`th share */
static void share(int total, int uops, int index, int *first, int *count) {
    *first = uops ? index * total / uops : 0;
    *count = uops ? (index + 1) * total / uops - *first : 0;
}

/* a mispredict found: the branch done at `done`, retiring at `retired`; fetch (and rename) start again on
 * the right path as config.recovery says */
static void recover(core_t *core, uint64_t done, uint64_t retired) {
    const config_t *config = &core->config;
    core->redirect = (config->recovery == 1 ? retired : done) + (uint64_t)config->mispredict_penalty;
    if (config->recovery == 2) core->rename_after = retired + 1;
}

void core_step(core_t *core, const trace_record_t *record, uint32_t next_eip) {
    const config_t *config = &core->config;
    insn_t insn;
    decode(record->bytes, record->length, &core->fp_stack, config->fxch_free, &insn);
    core->instructions++;

    /* the memory accesses, loads and stores apart */
    trace_access_t reads[TRACE_MAX_ACCESSES], writes[TRACE_MAX_ACCESSES];
    int read_count = 0, write_count = 0, load_uops = 0, store_uops = 0;
    for (int k = 0; k < record->access_count; k++) {
        if (record->accesses[k].kind & ACCESS_PORT) continue;
        if (record->accesses[k].kind & ACCESS_WRITE) writes[write_count++] = record->accesses[k];
        else reads[read_count++] = record->accesses[k];
    }
    for (int k = 0; k < insn.uop_count; k++) {
        load_uops += insn.uops[k].cls == UOP_LOAD;
        store_uops += insn.uops[k].cls == UOP_STORE_ADDRESS;
    }

    /* fetch and decode */
    uint64_t floor = prefetch_bound(core);
    calendar_advance(&core->load_port, floor);
    calendar_advance(&core->store_address_port, floor);
    calendar_advance(&core->store_data_port, floor);
    calendar_advance(&core->divider, floor);
    for (int k = 0; k < config->alu_ports; k++) calendar_advance(&core->alu[k], floor);
    for (int k = 0; k < config->fp_ports; k++) calendar_advance(&core->fp[k], floor);
    memory_advance(&core->memory, floor);
    int from_microcode = insn.repeated && record->eip == core->repeating_eip;
    uint64_t fetched = from_microcode ? core->fetch_clock : fetch(core, record->eip, record->length);
    uint64_t decoded = decode_clock(core, &insn, fetched, from_microcode);
    core->repeating_eip = insn.repeated && next_eip == record->eip ? record->eip : ~0u;

    /* the micro-ops */
    int load_index = 0, store_index = 0;
    uint64_t store_address_done = 0, last_done = decoded, last_retired = decoded;
    queued_store_t *store = 0;
    for (int k = 0; k < insn.uop_count; k++) {
        const uop_t *uop = &insn.uops[k];
        uint64_t renamed = rename_clock(core, uop->cls, decoded);
        uint64_t earliest = renamed + 1;
        for (int s = 0; s < UOP_SOURCES; s++)
            if (uop->source[s] != REG_NONE) earliest = max64(earliest, core->ready[uop->source[s]]);
        if (uop->cls == UOP_LOAD && !config->memory_disambiguation) earliest = max64(earliest, core->store_addresses_known);
        if (uop->cls == UOP_SERIAL || (insn.reads_x87_status && config->status_waits))
            earliest = max64(earliest, core->last_retire + 1);
        if (config->issue_width)
            earliest = max64(earliest, core->issue.clock + (core->issue.used == config->issue_width));
        uint64_t issued = issue(core, uop->cls, earliest);
        if (config->issue_width) stage_take(&core->issue, issued, config->issue_width);
        heap_push(scheduler_of(core, uop->cls), issued);
        uint64_t done = issued + (uint64_t)config->latency[uop->cls];
        int first, count;
        if (uop->cls == UOP_LOAD) {
            share(read_count, load_uops, load_index++, &first, &count);
            for (int a = first; a < first + count; a++)
                done = max64(done, load_data(core, reads[a].address, reads[a].kind & ACCESS_SIZE_MASK, issued));
        } else if (uop->cls == UOP_STORE_ADDRESS) {
            share(write_count, store_uops, store_index, &first, &count);
            store = &core->stores[core->store_queue.count % (uint64_t)config->store_queue];
            store->address = count ? writes[first].address : 0;
            store->bytes = 0;
            for (int a = first; a < first + count; a++)
                store->bytes = (int)(writes[a].address + (writes[a].kind & ACCESS_SIZE_MASK) - store->address);
            store_address_done = done;
            core->store_addresses_known = max64(core->store_addresses_known, done);
        }
        for (int d = 0; d < UOP_DESTINATIONS; d++)
            if (uop->destination[d] != REG_NONE) core->ready[uop->destination[d]] = done + (uint64_t)config->wakeup_extra;
        uint64_t retired = stage_take(&core->retire, max64(done + 1, core->last_retire), config->retire_width);
        core->last_retire = retired;
        ring_push(&core->rob, retired);
        ring_push(&core->uop_queue, renamed);
        if (uop->cls == UOP_LOAD) ring_push(&core->load_queue, retired);
        if (uop->cls == UOP_STORE_DATA && store) {              /* the store is complete: it's written after retiring */
            store->data_ready = max64(done, store_address_done);
            share(write_count, store_uops, store_index++, &first, &count);
            store->written = count ? write_store(core, store->address, count, retired) : retired;
            ring_push(&core->store_queue, store->written);
            store = 0;
        }
        if (uop->cls == UOP_BRANCH || k == insn.uop_count - 1) last_done = done, last_retired = retired;
        core->uops++;
    }

    /* where fetch goes next */
    if (insn.branch != BRANCH_NONE) {
        uint32_t direct_target = record->eip + record->length + (uint32_t)insn.displacement;
        prediction_t outcome = predict(&core->predictor, insn.branch, record->eip, record->length, direct_target, next_eip);
        if (outcome == PREDICT_MISPREDICT) recover(core, last_done, last_retired);
        if (outcome == PREDICT_DECODE_REDIRECT) core->redirect = decoded + 1;
        if (next_eip != record->eip + record->length) core->fetch_block = ~0u;   /* taken: a new block */
    } else if (insn.repeated && config->rep_end_mispredicts && core->repeating_eip == ~0u) {
        recover(core, last_done, last_retired);
    }
    if (next_eip != record->eip + record->length && insn.branch == BRANCH_NONE && !insn.repeated)
        core->fetch_block = ~0u;                                /* (an instruction that jumps: microcode) */
}

uint64_t core_clock(const core_t *core) { return core->last_retire; }

void core_reset_counters(core_t *core) {
    core->instructions = core->uops = core->fetch_blocks = core->loads = core->load_misses = core->forwarded = 0;
    for (int k = 0; k < WAIT_COUNT; k++) core->wait_clocks[k] = 0;
    for (int k = 0; k < UOP_CLASS_COUNT; k++) core->issued[k] = 0;
    core->predictor.branches = core->predictor.decode_redirects = core->predictor.mispredicts = 0;
    core->icache.accesses = core->icache.misses = core->dcache.accesses = core->dcache.misses = 0;
    core->l2.accesses = core->l2.misses = 0;
    core->memory.line_fills = core->memory.row_hits = core->memory.writes = core->memory.uncached = 0;
    core->memory.busy_clocks = 0;
}

void core_init(core_t *core, const config_t *config) {
    core->config = *config;
    fp_stack_reset(&core->fp_stack);
    predictor_init(&core->predictor, config->btb_entries, config->btb_ways, config->history_bits,
                   config->local_history, config->block_history, config->return_stack);
    cache_init(&core->icache, config->icache_bytes, config->icache_ways, code_line_bytes(config));
    cache_init(&core->dcache, config->dcache_bytes, config->dcache_ways, config->line_bytes);
    cache_init(&core->l2, config->l2_bytes, config->l2_ways, config->line_bytes);
    memory_init(&core->memory, &core->config);
    core->fetch_block = core->repeating_eip = ~0u;
    ring_init(&core->uop_queue, config->uop_queue);
    ring_init(&core->rob, config->rob_entries);
    ring_init(&core->load_queue, config->load_queue);
    ring_init(&core->store_queue, config->store_queue);
    ring_init(&core->write_buffer, config->write_buffer);
    core->stores = calloc((size_t)config->store_queue, sizeof *core->stores);
    int split = config->integer_queue > 0;
    int capacities[3] = { split ? config->integer_queue : config->scheduler_entries, config->memory_queue, config->fp_queue };
    for (int k = 0; k < (split ? 3 : 1); k++) {
        core->scheduler[k].capacity = capacities[k] > 0 ? capacities[k] : 1;
        core->scheduler[k].heap = calloc((size_t)core->scheduler[k].capacity + 1, sizeof *core->scheduler[k].heap);
    }
    core->alu = malloc((size_t)config->alu_ports * sizeof *core->alu);
    core->fp = malloc((size_t)config->fp_ports * sizeof *core->fp);
    for (int k = 0; k < config->alu_ports; k++) calendar_init(&core->alu[k], 1);
    for (int k = 0; k < config->fp_ports; k++) calendar_init(&core->fp[k], 1);
    calendar_init(&core->load_port, 1);
    calendar_init(&core->store_address_port, 1);
    calendar_init(&core->store_data_port, 1);
    calendar_init(&core->divider, 1);
}

void core_report(const core_t *core, uint64_t clocks, FILE *out) {
    static const char *const WAITS[WAIT_COUNT] = { "front end", "rob", "scheduler", "load queue", "store queue",
                                                   "rename width" };
    fprintf(out, "%.3f clocks a step, %.3f micro-ops a step\n", (double)clocks / (double)core->instructions,
            (double)core->uops / (double)core->instructions);
    fprintf(out, "branches %.4f a step: %.4f decode redirects, %.4f mispredicts a step\n",
            (double)core->predictor.branches / (double)core->instructions,
            (double)core->predictor.decode_redirects / (double)core->instructions,
            (double)core->predictor.mispredicts / (double)core->instructions);
    double loads = (double)(core->loads ? core->loads : 1);
    fprintf(out, "code cache %.4f misses a step; loads %.4f a step: %.4f miss the data cache, %.4f forwarded\n",
            (double)core->icache.misses / (double)core->instructions, (double)core->loads / (double)core->instructions,
            (double)core->load_misses / loads, (double)core->forwarded / loads);
    fprintf(out, "bus: %llu fills (%.2f row hits), %llu dword writes, %llu uncached, busy %.3f of the clocks\n",
            (unsigned long long)core->memory.line_fills, (double)core->memory.row_hits / (double)(core->memory.line_fills ? core->memory.line_fills : 1),
            (unsigned long long)core->memory.writes, (unsigned long long)core->memory.uncached,
            (double)core->memory.busy_clocks / (double)(clocks ? clocks : 1));
    fprintf(out, "rename's clocks, by what held it (clocks a step):\n");
    for (int k = 0; k < WAIT_COUNT; k++)
        fprintf(out, "  %-12s %.4f\n", WAITS[k], (double)core->wait_clocks[k] / (double)core->instructions);
    fprintf(out, "micro-ops issued a step:\n");
    for (int k = 0; k < UOP_CLASS_COUNT; k++)
        if (core->issued[k]) fprintf(out, "  %-13s %.4f\n", uop_class_name((uop_class_t)k), (double)core->issued[k] / (double)core->instructions);
}
