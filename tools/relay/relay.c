/* relay.c: the ARM's half of the board's network (step4_plan.md, the NIC): a bare-metal program for an A53 of
 * the ZCU104's processing system that brings up its Ethernet (GEM3, and the TI DP83867 PHY at MDIO address 12)
 * and relays frames between it and the core's network controller (rtl/chipset/nic.sv), through the board's host
 * window (A0000000h: the display's VRAM at 0, its palette at 10000h, the NIC's packet memory at 20000h, its
 * relay registers at 30000h).
 *
 * The core's frames (its transmit ring) go out on the Ethernet; the Ethernet's frames go into its receive ring
 * (dropped while the ring is full). The display goes out too, PICTURES_A_SECOND times a second as a monitor
 * refreshes, whatever the core is doing: its palette and its VRAM, as the display controller holds them, in UDP
 * broadcasts to STREAM_PORT (tools/quake_stream.py shows them). xsdb loads it into the OCM at FFFC0000h, sets
 * the mode word and starts the
 * A53 there (tools/quake_board.tcl); it runs with the MMU and caches off, so every access is the device's own.
 * One C file and no library: it is built without a linker (tools/relay/build.sh: -mcmodel=tiny, every symbol
 * in .text, the object's .text the image), so no data outside its functions' stack and no calls but its own.
 *
 * The mode word (FFFEFF00h, xsdb's before the start): bit 0 the GEM's local loopback (its frames come back to
 * it without the PHY: the relay's own test; the link reported up), bit 1 the link reported up whatever the PHY
 * says.
 * The status block (FFFEFF10h on, the relay's for xsdb to read): the stage reached, the PHY's identifier, the
 * link (up, speed), frames sent, frames received, frames dropped, input datagrams (keys and mouse).
 *
 * A received UDP datagram to port INPUT_PORT whose payload starts "HKEY" or "HMOU" is the laptop's keyboard or
 * mouse: its bytes (PS/2 scan codes, mouse packets) are pushed to the board's PS/2 device, not given to the
 * NIC (docs/arm_bridge.md: the virtual PS/2 cable). */

typedef unsigned int u32;
typedef unsigned long long u64;

#define OCM_MODE   0xFFFEFF00u
#define OCM_STATUS 0xFFFEFF10u
#define STACK_TOP  0xFFFEF000u

/* the GEM3's registers (Zynq UltraScale+ TRM, UG1085: the GEM) */
#define GEM        0xFF0E0000u
#define NET_CTRL   0x000u   /* 1 local loopback, 2 receive, 3 transmit, 4 MDIO, 5 clear statistics, 9 start */
#define NET_CFG    0x004u   /* 0 100 Mb/s, 1 full duplex, 4 copy all, 10 gigabit, 17 FCS removed, 20:18 MDC
                               divisor, 22:21 the DMA bus's width */
#define NET_STATUS 0x008u   /* 2 the MDIO idle */
#define DMA_CFG    0x010u   /* 4:0 bursts, 10 the full TX packet buffer, 9:8 the RX one, 23:16 RX buffers' size */
#define TX_STATUS  0x014u   /* 5 complete (write 1 to clear) */
#define RX_QUEUE   0x018u
#define TX_QUEUE   0x01Cu
#define RX_STATUS  0x020u
#define IRQ_OFF    0x02Cu
#define PHY_MAINT  0x034u
#define MAC_LOW    0x088u
#define MAC_HIGH   0x08Cu
#define TX_QUEUE1  0x440u
#define RX_QUEUE1  0x480u
#define TX_UPPER   0x4C8u   /* the queues' address bits 63:32 */
#define RX_UPPER   0x4D4u
#define GEM3_REF_CTRL 0xFF5E005Cu   /* CRL_APB: 13:8 divisor 0, 21:16 divisor 1 */

/* the board's host window: the NIC's packet memory and its relay registers */
#define TRANSMIT_SLOTS 0xA0020000u  /* 16 slots of 2 KB: a length dword, then the frame */
#define RECEIVE_SLOTS  0xA0028000u
#define RELAY_TX       0xA0030000u  /* 4:0 the core's tail (R), 20:16 our head */
#define RELAY_RX       0xA0030004u  /* 4:0 the core's head (R), 20:16 our tail */
#define RELAY_MAC_LOW  0xA0030008u
#define RELAY_MAC_HIGH 0xA003000Cu
#define RELAY_LINK     0xA0030010u  /* 0 up, 5:4 speed */
#define RELAY_KEYBOARD 0xA0030014u  /* write: a byte for the keyboard's PS/2 wire; read: its free entries */
#define RELAY_MOUSE    0xA0030018u  /* ... the mouse's */
#define INPUT_PORT     29051u       /* the laptop's keys and mouse (tools/quake_stream.py) */
#define BOARD_VRAM     0xA0000000u  /* the DC's VRAM (its first 64 KB): Quake's 320x200 at 0, a byte a pixel */
#define BOARD_PALETTE  0xA0010000u  /* 256 words of 00RRGGBBh */
#define COUNTER_RATE   0xFF260020u  /* the system counter's ticks a second (psu_init's: 100 MHz) */

/* the display's stream: UDP broadcasts from 169.254.77.2 to STREAM_PORT, each "HPRO", then little-endian the
 * picture's number, the piece's offset and the whole's size (768 bytes of palette, RGB, then the pixels), then
 * the piece */
#define PICTURES_A_SECOND 60u
#define STREAM_PORT    29050u
#define STREAM_MAGIC   0x4F525048u  /* "HPRO" */
#define PALETTE_BYTES  768u
#define WHOLE_BYTES    (PALETTE_BYTES + 320u * 200u)
#define PIECE_BYTES    1456u        /* (a multiple of 4: each piece's pixels start on a VRAM word) */
#define HEADER_BYTES   (14u + 20u + 8u + 16u)

/* the GEM's descriptors and buffers, in the OCM */
#define RX_COUNT       16
#define RX_RING        0xFFFD0000u  /* RX_COUNT descriptors of two words: the buffer | 1 used, 2 the last;
                                       its status (12:0 the length) */
#define TX_RING        0xFFFD0100u  /* two descriptors: the frame's (the buffer; 13:0 its length, 15 its last,
                                       31 used: ours), then one used and the last (30), where the GEM stops: so
                                       it sends each frame once (U-Boot's zynq_gem does the same) */
#define DUMMY_RING     0xFFFD0180u  /* the other queues': used, the last */
#define RX_BUFFERS     0xFFFD1000u  /* RX_COUNT of 1536 bytes */
#define TX_BUFFER      0xFFFDB000u
#define BUFFER_BYTES   1536u

#define PHY_ADDRESS    12u
#define MAC_ADDRESS_LOW  0x52504802u   /* 02:48:50:52:4F:01, locally administered ("HPRO") */
#define MAC_ADDRESS_HIGH 0x0000014Fu

static inline u32 read32(u32 address) { return *(volatile u32 *)(u64)address; }
static inline void write32(u32 address, u32 value) { *(volatile u32 *)(u64)address = value; }
static inline void write8(u32 address, u32 value) { *(volatile unsigned char *)(u64)address = (unsigned char)value; }
static void put16(u32 address, u32 value) { write8(address, value >> 8); write8(address + 1, value); }   /* (big) */
static void put32le(u32 address, u32 value) { for (u32 k = 0; k < 4; k++) write8(address + k, value >> 8 * k); }

static void main_loop(void);

/* the entry (the image's first bytes, at EL3): the instruction cache on (SCTLR_EL3.I; with the MMU off the
 * instructions are then fetched as cacheable memory, the data still as the device's own: each uncached fetch
 * from the OCM would cost a tenth of a microsecond), the stack (STACK_TOP), then the program */
__attribute__((naked, used)) static void start(void) {
    __asm__ volatile("ic iallu\n"
                     "dsb sy\n"
                     "mrs x0, sctlr_el3\n"
                     "orr x0, x0, #0x1000\n"
                     "msr sctlr_el3, x0\n"
                     "isb\n"
                     "mov x0, #0xF000\n"
                     "movk x0, #0xFFFE, lsl #16\n"
                     "mov sp, x0\n"
                     "bl main_loop\n"
                     "1: wfe\n"
                     "b 1b\n");
}

/* the relay's state (on its stack: the image has no data of its own) */
typedef struct {
    u32 mode;        /* the mode word */
    u32 link;        /* the link as last reported: 0 up, 5:4 the speed */
    u32 clock;       /* GEM3_REF_CTRL as psu_init left it: the gigabit's 125 MHz */
    u32 rx_next;     /* the GEM's next receive descriptor */
    u32 picture;     /* the display's pictures streamed */
    u32 ip_id;       /* the stream's next IPv4 identification */
    u32 sending;     /* a frame given to the GEM, its sending not yet seen complete */
    u64 due;         /* the system counter's tick at which the next picture is due */
} relay_t;

enum { STAGE, PHY_ID, LINK, SENT, RECEIVED, DROPPED, INPUTS };
static void status(u32 field, u32 value) { write32(OCM_STATUS + 4 * field, value); }
static void count(u32 field) { write32(OCM_STATUS + 4 * field, read32(OCM_STATUS + 4 * field) + 1); }

/* the PHY's registers through the GEM's MDIO (clause 22) */
static u32 mdio(u32 operation, u32 reg, u32 data) {
    while (!(read32(GEM + NET_STATUS) & 4u)) {}
    write32(GEM + PHY_MAINT, 0x40020000u | operation << 28 | PHY_ADDRESS << 23 | reg << 18 | (data & 0xFFFFu));
    while (!(read32(GEM + NET_STATUS) & 4u)) {}
    return read32(GEM + PHY_MAINT) & 0xFFFFu;
}
static u32 phy_read(u32 reg) { return mdio(2u, reg, 0); }
static void phy_write(u32 reg, u32 value) { mdio(1u, reg, value); }
/* ... its extended registers, through REGCR (0Dh) and ADDAR (0Eh) */
static void phy_extended_write(u32 reg, u32 value) {
    phy_write(0x0Du, 0x001Fu);
    phy_write(0x0Eu, reg);
    phy_write(0x0Du, 0x401Fu);
    phy_write(0x0Eu, value);
}
static u32 phy_extended_read(u32 reg) {
    phy_write(0x0Du, 0x001Fu);
    phy_write(0x0Eu, reg);
    phy_write(0x0Du, 0x401Fu);
    return phy_read(0x0Eu);
}

/* the DP83867 as the ZCU104's device tree sets it (Linux's dp83867 driver): RGMII with both clocks delayed in the
 * PHY (RX 2.25 ns, TX 2.75 ns), its TX FIFO depth 1 (PHYCR 15:14), the RX_CTRL strap's quirk (CFG4 bit 7 clear);
 * then autonegotiation restarted */
static void phy_start(void) {
    phy_write(0x10u, (phy_read(0x10u) & ~0xC000u) | 0x4000u);
    phy_extended_write(0x32u, phy_extended_read(0x32u) | 3u);
    phy_extended_write(0x86u, 0xA8u);
    phy_extended_write(0x31u, phy_extended_read(0x31u) & ~0x80u);
    phy_write(0x00u, phy_read(0x00u) | 0x1200u);
}

/* the link: PHYSTS (11h) 10 up, 15:14 the speed (2 1000, 1 100, 0 10); the GEM's speed and its clock set to it
 * (psu_init's 125 MHz, then divisor 0 five times for 25 MHz, and divisor 1 ten times for 2.5) */
static void link_update(relay_t *relay) {
    u32 physts = phy_read(0x11u);
    u32 speed = physts >> 14 & 3u, link = (physts >> 10 & 1u) | speed << 4;
    if (relay->mode & 3u) speed = 2u, link = 1u | 2u << 4;   /* (loopback's, or forced: up at 1000) */
    if (link == relay->link) return;
    relay->link = link;
    u32 config = read32(GEM + NET_CFG) & ~0x401u, clock = relay->clock;
    u32 divisor0 = clock >> 8 & 0x3Fu, divisor1 = clock >> 16 & 0x3Fu;
    if (speed == 2u) config |= 0x400u;
    else {
        if (speed == 1u) config |= 1u;
        else divisor1 *= 10u;
        clock = (clock & ~0x3F3F00u) | (divisor0 * 5u) << 8 | divisor1 << 16;
    }
    write32(GEM + NET_CFG, config);
    write32(GEM3_REF_CTRL, clock);
    write32(RELAY_LINK, link);
    status(LINK, link);
}

static void gem_start(u32 loopback) {
    write32(GEM + NET_CTRL, 0);
    write32(GEM + IRQ_OFF, 0xFFFFFFFFu);
    write32(GEM + TX_STATUS, 0xFFu);
    write32(GEM + RX_STATUS, 0xFu);
    /* full duplex, FCS removed, MDC the bus clock / 224, a 64-bit DMA bus; gigabit until the link says */
    write32(GEM + NET_CFG, 1u << 1 | 1u << 17 | 7u << 18 | 1u << 21 | 1u << 10);
    write32(GEM + DMA_CFG, (BUFFER_BYTES / 64u) << 16 | 1u << 10 | 3u << 8 | 0x10u);
    write32(GEM + MAC_LOW, MAC_ADDRESS_LOW);
    write32(GEM + MAC_HIGH, MAC_ADDRESS_HIGH);
    for (u32 i = 0; i < RX_COUNT; i++) {
        write32(RX_RING + 8 * i, (RX_BUFFERS + BUFFER_BYTES * i) | (i == RX_COUNT - 1 ? 2u : 0u));
        write32(RX_RING + 8 * i + 4, 0);
    }
    write32(TX_RING, TX_BUFFER);
    write32(TX_RING + 4, 1u << 31);
    write32(TX_RING + 8, 0);
    write32(TX_RING + 12, 1u << 31 | 1u << 30 | 1u << 15);
    write32(DUMMY_RING, 3u);                          /* (an RX descriptor used and last) */
    write32(DUMMY_RING + 4, 1u << 31 | 1u << 30);     /* (a TX one) */
    write32(DUMMY_RING + 8, 1u << 31 | 1u << 30);
    write32(GEM + TX_UPPER, 0);
    write32(GEM + RX_UPPER, 0);
    write32(GEM + RX_QUEUE, RX_RING);
    write32(GEM + TX_QUEUE, TX_RING);
    write32(GEM + RX_QUEUE1, DUMMY_RING);
    write32(GEM + TX_QUEUE1, DUMMY_RING + 4);
    write32(GEM + NET_CTRL, 1u << 4 | 1u << 5);       /* MDIO on, statistics cleared */
    write32(GEM + NET_CTRL, 1u << 4 | 1u << 2 | 1u << 3 | (loopback ? 1u << 1 : 0u));
}

/* the GEM idle: no frame sent, or the last one's sending complete (TX_STATUS bit 5, then cleared) */
static u32 transmit_idle(relay_t *relay) {
    if (relay->sending && (read32(GEM + TX_STATUS) & 0x20u)) {
        write32(GEM + TX_STATUS, 0xFFu);
        relay->sending = 0;
    }
    return !relay->sending;
}

/* TX_BUFFER's frame of length bytes out: the frame's descriptor the GEM's, the queue back at its start (the GEM
 * stopped on the second, used) */
static void gem_send(relay_t *relay, u32 length) {
    write32(TX_RING + 4, length | 1u << 15);                   /* the GEM's to send: used clear */
    write32(GEM + TX_QUEUE, TX_RING);
    __asm__ volatile("dsb sy" ::: "memory");                   /* (the frame in the OCM before the GEM looks) */
    write32(GEM + NET_CTRL, read32(GEM + NET_CTRL) | 1u << 9);
    relay->sending = 1;
    count(SENT);
}

/* the core's oldest frame out, when one waits and the GEM is idle */
static void transmit(relay_t *relay) {
    u32 tx = read32(RELAY_TX), tail = tx & 31u, head = tx >> 16 & 31u;
    if (head == tail || !transmit_idle(relay)) return;
    u32 slot = TRANSMIT_SLOTS + 2048u * (head & 15u), length = read32(slot);
    if (length >= 14u && length <= 1514u && (relay->link & 1u)) {
        for (u32 k = 0; k < (length + 3u) / 4u; k++) write32(TX_BUFFER + 4 * k, read32(slot + 4 + 4 * k));
        gem_send(relay, length);
    } else count(DROPPED);
    write32(RELAY_TX, ((head + 1u) & 31u) << 16);
}

/* one piece of the display's frame into TX_BUFFER (the OCM written a byte at a time: the header's 58 bytes leave
 * the piece unaligned) and out */
static void stream_piece(relay_t *relay, u32 offset, u32 bytes) {
    u32 p = TX_BUFFER, sum = 0;
    for (u32 k = 0; k < 6; k++) write8(p + k, 0xFFu);          /* Ethernet: to everyone */
    put32le(p + 6, MAC_ADDRESS_LOW);
    write8(p + 10, MAC_ADDRESS_HIGH);
    write8(p + 11, MAC_ADDRESS_HIGH >> 8);
    put16(p + 12, 0x0800u);
    u32 ip[10] = {0x4500u, 20u + 8u + 16u + bytes, relay->ip_id++ & 0xFFFFu, 0x4000u, 64u << 8 | 17u, 0,
                  169u << 8 | 254u, 77u << 8 | 2u, 0xFFFFu, 0xFFFFu};   /* IPv4: don't fragment, TTL 64, UDP */
    for (u32 k = 0; k < 10; k++) sum += ip[k];
    while (sum >> 16) sum = (sum & 0xFFFFu) + (sum >> 16);
    ip[5] = ~sum & 0xFFFFu;
    for (u32 k = 0; k < 10; k++) put16(p + 14 + 2 * k, ip[k]);
    put16(p + 34, STREAM_PORT);                                 /* UDP: its checksum none */
    put16(p + 36, STREAM_PORT);
    put16(p + 38, 8u + 16u + bytes);
    put16(p + 40, 0);
    put32le(p + 42, STREAM_MAGIC);
    put32le(p + 46, relay->picture);
    put32le(p + 50, offset);
    put32le(p + 54, WHOLE_BYTES);
    for (u32 k = offset; k < offset + bytes; k++) {
        u32 at = p + HEADER_BYTES + k - offset;
        if (k < PALETTE_BYTES) write8(at, read32(BOARD_PALETTE + 4 * (k / 3u)) >> 8 * (2u - k % 3u));
        else if ((k - PALETTE_BYTES) % 4u == 0) put32le(at, read32(BOARD_VRAM + k - PALETTE_BYTES));
    }
    gem_send(relay, HEADER_BYTES + bytes);
}

/* the system counter (the A53's generic timer, CNTPCT) */
static u64 ticks(void) {
    u64 now;
    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(now));
    return now;
}

/* the display out once its picture is due: every piece, each once the GEM is idle */
static void stream(relay_t *relay) {
    if (!(relay->link & 1u) || ticks() < relay->due) return;
    relay->due = ticks() + read32(COUNTER_RATE) / PICTURES_A_SECOND;
    relay->picture++;
    for (u32 offset = 0; offset < WHOLE_BYTES; offset += PIECE_BYTES) {
        while (!transmit_idle(relay)) {}
        stream_piece(relay, offset, WHOLE_BYTES - offset < PIECE_BYTES ? WHOLE_BYTES - offset : PIECE_BYTES);
    }
}

/* the byte at an address (the buffers read a word at a time: the memory is the device's, as the MMU is off) */
static u32 byte_at(u32 address) { return read32(address & ~3u) >> 8 * (address & 3u) & 0xFFu; }
static u32 big16(u32 address) { return byte_at(address) << 8 | byte_at(address + 1); }

/* a frame from the laptop's keyboard or mouse: an IPv4 UDP datagram to INPUT_PORT, "HKEY" or "HMOU", then its
 * bytes, each pushed to the device while it has room (the rest dropped); 1 when the frame was one */
static u32 input(u32 frame, u32 length) {
    if (length < 14u + 20u + 8u + 4u || big16(frame + 12) != 0x0800u || byte_at(frame + 14 + 9) != 17u) return 0;
    u32 udp = frame + 14 + 4 * (byte_at(frame + 14) & 15u);
    if (big16(udp + 2) != INPUT_PORT) return 0;
    u32 end = udp + big16(udp + 4), payload = udp + 8;   /* (the UDP length: a short frame's padding is not ours) */
    if (end > frame + length || payload + 4 > end) return 0;
    u32 magic = byte_at(payload) | byte_at(payload + 1) << 8 | byte_at(payload + 2) << 16 | byte_at(payload + 3) << 24;
    u32 device = magic == 0x59454B48u ? RELAY_KEYBOARD : magic == 0x554F4D48u ? RELAY_MOUSE : 0;   /* HKEY, HMOU */
    if (!device) return 0;
    for (u32 p = payload + 4; p < end && read32(device) != 0; p++) write32(device, byte_at(p));
    count(INPUTS);
    return 1;
}

/* the GEM's received frames: the laptop's keys and mouse to their devices, the others into the core's receive
 * ring */
static void receive(relay_t *relay) {
    u32 descriptor = RX_RING + 8 * relay->rx_next, address = read32(descriptor);
    if (!(address & 1u)) return;
    u32 length = read32(descriptor + 4) & 0x1FFFu, buffer = address & ~3u;
    if (!input(buffer, length)) {
        u32 rx = read32(RELAY_RX), head = rx & 31u, tail = rx >> 16 & 31u;
        if (((tail - head) & 31u) < 16u && length <= 1514u) {
            u32 slot = RECEIVE_SLOTS + 2048u * (tail & 15u);
            write32(slot, length);
            for (u32 k = 0; k < (length + 3u) / 4u; k++) write32(slot + 4 + 4 * k, read32(buffer + 4 * k));
            write32(RELAY_RX, ((tail + 1u) & 31u) << 16);
            count(RECEIVED);
        } else count(DROPPED);
    }
    write32(descriptor + 4, 0);
    write32(descriptor, address & ~1u);               /* the GEM's again */
    relay->rx_next = (relay->rx_next + 1u) % RX_COUNT;
}

__attribute__((used)) static void main_loop(void) {
    relay_t relay = {read32(OCM_MODE), 0xFFFFFFFFu, read32(GEM3_REF_CTRL), 0, 0, 0, 0, 0};
    for (u32 field = STAGE; field <= INPUTS; field++) status(field, 0);
    status(STAGE, 1);
    write32(RELAY_MAC_LOW, MAC_ADDRESS_LOW);
    write32(RELAY_MAC_HIGH, MAC_ADDRESS_HIGH);
    gem_start(relay.mode & 1u);
    status(STAGE, 2);
    status(PHY_ID, phy_read(2u) << 16 | phy_read(3u));
    phy_start();
    status(STAGE, 3);
    for (u32 n = 0;; n++) {
        if ((n & 0xFFFFu) == 0) link_update(&relay);
        transmit(&relay);
        receive(&relay);
        stream(&relay);
    }
}
