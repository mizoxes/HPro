/* check_decode.c: runs the decoder over a trace and checks it against what
 * the architectural model did: an instruction the decoder gives a load must
 * have read memory, one with a store must have written it, and the other
 * way round; a direct branch that was taken must have gone to its decoded
 * target. Prints the opcodes that disagree or that the decoder doesn't
 * know, with their counts.
 *
 * usage: check_decode TRACE [MAX_STEPS] */
#include "decode.h"
#include "../tools/trace/trace.h"
#include <stdio.h>
#include <stdlib.h>

enum { OPCODE_KEYS = 0x10000 };     /* an opcode byte, with the 0F byte or the ModRM reg field */

/* the opcode a record is filed under: the byte after the prefixes, then the second byte for 0F and the
 * ModRM byte for the x87, or the reg field for the groups that pick their operation by it */
static unsigned opcode_key(const trace_record_t *record) {
    int k = 0;
    while (k < record->length - 1 && (record->bytes[k] == 0x66 || record->bytes[k] == 0xF2 || record->bytes[k] == 0xF3 ||
           record->bytes[k] == 0xF0 || (record->bytes[k] & 0xE7) == 0x26 || record->bytes[k] == 0x64 ||
           record->bytes[k] == 0x65))
        k++;
    unsigned op = record->bytes[k], next = k + 1 < record->length ? record->bytes[k + 1] : 0;
    if (op == 0x0F || (op >= 0xD8 && op <= 0xDF && next >= 0xC0)) return op << 8 | next;
    if (op >= 0xD8 && op <= 0xDF) return op << 8 | (next & 0x38);
    if (op == 0x80 || op == 0x81 || op == 0x83 || op == 0xF6 || op == 0xF7 || op == 0xFE || op == 0xFF ||
        op == 0xC0 || op == 0xC1 || (op >= 0xD0 && op <= 0xD3))
        return op << 8 | (next & 0x38);
    return op << 8;
}

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: check_decode TRACE [MAX_STEPS]\n"); return 2; }
    FILE *trace = fopen(argv[1], "rb");
    if (!trace) { perror(argv[1]); return 1; }
    unsigned long long max_steps = argc > 2 ? strtoull(argv[2], 0, 0) : ~0ull;
    static unsigned long long unknown[OPCODE_KEYS], disagree[OPCODE_KEYS];
    static uint8_t example[OPCODE_KEYS][TRACE_MAX_LENGTH + 1];
    static trace_record_t record;
    unsigned long long steps = 0, uops = 0, microcoded = 0, wrong_targets = 0;
    uint32_t fall_through = 0, direct_target = 0;               /* the previous instruction's, if a direct branch */
    int direct = 0;
    fp_stack_t stack;
    fp_stack_reset(&stack);
    int status;
    while (steps < max_steps && (status = trace_read(trace, &record)) == 1) {
        if (record.is_frame) continue;
        steps++;
        if (direct && record.eip != fall_through && record.eip != direct_target) wrong_targets++;
        insn_t insn;
        decode(record.bytes, record.length, &stack, 1, &insn);
        fall_through = record.eip + record.length;
        direct_target = fall_through + (uint32_t)insn.displacement;
        direct = insn.branch == BRANCH_CONDITIONAL || insn.branch == BRANCH_JUMP || insn.branch == BRANCH_CALL;
        uops += (unsigned long long)insn.uop_count;
        unsigned key = opcode_key(&record);
        if (!example[key][0]) { example[key][0] = record.length; for (int b = 0; b < record.length; b++) example[key][b + 1] = record.bytes[b]; }
        if (!insn.known) { unknown[key]++; continue; }
        if (insn.has_load < 0) { microcoded++; continue; }
        int reads = 0, writes = 0;
        for (int k = 0; k < record.access_count; k++) {
            if (record.accesses[k].kind & ACCESS_PORT) continue;
            if (record.accesses[k].kind & ACCESS_WRITE) writes = 1; else reads = 1;
        }
        int empty_repeat = insn.repeated && record.access_count == 0;   /* (a REP with ECX = 0 touches nothing) */
        if (!empty_repeat && (reads != insn.has_load || writes != insn.has_store)) disagree[key]++;
    }
    if (status < 0) { fprintf(stderr, "malformed trace after %llu steps\n", steps); return 1; }
    printf("%llu steps, %.3f micro-ops a step, %llu microcoded, %llu direct branches to a wrong target\n",
           steps, (double)uops / (double)steps, microcoded, wrong_targets);
    int problems = wrong_targets != 0;
    for (unsigned key = 0; key < OPCODE_KEYS; key++) {
        if (!unknown[key] && !disagree[key]) continue;
        problems++;
        printf("%-9s %04X %10llu  e.g.", unknown[key] ? "unknown" : "disagrees", key,
               unknown[key] ? unknown[key] : disagree[key]);
        for (int b = 0; b < example[key][0]; b++) printf(" %02X", example[key][b + 1]);
        printf("\n");
    }
    return problems ? 1 : 0;
}
