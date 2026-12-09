/* stdio.h: the part of stdio the Quake port uses (tests/c/quake/qlibc.c).
 * Files are read from the RAM disk (a preloaded pak, sys_hcpu.c); stdout
 * and stderr go to the board's debug window. */
#ifndef QUAKE_STDIO_H
#define QUAKE_STDIO_H
#include <stddef.h>
#include <stdarg.h>

typedef struct quake_file FILE;
extern FILE *stdout, *stderr;
#define EOF      (-1)
#define SEEK_SET 0
#define SEEK_CUR 1
#define SEEK_END 2

int printf(const char *format, ...);
int fprintf(FILE *file, const char *format, ...);
int sprintf(char *buffer, const char *format, ...);
int snprintf(char *buffer, size_t size, const char *format, ...);
int vsprintf(char *buffer, const char *format, va_list arguments);
int vsnprintf(char *buffer, size_t size, const char *format, va_list arguments);
int vprintf(const char *format, va_list arguments);
int vfprintf(FILE *file, const char *format, va_list arguments);
int sscanf(const char *string, const char *format, ...);
int fscanf(FILE *file, const char *format, ...);
int puts(const char *string);
int putchar(int character);
int fputs(const char *string, FILE *file);
int fputc(int character, FILE *file);
int fgetc(FILE *file);
#define getc(f)    fgetc(f)
#define putc(c, f) fputc(c, f)
FILE *fopen(const char *path, const char *mode);
int fclose(FILE *file);
size_t fread(void *buffer, size_t size, size_t count, FILE *file);
size_t fwrite(const void *buffer, size_t size, size_t count, FILE *file);
int fseek(FILE *file, long offset, int whence);
long ftell(FILE *file);
int fflush(FILE *file);
int feof(FILE *file);
int remove(const char *path);
#endif
