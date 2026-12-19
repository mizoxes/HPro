/* x87_tables: the transcendental unit's tables and constants (step4_plan.md M5d3), written as
 * rtl/core/x87_tables.svh from quadmath's 113-bit values: each a fixed-point value of TABLE_BITS bits whose lsb is
 * 2^-FRACTION_BITS, truncated (`make x87_tables` checks the file is what this writes).
 *   SINE_TABLE[k], COSINE_TABLE[k]   sin and cos of k/512, k = 0 to 402 (k/512 up to pi/4, rounded)
 *   ARCTANGENT_TABLE[k]              atan(k/4096), k = 0 to 4096
 *   EXPONENTIAL_TABLE[i]             2^(i/512 - 2), i = 0 to 1024 (half of 2^(k/512), k = i - 512 from -512
 *                                    to 512: to 1, as the bank's signed factors)
 *   LOG_RECIPROCAL_TABLE[i]          R_k: 1 / (1 + k/512) rounded to 14 bits (13 after the point), k = i - 128 from
 *                                    -128 to 256, as an integer (R_0 exactly 1)
 *   LOG_TABLE[i]                     1 - log2 R_k (1 + T_k: positive, for the fixed format)
 *   LOG_SERIES[n]                    1 / (n ln 2), n = 1 to 7 (log2(1 + z)'s series)
 *   ONE_SIXTH, ONE_HALF, ONE_24TH, ONE_120TH, ONE_THIRD, ONE_FIFTH, ONE_720TH   the series' coefficients
 *   HALF_PI_FIXED                    pi/2 (the arctangent's octants)
 *   LN2                              ln 2 (F2XM1's 2^t = e^(t ln 2))
 *   ONE_FOURTH, ONE_SEVENTH, LOG2_E  the flows' log2(1 + z) = log2 e z (1 - z/2 + z^2 (1/3 - z/4) + ... + z^6/7)
 *   HALF_PI                          the x87's pi/2: truncated to 66 bits, as a 66-bit integer (lsb 2^-65)
 *   HALF_PI_RECIPROCAL               1 / HALF_PI to 72 bits, truncated, as an integer (lsb 2^-72)
 *   RECIPROCAL_TABLE[i]              the seed of 1/D for D in [1 + i/8192, 1 + (i + 1)/8192): 1 over the middle,
 *                                    rounded to 14 bits after the point (14 bits: within 2^-13.4 of 1/D) */
#include <stdio.h>
#include <stdint.h>
#include <quadmath.h>
#define FRACTION_BITS 82
#define TABLE_BITS 84
static void fixed(const char *name, __float128 v) {   /* v in [0, 4): its bits above 2^-FRACTION_BITS */
    __float128 scaled = floorq(ldexpq(v, FRACTION_BITS));
    uint64_t high = (uint64_t)floorq(ldexpq(scaled, -64)), low = (uint64_t)(scaled - ldexpq((__float128)high, 64));
    printf("%s%d'h%05llX_%016llX", name, TABLE_BITS, (unsigned long long)high, (unsigned long long)low);
}
enum function { SINE, COSINE, ARCTANGENT, EXPONENTIAL };   /* (EXPONENTIAL: 2^(x - 2)) */
static void table(const char *name, enum function function, int last, int steps) {   /* f(k / steps), k to last */
    printf("  localparam logic [%d:0] %s [0:%d] = '{\n", TABLE_BITS - 1, name, last);
    for (int k = 0; k <= last; k++) {
        __float128 x = (__float128)k / steps;
        fixed("    ", function == SINE ? sinq(x) : function == COSINE ? cosq(x) : function == ARCTANGENT ? atanq(x)
                                                                                                  : exp2q(x - 2));
        printf(k < last ? ",\n" : "};\n");
    }
}
static unsigned log_reciprocal(int k) {   /* R_k times 2^13 */
    return (unsigned)rintq(ldexpq(1 / (1 + (__float128)k / 512), 13));
}
int main(void) {
    printf("// x87_tables.svh: the transcendental unit's tables and constants, written by tools/x87_tables.c (quadmath):\n"
           "// fixed-point values, %d bits, the lsb 2^-%d, truncated. Not edited by hand.\n", TABLE_BITS, FRACTION_BITS);
    table("SINE_TABLE", SINE, 402, 512);
    table("COSINE_TABLE", COSINE, 402, 512);
    table("ARCTANGENT_TABLE", ARCTANGENT, 4096, 4096);
    table("EXPONENTIAL_TABLE", EXPONENTIAL, 1024, 512);
    const char *names[12] = {"ONE_SIXTH", "ONE_HALF", "ONE_24TH", "ONE_120TH", "ONE_THIRD", "ONE_FIFTH", "ONE_720TH",
                             "HALF_PI_FIXED", "LN2", "ONE_FOURTH", "ONE_SEVENTH", "LOG2_E"};
    __float128 values[12] = {(__float128)1 / 6, 0.5Q, (__float128)1 / 24, (__float128)1 / 120, (__float128)1 / 3,
                             (__float128)1 / 5, (__float128)1 / 720, M_PI_2q, M_LN2q, 0.25Q, (__float128)1 / 7,
                             1 / M_LN2q};
    for (int i = 0; i < 12; i++) {
        printf("  localparam logic [%d:0] %s = ", TABLE_BITS - 1, names[i]);
        fixed("", values[i]);
        printf(";\n");
    }
    /* pi/2 truncated to 66 bits: C90FDAA2 2168C234 and the next two bits (C4C6..: 11) */
    __float128 half_pi = floorq(ldexpq(M_PI_2q, 65));
    printf("  localparam logic [65:0] HALF_PI = 66'h%01llX_%016llX;\n", (unsigned long long)floorq(ldexpq(half_pi, -64)),
           (unsigned long long)(half_pi - ldexpq(floorq(ldexpq(half_pi, -64)), 64)));
    /* 1 / that pi/2, to 72 bits (2/pi's leading bit is 2^-1: lsb 2^-72) */
    __float128 reciprocal = floorq(ldexpq(1 / ldexpq(half_pi, -65), 72));
    printf("  localparam logic [71:0] HALF_PI_RECIPROCAL = 72'h%02llX_%016llX;\n",
           (unsigned long long)floorq(ldexpq(reciprocal, -64)),
           (unsigned long long)(reciprocal - ldexpq(floorq(ldexpq(reciprocal, -64)), 64)));
    printf("  localparam logic [13:0] LOG_RECIPROCAL_TABLE [0:384] = '{");
    for (int i = 0; i <= 384; i++)
        printf("%s14'h%04X", i % 8 ? ", " : i ? ",\n    " : "\n    ", (unsigned)log_reciprocal(i - 128));
    printf("};\n");
    printf("  localparam logic [%d:0] LOG_TABLE [0:384] = '{\n", TABLE_BITS - 1);
    for (int i = 0; i <= 384; i++) {
        fixed("    ", 1 - log2q(ldexpq(log_reciprocal(i - 128), -13)));
        printf(i < 384 ? ",\n" : "};\n");
    }
    printf("  localparam logic [%d:0] LOG_SERIES [1:7] = '{\n", TABLE_BITS - 1);
    for (int n = 1; n <= 7; n++) {
        fixed("    ", 1 / (n * M_LN2q));
        printf(n < 7 ? ",\n" : "};\n");
    }
    printf("  localparam logic [13:0] RECIPROCAL_TABLE [0:8191] = '{");
    for (int i = 0; i < 8192; i++)
        printf("%s14'h%04X", i % 8 ? ", " : i ? ",\n    " : "\n    ",
               (unsigned)rintq(ldexpq(1 / (1 + ((__float128)i + 0.5Q) / 8192), 14)));
    printf("};\n");
    return 0;
}
