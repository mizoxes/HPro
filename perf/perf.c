/* perf.c: the performance model's driver. Times Quake's trace on a machine
 * given as name=value settings over config.c's defaults, and reports the
 * clocks a frame over frames FIRST..LAST (the timedemo's window, D2) with
 * the counters behind them, and the machine's estimated cost (area.c).
 *
 * usage: perf TRACE [first=5] [last=80] [-config: print the settings] [-area: the cost alone]
 *             [name=value ...] */
#include "area.h"
#include "config.h"
#include "core.h"
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    static config_t config;
    static core_t core;
    int first_frame = 5, last_frame = 80, print_config = 0, area_only = 0;
    config_defaults(&config);
    if (argc < 2) { fprintf(stderr, "usage: perf TRACE [first=N] [last=N] [-config] [-area] [name=value ...]\n"); return 2; }
    for (int k = 2; k < argc; k++) {
        if (!strcmp(argv[k], "-config")) print_config = 1;
        else if (!strcmp(argv[k], "-area")) area_only = 1;
        else if (!strncmp(argv[k], "first=", 6)) first_frame = atoi(argv[k] + 6);
        else if (!strncmp(argv[k], "last=", 5)) last_frame = atoi(argv[k] + 5);
        else if (!config_set(&config, argv[k])) { fprintf(stderr, "perf: bad setting %s\n", argv[k]); return 2; }
    }
    if (print_config) config_print(&config, stdout);
    if (area_only) { area_report(&config, stdout); return 0; }
    FILE *trace = fopen(argv[1], "rb");
    if (!trace) { perror(argv[1]); return 1; }
    core_init(&core, &config);

    /* each instruction is timed once the next one shows where it went; a frame mark waits with it */
    static trace_record_t records[2];
    trace_record_t *pending = 0, *next = &records[0];
    int pending_frame = 0, status;
    uint64_t window_start = 0, window_end = 0, steps = 0;
    while ((status = trace_read(trace, next)) == 1) {
        if (next->is_frame) { pending_frame = (int)next->frame; continue; }
        if (pending) core_step(&core, pending, next->eip);
        steps++;
        if (pending_frame == first_frame - 1) { window_start = core_clock(&core); core_reset_counters(&core); }
        if (pending_frame == last_frame) { window_end = core_clock(&core); break; }
        pending_frame = 0;
        pending = next;
        next = &records[pending == &records[0]];
    }
    if (status < 0) { fprintf(stderr, "perf: malformed trace after %llu steps\n", (unsigned long long)steps); return 1; }
    if (!window_end) { fprintf(stderr, "perf: the trace ends before frame %d\n", last_frame); return 1; }
    uint64_t clocks = window_end - window_start;
    printf("%.0f clocks a frame over frames %d-%d\n", (double)clocks / (last_frame - first_frame + 1), first_frame, last_frame);
    core_report(&core, clocks, stdout);
    area_report(&config, stdout);
    return 0;
}
