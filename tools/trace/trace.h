/* trace.h: the instruction trace's format, shared by its writer (qtrace.c) and
 * its readers (the performance model, step 3).
 *
 * A trace is the architectural model's retired instruction stream: one
 * record for each model step (an instruction, or one element of a REP
 * string), in order, with the data accesses the step made. Little endian,
 * no header, records back to back:
 *
 *   instruction record:
 *     u8   tag             RECORD_INSTRUCTION | access count (0 to 127)
 *     u32  eip             the linear address of the instruction's first byte
 *     u8   length          its bytes, prefixes included (1 to 15)
 *     u8   bytes[length]   the instruction's bytes
 *     then for each data access, in the order the model made them:
 *     u32  address         physical (Quake runs with paging off: also linear)
 *     u8   kind            ACCESS_* flags | size in bytes (1, 2 or 4)
 *
 *   frame record (after each frame Quake finishes):
 *     u8   tag             RECORD_FRAME
 *     u32  frame           the frame number, from 1
 *
 * Code fetches are not data accesses: a reader has the instruction's EIP
 * and length. A step that delivered an event (none in Quake's run) has no
 * record. */
#ifndef TRACE_H
#define TRACE_H
#include <stdint.h>
#include <stdio.h>

enum {
    RECORD_FRAME       = 0x01,
    RECORD_INSTRUCTION = 0x80,      /* the low 7 bits: the access count */
};
enum {
    ACCESS_SIZE_MASK = 0x07,        /* 1, 2 or 4 bytes */
    ACCESS_WRITE     = 0x08,        /* a store (else a load) */
    ACCESS_PORT      = 0x10,        /* an I/O port (IN, OUT, INS, OUTS), else memory */
};
enum { TRACE_MAX_ACCESSES = 127, TRACE_MAX_LENGTH = 15 };

typedef struct {
    uint32_t address;
    uint8_t  kind;
} trace_access_t;

/* one decoded record: an instruction (is_frame = 0) or a frame mark */
typedef struct {
    int            is_frame;
    uint32_t       frame;                       /* (a frame record) */
    uint32_t       eip;                         /* (an instruction record, from here on) */
    uint8_t        length;
    uint8_t        bytes[TRACE_MAX_LENGTH];
    uint8_t        access_count;
    trace_access_t accesses[TRACE_MAX_ACCESSES];
} trace_record_t;

/* reads the next record; returns 0 at the end of the trace, -1 on a malformed one */
static inline int trace_read(FILE *trace, trace_record_t *record) {
    int tag = getc(trace);
    uint8_t word[4];
    if (tag == EOF) return 0;
    if (tag == RECORD_FRAME) {
        if (fread(word, 1, 4, trace) != 4) return -1;
        record->is_frame = 1;
        record->frame = (uint32_t)word[0] | (uint32_t)word[1] << 8 | (uint32_t)word[2] << 16 | (uint32_t)word[3] << 24;
        return 1;
    }
    if (!(tag & RECORD_INSTRUCTION)) return -1;
    record->is_frame = 0;
    record->access_count = (uint8_t)(tag & 0x7F);
    if (fread(word, 1, 4, trace) != 4) return -1;
    record->eip = (uint32_t)word[0] | (uint32_t)word[1] << 8 | (uint32_t)word[2] << 16 | (uint32_t)word[3] << 24;
    int length = getc(trace);
    if (length < 1 || length > TRACE_MAX_LENGTH) return -1;
    record->length = (uint8_t)length;
    if (fread(record->bytes, 1, (size_t)length, trace) != (size_t)length) return -1;
    for (int k = 0; k < record->access_count; k++) {
        uint8_t entry[5];
        if (fread(entry, 1, 5, trace) != 5) return -1;
        record->accesses[k].address = (uint32_t)entry[0] | (uint32_t)entry[1] << 8 | (uint32_t)entry[2] << 16 |
                                      (uint32_t)entry[3] << 24;
        record->accesses[k].kind = entry[4];
    }
    return 1;
}

#endif
