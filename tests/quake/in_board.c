/* in_board.c: Quake's keyboard and mouse on the Quake board (QUAKE_INPUT builds, in place of id's in_null.c and
 * sys_board.c's empty Sys_SendKeyEvents).
 *
 * The board's two PS/2 controllers (HSoC's kbc.sv): the keyboard's at I/O E0h on the HIC's line 5, the mouse's at
 * 180h on line 7; on their wires the board's PS/2 devices, which the ARM relay feeds with what the laptop's
 * browser sends (docs/arm_bridge.md). Each controller holds 8 bytes and drops the rest, so the bytes are taken
 * as they come, by interrupt, into a ring of this driver's; the game then reads the rings once a frame: the
 * keyboard's scan codes (set 2: E0h before an extended key's, F0h before a release's) become Key_Event calls,
 * the mouse's 3-byte packets (buttons, X, Y up) the mouse buttons' Key_Event calls and the view's turn (as id's
 * in_dos.c). Mouse look is on from the start: the mouse turns and pitches the view, as a player now expects. */
#include "quakedef.h"

#define KEYBOARD     0xE0              /* the controllers' first ports */
#define MOUSE        0x180
#define KBC_DATA     0x04              /* R: a byte popped (bit 31 set when none); W: a byte sent */
#define KBC_CTRL     0x0C              /* bit 0 enabled, bit 1 the receive interrupt */
#define KBC_TCLK     0x10              /* bus clocks a microsecond */
#define BUS_MHZ      150
#define HIC_IMR      0x28              /* bit n set: line n masked */
#define HIC_EOI      0x2C              /* W: the line whose interrupt has ended */
#define KEYBOARD_LINE 5
#define MOUSE_LINE   7
#define HIC_VECTORS  0x20              /* (the HIC's line 0 vector) */
#define EMPTY        0x80000000UL
#define MOUSE_ENABLE 0xF4
#define MOUSE_ACK    0xFA

static unsigned long in32(unsigned short port) {
    unsigned long value;
    __asm__ volatile("inl %w1, %0" : "=a"(value) : "Nd"(port));
    return value;
}
static void out32(unsigned short port, unsigned long value) {
    __asm__ volatile("outl %0, %w1" : : "a"(value), "Nd"(port));
}

/* ---- the rings: filled by the interrupts, emptied by the game ---- */
typedef struct {
    volatile unsigned char bytes[256];
    volatile unsigned char head, tail;   /* (bytes[tail] the oldest; head == tail: empty) */
} ring_t;
static ring_t keyboard_ring, mouse_ring;

static void drain(unsigned short controller, ring_t *ring, int line) {
    unsigned long data;
    while (!((data = in32(controller + KBC_DATA)) & EMPTY))
        if ((unsigned char)(ring->head + 1) != ring->tail) ring->bytes[ring->head++] = (unsigned char)data;
    out32(HIC_EOI, line);
}
void in_keyboard_interrupt(void) { drain(KEYBOARD, &keyboard_ring, KEYBOARD_LINE); }
void in_mouse_interrupt(void) { drain(MOUSE, &mouse_ring, MOUSE_LINE); }
static int ring_take(ring_t *ring) { return ring->head == ring->tail ? -1 : ring->bytes[ring->tail++]; }

/* the entries the IDT names: the registers kept, the C ABI's clear direction flag, the handler, IRET; any other
 * vector a fault this program does not expect, so it halts */
__asm__(".text\n"
        "in_keyboard_entry: pushal; cld; call in_keyboard_interrupt; popal; iret\n"
        "in_mouse_entry: pushal; cld; call in_mouse_interrupt; popal; iret\n"
        "in_unexpected_entry: cli; hlt; jmp in_unexpected_entry\n");
extern char in_keyboard_entry[], in_mouse_entry[], in_unexpected_entry[];

/* ---- the descriptor tables: a flat GDT of our own (the gates name its code selector), the IDT ---- */
#define CODE 0x08
#define DATA 0x10
static unsigned long long gdt[3] = {0, 0x00CF9A000000FFFFULL, 0x00CF92000000FFFFULL};
static unsigned long long idt[256];
static struct __attribute__((packed)) { unsigned short limit; void *base; } gdt_pointer, idt_pointer;

static unsigned long long gate(void *entry) {   /* a 32-bit interrupt gate, ring 0 */
    unsigned long at = (unsigned long)entry;
    return (unsigned long long)((at & 0xFFFF0000UL) | 0x8E00) << 32 | (CODE << 16) | (at & 0xFFFF);
}

static void tables_load(void) {
    int vector;
    for (vector = 0; vector < 256; vector++) idt[vector] = gate(in_unexpected_entry);
    idt[HIC_VECTORS + KEYBOARD_LINE] = gate(in_keyboard_entry);
    idt[HIC_VECTORS + MOUSE_LINE] = gate(in_mouse_entry);
    gdt_pointer.limit = sizeof gdt - 1;
    gdt_pointer.base = gdt;
    idt_pointer.limit = sizeof idt - 1;
    idt_pointer.base = idt;
    __asm__ volatile("lgdt %0\n\t"
                     "ljmp %1, $1f\n"
                     "1:\tmovw %2, %%ax\n\t"
                     "movw %%ax, %%ds\n\tmovw %%ax, %%es\n\tmovw %%ax, %%fs\n\tmovw %%ax, %%gs\n\tmovw %%ax, %%ss\n\t"
                     "lidt %3"
                     : : "m"(gdt_pointer), "i"(CODE), "i"(DATA), "m"(idt_pointer) : "eax", "memory");
}

/* ---- the keyboard: set 2 scan codes to Quake's keys ---- */
static const unsigned char set2[0x84] = {
    [0x1C] = 'a', [0x32] = 'b', [0x21] = 'c', [0x23] = 'd', [0x24] = 'e', [0x2B] = 'f', [0x34] = 'g', [0x33] = 'h',
    [0x43] = 'i', [0x3B] = 'j', [0x42] = 'k', [0x4B] = 'l', [0x3A] = 'm', [0x31] = 'n', [0x44] = 'o', [0x4D] = 'p',
    [0x15] = 'q', [0x2D] = 'r', [0x1B] = 's', [0x2C] = 't', [0x3C] = 'u', [0x2A] = 'v', [0x1D] = 'w', [0x22] = 'x',
    [0x35] = 'y', [0x1A] = 'z', [0x45] = '0', [0x16] = '1', [0x1E] = '2', [0x26] = '3', [0x25] = '4', [0x2E] = '5',
    [0x36] = '6', [0x3D] = '7', [0x3E] = '8', [0x46] = '9', [0x0E] = '`', [0x4E] = '-', [0x55] = '=',
    [0x5D] = '\\', [0x54] = '[', [0x5B] = ']', [0x4C] = ';', [0x52] = '\'', [0x41] = ',', [0x49] = '.',
    [0x4A] = '/', [0x29] = K_SPACE, [0x0D] = K_TAB, [0x5A] = K_ENTER, [0x76] = K_ESCAPE, [0x66] = K_BACKSPACE,
    [0x12] = K_SHIFT, [0x59] = K_SHIFT, [0x14] = K_CTRL, [0x11] = K_ALT,
    [0x05] = K_F1, [0x06] = K_F2, [0x04] = K_F3, [0x0C] = K_F4, [0x03] = K_F5, [0x0B] = K_F6, [0x83] = K_F7,
    [0x0A] = K_F8, [0x01] = K_F9, [0x09] = K_F10, [0x78] = K_F11, [0x07] = K_F12};
static const unsigned char set2_extended[0x80] = {
    [0x14] = K_CTRL, [0x11] = K_ALT, [0x70] = K_INS, [0x71] = K_DEL, [0x6C] = K_HOME, [0x69] = K_END,
    [0x7D] = K_PGUP, [0x7A] = K_PGDN, [0x75] = K_UPARROW, [0x72] = K_DOWNARROW, [0x6B] = K_LEFTARROW,
    [0x74] = K_RIGHTARROW};

void Sys_SendKeyEvents(void) {
    static qboolean extended, release;
    int code;
    while ((code = ring_take(&keyboard_ring)) >= 0) {
        int key = 0;
        if (code == 0xE0) { extended = true; continue; }
        if (code == 0xF0) { release = true; continue; }
        if (extended) key = code < (int)sizeof set2_extended ? set2_extended[code] : 0;
        else key = code < (int)sizeof set2 ? set2[code] : 0;
        if (key) Key_Event(key, !release);
        extended = release = false;
    }
}

/* ---- the mouse: whole packets into the buttons and a movement summed until IN_Move ---- */
static int mouse_x, mouse_y, mouse_buttons;   /* (mouse_y down, as the screen's: in_dos.c's sense) */

void IN_Commands(void) {
    static unsigned char packet[3];
    static int have;
    int byte;
    while ((byte = ring_take(&mouse_ring)) >= 0) {
        if (have == 0 && !(byte & 0x08)) continue;   /* (a first byte has bit 3 set: in step again) */
        packet[have++] = (unsigned char)byte;
        if (have == 3) {
            int buttons = packet[0] & 7, changed = buttons ^ mouse_buttons, button;
            static const int keys[3] = {K_MOUSE1, K_MOUSE2, K_MOUSE3};   /* (PS/2: left, right, middle) */
            mouse_x += packet[1] - (packet[0] & 0x10 ? 256 : 0);
            mouse_y -= packet[2] - (packet[0] & 0x20 ? 256 : 0);
            for (button = 0; button < 3; button++)
                if (changed & 1 << button) Key_Event(keys[button], (buttons >> button & 1) != 0);
            mouse_buttons = buttons;
            have = 0;
        }
    }
}

void IN_Move(usercmd_t *cmd) {   /* (in_dos.c's IN_MouseMove, without its filter) */
    float x = mouse_x * sensitivity.value, y = mouse_y * sensitivity.value;
    mouse_x = mouse_y = 0;
    if ((in_strafe.state & 1) || (lookstrafe.value && (in_mlook.state & 1))) cmd->sidemove += m_side.value * x;
    else cl.viewangles[YAW] -= m_yaw.value * x;
    if (in_mlook.state & 1) V_StopPitchDrift();
    if ((in_mlook.state & 1) && !(in_strafe.state & 1)) {
        cl.viewangles[PITCH] += m_pitch.value * y;
        if (cl.viewangles[PITCH] > 80) cl.viewangles[PITCH] = 80;
        if (cl.viewangles[PITCH] < -70) cl.viewangles[PITCH] = -70;
    } else if ((in_strafe.state & 1) && noclip_anglehack) cmd->upmove -= m_forward.value * y;
    else cmd->forwardmove -= m_forward.value * y;
}

/* ---- set-up: the controllers' clock, the mouse's reports on (its FAh taken here, before the interrupts, so
 * no packet begins with it), the tables, the HIC's two lines, interrupts on ---- */
void IN_Init(void) {
    long wait;
    out32(KEYBOARD + KBC_TCLK, BUS_MHZ);
    out32(MOUSE + KBC_TCLK, BUS_MHZ);
    out32(KEYBOARD + KBC_CTRL, 1);
    out32(MOUSE + KBC_CTRL, 1);
    out32(MOUSE + KBC_DATA, MOUSE_ENABLE);
    for (wait = 0; wait < 10000000L; wait++) {   /* (the answer takes about 2 ms; this bound, a second or more) */
        unsigned long data = in32(MOUSE + KBC_DATA);
        if (!(data & EMPTY) && (data & 0xFF) == MOUSE_ACK) break;
    }
    if (wait == 10000000L) Con_Printf("IN_Init: the mouse did not answer\n");
    tables_load();
    out32(KEYBOARD + KBC_CTRL, 3);
    out32(MOUSE + KBC_CTRL, 3);
    out32(HIC_IMR, in32(HIC_IMR) & ~(1UL << KEYBOARD_LINE | 1UL << MOUSE_LINE));
    __asm__ volatile("sti");
    Cbuf_AddText("+mlook\n");
}

void IN_Shutdown(void) {
    __asm__ volatile("cli");
    out32(KEYBOARD + KBC_CTRL, 0);
    out32(MOUSE + KBC_CTRL, 0);
}
