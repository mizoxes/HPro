/* qlibc.c: the C library the Quake port needs on the board (no operating
 * system): strings and memory, formatted output to the debug window's
 * console port (sys_board.c), a bump allocator, number parsing, and the
 * math functions on the x87's own instructions. Files: fopen() opens the
 * RAM disk's files for reading (sys_board.c: the pak, from which Quake
 * reads its demos through stdio); writing fails (a config, save games,
 * which Quake skips then). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <math.h>
#include <time.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

void quake_console_write(const char *text, size_t length);   /* sys_board.c: the debug window */
int quake_ram_disk_find(const char *path, unsigned char **base, long *size);   /* sys_board.c */
void quake_halt(void) __attribute__((noreturn));            /* sys_board.c */

int errno;
FILE *stdout = (FILE *)1, *stderr = (FILE *)2;

/* ---- memory and strings ---- */
/* (memcpy and memset as DOS Quake's libc had them: REP MOVSD / STOSD, then
 * the last bytes) */
void *memcpy(void *destination, const void *source, size_t count) {
    void *d = destination;
    const void *s = source;
    size_t dwords = count >> 2, bytes = count & 3;
    __asm__ volatile("cld; rep movsl; movl %3, %%ecx; rep movsb"
                     : "+D"(d), "+S"(s), "+c"(dwords) : "r"(bytes) : "memory");
    return destination;
}

void *memmove(void *destination, const void *source, size_t count) {
    unsigned char *d = destination;
    const unsigned char *s = source;
    if (d < s) while (count--) *d++ = *s++;
    else { d += count; s += count; while (count--) *--d = *--s; }
    return destination;
}

void *memset(void *destination, int value, size_t count) {
    void *d = destination;
    unsigned long pattern = (unsigned char)value * 0x01010101UL;
    size_t dwords = count >> 2, bytes = count & 3;
    __asm__ volatile("cld; rep stosl; movl %3, %%ecx; rep stosb"
                     : "+D"(d), "+c"(dwords), "+a"(pattern) : "r"(bytes) : "memory");
    return destination;
}

int memcmp(const void *a, const void *b, size_t count) {
    const unsigned char *x = a, *y = b;
    for (; count; count--, x++, y++) if (*x != *y) return *x - *y;
    return 0;
}

size_t strlen(const char *string) { const char *s = string; while (*s) s++; return (size_t)(s - string); }
char *strcpy(char *destination, const char *source) { char *d = destination; while ((*d++ = *source++) != 0) ; return destination; }

char *strncpy(char *destination, const char *source, size_t count) {
    char *d = destination;
    while (count && *source) { *d++ = *source++; count--; }
    while (count--) *d++ = 0;
    return destination;
}

char *strcat(char *destination, const char *source) { strcpy(destination + strlen(destination), source); return destination; }

char *strncat(char *destination, const char *source, size_t count) {
    char *d = destination + strlen(destination);
    while (count-- && *source) *d++ = *source++;
    *d = 0;
    return destination;
}

int strcmp(const char *a, const char *b) {
    while (*a && *a == *b) { a++; b++; }
    return (unsigned char)*a - (unsigned char)*b;
}

int strncmp(const char *a, const char *b, size_t count) {
    for (; count; count--, a++, b++) {
        if (*a != *b) return (unsigned char)*a - (unsigned char)*b;
        if (!*a) return 0;
    }
    return 0;
}

int strcasecmp(const char *a, const char *b) {
    while (*a && tolower((unsigned char)*a) == tolower((unsigned char)*b)) { a++; b++; }
    return tolower((unsigned char)*a) - tolower((unsigned char)*b);
}

int strncasecmp(const char *a, const char *b, size_t count) {
    for (; count; count--, a++, b++) {
        int x = tolower((unsigned char)*a), y = tolower((unsigned char)*b);
        if (x != y) return x - y;
        if (!x) return 0;
    }
    return 0;
}

char *strchr(const char *string, int character) {
    for (;; string++) {
        if (*string == (char)character) return (char *)string;
        if (!*string) return 0;
    }
}

char *strrchr(const char *string, int character) {
    const char *found = 0;
    for (;; string++) {
        if (*string == (char)character) found = string;
        if (!*string) return (char *)found;
    }
}

char *strstr(const char *haystack, const char *needle) {
    size_t length = strlen(needle);
    for (; *haystack; haystack++) if (strncmp(haystack, needle, length) == 0) return (char *)haystack;
    return length == 0 ? (char *)haystack : 0;
}

char *strdup(const char *string) {
    char *copy = malloc(strlen(string) + 1);
    if (copy) strcpy(copy, string);
    return copy;
}

char *strerror(int number) { (void)number; return "error"; }

/* ---- ctype (ASCII) ---- */
int isdigit(int c)  { return c >= '0' && c <= '9'; }
int isspace(int c)  { return c == ' ' || (c >= '\t' && c <= '\r'); }
int isupper(int c)  { return c >= 'A' && c <= 'Z'; }
int islower(int c)  { return c >= 'a' && c <= 'z'; }
int isalpha(int c)  { return isupper(c) || islower(c); }
int isalnum(int c)  { return isalpha(c) || isdigit(c); }
int isprint(int c)  { return c >= 0x20 && c < 0x7F; }
int isxdigit(int c) { return isdigit(c) || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'); }
int toupper(int c)  { return islower(c) ? c - 'a' + 'A' : c; }
int tolower(int c)  { return isupper(c) ? c - 'A' + 'a' : c; }

/* ---- the allocator: a bump pointer through a fixed region (sys_board.c's
 * map); free() keeps nothing (Quake allocates once, its hunk) ---- */
extern unsigned char quake_malloc_start[], quake_malloc_end[];   /* sys_board.c */
static unsigned char *malloc_next;

void *malloc(size_t size) {
    unsigned char *block;
    if (!malloc_next) malloc_next = quake_malloc_start;
    size = (size + 15) & ~(size_t)15;
    if ((size_t)(quake_malloc_end - malloc_next) < size) return 0;
    block = malloc_next;
    malloc_next += size;
    return block;
}

void *calloc(size_t count, size_t size) {
    void *block = malloc(count * size);
    if (block) memset(block, 0, count * size);
    return block;
}

void *realloc(void *pointer, size_t size) {   /* (copies all it may: the old size isn't kept) */
    void *block = malloc(size);
    if (block && pointer) memmove(block, pointer, size);
    return block;
}

void free(void *pointer) { (void)pointer; }

/* ---- numbers ---- */
int abs(int value) { return value < 0 ? -value : value; }
long labs(long value) { return value < 0 ? -value : value; }

long strtol(const char *string, char **end, int base) {
    unsigned long magnitude;
    int negative = 0;
    while (isspace((unsigned char)*string)) string++;
    if (*string == '-') { negative = 1; string++; } else if (*string == '+') string++;
    magnitude = strtoul(string, end, base);
    return negative ? -(long)magnitude : (long)magnitude;
}

unsigned long strtoul(const char *string, char **end, int base) {
    unsigned long value = 0;
    while (isspace((unsigned char)*string)) string++;
    if ((base == 0 || base == 16) && string[0] == '0' && (string[1] == 'x' || string[1] == 'X')) { string += 2; base = 16; }
    else if (base == 0) base = string[0] == '0' ? 8 : 10;
    for (;; string++) {
        int digit;
        if (isdigit((unsigned char)*string)) digit = *string - '0';
        else if (isalpha((unsigned char)*string)) digit = tolower((unsigned char)*string) - 'a' + 10;
        else break;
        if (digit >= base) break;
        value = value * (unsigned long)base + (unsigned long)digit;
    }
    if (end) *end = (char *)string;
    return value;
}

int atoi(const char *string) { return (int)strtol(string, 0, 10); }
long atol(const char *string) { return strtol(string, 0, 10); }

double strtod(const char *string, char **end) {
    double value = 0.0, scale;
    int negative = 0, exponent = 0, exponent_negative = 0;
    while (isspace((unsigned char)*string)) string++;
    if (*string == '-') { negative = 1; string++; } else if (*string == '+') string++;
    while (isdigit((unsigned char)*string)) value = value * 10.0 + (*string++ - '0');
    if (*string == '.') {
        string++;
        scale = 0.1;
        while (isdigit((unsigned char)*string)) { value += (*string++ - '0') * scale; scale *= 0.1; }
    }
    if (*string == 'e' || *string == 'E') {
        const char *mark = string++;
        if (*string == '-') { exponent_negative = 1; string++; } else if (*string == '+') string++;
        if (!isdigit((unsigned char)*string)) string = mark;
        else while (isdigit((unsigned char)*string)) exponent = exponent * 10 + (*string++ - '0');
        while (exponent--) value = exponent_negative ? value / 10.0 : value * 10.0;
    }
    if (end) *end = (char *)string;
    return negative ? -value : value;
}

double atof(const char *string) { return strtod(string, 0); }

static unsigned long random_state = 1;
int rand(void) { random_state = random_state * 1103515245UL + 12345UL; return (int)((random_state >> 16) & 0x7FFF); }
void srand(unsigned int seed) { random_state = seed; }
char *getenv(const char *name) { (void)name; return 0; }
time_t time(time_t *result) { if (result) *result = 0; return 0; }
void exit(int status) { (void)status; quake_halt(); }
void abort(void) { quake_halt(); }

void qsort(void *base, size_t count, size_t size, int (*compare)(const void *, const void *)) {
    unsigned char *bytes = base;   /* (an insertion sort: Quake sorts little) */
    size_t i, j, k;
    for (i = 1; i < count; i++)
        for (j = i; j > 0 && compare(bytes + (j - 1) * size, bytes + j * size) > 0; j--)
            for (k = 0; k < size; k++) {
                unsigned char t = bytes[(j - 1) * size + k];
                bytes[(j - 1) * size + k] = bytes[j * size + k];
                bytes[j * size + k] = t;
            }
}

/* ---- formatted output ---- */
typedef struct { char *buffer; size_t size, length; } output_t;   /* length counts all, stored or not */

static void put_char(output_t *out, char c) {
    if (out->length + 1 < out->size) out->buffer[out->length] = c;
    out->length++;
}

static void put_padded(output_t *out, const char *text, size_t length, int width, int left, char pad) {
    int fill = width - (int)length;
    if (!left && pad == '0' && length > 0 && (text[0] == '-' || text[0] == '+' || text[0] == ' ')) {
        put_char(out, text[0]); text++; length--;   /* (the sign before the zeros) */
    }
    if (!left) while (fill-- > 0) put_char(out, pad);
    while (length--) put_char(out, *text++);
    if (left) while (fill-- > 0) put_char(out, ' ');
}

static size_t format_unsigned(char *digits, unsigned long value, unsigned base, int upper) {
    char reversed[24];
    size_t count = 0, i;
    const char *set = upper ? "0123456789ABCDEF" : "0123456789abcdef";
    do { reversed[count++] = set[value % base]; value /= base; } while (value);
    for (i = 0; i < count; i++) digits[i] = reversed[count - 1 - i];
    return count;
}

/* a double with `precision` decimals (values beyond 4e9 lose their low digits) */
static size_t format_fixed(char *text, double value, int precision, char sign) {
    size_t length = 0;
    double rounding = 0.5, fraction;
    unsigned long whole;
    int i;
    if (value < 0) { text[length++] = '-'; value = -value; }
    else if (sign) text[length++] = sign;
    if (precision > 9) precision = 9;
    for (i = 0; i < precision; i++) rounding /= 10.0;
    value += rounding;
    if (value >= 4294967295.0) value = 4294967295.0;
    whole = (unsigned long)value;
    fraction = value - (double)whole;
    length += format_unsigned(text + length, whole, 10, 0);
    if (precision > 0) {
        text[length++] = '.';
        for (i = 0; i < precision; i++) {
            int digit;
            fraction *= 10.0;
            digit = (int)fraction;
            if (digit > 9) digit = 9;
            text[length++] = (char)('0' + digit);
            fraction -= digit;
        }
    }
    return length;
}

int vsnprintf(char *buffer, size_t size, const char *format, va_list arguments) {
    output_t out;
    out.buffer = buffer; out.size = size; out.length = 0;
    for (; *format; format++) {
        int left = 0, width = 0, precision = -1, is_long = 0;
        char pad = ' ', sign = 0, text[64];
        size_t length;
        if (*format != '%') { put_char(&out, *format); continue; }
        format++;
        for (;; format++) {
            if (*format == '-') left = 1;
            else if (*format == '0') pad = '0';
            else if (*format == '+') sign = '+';
            else if (*format == ' ') { if (!sign) sign = ' '; }
            else if (*format == '#') ;
            else break;
        }
        if (*format == '*') { width = va_arg(arguments, int); format++; }
        else while (isdigit((unsigned char)*format)) width = width * 10 + (*format++ - '0');
        if (*format == '.') {
            format++;
            precision = 0;
            if (*format == '*') { precision = va_arg(arguments, int); format++; }
            else while (isdigit((unsigned char)*format)) precision = precision * 10 + (*format++ - '0');
        }
        while (*format == 'l' || *format == 'h') { if (*format == 'l') is_long = 1; format++; }
        switch (*format) {
        case 'd': case 'i': {
            long value = is_long ? va_arg(arguments, long) : va_arg(arguments, int);
            length = 0;
            if (value < 0) { text[length++] = '-'; value = -value; }
            else if (sign) text[length++] = sign;
            length += format_unsigned(text + length, (unsigned long)value, 10, 0);
            put_padded(&out, text, length, width, left, pad);
            break;
        }
        case 'u': case 'x': case 'X': case 'o': {
            unsigned long value = is_long ? va_arg(arguments, unsigned long) : va_arg(arguments, unsigned int);
            length = format_unsigned(text, value, *format == 'u' ? 10 : *format == 'o' ? 8 : 16, *format == 'X');
            put_padded(&out, text, length, width, left, pad);
            break;
        }
        case 'p': {
            unsigned long value = (unsigned long)va_arg(arguments, void *);
            text[0] = '0'; text[1] = 'x';
            length = 2 + format_unsigned(text + 2, value, 16, 0);
            put_padded(&out, text, length, width, left, ' ');
            break;
        }
        case 'c':
            text[0] = (char)va_arg(arguments, int);
            put_padded(&out, text, 1, width, left, ' ');
            break;
        case 's': {
            const char *string = va_arg(arguments, const char *);
            if (!string) string = "(null)";
            length = strlen(string);
            if (precision >= 0 && (size_t)precision < length) length = (size_t)precision;
            put_padded(&out, string, length, width, left, ' ');
            break;
        }
        case 'f': case 'F': case 'g': case 'G': case 'e': case 'E':
            length = format_fixed(text, va_arg(arguments, double), precision < 0 ? 6 : precision, sign);
            put_padded(&out, text, length, width, left, pad);
            break;
        case '%':
            put_char(&out, '%');
            break;
        default:   /* (an unknown conversion: printed as it stands) */
            put_char(&out, '%');
            if (*format) put_char(&out, *format); else format--;
            break;
        }
    }
    if (out.size > 0) out.buffer[out.length < out.size ? out.length : out.size - 1] = 0;
    return (int)out.length;
}

int vsprintf(char *buffer, const char *format, va_list arguments) { return vsnprintf(buffer, 0x7FFFFFFF, format, arguments); }

int sprintf(char *buffer, const char *format, ...) {
    va_list arguments;
    int length;
    va_start(arguments, format);
    length = vsprintf(buffer, format, arguments);
    va_end(arguments);
    return length;
}

int snprintf(char *buffer, size_t size, const char *format, ...) {
    va_list arguments;
    int length;
    va_start(arguments, format);
    length = vsnprintf(buffer, size, format, arguments);
    va_end(arguments);
    return length;
}

int vprintf(const char *format, va_list arguments) {
    static char text[4096];
    int length = vsnprintf(text, sizeof text, format, arguments);
    quake_console_write(text, strlen(text));
    return length;
}

int vfprintf(FILE *file, const char *format, va_list arguments) {
    if (file == stdout || file == stderr) return vprintf(format, arguments);
    return -1;
}

int printf(const char *format, ...) {
    va_list arguments;
    int length;
    va_start(arguments, format);
    length = vprintf(format, arguments);
    va_end(arguments);
    return length;
}

int fprintf(FILE *file, const char *format, ...) {
    va_list arguments;
    int length;
    va_start(arguments, format);
    length = vfprintf(file, format, arguments);
    va_end(arguments);
    return length;
}

int puts(const char *string) { quake_console_write(string, strlen(string)); quake_console_write("\n", 1); return 0; }
int putchar(int character) { char c = (char)character; quake_console_write(&c, 1); return character; }
int fputs(const char *string, FILE *file) { if (file == stdout || file == stderr) quake_console_write(string, strlen(string)); return 0; }
int fputc(int character, FILE *file) { if (file == stdout || file == stderr) putchar(character); return character; }

/* ---- files: the RAM disk's, read only ---- */
struct quake_file { int open; unsigned char *base; long size, position; };
static struct quake_file file_slots[4];

static int is_ram_file(FILE *file) {
    return file >= &file_slots[0] && file < &file_slots[4] && file->open;
}

FILE *fopen(const char *path, const char *mode) {
    int i;
    unsigned char *base;
    long size;
    if (strchr(mode, 'w') || strchr(mode, 'a') || strchr(mode, '+') || !quake_ram_disk_find(path, &base, &size)) {
        errno = ENOENT;
        return 0;
    }
    for (i = 0; i < 4; i++)
        if (!file_slots[i].open) {
            file_slots[i].open = 1;
            file_slots[i].base = base;
            file_slots[i].size = size;
            file_slots[i].position = 0;
            return &file_slots[i];
        }
    errno = ENOENT;
    return 0;
}

int fclose(FILE *file) { if (is_ram_file(file)) file->open = 0; return 0; }

size_t fread(void *buffer, size_t size, size_t count, FILE *file) {
    long left, whole;
    if (!is_ram_file(file) || size == 0) return 0;
    left = file->size - file->position;
    whole = left < 0 ? 0 : (long)((size_t)left / size);
    if ((size_t)whole < count) count = (size_t)whole;
    memcpy(buffer, file->base + file->position, size * count);
    file->position += (long)(size * count);
    return count;
}

size_t fwrite(const void *buffer, size_t size, size_t count, FILE *file) {
    if (file == stdout || file == stderr) { quake_console_write(buffer, size * count); return count; }
    return 0;
}

int fseek(FILE *file, long offset, int whence) {
    if (!is_ram_file(file)) return -1;
    if (whence == SEEK_CUR) offset += file->position;
    else if (whence == SEEK_END) offset += file->size;
    if (offset < 0) return -1;
    file->position = offset;
    return 0;
}

long ftell(FILE *file) { return is_ram_file(file) ? file->position : -1; }
int fflush(FILE *file) { (void)file; return 0; }
int feof(FILE *file) { return !is_ram_file(file) || file->position >= file->size; }
int fgetc(FILE *file) {
    if (!is_ram_file(file) || file->position >= file->size) return EOF;
    return file->base[file->position++];
}
int fscanf(FILE *file, const char *format, ...) { (void)file; (void)format; return EOF; }
int sscanf(const char *string, const char *format, ...) { (void)string; (void)format; return 0; }
int remove(const char *path) { (void)path; return -1; }
int unlink(const char *path) { (void)path; return -1; }
int open(const char *path, int flags, ...) { (void)path; (void)flags; return -1; }
int write(int descriptor, const void *buffer, size_t count) { (void)descriptor; (void)buffer; (void)count; return -1; }
int close(int descriptor) { (void)descriptor; return -1; }

/* ---- math: the x87's instructions ---- */
double sqrt(double x) { __asm__("fsqrt" : "+t"(x)); return x; }
double fabs(double x) { __asm__("fabs" : "+t"(x)); return x; }
double sin(double x)  { __asm__("fsin" : "+t"(x)); return x; }
double cos(double x)  { __asm__("fcos" : "+t"(x)); return x; }
double tan(double x)  { double one; __asm__("fptan" : "=t"(one), "=u"(x) : "0"(x)); return x; }

double atan2(double y, double x) {
    double result;
    __asm__("fpatan" : "=t"(result) : "0"(x), "u"(y) : "st(1)");
    return result;
}

double atan(double x) { return atan2(x, 1.0); }
double asin(double x) { return atan2(x, sqrt(1.0 - x * x)); }
double acos(double x) { return atan2(sqrt(1.0 - x * x), x); }

static double round_with(double x, unsigned short rounding) {   /* FRNDINT under a rounding mode */
    unsigned short saved, changed;
    __asm__ volatile("fnstcw %0" : "=m"(saved));
    changed = (unsigned short)((saved & ~0x0C00) | rounding);
    __asm__ volatile("fldcw %0" : : "m"(changed));
    __asm__("frndint" : "+t"(x));
    __asm__ volatile("fldcw %0" : : "m"(saved));
    return x;
}

double floor(double x) { return round_with(x, 0x0400); }
double ceil(double x)  { return round_with(x, 0x0800); }

double fmod(double x, double y) {
    double result;
    unsigned short status;
    do {
        __asm__("fprem; fnstsw %%ax" : "=t"(result), "=a"(status) : "0"(x), "u"(y));
        x = result;
    } while (status & 0x0400);
    return result;
}

static double exp2_of(double x) {   /* 2^x: F2XM1 on the fraction, FSCALE by the whole */
    double whole = floor(x), result, fraction = x - whole;
    __asm__("f2xm1" : "+t"(fraction));
    fraction += 1.0;
    __asm__("fscale" : "=t"(result) : "0"(fraction), "u"(whole));
    return result;
}

static double log2_of(double x) {   /* FYL2X with y = 1 */
    double result;
    __asm__("fyl2x" : "=t"(result) : "0"(x), "u"(1.0) : "st(1)");
    return result;
}

double pow(double x, double y) {
    if (x == 0.0) return y == 0.0 ? 1.0 : 0.0;
    if (x < 0.0) {   /* (an integer power only) */
        double magnitude = exp2_of(y * log2_of(-x));
        long whole = (long)y;
        return (whole & 1) ? -magnitude : magnitude;
    }
    return exp2_of(y * log2_of(x));
}

double exp(double x)   { return exp2_of(x * 1.4426950408889634074); }
double log(double x)   { return log2_of(x) * 0.69314718055994530942; }
double log10(double x) { return log2_of(x) * 0.30102999566398119521; }
