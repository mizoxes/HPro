// tb/bringup: the first-light board in simulation (rtl/bringup/test_system.sv),
// its host side driven as the FPGA's JTAG-to-AXI master drives it: memory and
// the ports loaded while the core is held, the end's address written, the run
// started and waited for, then memory, the ports, the registers and the flags
// read back and compared with the model's (tools/first_light/expect.c). KEN#
// on (`cached`): only the registers and the ports compare (stores may stay in
// the data cache).
// usage: Vtest_system PROGRAM.bin EXPECTED_DIRECTORY [cached]   (exit 0: the board's state is the model's)
#include "Vtest_system.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

static Vtest_system top;
static unsigned long ticks;
static void tick() {
    top.clk = 0; top.eval();
    top.clk = 1; top.eval();
    ticks++;
}

// one AXI4 INCR burst of up to 256 words each way
static void write_burst(uint32_t address, const uint32_t *words, int count) {
    top.s_axi_awaddr = address; top.s_axi_awlen = count - 1; top.s_axi_awvalid = 1;
    top.eval();
    while (!top.s_axi_awready) { tick(); top.eval(); }
    tick();
    top.s_axi_awvalid = 0;
    for (int k = 0; k < count; k++) {
        top.s_axi_wdata = words[k]; top.s_axi_wstrb = 0xF; top.s_axi_wvalid = 1;
        top.eval();
        while (!top.s_axi_wready) { tick(); top.eval(); }
        tick();
    }
    top.s_axi_wvalid = 0; top.s_axi_bready = 1;
    top.eval();
    while (!top.s_axi_bvalid) { tick(); top.eval(); }
    tick();
    top.s_axi_bready = 0;
}
static void read_burst(uint32_t address, uint32_t *words, int count) {
    top.s_axi_araddr = address; top.s_axi_arlen = count - 1; top.s_axi_arvalid = 1;
    top.eval();
    while (!top.s_axi_arready) { tick(); top.eval(); }
    tick();
    top.s_axi_arvalid = 0; top.s_axi_rready = 1;
    for (int k = 0; k < count; k++) {
        top.eval();
        while (!top.s_axi_rvalid) { tick(); top.eval(); }
        words[k] = top.s_axi_rdata;
        tick();
    }
    top.s_axi_rready = 0;
}
static void write_words(uint32_t address, const std::vector<uint32_t> &words) {
    for (size_t at = 0; at < words.size(); at += 256)
        write_burst(address + 4 * at, &words[at], (int)std::min<size_t>(256, words.size() - at));
}
static std::vector<uint32_t> read_words(uint32_t address, size_t count) {
    std::vector<uint32_t> words(count);
    for (size_t at = 0; at < count; at += 256) read_burst(address + 4 * at, &words[at], (int)std::min<size_t>(256, count - at));
    return words;
}
static uint32_t read_word(uint32_t address) { uint32_t w; read_burst(address, &w, 1); return w; }
static void write_word(uint32_t address, uint32_t w) { write_burst(address, &w, 1); }

static std::vector<uint32_t> load(const std::string &path, size_t words) {
    std::vector<uint32_t> data(words, 0);
    FILE *f = fopen(path.c_str(), "rb");
    if (!f) { perror(path.c_str()); exit(2); }
    size_t got = fread(data.data(), 1, words * 4, f);
    (void)got;
    fclose(f);
    return data;
}

enum { MEMORY = 0x00000, PORTS = 0x40000, CONTROL = 0x50000, END = 0x50004, STATUS = 0x50008, CLOCKS = 0x5000C,
       INSTRUCTIONS = 0x50010, FLAGS = 0x50014, REGISTERS = 0x50020 };
static const size_t MEMORY_WORDS = 65536, PORT_WORDS = 16384;

int main(int argc, char **argv) {
    if (argc < 3 || argc > 4) { fprintf(stderr, "usage: %s PROGRAM.bin EXPECTED_DIRECTORY [cached]\n", argv[0]); return 2; }
    bool cached = argc == 4 && !strcmp(argv[3], "cached");
    std::string expected = argv[2];
    top.reset = 1;
    for (int k = 0; k < 4; k++) tick();
    top.reset = 0;

    std::vector<uint32_t> ports(PORT_WORDS);
    for (size_t p = 0; p < PORT_WORDS * 4; p++) ((uint8_t *)ports.data())[p] = (uint8_t)(p * 37 + 11);
    write_words(MEMORY, load(argv[1], MEMORY_WORDS));
    write_words(PORTS, ports);
    uint32_t end = 0;
    std::vector<std::pair<std::string, uint32_t>> state;
    FILE *f = fopen((expected + "/state.txt").c_str(), "r");
    if (!f) { perror("state.txt"); return 2; }
    char name[32]; unsigned long value;
    while (fscanf(f, "%31s %lx", name, &value) == 2) {
        if (!strcmp(name, "end")) end = (uint32_t)value;
        else if (strcmp(name, "instructions")) state.push_back({name, (uint32_t)value});
    }
    fclose(f);
    write_word(END, end);
    write_word(CONTROL, cached ? 3 : 1);
    unsigned long waited = 0;
    while (read_word(CONTROL) & 1)
        if (++waited > 2000000) { write_word(CONTROL, 0); fprintf(stderr, "%s: no end (stopped)\n", argv[1]); break; }
    uint32_t status = read_word(STATUS);
    int bad = 0;
    if (!(status & 1)) { fprintf(stderr, "%s: the run didn't end (status %X)\n", argv[1], status); bad++; }
    static const char *names[8] = {"eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi"};
    for (auto &[n, v] : state) {
        uint32_t got = 0;
        if (n == "flags") got = read_word(FLAGS);
        for (int r = 0; r < 8; r++) if (n == names[r]) got = read_word(REGISTERS + 4 * r);
        if (got != v) { fprintf(stderr, "%s: %s %08X, the model's %08X\n", argv[1], n.c_str(), got, v); bad++; }
    }
    std::vector<uint32_t> got_ports = read_words(PORTS, PORT_WORDS), want_ports = load(expected + "/ports.bin", PORT_WORDS);
    for (size_t w = 0; w < PORT_WORDS; w++)
        if (got_ports[w] != want_ports[w] && bad++ < 20)
            fprintf(stderr, "%s: ports %04zX: %08X, the model's %08X\n", argv[1], 4 * w, got_ports[w], want_ports[w]);
    if (!cached) {
        std::vector<uint32_t> got = read_words(MEMORY, MEMORY_WORDS), want = load(expected + "/memory.bin", MEMORY_WORDS);
        for (size_t w = 0; w < MEMORY_WORDS; w++)
            if (got[w] != want[w] && bad++ < 20)
                fprintf(stderr, "%s: memory %05zX: %08X, the model's %08X\n", argv[1], 4 * w, got[w], want[w]);
    }
    printf("%s: %s, %u clocks, %u instructions\n", argv[1], bad ? "DIFFERS" : "as the model's", read_word(CLOCKS),
           read_word(INSTRUCTIONS));
    return bad ? 1 : 0;
}
