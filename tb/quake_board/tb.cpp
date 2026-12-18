// tb/quake_board/tb.cpp: the Quake board (rtl/bringup/quake_board.sv, step4_plan.md M7b) in simulation, with the
// core: a C++ DDR4 behind its memory port, each read answered LATENCY clocks after its address is taken (the
// processing system's, as the board will add), and its host port driven as tools/quake_board.tcl drives it over
// JTAG: Quake loaded into DDR4, the stop frame set, `run`; at the stop the screen is read back through the host
// port, written as SCREENS_NNN.ppm and compared with EXPECTED_NNN.ppm (tb/quake's, the model's to the pixel).
// Each frame's clocks are printed as the board counts them. EXPECTED "-": no screen, the console printed at the
// stop instead (a board check's: tests/board). With "relay" after it, the bench plays the network's relay
// (tools/relay/relay.c) through the host port: the link up and the board's MAC address reported, and each frame
// the core sends given back to it, every byte inverted (tests/board/nic.S's check). With "ps2", it plays the
// relay's other part: from clock PS2_PUSH_CLOCK (the core's set-up done) a key's press and release to the
// keyboard and a mouse packet to the mouse (tests/board/ps2.S's check).
//
// usage: Vquake_system PROGRAM.bin PAK ARGS.txt FRAME LATENCY SCREENS EXPECTED [relay | ps2]
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <vector>
#include "Vquake_system.h"

static const uint32_t DDR_BASE = 0x10000000u, RAM_BYTES = 64u << 20;
static const uint32_t ARGS_ADDRESS = 0x013FF000u, PAK_ADDRESS = 0x01400000u;
static const uint32_t PALETTE = 0x10000, CONSOLE = 0x14000, CONTROL = 0x18000;
static const uint32_t TRANSMIT_SLOTS = 0x20000, RECEIVE_SLOTS = 0x28000, RELAY_TX = 0x30000, RELAY_RX = 0x30004,
                      RELAY_MAC_LOW = 0x30008, RELAY_MAC_HIGH = 0x3000C, RELAY_LINK = 0x30010,
                      RELAY_KEYBOARD = 0x30014, RELAY_MOUSE = 0x30018;
static const unsigned long PS2_PUSH_CLOCK = 6000000;   // (after the resets' and the mouse's answers: about 4M clocks)
static const int WIDTH = 320, HEIGHT = 200;

static Vquake_system top;
static std::vector<uint8_t> ddr(RAM_BYTES);
static unsigned latency;
static unsigned long clocks;

// the DDR4: one read burst at a time, its first beat LATENCY clocks after its address and the rest on the clocks
// after it; writes taken at once, each response LATENCY clocks after, in order
struct Ddr {
    bool reading = false;
    unsigned read_wait = 0, read_beat = 0, read_beats = 0;
    uint32_t read_address = 0;
    std::deque<unsigned> responses;                  // the writes' clocks to their responses, oldest first
    static size_t place(uint32_t address) { return (address - DDR_BASE) & (RAM_BYTES - 1); }
    void drive() {
        top.m_axi_arready = !reading;
        top.m_axi_rvalid = reading && read_wait == 0;
        // a WRAP burst's beat: from the asked-for one, round its read_beats * 16 bytes
        uint32_t span = read_beats * 16, beat = (read_address & ~(span - 1)) | ((read_address + 16 * read_beat) & (span - 1));
        for (int k = 0; k < 4; k++) {
            uint32_t word;
            memcpy(&word, &ddr[place(beat + 4 * k)], 4);
            top.m_axi_rdata[k] = word;
        }
        top.m_axi_awready = top.m_axi_wready = 1;    // (the board sends a write's address and data together)
        top.m_axi_bvalid = !responses.empty() && responses.front() == 0;
    }
    void sample() {                                  // the handshakes of the clock ending
        if (reading && read_wait == 0 && top.m_axi_rready) reading = ++read_beat < read_beats;
        else if (reading && read_wait) read_wait--;
        if (!reading && top.m_axi_arvalid && top.m_axi_arready) {
            if (top.m_axi_arburst != 2 || top.m_axi_arsize != 4) {
                fprintf(stderr, "quake_board: a read burst not WRAP of 16-byte beats\n");
                exit(1);
            }
            reading = true; read_wait = latency; read_address = top.m_axi_araddr;
            read_beat = 0; read_beats = top.m_axi_arlen + 1u;
        }
        if (top.m_axi_bvalid && top.m_axi_bready) responses.pop_front();
        for (unsigned &wait : responses) if (wait) wait--;
        if (top.m_axi_awvalid != top.m_axi_wvalid) { fprintf(stderr, "quake_board: a write's address without its data\n"); exit(1); }
        if (top.m_axi_wvalid) {
            for (int b = 0; b < 16; b++)
                if (top.m_axi_wstrb >> b & 1)
                    ddr[place(top.m_axi_awaddr + b)] = (uint8_t)(top.m_axi_wdata[b / 4] >> (8 * (b % 4)));
            responses.push_back(latency);
        }
    }
};
static Ddr memory;

// the clock's rising edge; the HIT's 1 MHz reference as on the board (quake_top.sv: 75 clocks a half period, the
// core at 150 MHz)
static void rise() {
    top.clk = 1;
    top.eval();
    clocks++;
    top.timer_clock = clocks / 75 % 2;
}
static void tick() {
    top.clk = 0;
    top.eval();
    memory.drive();
    top.eval();
    memory.sample();
    rise();
}

// the host's single-beat transactions
static void host_write(uint32_t address, uint32_t value) {
    top.s_axi_awaddr = address; top.s_axi_awlen = 0; top.s_axi_awid = 0; top.s_axi_awvalid = 1;
    top.s_axi_wdata = value; top.s_axi_wvalid = 1; top.s_axi_bready = 1;
    bool address_taken = false, data_taken = false;
    for (;;) {
        top.clk = 0; top.eval(); memory.drive(); top.eval();
        bool response = top.s_axi_bvalid;
        address_taken = address_taken || top.s_axi_awready;
        data_taken = data_taken || (address_taken && top.s_axi_wready);
        memory.sample();
        rise();
        if (address_taken) top.s_axi_awvalid = 0;
        if (data_taken) top.s_axi_wvalid = 0;
        if (response) break;
    }
    top.s_axi_bready = 0;
}
static uint32_t host_read(uint32_t address) {
    top.s_axi_araddr = address; top.s_axi_arlen = 0; top.s_axi_arid = 0; top.s_axi_arvalid = 1; top.s_axi_rready = 1;
    for (;;) {
        top.clk = 0; top.eval(); memory.drive(); top.eval();
        bool taken = top.s_axi_arready, answered = top.s_axi_rvalid;
        uint32_t value = top.s_axi_rdata;
        memory.sample();
        rise();
        if (taken) top.s_axi_arvalid = 0;
        if (answered) { top.s_axi_rready = 0; return value; }
    }
}

// the relay's part: each frame in the transmit ring back into the receive ring, its bytes inverted (dropped
// while the receive ring is full), counted; and the display's VRAM read as the relay streams it, while the core
// runs: its first word must come to be tests/board/nic.S's SCAN_WORD
static const uint32_t SCAN_WORD = 0x4E494321;
static unsigned long relayed;
static bool scanned;
static void relay() {
    if (host_read(0) == SCAN_WORD) scanned = true;
    uint32_t tx = host_read(RELAY_TX), tail = tx & 31, head = tx >> 16 & 31;
    for (; head != tail; head = (head + 1) & 31) {
        uint32_t from = TRANSMIT_SLOTS + 2048 * (head & 15), length = host_read(from);
        uint32_t rx = host_read(RELAY_RX), rx_head = rx & 31, rx_tail = rx >> 16 & 31;
        if (((rx_tail - rx_head) & 31) < 16) {
            uint32_t into = RECEIVE_SLOTS + 2048 * (rx_tail & 15);
            host_write(into, length);
            for (uint32_t k = 0; k < (length + 3) / 4 && k < 512; k++)
                host_write(into + 4 + 4 * k, ~host_read(from + 4 + 4 * k));
            host_write(RELAY_RX, ((rx_tail + 1) & 31) << 16);
        }
        host_write(RELAY_TX, ((head + 1) & 31) << 16);
        relayed++;
    }
}

// the console's characters so far (the ring's last 4096), to stderr
static void print_console() {
    uint32_t count = host_read(CONTROL + 0x14);
    for (uint32_t k = count > 4096 ? count - 4096 : 0; k < count; k++)
        fputc((int)(host_read(CONSOLE + 4 * (k % 4096)) & 0xFF), stderr);
}

static bool load(const char *path, uint32_t address) {
    FILE *f = fopen(path, "rb");
    if (!f) { perror(path); return false; }
    size_t room = RAM_BYTES - address, got = fread(ddr.data() + address, 1, room, f);
    bool fits = got < room || getc(f) == EOF;
    fclose(f);
    if (!fits) fprintf(stderr, "%s doesn't fit at %08X\n", path, address);
    return fits;
}

int main(int argc, char **argv) {
    bool relaying = argc == 9 && !strcmp(argv[8], "relay"), pushing = argc == 9 && !strcmp(argv[8], "ps2");
    if (argc != 8 && !relaying && !pushing) {
        fprintf(stderr, "usage: %s PROGRAM.bin PAK ARGS.txt FRAME LATENCY SCREENS EXPECTED [relay | ps2]\n", argv[0]);
        return 2;
    }
    unsigned stop = (unsigned)strtoul(argv[4], nullptr, 0);
    latency = (unsigned)strtoul(argv[5], nullptr, 0);
    if (!load(argv[1], 0) || !load(argv[3], ARGS_ADDRESS) || !load(argv[2], PAK_ADDRESS)) return 2;
    top.reset = 1;
    for (int k = 0; k < 4; k++) tick();
    top.reset = 0;
    if (relaying) {
        host_write(RELAY_MAC_LOW, 0x52504802u);      // 02:48:50:52:4F:01, relay.c's
        host_write(RELAY_MAC_HIGH, 0x014Fu);
        host_write(RELAY_LINK, 0x21u);               // up, 1000 Mb/s
    }
    host_write(CONTROL + 4, stop);
    host_write(CONTROL, 1);
    // A check every 2^16 clocks; progress every 2^24; stuck if no instruction ends in 2^26 (a REP ends once, and
    // Quake's longest, 300K dwords, takes far fewer clocks than that even at a long latency).
    unsigned frame = 0;
    uint32_t last_frame_clocks = 0, instructions_before = 0, instructions_at_check = 0;
    const unsigned HALTED_CHECKS = 128;              // (8.4M clocks: 56 ms at 150 MHz)
    unsigned halted_checks = 0;
    for (unsigned long checks = 1; !(host_read(CONTROL) & 2); checks++) {   // until paused at the stop frame
        for (int k = 0; k < 65536; k++) {
            tick();
            if (relaying && k % 1024 == 0) relay();
        }
        if (pushing && clocks >= PS2_PUSH_CLOCK) {
            for (uint32_t key : {0x1Cu, 0xF0u, 0x1Cu}) host_write(RELAY_KEYBOARD, key);   // A pressed, released
            for (uint32_t packet : {0x29u, 0x05u, 0xFBu}) host_write(RELAY_MOUSE, packet); // left, 5 right, 5 down
            pushing = false;
        }
        if (checks % 256 == 0)
            fprintf(stderr, "quake_board: clock %u, %u instructions, %u console characters\n", host_read(CONTROL + 0xC),
                    host_read(CONTROL + 0x10), host_read(CONTROL + 0x14));
        if (checks % 1024 == 0) {
            uint32_t instructions = host_read(CONTROL + 0x10);
            if (instructions == instructions_before) {
                print_console();
                fprintf(stderr, "quake_board: no instruction ended in 2^26 clocks, to clock %u\n", host_read(CONTROL + 0xC));
                return 1;
            }
            instructions_before = instructions;
        }
        unsigned now = host_read(CONTROL + 8);
        if (now != frame) {
            uint32_t at = host_read(CONTROL + 0x1C);
            fprintf(stderr, "frame %u: %u clocks\n", now, at - last_frame_clocks);
            frame = now;
            last_frame_clocks = at;
        }
        // halted with no instruction through HALTED_CHECKS checks: halted for good (a HLT waiting for an
        // interrupt ends well within them: tests/board's, a PS/2 byte's millisecond among them)
        uint32_t instructions = host_read(CONTROL + 0x10);
        halted_checks = host_read(CONTROL + 0x18) & 1 && instructions == instructions_at_check ? halted_checks + 1 : 0;
        if (halted_checks == HALTED_CHECKS) {
            print_console();
            fprintf(stderr, "quake_board: the core halted at clock %u\n", host_read(CONTROL + 0xC));
            return 1;
        }
        instructions_at_check = instructions;
    }
    // (the board's clocks stop at the pause: the stop frame's are those since the last frame)
    fprintf(stderr, "frame %u: %u clocks\n", stop, host_read(CONTROL + 0xC) - last_frame_clocks);
    if (relaying) fprintf(stderr, "quake_board: %lu frames relayed\n", relayed);
    if (relaying && !scanned) {
        fprintf(stderr, "quake_board: the display's VRAM not read while the core ran\n");
        return 1;
    }
    if (!strcmp(argv[7], "-")) {
        print_console();
        return 0;
    }
    // the stop frame's screen, through the host port
    std::vector<uint8_t> screen(WIDTH * HEIGHT * 3);
    uint32_t palette[256];
    for (int i = 0; i < 256; i++) palette[i] = host_read(PALETTE + 4 * i);
    for (int i = 0; i < WIDTH * HEIGHT; i += 4) {
        uint32_t word = host_read((uint32_t)i);
        for (int b = 0; b < 4; b++) {
            uint32_t rgb = palette[word >> (8 * b) & 0xFF];
            uint8_t *pixel = &screen[3 * (i + b)];
            pixel[0] = (uint8_t)(rgb >> 16); pixel[1] = (uint8_t)(rgb >> 8); pixel[2] = (uint8_t)rgb;
        }
    }
    char path[512];
    snprintf(path, sizeof path, "%s_%03u.ppm", argv[6], stop);
    FILE *f = fopen(path, "wb");
    if (!f) { perror(path); return 2; }
    fprintf(f, "P6\n%d %d\n255\n", WIDTH, HEIGHT);
    fwrite(screen.data(), 1, screen.size(), f);
    fclose(f);
    // against tb/quake's screen of the same frame
    snprintf(path, sizeof path, "%s_%03u.ppm", argv[7], stop);
    f = fopen(path, "rb");
    if (!f) { perror(path); return 2; }
    std::vector<uint8_t> expected(15 + screen.size());
    size_t got = fread(expected.data(), 1, expected.size(), f);
    fclose(f);
    size_t header = strlen("P6\n320 200\n255\n");
    unsigned long differing = 0;
    for (size_t i = 0; i < screen.size(); i++) differing += got != header + screen.size() || screen[i] != expected[header + i];
    printf("quake_board: frame %u at latency %u, %lu clocks; %lu of the screen's bytes not tb/quake's\n", stop, latency,
           clocks, differing);
    host_write(CONTROL, 1);                          // (the pause ended: the OUT answered)
    for (int k = 0; k < 100; k++) tick();
    return differing != 0;
}
