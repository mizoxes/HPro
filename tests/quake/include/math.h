/* math.h: the part the Quake port uses (qlibc.c: the x87's own
 * instructions, FSIN, FCOS, FPATAN, FSQRT, FRNDINT, F2XM1, FYL2X) */
#ifndef QUAKE_MATH_H
#define QUAKE_MATH_H
double sin(double x);
double cos(double x);
double tan(double x);
double atan(double x);
double atan2(double y, double x);
double asin(double x);
double acos(double x);
double sqrt(double x);
double floor(double x);
double ceil(double x);
double fabs(double x);
double fmod(double x, double y);
double pow(double x, double y);
double exp(double x);
double log(double x);
double log10(double x);
#endif
