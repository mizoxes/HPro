/* test_core.c: the timing model on small loops whose clocks can be worked
 * out by hand. Each loop is a body of instructions and a JMP back, run
 * long enough that the predictor and caches are warm; the clocks an
 * iteration takes are compared with the expected figure (exact: the
 * model is deterministic). Loads and stores use one cached dword at 0x1000. */
#include "core.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { BODY_ADDRESS = 0x10000, DATA_ADDRESS = 0x1000, WARM = 200, MEASURED = 1000 };

typedef struct {
    const char *name;
    const char *body[8];            /* the instructions in hex, each a string ("01 D8"); a JMP back is added */
    double      clocks;             /* expected clocks an iteration */
    const char *setting;            /* a config setting for this loop, or 0 */
} loop_test_t;

static int parse(const char *hex, uint8_t *bytes) {
    int length = 0;
    for (const char *p = hex; *p; ) {
        if (*p == ' ') { p++; continue; }
        bytes[length++] = (uint8_t)strtol((char[]){ p[0], p[1], 0 }, 0, 16);
        p += 2;
    }
    return length;
}

/* the loop's instructions as trace records, with the reads and writes the decoder says they make */
static int build(const loop_test_t *test, trace_record_t *records) {
    int count = 0;
    uint32_t eip = BODY_ADDRESS;
    for (; test->body[count]; count++) {
        trace_record_t *record = &records[count];
        memset(record, 0, sizeof *record);
        record->eip = eip;
        record->length = (uint8_t)parse(test->body[count], record->bytes);
        insn_t insn;
        fp_stack_t stack;
        fp_stack_reset(&stack);
        decode(record->bytes, record->length, &stack, 1, &insn);
        if (insn.has_load > 0) record->accesses[record->access_count++] = (trace_access_t){ DATA_ADDRESS, 4 };
        if (insn.has_store > 0) record->accesses[record->access_count++] = (trace_access_t){ DATA_ADDRESS, 4 | ACCESS_WRITE };
        eip += record->length;
    }
    trace_record_t *jump = &records[count];                     /* JMP rel8 back to the body */
    memset(jump, 0, sizeof *jump);
    jump->eip = eip;
    jump->length = 2;
    jump->bytes[0] = 0xEB;
    jump->bytes[1] = (uint8_t)(BODY_ADDRESS - (eip + 2));
    return count + 1;
}

static double clocks_an_iteration(const loop_test_t *test) {
    static core_t core;
    static trace_record_t records[9];
    config_t config;
    config_defaults(&config);
    if (test->setting && !config_set(&config, test->setting)) { fprintf(stderr, "bad setting %s\n", test->setting); exit(2); }
    memset(&core, 0, sizeof core);
    core_init(&core, &config);
    int count = build(test, records);
    uint64_t start = 0;
    for (int iteration = 0; iteration < WARM + MEASURED; iteration++) {
        if (iteration == WARM) start = core_clock(&core);
        for (int k = 0; k < count; k++)
            core_step(&core, &records[k], k + 1 < count ? records[k + 1].eip : records[0].eip);
    }
    return (double)(core_clock(&core) - start) / MEASURED;
}

int main(void) {
    static const loop_test_t TESTS[] = {
        /* four dependent ADDs: one clock each */
        { "add chain", { "01 D8", "01 D8", "01 D8", "01 D8" }, 4, 0 },
        /* the same with wakeup and select in separate clocks: two each */
        { "add chain, slow wakeup", { "01 D8", "01 D8", "01 D8", "01 D8" }, 8, "wakeup_extra=1" },
        /* the loop's 5 instructions decode 2 a clock: fetch runs ahead through the JMP, so it pairs with the
           next iteration's first ADD */
        { "independent adds", { "83 C0 01", "83 C3 01", "83 C1 01", "83 C2 01" }, 2.5, 0 },
        /* IMUL EAX, EAX: 4 clocks */
        { "imul chain", { "0F AF C0", "0F AF C0" }, 8, 0 },
        /* MOV EAX, [EAX]: a load hitting the cache, 3 clocks */
        { "load chain", { "8B 00", "8B 00" }, 6, 0 },
        /* FMUL ST, ST(1): 5 clocks */
        { "fmul chain", { "D8 C9", "D8 C9" }, 10, 0 },
        /* FADD ST, ST(1); FXCH: each FADD needs the other's result, 3 clocks each; FXCH free */
        { "fadd fxch", { "D8 C1", "D9 C9", "D8 C1", "D9 C9" }, 6, 0 },
        /* the same with FXCH as a micro-op: one more clock in each FADD's chain */
        { "fadd fxch paid", { "D8 C1", "D9 C9", "D8 C1", "D9 C9" }, 8, "fxch_free=0" },
        /* DIV ECX: 36 clocks (HPro's divider, to EDX), unpipelined; two independent ones still take 72 */
        { "div", { "F7 F1", "F7 F1" }, 72, 0 },
        /* ADD [mem], 1 twice: load 3 + add 1 + store data 1, then the next load forwards (3 + 1 + 1 again) */
        { "read-modify-write", { "83 00 01", "83 00 01" }, 10, 0 },
    };
    int failures = 0;
    for (size_t k = 0; k < sizeof TESTS / sizeof TESTS[0]; k++) {
        double clocks = clocks_an_iteration(&TESTS[k]);
        int ok = clocks == TESTS[k].clocks;
        failures += !ok;
        printf("%-24s %6.2f clocks an iteration%s", TESTS[k].name, clocks, ok ? "" : "  FAILS: expected");
        if (!ok) printf(" %.2f", TESTS[k].clocks);
        printf("\n");
    }
    return failures != 0;
}
