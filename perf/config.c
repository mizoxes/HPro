/* config.c: the defaults and the name=value settings (config.h). */
#include "config.h"
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

void config_defaults(config_t *config) {
    static const struct { uop_class_t cls; int latency, unpipelined; } LATENCIES[] = {
        { UOP_ALU, 1, 0 },        { UOP_SHIFT, 1, 0 },          { UOP_LEA, 1, 0 },
        { UOP_BRANCH, 1, 0 },     { UOP_IMUL, 4, 0 },           { UOP_DIV, 36, 1 },     /* DIV r32: EDX's */
        { UOP_LOAD, 3, 0 },       { UOP_STORE_ADDRESS, 1, 0 },  { UOP_STORE_DATA, 1, 0 },
        { UOP_FP_ADD, 3, 0 },     { UOP_FP_MUL, 5, 0 },         { UOP_FP_DIV, 38, 1 },  /* extended precision */
        { UOP_FP_MOVE, 1, 0 },    { UOP_FP_CONVERT, 3, 0 },     { UOP_FP_LONG, 60, 1 },
        { UOP_SERIAL, 20, 1 },
    };
    *config = (config_t){
        .fetch_bytes = 16, .decode_width = 2, .complex_decoders = 1, .microcode_uops = 4, .uop_queue = 12,
        .front_end_depth = 3, .mispredict_penalty = 2, .fxch_free = 1, .rep_end_mispredicts = 1,
        .btb_entries = 512, .btb_ways = 4, .history_bits = 10, .return_stack = 8,
        .rename_width = 3, .rob_entries = 32, .scheduler_entries = 16, .retire_width = 3,
        .load_queue = 12, .store_queue = 8, .alu_ports = 2, .fp_ports = 1, .memory_disambiguation = 0,
        .line_bytes = 16, .icache_bytes = 8192, .icache_ways = 4, .dcache_bytes = 8192, .dcache_ways = 4,
        .dcache_write_back = 0, .write_buffer = 8, .l2_bytes = 0, .l2_ways = 4, .l2_latency = 6,
        .bus_bytes = 4, .fills_in_flight = 1,
        .forward_latency = 3,
        .memory_first = 8, .memory_first_page_hit = 6, .memory_next = 1, .memory_page_bytes = 4096,
        .memory_banks = 4, .uncached_access = 3, .write_bus = 2,
    };
    for (size_t k = 0; k < sizeof LATENCIES / sizeof LATENCIES[0]; k++) {
        config->latency[LATENCIES[k].cls] = LATENCIES[k].latency;
        config->unpipelined[LATENCIES[k].cls] = LATENCIES[k].unpipelined;
    }
}

/* the plain fields, by name */
#define FIELD(name) { #name, offsetof(config_t, name) }
static const struct { const char *name; size_t offset; } FIELDS[] = {
    FIELD(fetch_bytes), FIELD(decode_width), FIELD(complex_decoders), FIELD(microcode_uops), FIELD(uop_queue),
    FIELD(front_end_depth), FIELD(mispredict_penalty), FIELD(recovery), FIELD(fxch_free), FIELD(rep_end_mispredicts),
    FIELD(btb_entries), FIELD(btb_ways), FIELD(history_bits), FIELD(local_history), FIELD(block_history), FIELD(return_stack),
    FIELD(rename_width), FIELD(rob_entries), FIELD(scheduler_entries), FIELD(integer_queue), FIELD(memory_queue),
    FIELD(fp_queue), FIELD(wakeup_extra), FIELD(retire_width),
    FIELD(load_queue), FIELD(store_queue), FIELD(alu_ports), FIELD(fp_ports), FIELD(p6_ports), FIELD(issue_width), FIELD(memory_disambiguation), FIELD(status_waits),
    FIELD(line_bytes), FIELD(code_line_bytes), FIELD(icache_bytes), FIELD(icache_ways), FIELD(dcache_bytes), FIELD(dcache_ways),
    FIELD(dcache_write_back), FIELD(write_buffer), FIELD(l2_bytes), FIELD(l2_ways), FIELD(l2_latency), FIELD(l2_on_bus), FIELD(bus_bytes), FIELD(fills_in_flight),
    FIELD(forward_latency),
    FIELD(memory_first), FIELD(memory_first_page_hit), FIELD(memory_next), FIELD(memory_page_bytes),
    FIELD(memory_banks), FIELD(uncached_access), FIELD(write_bus),
};
enum { FIELD_COUNT = sizeof FIELDS / sizeof FIELDS[0] };

static int *find(config_t *config, const char *name, size_t name_length) {
    for (int k = 0; k < FIELD_COUNT; k++)
        if (strlen(FIELDS[k].name) == name_length && !strncmp(FIELDS[k].name, name, name_length))
            return (int *)((char *)config + FIELDS[k].offset);
    static const char *const TABLES[] = { "latency.", "unpipelined." };
    for (int table = 0; table < 2; table++) {
        size_t prefix = strlen(TABLES[table]);
        if (name_length <= prefix || strncmp(name, TABLES[table], prefix)) continue;
        for (int cls = 0; cls < UOP_CLASS_COUNT; cls++) {
            const char *class_name = uop_class_name((uop_class_t)cls);
            if (strlen(class_name) == name_length - prefix && !strncmp(class_name, name + prefix, name_length - prefix))
                return table == 0 ? &config->latency[cls] : &config->unpipelined[cls];
        }
    }
    return 0;
}

int config_set(config_t *config, const char *assignment) {
    const char *equals = strchr(assignment, '=');
    if (!equals || !equals[1]) return 0;
    int *field = find(config, assignment, (size_t)(equals - assignment));
    char *end;
    long value = strtol(equals + 1, &end, 0);
    if (!field || *end || value < 0) return 0;
    *field = (int)value;
    return 1;
}

void config_print(const config_t *config, FILE *out) {
    config_t copy = *config;
    for (int k = 0; k < FIELD_COUNT; k++)
        fprintf(out, "%s=%d\n", FIELDS[k].name, *find(&copy, FIELDS[k].name, strlen(FIELDS[k].name)));
    for (int cls = 0; cls < UOP_CLASS_COUNT; cls++)
        fprintf(out, "latency.%s=%d%s\n", uop_class_name((uop_class_t)cls), config->latency[cls],
                config->unpipelined[cls] ? " (unpipelined)" : "");
}
