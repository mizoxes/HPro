/* qtrace.c: runs Quake on the architectural model alone and writes its
 * instruction trace (trace.h) for the performance model (step 3, D9).
 *
 * The memory is the board's as Quake sees it: 64 MB of RAM from 0, the
 * display controller's VRAM at E000_0000 (writes go nowhere, reads give FFh:
 * the model has no chipset), FFh elsewhere. The program, its argument line
 * and its pak are loaded where the port expects them (the program at 0, the
 * arguments at 013FF000h, the pak at 01400000h) and the model starts at 0 in
 * its reset state (HSoC's boot ROM only jumps there). The port's debug
 * window: OUT B0h a console character ((sequence << 8) | character), printed
 * here; OUT B4h the frame count after each frame, a frame record in the
 * trace. Port reads give FFFFFFFFh. The run ends when Quake halts (Sys_Quit).
 *
 * usage: qtrace PROGRAM.bin PAK ARGS.txt TRACE [MAX_STEPS]
 * prints the console, then each frame's instruction count. */
#include "../../model/model.h"
#include "trace.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
    RAM_BYTES    = 64u << 20,
    ARGS_ADDRESS = 0x013FF000u,
    PAK_ADDRESS  = 0x01400000u,
    CONSOLE_PORT = 0xB0,
    FRAME_PORT   = 0xB4,
};

static uint8_t *ram;
static model_t model;
static FILE    *trace;

/* the step being recorded: its fetched bytes and its data accesses */
static uint8_t        step_bytes[TRACE_MAX_LENGTH];
static int            step_length;          /* bytes fetched (more than 15 is an error) */
static trace_access_t step_accesses[TRACE_MAX_ACCESSES];
static int            step_access_count;
static uint32_t       frame_done;           /* the frame number OUT B4h gave in this step, 0 if none */

static uint8_t memory_byte(uint32_t address) {
    return address < RAM_BYTES ? ram[address] : 0xFF;
}
static void record_access(uint32_t address, int bytes, uint8_t flags) {
    if (step_access_count == TRACE_MAX_ACCESSES) { printf("qtrace: more than %d accesses in a step\n", TRACE_MAX_ACCESSES); exit(1); }
    step_accesses[step_access_count++] = (trace_access_t){ address, (uint8_t)(flags | bytes) };
}
static uint32_t bus_read(void *context, uint32_t address, int bytes) {
    uint32_t value = 0;
    (void)context;
    for (int k = 0; k < bytes; k++) value |= (uint32_t)memory_byte(address + (uint32_t)k) << (8 * k);
    if (model.fetching) {
        for (int k = 0; k < bytes; k++) {
            if (step_length < TRACE_MAX_LENGTH) step_bytes[step_length] = (uint8_t)(value >> (8 * k));
            step_length++;
        }
    } else {
        record_access(address, bytes, 0);
    }
    return value;
}
static void bus_write(void *context, uint32_t address, int bytes, uint32_t value) {
    (void)context;
    for (int k = 0; k < bytes; k++)
        if (address + (uint32_t)k < RAM_BYTES) ram[address + (uint32_t)k] = (uint8_t)(value >> (8 * k));
    record_access(address, bytes, ACCESS_WRITE);
}
static uint32_t bus_in(void *context, uint16_t port, int bytes) {
    (void)context;
    record_access(port, bytes, ACCESS_PORT);
    return 0xFFFFFFFFu;
}
static void bus_out(void *context, uint16_t port, int bytes, uint32_t value) {
    (void)context;
    record_access(port, bytes, ACCESS_PORT | ACCESS_WRITE);
    if (port == CONSOLE_PORT) putchar((int)(value & 0xFF));
    if (port == FRAME_PORT) frame_done = value;
}
static int bus_acknowledge(void *context) { (void)context; return 0; }

static void load_file(const char *path, uint32_t address) {
    FILE *file = fopen(path, "rb");
    if (!file) { printf("qtrace: cannot read %s\n", path); exit(2); }
    size_t room = RAM_BYTES - address, got = fread(ram + address, 1, room, file);
    if (got == room && getc(file) != EOF) { printf("qtrace: %s doesn't fit at %08X\n", path, address); exit(2); }
    fclose(file);
}
static void put_u32(uint32_t value) {
    uint8_t word[4] = { (uint8_t)value, (uint8_t)(value >> 8), (uint8_t)(value >> 16), (uint8_t)(value >> 24) };
    fwrite(word, 1, 4, trace);
}
static void write_instruction(uint32_t eip) {
    putc(RECORD_INSTRUCTION | step_access_count, trace);
    put_u32(eip);
    putc(step_length, trace);
    fwrite(step_bytes, 1, (size_t)step_length, trace);
    for (int k = 0; k < step_access_count; k++) {
        put_u32(step_accesses[k].address);
        putc(step_accesses[k].kind, trace);
    }
}

int main(int argc, char **argv) {
    if (argc < 5) { printf("usage: qtrace PROGRAM.bin PAK ARGS.txt TRACE [MAX_STEPS]\n"); return 2; }
    unsigned long long max_steps = argc > 5 ? strtoull(argv[5], 0, 0) : ~0ull;
    ram = calloc(RAM_BYTES, 1);
    trace = fopen(argv[4], "wb");
    if (!ram || !trace) { printf("qtrace: no memory, or cannot write %s\n", argv[4]); return 2; }
    setvbuf(trace, 0, _IOFBF, 1 << 22);
    load_file(argv[1], 0);
    load_file(argv[3], ARGS_ADDRESS);
    load_file(argv[2], PAK_ADDRESS);
    model.bus = (bus_t){ 0, bus_read, bus_write, bus_in, bus_out, bus_acknowledge };
    model_reset(&model, 0);

    unsigned long long steps = 0, frame_start = 0;
    step_t outcome = STEP_OK;
    for (; steps < max_steps; steps++) {
        uint32_t eip = model.seg[CS].base + model.eip;
        step_length = 0; step_access_count = 0; frame_done = 0;
        outcome = model_step(&model);
        if (outcome == STEP_HALTED || outcome == STEP_SHUTDOWN) break;
        if (outcome == STEP_OK) {
            if (step_length < 1 || step_length > TRACE_MAX_LENGTH) {
                printf("qtrace: step %llu at %08X fetched %d bytes\n", steps, eip, step_length);
                return 1;
            }
            write_instruction(eip);
        }
        if (frame_done) {
            putc(RECORD_FRAME, trace);
            put_u32(frame_done);
            fprintf(stderr, "frame %u: %llu instructions\n", frame_done, steps + 1 - frame_start);
            frame_start = steps + 1;
        }
    }
    fclose(trace);
    printf("qtrace: %llu steps, ended by %s\n", steps,
           outcome == STEP_HALTED ? "HLT" : outcome == STEP_SHUTDOWN ? "a shutdown" : "the step limit");
    return outcome == STEP_SHUTDOWN;
}
