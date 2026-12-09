/* unistd.h: write() and close() on descriptors open() never gives (the Quake port) */
#ifndef QUAKE_UNISTD_H
#define QUAKE_UNISTD_H
#include <stddef.h>
int write(int descriptor, const void *buffer, size_t count);
int close(int descriptor);
int unlink(const char *path);
#endif
