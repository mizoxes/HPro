/* area.c: the cost estimate (area.h). Each structure's ALMs are a formula in
 * the configuration's sizes; the constants below are guesses unless marked
 * "measured" (Quartus on the rtl/explore blocks, build/quartus/blocks*.txt;
 * D4: Quartus replaces the guesses block by block). Conventions: a flop costs half an ALM
 * (two used of an ALM's four, with routing); an N-to-1 multiplexer costs
 * N/4 ALMs a bit (6-input LUTs); a comparison of k bits costs k/3 ALMs.
 * The device: 41,910 ALMs, 553 M10K, 112 DSP blocks (5CSEBA6). */
#include "area.h"

enum {
    DEVICE_ALMS = 41910, DEVICE_M10KS = 553, DEVICE_DSPS = 112,
    M10K_BITS = 10240,
    /* the front end */
    FETCH_ALMS = 800,               /* the fetch address, the prefetch queue, the code cache's port */
    LENGTH_ALMS_PER_BYTE = 80,      /* finding instruction starts across the fetch block */
    COMPLEX_DECODER_ALMS = 1200,    /* one instruction of up to 4 micro-ops, with prefixes and ModRM/SIB */
    SIMPLE_DECODER_ALMS = 500,      /* one instruction of one micro-op */
    MICROCODE_ALMS = 600,           /* the sequencer (its ROM: MICROCODE_M10KS) */
    MICROCODE_M10KS = 26,           /* 4K words of 64 bits */
    UOP_BITS = 96,                  /* a micro-op in the queue and the scheduler: operation, registers,
                                       immediate or displacement */
    PREDICTOR_ALMS = 400,           /* BTB compare, gshare index, the redirect */
    BTB_ENTRY_BITS = 52,            /* tag and target */
    /* the out-of-order core */
    RENAME_ALMS_PER_WIDTH = 200,    /* map-table ports and the dependence check inside a group */
    RETIRE_ALMS_PER_WIDTH = 150,    /* commit to the architectural state, events */
    ROB_STATUS_BITS = 64,           /* each entry's done, event, EIP and destination (MLAB: 20 bits per
                                       10 ALMs per 32 entries) */
    INTEGER_BITS = 32,
    FP_BITS = 82,                   /* an x87 value: 64-bit significand, 15-bit exponent, sign, tag */
    ALU_ALMS = 250,
    SHIFTER_ALMS = 300,
    IMUL_ALMS = 150, IMUL_DSPS = 4,
    DIVIDER_ALMS = 400,             /* radix-2, 32 bits */
    AGU_ALMS = 450,                 /* base + index + displacement + segment base, the limit check */
    STORE_ENTRY_ALMS = 45,          /* address, data, bytes, the forwarding compare */
    LOAD_ENTRY_ALMS = 25,           /* address and the ordering check */
    WRITE_BUFFER_ENTRY_ALMS = 40,
    /* the x87 */
    FP_ADDER_ALMS = 950,            /* measured: explore_fp_adder, 946 in three clocks (77 MHz: four or five
                                       clocks for the target, a few more registers) */
    RESULT_ALMS_PER_ENTRY = 110,    /* measured: explore_regfile, 32 bits, 9 reads, 4 writes: 1,833 / 3,526 /
                                       5,168 ALMs at 16 / 32 / 48 entries */
    QUEUE_ALMS_PER_ENTRY = 105,     /* measured: explore_scheduler split, 2-3 ports and 6 wakeups: 817-835 at
                                       8 entries, 1,133-1,333 at 12 */
    FP_MULTIPLIER_ALMS = 800, FP_MULTIPLIER_DSPS = 9,   /* 64 x 64 in 27 x 27 blocks, round, exponent */
    FP_DIVIDER_ALMS = 1200,         /* radix-4 division and square root */
    FP_MISC_ALMS = 1200,            /* compares, conversions, the control and status words */
    /* memory */
    CACHE_ALMS = 600,               /* tag compare, way select, fill buffer, miss control */
    WRITE_BACK_ALMS = 300,          /* dirty bits and the eviction buffer */
    TLB_ALMS = 1400,                /* the 32-entry TLB, the code TLB, the walker */
    BUS_ALMS = 600,                 /* the i486 bus interface */
    SYSTEM_ALMS = 1500,             /* segment registers and descriptor caches, CRs and DRs, events */
    /* outside the CPU */
    BOARD_ALMS = 3400,              /* HSoC's chipset: SYSC, MC (SDRAM), HIC, HIT, DC, SDC, KBC */
    VRAM_M10KS = 52,                /* 64 KB */
    FRAMEWORK_ALMS = 6000,          /* MiSTer's sys/ (HPS bridge, scaler, OSD): to be measured */
    FRAMEWORK_M10KS = 60,
};

/* measured: explore_scheduler unified, 6 ports: 1,173 / 1,811 / 2,436 / 4,466 / 8,101 ALMs at 8 / 12 / 16 /
 * 24 / 32 entries; between them, a straight line */
static int unified_scheduler_alms(int entries) {
    static const int SIZES[] = { 8, 12, 16, 24, 32 }, ALMS[] = { 1173, 1811, 2436, 4466, 8101 };
    if (entries <= SIZES[0]) return ALMS[0] * entries / SIZES[0];
    for (int k = 1; k < 5; k++)
        if (entries <= SIZES[k])
            return ALMS[k - 1] + (ALMS[k] - ALMS[k - 1]) * (entries - SIZES[k - 1]) / (SIZES[k] - SIZES[k - 1]);
    return ALMS[4] * entries / SIZES[4];
}

static int log2_up(int n) { int bits = 0; while ((1 << bits) < n) bits++; return bits; }
static int m10ks(long bits) { return (int)((bits + M10K_BITS - 1) / M10K_BITS); }

static void item(area_t *total, FILE *out, const char *name, int alms, int m10k, int dsp) {
    total->alms += alms; total->m10ks += m10k; total->dsps += dsp;
    if (out) fprintf(out, "  %-26s %6d ALMs %4d M10K %3d DSP\n", name, alms, m10k, dsp);
}

area_t area_report(const config_t *config, FILE *out) {
    area_t total = { 0, 0, 0 };
    int rob = config->rob_entries, scheduler = config->scheduler_entries, tag = log2_up(rob);
    int result_buses = config->alu_ports + 1 + config->fp_ports;                /* ALUs, the load port, FP */
    int integer_reads = 2 * config->alu_ports + 5;      /* two an ALU; load base and index; store address
                                                           base and index; store data */
    int fp_registers = rob / 2 + 8, fp_reads = 2 * config->fp_ports + 1;
    int decoders = config->decode_width, complex = config->complex_decoders < decoders ? config->complex_decoders : decoders;
    if (out) fprintf(out, "estimated cost (guesses, except the structures area.c marks measured; D4):\n");

    item(&total, out, "fetch and length", FETCH_ALMS + LENGTH_ALMS_PER_BYTE * config->fetch_bytes, 0, 0);
    item(&total, out, "decoders", complex * COMPLEX_DECODER_ALMS + (decoders - complex) * SIMPLE_DECODER_ALMS, 0, 0);
    item(&total, out, "microcode", MICROCODE_ALMS, MICROCODE_M10KS, 0);
    item(&total, out, "micro-op queue", config->uop_queue * UOP_BITS / 2, 0, 0);
    item(&total, out, "branch prediction", PREDICTOR_ALMS + config->return_stack * 16,
         m10ks((long)config->btb_entries * BTB_ENTRY_BITS) + m10ks(2L << config->history_bits), 0);
    item(&total, out, "rename", RENAME_ALMS_PER_WIDTH * config->rename_width + 20 * tag / 2, 0, 0);
    item(&total, out, "rob and integer results", rob * ROB_STATUS_BITS / 64 + rob * RESULT_ALMS_PER_ENTRY, 0, 0);
    item(&total, out, "x87 registers",
         fp_registers * FP_BITS / 2 + fp_reads * FP_BITS * fp_registers / 4, 0, 0);
    item(&total, out, "scheduler", config->integer_queue
         ? QUEUE_ALMS_PER_ENTRY * (config->integer_queue + config->memory_queue + config->fp_queue)
         : unified_scheduler_alms(scheduler), 0, 0);
    item(&total, out, "bypass", integer_reads * INTEGER_BITS * (result_buses + 1) / 4, 0, 0);
    item(&total, out, "integer units",
         config->alu_ports * ALU_ALMS + SHIFTER_ALMS + IMUL_ALMS + DIVIDER_ALMS, 0, IMUL_DSPS);
    item(&total, out, "address units", 2 * AGU_ALMS, 0, 0);
    item(&total, out, "load and store queues",
         config->load_queue * LOAD_ENTRY_ALMS + config->store_queue * STORE_ENTRY_ALMS
         + INTEGER_BITS * config->store_queue / 4, 0, 0);
    item(&total, out, "retire", RETIRE_ALMS_PER_WIDTH * config->retire_width, 0, 0);
    item(&total, out, "x87 units", FP_ADDER_ALMS + FP_MULTIPLIER_ALMS + FP_DIVIDER_ALMS + FP_MISC_ALMS
         + (config->fp_ports - 1) * 200, 0, FP_MULTIPLIER_DSPS);
    item(&total, out, "code cache", CACHE_ALMS, m10ks(config->icache_bytes * 8L) + 2, 0);
    item(&total, out, "data cache", CACHE_ALMS + (config->dcache_write_back ? WRITE_BACK_ALMS
                                                  : config->write_buffer * WRITE_BUFFER_ENTRY_ALMS),
         m10ks(config->dcache_bytes * 8L) + 2, 0);
    if (config->l2_bytes) item(&total, out, "l2 cache", CACHE_ALMS + WRITE_BACK_ALMS, m10ks(config->l2_bytes * 9L), 0);
    item(&total, out, "tlbs", TLB_ALMS, 0, 0);
    item(&total, out, "bus interface", BUS_ALMS, 0, 0);
    item(&total, out, "system state", SYSTEM_ALMS, 0, 0);
    item(&total, out, "board (HSoC chipset)", BOARD_ALMS, VRAM_M10KS, 0);
    item(&total, out, "MiSTer framework", FRAMEWORK_ALMS, FRAMEWORK_M10KS, 0);
    if (out) fprintf(out, "about %d ALMs (%.0f%% of %d), %d M10K (of %d), %d DSP (of %d)\n", total.alms,
                     100.0 * total.alms / DEVICE_ALMS, DEVICE_ALMS, total.m10ks, DEVICE_M10KS, total.dsps, DEVICE_DSPS);
    return total;
}
