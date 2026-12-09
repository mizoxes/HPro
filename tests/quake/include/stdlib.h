/* stdlib.h: the part the Quake port uses (qlibc.c) */
#ifndef QUAKE_STDLIB_H
#define QUAKE_STDLIB_H
#include <stddef.h>
void *malloc(size_t size);
void *calloc(size_t count, size_t size);
void *realloc(void *pointer, size_t size);
void free(void *pointer);
int atoi(const char *string);
long atol(const char *string);
double atof(const char *string);
long strtol(const char *string, char **end, int base);
unsigned long strtoul(const char *string, char **end, int base);
double strtod(const char *string, char **end);
int abs(int value);
long labs(long value);
void exit(int status);
void abort(void);
int rand(void);
void srand(unsigned int seed);
#define RAND_MAX 0x7FFF
char *getenv(const char *name);
void qsort(void *base, size_t count, size_t size, int (*compare)(const void *, const void *));
#endif
