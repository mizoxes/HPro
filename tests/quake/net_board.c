/* net_board.c: the board's network controller (rtl/chipset/nic.sv) and Quake's frames streamed through it, the
 * QUAKE_STREAM build's (step4_plan.md, the NIC; D12's binary has none of it). A frame goes into a transmit slot
 * of the controller's packet memory (F0000000h, uncached), its tail moved on; a received frame is read from a
 * receive slot, its head moved on. Each of Quake's frames, its palette (768 bytes of RGB) then its pixels
 * (320x200), goes out in UDP broadcasts to port STREAM_PORT, each with its header (STREAM_MAGIC, the frame's
 * number, the piece's offset and the whole's size, little-endian), for tools/quake_stream.py on the computer at
 * the board's Ethernet. Nothing is sent while the link is down (no relay running, or no cable): Quake runs on. */
#include "quakedef.h"

#define NIC_ID       0x160
#define NIC_CTRL     0x164
#define NIC_STATUS   0x168   /* 0 a frame received, 1 one sent, 2 the link up */
#define NIC_TX       0x16C   /* 4:0 our tail, 20:16 the relay's head */
#define NIC_RX       0x170   /* 4:0 our head, 20:16 the relay's tail */
#define NIC_MAC_LOW  0x174
#define NIC_MAC_HIGH 0x178
#define TRANSMIT_SLOTS ((unsigned char *)0xF0000000UL)   /* 16 of 2 KB: a length dword, then the frame */
#define RECEIVE_SLOTS  ((unsigned char *)0xF0008000UL)

#define STREAM_PORT  29050
#define STREAM_MAGIC 0x4F525048UL   /* "HPRO" */
#define PIECE_BYTES  1456           /* a piece's data: 1500 less IP's 20, UDP's 8 and our 16 */
#define HEADER_BYTES 58             /* Ethernet 14, IP 20, UDP 8, ours 16 */

static unsigned long port_in32(unsigned short port) {
    unsigned long value;
    __asm__ volatile("inl %w1, %0" : "=a"(value) : "Nd"(port));
    return value;
}
static void port_out32(unsigned short port, unsigned long value) {
    __asm__ volatile("outl %0, %w1" : : "a"(value), "Nd"(port));
}

int NET_LinkUp(void) { return port_in32(NIC_ID) == 0x0143494EUL && (port_in32(NIC_STATUS) & 4); }

/* a frame of `length` bytes (14 to 1514, from a dword boundary) into the next transmit slot, once there is one */
void NET_Send(const void *frame, int length) {
    unsigned long tx, tail;
    void *destination;
    const void *source = frame;
    unsigned long dwords = ((unsigned long)length + 3) >> 2;
    do tx = port_in32(NIC_TX);
    while ((((tx & 31) - (tx >> 16 & 31)) & 31) >= 16);   /* (16 in the ring: full) */
    tail = tx & 31;
    destination = TRANSMIT_SLOTS + 2048 * (tail & 15);
    *(volatile unsigned long *)destination = (unsigned long)length;
    destination = (unsigned char *)destination + 4;
    __asm__ volatile("cld; rep movsl" : "+D"(destination), "+S"(source), "+c"(dwords) : : "memory");
    port_out32(NIC_TX, (tail + 1) & 31);
}

/* the oldest received frame into `frame` (room for 1514 bytes), its length; 0 when none waits */
int NET_Receive(void *frame) {
    unsigned long rx = port_in32(NIC_RX), head = rx & 31, length;
    const unsigned char *slot = RECEIVE_SLOTS + 2048 * (head & 15);
    void *destination = frame;
    const void *source = slot + 4;
    unsigned long dwords;
    if (head == (rx >> 16 & 31)) return 0;
    length = *(volatile const unsigned long *)slot;
    dwords = (length + 3) >> 2;
    __asm__ volatile("cld; rep movsl" : "+D"(destination), "+S"(source), "+c"(dwords) : : "memory");
    port_out32(NIC_RX, (head + 1) & 31);
    return (int)length;
}

/* ---- the stream ---- */
static unsigned long packet[(HEADER_BYTES + PIECE_BYTES + 3) / 4 + 1];
static unsigned char whole[768 + 320 * 200];   /* the palette, then the pixels */
static unsigned long frames_streamed;
static unsigned short ip_id;

static void put16(unsigned char *p, unsigned value) { p[0] = (unsigned char)(value >> 8); p[1] = (unsigned char)value; }
static void put32le(unsigned char *p, unsigned long value) {
    p[0] = (unsigned char)value; p[1] = (unsigned char)(value >> 8);
    p[2] = (unsigned char)(value >> 16); p[3] = (unsigned char)(value >> 24);
}

/* one piece of `whole` as a UDP broadcast from 169.254.77.2 */
static void send_piece(unsigned long offset, unsigned long bytes) {
    unsigned char *p = (unsigned char *)packet;
    unsigned long mac_low = port_in32(NIC_MAC_LOW), mac_high = port_in32(NIC_MAC_HIGH), sum = 0;
    int k;
    for (k = 0; k < 6; k++) p[k] = 0xFF;                       /* Ethernet: to everyone */
    put32le(p + 6, mac_low);
    p[10] = (unsigned char)mac_high; p[11] = (unsigned char)(mac_high >> 8);
    put16(p + 12, 0x0800);
    p[14] = 0x45; p[15] = 0;                                    /* IPv4: no options */
    put16(p + 16, (unsigned)(20 + 8 + 16 + bytes));
    put16(p + 18, ip_id++);
    put16(p + 20, 0x4000);                                      /* don't fragment */
    p[22] = 64; p[23] = 17;                                     /* TTL, UDP */
    put16(p + 24, 0);
    p[26] = 169; p[27] = 254; p[28] = 77; p[29] = 2;
    p[30] = p[31] = p[32] = p[33] = 255;
    for (k = 14; k < 34; k += 2) sum += (unsigned long)p[k] << 8 | p[k + 1];
    while (sum >> 16) sum = (sum & 0xFFFF) + (sum >> 16);
    put16(p + 24, (unsigned)~sum & 0xFFFF);
    put16(p + 34, STREAM_PORT); put16(p + 36, STREAM_PORT);    /* UDP: its checksum none */
    put16(p + 38, (unsigned)(8 + 16 + bytes)); put16(p + 40, 0);
    put32le(p + 42, STREAM_MAGIC);
    put32le(p + 46, frames_streamed);
    put32le(p + 50, offset);
    put32le(p + 54, sizeof whole);
    Q_memcpy(p + HEADER_BYTES, whole + offset, (int)bytes);
    NET_Send(packet, HEADER_BYTES + (int)bytes);
}

/* the frame just drawn (vid_buffer, 320x200) and its palette (as VID_SetPalette last loaded it); the frames
 * received meanwhile given back unread (Quake's stream listens to nothing) */
void NET_StreamFrame(const unsigned char *pixels, const unsigned char *palette) {
    unsigned long offset;
    if (!NET_LinkUp()) return;
    port_out32(NIC_RX, port_in32(NIC_RX) >> 16 & 31);
    Q_memcpy(whole, (void *)palette, 768);
    Q_memcpy(whole + 768, (void *)pixels, 320 * 200);
    for (offset = 0; offset < sizeof whole; offset += PIECE_BYTES)
        send_piece(offset, sizeof whole - offset < PIECE_BYTES ? sizeof whole - offset : PIECE_BYTES);
    frames_streamed++;
}
