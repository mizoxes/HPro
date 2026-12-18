/* vid_board.c: Quake's video driver on HSoC's board (the port written for hcpu, in ~/hcore).
 * Quake draws into vid_buffer, a 320x200 8-bit frame in RAM, as its
 * software renderer does on a DOS VGA card; VID_Update copies the dirty
 * rectangles to the display controller's VRAM (E000_0000, uncached, a
 * dword at a time: REP MOVSD) and VID_SetPalette loads its palette
 * (PALIDX 144h, PALDATA 148h). VID_Init sets the controller's 320x200
 * mode: line doubling, VGA's 640x400 at 70 Hz timing, pitch 320
 * (HSoC's board/chipset.md, the DC), as h86's examples/mandel.asm does.
 * The QUAKE_STREAM build also sends each frame and its palette on the
 * board's network (net_board.c). */
#include "quakedef.h"
#include "d_local.h"

viddef_t vid;   /* the global video state */

#define BASE_WIDTH  320
#define BASE_HEIGHT 200
#define VRAM        ((unsigned char *)0xE0000000UL)
#define DC_CTRL     0x124
#define DC_START    0x12C
#define DC_PITCH    0x130
#define DC_VTIM1    0x13C
#define DC_VTIM2    0x140
#define DC_PALIDX   0x144
#define DC_PALDATA  0x148

byte  vid_buffer[BASE_WIDTH * BASE_HEIGHT];
short zbuffer[BASE_WIDTH * BASE_HEIGHT];
byte  surfcache[256 * 1024];

unsigned short d_8to16table[256];
unsigned       d_8to24table[256];

static void port_out32(unsigned short port, unsigned long value) {
    __asm__ volatile("outl %0, %w1" : : "a"(value), "Nd"(port));
}

#ifdef QUAKE_STREAM
void NET_StreamFrame(const unsigned char *pixels, const unsigned char *palette);
static unsigned char stream_palette[768];   /* the palette as last loaded */
#endif

void VID_SetPalette(unsigned char *palette) {
    int i;
#ifdef QUAKE_STREAM
    Q_memcpy(stream_palette, palette, sizeof stream_palette);
#endif
    port_out32(DC_PALIDX, 0);
    for (i = 0; i < 256; i++, palette += 3)
        port_out32(DC_PALDATA, ((unsigned long)palette[0] << 16) | ((unsigned long)palette[1] << 8) | palette[2]);
}

void VID_ShiftPalette(unsigned char *palette) { VID_SetPalette(palette); }

void VID_Init(unsigned char *palette) {
    vid.maxwarpwidth = vid.width = vid.conwidth = BASE_WIDTH;
    vid.maxwarpheight = vid.height = vid.conheight = BASE_HEIGHT;
    vid.aspect = 1.0;
    vid.numpages = 1;
    vid.colormap = host_colormap;
    vid.fullbright = 256 - LittleLong(*((int *)vid.colormap + 2048));
    vid.buffer = vid.conbuffer = vid_buffer;
    vid.rowbytes = vid.conrowbytes = BASE_WIDTH;
    d_pzbuffer = zbuffer;
    D_InitCaches(surfcache, sizeof surfcache);

    port_out32(DC_VTIM1, 0x01C10190UL);   /* total 449 lines, 400 active */
    port_out32(DC_VTIM2, 0x019E019CUL);   /* sync from 412 to 414 */
    port_out32(DC_PITCH, BASE_WIDTH);
    port_out32(DC_START, 0);
    VID_SetPalette(palette);
    port_out32(DC_CTRL, 0x13);            /* enabled, doubled, VSYNC active high */
}

void VID_Shutdown(void) { port_out32(DC_CTRL, 0); }

void VID_Update(vrect_t *rects) {   /* each rectangle's rows, dwords at a time */
    for (; rects; rects = rects->pnext) {
        int x0 = rects->x & ~3, x1 = (rects->x + rects->width + 3) & ~3, y;
        if (x1 > BASE_WIDTH) x1 = BASE_WIDTH;
        for (y = rects->y; y < rects->y + rects->height && y < BASE_HEIGHT; y++) {
            void *destination = VRAM + y * BASE_WIDTH + x0;
            const void *source = vid_buffer + y * BASE_WIDTH + x0;
            unsigned long dwords = (unsigned long)(x1 - x0) >> 2;
            __asm__ volatile("cld; rep movsl" : "+D"(destination), "+S"(source), "+c"(dwords) : : "memory");
        }
    }
#ifdef QUAKE_STREAM
    NET_StreamFrame(vid_buffer, stream_palette);
#endif
}

void D_BeginDirectRect(int x, int y, byte *bitmap, int width, int height) {
    (void)x; (void)y; (void)bitmap; (void)width; (void)height;
}

void D_EndDirectRect(int x, int y, int width, int height) { (void)x; (void)y; (void)width; (void)height; }
