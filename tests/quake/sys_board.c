/* sys_board.c: Quake's system driver on HSoC's board (the port written for hcpu, in ~/hcore).
 *
 * The board has no operating system and no disk driver here: the
 * testbench preloads id1/pak0.pak into RAM (a RAM disk) and, optionally,
 * a command line; the console goes to the debug window. The map, in a
 * board of 48 MB:
 *   0          the program (code, data, BSS); the stack below 4 MB
 *   4 MB       Quake's hunk (all its memory: Host_Init's memsize)
 *   QUAKE_ARGS a command line (text, NUL or zero padded), else the default
 *   20 MB      id1/pak0.pak (its size from its own directory)
 *   40 MB      the allocator's region (qlibc.c's malloc)
 * The debug window (I/O 80h-BFh, the testbench's hooks): port B0h takes
 * a dword (sequence << 8) | character for each console character, port
 * B4h the frame count after each frame (the testbench logs its clock).
 *
 * Time: Host_Frame is given 1/72 s a frame; under timedemo, Quake plays
 * one demo message a frame whatever the time, so a run is the same on
 * every model (the board's clocks a frame give its real rate). Built with
 * QUAKE_REAL_TIME (make quake_real_time: for the board, apart from D12's
 * binary), the time is the board's instead: the HIT's channel 0 (I/O 40h,
 * rtl/chipset/hit.sv) counting microseconds, so timedemo's closing line
 * gives the real seconds and fps. "-frames N" quits after N timedemo
 * frames. */
#include "quakedef.h"

#define QUAKE_HUNK_BASE  0x00400000UL
#define QUAKE_HUNK_SIZE  0x00FF0000UL
#define QUAKE_ARGS       0x013FF000UL
#define QUAKE_PAK_BASE   0x01400000UL
#define QUAKE_FRAME_TIME (1.0 / 72.0)
#define CONSOLE_PORT     0xB0
#define FRAME_PORT       0xB4

qboolean isDedicated = false;

/* the allocator's region (qlibc.c): fixed addresses, as symbols */
__asm__(".globl quake_malloc_start\n.set quake_malloc_start, 0x02800000\n"
        ".globl quake_malloc_end\n.set quake_malloc_end, 0x03000000");

static void port_out32(unsigned short port, unsigned long value) {
    __asm__ volatile("outl %0, %w1" : : "a"(value), "Nd"(port));
}

#if QUAKE_REAL_TIME
#define HIT_DIV          0x40
#define HIT_CTRL0        0x50
#define HIT_RELOAD0      0x54
#define HIT_COUNT0       0x58

static unsigned long port_in32(unsigned short port) {
    unsigned long value;
    __asm__ volatile("inl %w1, %0" : "=a"(value) : "Nd"(port));
    return value;
}
#endif

void quake_halt(void) {
    for (;;) __asm__ volatile("cli; hlt");
}

void quake_console_write(const char *text, size_t length) {
    static unsigned long sequence;
    while (length--) {
        sequence = (sequence + 1) & 0xFF;
        port_out32(CONSOLE_PORT, (sequence << 8) | (unsigned char)*text++);
    }
}

/* ---- the RAM disk: id1/pak0.pak alone ---- */
typedef struct { int open; unsigned char *base; long size, position; } ram_file_t;
static ram_file_t ram_files[4];

#if QUAKE_REAL_TIME
static long little_long(const unsigned char *p) { return p[0] | (p[1] << 8) | (p[2] << 16) | ((long)p[3] << 24); }

/* the pak's size: the furthest end of its directory and of each file the directory lists (its header "PACK",
 * the directory's offset and length; each entry 64 bytes, a 56-byte name, the file's offset and length). The
 * directory is not always last: in id's pak0.pak, progs.dat follows it */
static long pak_size(void) {
    const unsigned char *pak = (const unsigned char *)QUAKE_PAK_BASE, *entry;
    long directory, length, size;
    if (pak[0] != 'P' || pak[1] != 'A' || pak[2] != 'C' || pak[3] != 'K') return -1;
    directory = little_long(pak + 4);
    length = little_long(pak + 8);
    size = directory + length;
    for (entry = pak + directory; entry < pak + directory + length; entry += 64)
        if (little_long(entry + 56) + little_long(entry + 60) > size) size = little_long(entry + 56) + little_long(entry + 60);
    return size;
}
#else
/* D12's binary's (HSoC's, kept byte for byte the one measured): the pak taken to end with its directory, as
 * its timedemo loads nothing past it (the board's builds above: id's pak0.pak keeps progs.dat after it) */
static long pak_size(void) {   /* the pak's header: "PACK", its directory's offset and length */
    const unsigned char *pak = (const unsigned char *)QUAKE_PAK_BASE;
    long offset, length;
    if (pak[0] != 'P' || pak[1] != 'A' || pak[2] != 'C' || pak[3] != 'K') return -1;
    offset = pak[4] | (pak[5] << 8) | (pak[6] << 16) | ((long)pak[7] << 24);
    length = pak[8] | (pak[9] << 8) | (pak[10] << 16) | ((long)pak[11] << 24);
    return offset + length;
}
#endif

static int is_pak_path(const char *path) {
    size_t length = strlen(path);
    return length >= 12 && Q_strcasecmp(path + length - 12, "id1/pak0.pak") == 0;
}

/* (stdio's view of the same files: qlibc.c's fopen) */
int quake_ram_disk_find(const char *path, unsigned char **base, long *size) {
    if (!is_pak_path(path) || (*size = pak_size()) < 0) return 0;
    *base = (unsigned char *)QUAKE_PAK_BASE;
    return 1;
}

int Sys_FileOpenRead(char *path, int *handle) {
    int i;
    long size;
    *handle = -1;
    if (!is_pak_path(path) || (size = pak_size()) < 0) return -1;
    for (i = 0; i < 4; i++)
        if (!ram_files[i].open) {
            ram_files[i].open = 1;
            ram_files[i].base = (unsigned char *)QUAKE_PAK_BASE;
            ram_files[i].size = size;
            ram_files[i].position = 0;
            *handle = i;
            return (int)size;
        }
    Sys_Error("Sys_FileOpenRead: out of handles");
    return -1;
}

int Sys_FileOpenWrite(char *path) { (void)path; return -1; }   /* (nothing is written) */
void Sys_FileClose(int handle) { if (handle >= 0 && handle < 4) ram_files[handle].open = 0; }
void Sys_FileSeek(int handle, int position) { ram_files[handle].position = position; }

int Sys_FileRead(int handle, void *destination, int count) {
    ram_file_t *file = &ram_files[handle];
    if (count > file->size - file->position) count = (int)(file->size - file->position);
    if (count < 0) count = 0;
    memcpy(destination, file->base + file->position, (size_t)count);
    file->position += count;
    return count;
}

int Sys_FileWrite(int handle, void *data, int count) { (void)handle; (void)data; (void)count; return 0; }
int Sys_FileTime(char *path) { return (is_pak_path(path) && pak_size() >= 0) ? 1 : -1; }
void Sys_mkdir(char *path) { (void)path; }

/* ---- the rest of the system interface ---- */
static double quake_time;
static double time_step;   /* (each call a little later: callers may want it to move) */

#if QUAKE_REAL_TIME
/* the seconds since the first call: the HIT's channel 0 started then, a tick each 1 MHz reference period,
 * counting down from 2^32 (RELOAD 0); each call adds the ticks since the last (wrapping: calls are far less
 * than 2^32 us apart) */
double Sys_FloatTime(void) {
    static int started;
    static unsigned long last;
    static double seconds;
    unsigned long now;
    if (!started) {
        port_out32(HIT_DIV, 0);
        port_out32(HIT_RELOAD0, 0);
        port_out32(HIT_CTRL0, 1);
        last = port_in32(HIT_COUNT0);
        started = 1;
    }
    now = port_in32(HIT_COUNT0);
    seconds += (last - now) * 1e-6;
    last = now;
    return seconds;
}
#else
double Sys_FloatTime(void) { time_step += 1e-6; return quake_time + time_step; }
#endif
char *Sys_ConsoleInput(void) { return NULL; }
#if !QUAKE_INPUT   /* (with it, in_board.c's: the board's keyboard) */
void Sys_SendKeyEvents(void) { }
#endif
#if !id386   /* (the assembly build, measured apart from D12's binary, takes these from id's sys_dosa.s) */
void Sys_HighFPPrecision(void) { }
void Sys_LowFPPrecision(void) { }
#endif
void Sys_MakeCodeWriteable(unsigned long start, unsigned long length) { (void)start; (void)length; }

void Sys_Printf(char *format, ...) {
    va_list arguments;
    static char text[2048];
    va_start(arguments, format);
    vsnprintf(text, sizeof text, format, arguments);
    va_end(arguments);
    quake_console_write(text, strlen(text));
}

void Sys_Error(char *error, ...) {
    va_list arguments;
    static char text[1024];
    va_start(arguments, error);
    vsnprintf(text, sizeof text, error, arguments);
    va_end(arguments);
    quake_console_write("Sys_Error: ", 11);
    quake_console_write(text, strlen(text));
    quake_console_write("\n", 1);
    quake_halt();
}

void Sys_Quit(void) {
    Sys_Printf("Sys_Quit\n");
    quake_halt();
}

/* ---- the command line: the testbench's text at QUAKE_ARGS, else this ---- */
#define MAX_ARGUMENTS 32
static char default_arguments[] = "quake -frames 3 +timedemo demo1";

static int split_arguments(char *text, char **argv) {
    int argc = 0;
    while (*text && argc < MAX_ARGUMENTS) {
        while (*text == ' ' || *text == '\t' || *text == '\n' || *text == '\r') *text++ = 0;
        if (!*text) break;
        argv[argc++] = text;
        while (*text && *text != ' ' && *text != '\t' && *text != '\n' && *text != '\r') text++;
    }
    return argc;
}

int main(void) {
    static quakeparms_t parms;
    static char *argv[MAX_ARGUMENTS];
    char *text = (char *)QUAKE_ARGS;
    int argc, frames_wanted = 0, timedemo_frames = 0, frame = 0, was_timedemo = 0, index;

    if (text[0] == 0) text = default_arguments;
    argc = split_arguments(text, argv);
    parms.memsize = QUAKE_HUNK_SIZE;
    parms.membase = (void *)QUAKE_HUNK_BASE;
    parms.basedir = ".";
    parms.cachedir = NULL;
    COM_InitArgv(argc, argv);
    parms.argc = com_argc;
    parms.argv = com_argv;
    index = COM_CheckParm("-frames");
    if (index && index + 1 < com_argc) frames_wanted = Q_atoi(com_argv[index + 1]);

    /* (the two console lines keep the word "hcpu" so the binary stays byte for byte the one HSoC
     * measured, 8.86 M clocks a frame: decisions.md D12) */
    Sys_Printf("Quake on hcpu: %d arguments\n", argc);
#if id386
    Sys_SetFPCW();      /* (the assembly's rounding and precision control words, as Linux's Sys_Init) */
#endif
    Host_Init(&parms);
#if QUAKE_REAL_TIME
    quake_time = Sys_FloatTime();
#endif
    for (;;) {
#if QUAKE_REAL_TIME
        int frames_before = host_framecount;
        double now = Sys_FloatTime();
        Host_Frame((float)(now - quake_time));
        quake_time = now;
        if (host_framecount == frames_before) continue;   /* (too soon after the last: Host_FilterTime) */
#else
        Host_Frame((float)QUAKE_FRAME_TIME);
        quake_time += QUAKE_FRAME_TIME;
        time_step = 0;
#endif
        port_out32(FRAME_PORT, (unsigned long)++frame);
        if (cls.timedemo) {
            was_timedemo = 1;
            timedemo_frames++;
            if (frames_wanted && timedemo_frames >= frames_wanted) {
                Sys_Printf("hcpu: %d timedemo frames, %d frames in all\n", timedemo_frames, frame);
                Sys_Quit();
            }
        } else if (was_timedemo) {
            Sys_Quit();   /* (the demo ended: CL_FinishTimeDemo has printed its rate) */
        }
    }
}
