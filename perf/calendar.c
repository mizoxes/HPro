/* calendar.c: clock-by-clock booking of a resource (calendar.h). */
#include "calendar.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

void calendar_init(calendar_t *calendar, int capacity) {
    memset(calendar, 0, sizeof *calendar);
    calendar->capacity = capacity;
}

static void check_window(const calendar_t *calendar, uint64_t clock, uint64_t earliest, int duration) {
    if (clock - calendar->floor >= CALENDAR_WINDOW) {
        fprintf(stderr, "calendar: a booking of %d clocks from %llu reaches clock %llu, past the window from %llu"
                " (capacity %d)\n", duration, (unsigned long long)earliest, (unsigned long long)clock,
                (unsigned long long)calendar->floor, calendar->capacity);
        exit(1);
    }
}

uint64_t calendar_find(const calendar_t *calendar, uint64_t earliest, int duration) {
    uint64_t start = earliest < calendar->floor ? calendar->floor : earliest;
    for (int free_run = 0; free_run < duration; ) {
        uint64_t clock = start + (uint64_t)free_run;
        check_window(calendar, clock, earliest, duration);
        if (calendar->used[clock % CALENDAR_WINDOW] < calendar->capacity) free_run++;
        else { start = clock + 1; free_run = 0; }
    }
    return start;
}

void calendar_book(calendar_t *calendar, uint64_t start, int duration) {
    for (int k = 0; k < duration; k++) calendar->used[(start + (uint64_t)k) % CALENDAR_WINDOW]++;
}

void calendar_advance(calendar_t *calendar, uint64_t floor) {
    if (floor <= calendar->floor) return;
    if (floor - calendar->floor >= CALENDAR_WINDOW) memset(calendar->used, 0, sizeof calendar->used);
    else for (uint64_t clock = calendar->floor; clock < floor; clock++) calendar->used[clock % CALENDAR_WINDOW] = 0;
    calendar->floor = floor;
}
