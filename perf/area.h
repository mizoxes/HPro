/* area.h: a rough Cyclone V cost of a configured machine: ALMs, M10K
 * blocks and DSP blocks, structure by structure (area.c).
 *
 * Every figure is an estimate from per-structure formulas whose constants
 * are guesses (named, one place, in area.c), to be replaced by Quartus's
 * figures for real blocks (D4) as they are built. Its use until then is
 * comparing configurations, not promising a fit. */
#ifndef AREA_H
#define AREA_H
#include "config.h"
#include <stdio.h>

typedef struct {
    int alms, m10ks, dsps;
} area_t;

/* prints each structure's estimate and returns the total (CPU, board and MiSTer framework) */
area_t area_report(const config_t *config, FILE *out);

#endif
