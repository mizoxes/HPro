/* calendar.h: a resource booked clock by clock (an execution port, the bus).
 *
 * The model handles micro-ops in program order but their clocks are not in
 * order: a younger load can need the bus before an older store's write.
 * So a resource is a ring of clocks, each with a count of units in use,
 * and a booking takes the first run of free clocks at or after a time.
 * The ring covers WINDOW clocks from the oldest time that can still be
 * booked; the model moves that floor forward as fetch moves on. */
#ifndef CALENDAR_H
#define CALENDAR_H
#include <stdint.h>

enum { CALENDAR_WINDOW = 1 << 16 };

typedef struct {
    int      capacity;                          /* units: bookings a clock can hold */
    uint64_t floor;                             /* no booking starts before this clock */
    uint8_t  used[CALENDAR_WINDOW];             /* units booked, by clock mod WINDOW */
} calendar_t;

void calendar_init(calendar_t *calendar, int capacity);
/* the first clock >= earliest at which `duration` clocks in a row have a unit free */
uint64_t calendar_find(const calendar_t *calendar, uint64_t earliest, int duration);
/* books one unit for `duration` clocks from `start` (a clock calendar_find gave) */
void calendar_book(calendar_t *calendar, uint64_t start, int duration);
/* forgets the clocks before `floor` */
void calendar_advance(calendar_t *calendar, uint64_t floor);

#endif
