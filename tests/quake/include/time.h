/* time.h: no clock on the board's RAM-disk port; time() returns 0 */
#ifndef QUAKE_TIME_H
#define QUAKE_TIME_H
typedef long time_t;
time_t time(time_t *result);
#endif
