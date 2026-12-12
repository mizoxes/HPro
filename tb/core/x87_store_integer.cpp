// x87_store_integer (FIST and FISTP's conversion) against the host's x87: random register values (every class,
// the exponents near each format's range and near zero, ties and a tie broken by the last bit), each format and
// RC; the stored bits, the exceptions and C1 compared. The host must be an x86 with an x87 (x86-64 has one): its FLD m80 and FISTP m16,
// m32 and m64 are the reference.
#include "Vx87_store_integer.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
struct reg80 { uint64_t m; uint16_t se; } __attribute__((packed));
static void host(reg80 v, int size, int rc, uint64_t &bits, int &sw) {
    uint16_t cw = 0x037F | rc << 10, s; uint64_t out = 0;
    if (size == 1) { uint16_t o; __asm__ volatile("fninit; fldcw %2; fldt %3; fistps %0; fnstsw %1" : "=m"(o), "=m"(s) : "m"(cw), "m"(v)); out = o; }
    else if (size == 2) { uint32_t o; __asm__ volatile("fninit; fldcw %2; fldt %3; fistpl %0; fnstsw %1" : "=m"(o), "=m"(s) : "m"(cw), "m"(v)); out = o; }
    else __asm__ volatile("fninit; fldcw %2; fldt %3; fistpll %0; fnstsw %1" : "=m"(out), "=m"(s) : "m"(cw), "m"(v));
    __asm__ volatile("fninit");
    bits = out; sw = s;
}
static uint64_t rnd() { return (uint64_t)rand() << 62 ^ (uint64_t)rand() << 31 ^ (uint64_t)rand(); }
int main(int argc, char **argv) {
    long n = argc > 1 ? atol(argv[1]) : 1000000, bad = 0;
    Vx87_store_integer *c = new Vx87_store_integer;
    srand(3);
    for (long i = 0; i < n; i++) {
        reg80 v; int size = 1 + rand() % 3, rc = rand() & 3, kind = rand() % 16;
        int bits = size == 1 ? 16 : size == 2 ? 32 : 64;
        uint64_t m = rnd();
        switch (rand() % 8) {
        case 0: m &= ~0ull << (rand() % 64); break;
        case 1: m |= (1ull << (rand() % 64)) - 1; break;
        case 2: m = 1ull << 63 | 1ull << (rand() % 3); break;   // a half and only the last bits below it
        default: break;
        }
        int e;
        if (kind < 6) e = 16383 + bits - 1 + (rand() % 5) - 3;          // near the format's range (and -2^(bits-1))
        else if (kind < 10) e = 16383 + (rand() % 70) - 4;              // within it, ties at its low bits
        else if (kind < 12) e = 16383 - (rand() % 6);                   // near zero
        else if (kind < 13) e = rand() & 0x7FFF;
        else if (kind < 14) e = 0x7FFF;
        else if (kind < 15) e = 0;
        else e = 16383 + (rand() % 40) - 20;
        if (kind != 15 && rand() % 8) m |= 1ull << 63;
        if (kind < 6 && rand() % 4 == 0) m = 1ull << 63;                // a power of 2: -2^(bits-1) itself
        v.m = m; v.se = (uint16_t)(e | (rand() & 1) << 15);
        uint64_t hb; int sw; host(v, size, rc, hb, sw);
        // x87_value_t {sign, exponent[14:0], significand[63:0]}: 80 bits, significand low
        c->value[0] = (uint32_t)m; c->value[1] = (uint32_t)(m >> 32); c->value[2] = v.se;
        c->size = size; c->rounding = rc; c->eval();
        uint64_t cb = c->stored; int flags = c->raised & 0x3F, c1 = c->raised >> 6 & 1;
        if (cb != hb || flags != (sw & 0x3F) || c1 != (sw >> 9 & 1)) {
            if (bad++ < 10) printf("m%d rc %d %04X:%016llX host %016llX %02X %d core %016llX %02X %d\n", bits, rc, v.se,
                                   (unsigned long long)m, (unsigned long long)hb, sw & 0x3F, sw >> 9 & 1,
                                   (unsigned long long)cb, flags, c1);
        }
    }
    printf("%ld of %ld differ\n", bad, n);
    return bad != 0;
}
