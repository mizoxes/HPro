// x87_store_convert (FST m32 and m64's conversion) against the host's x87: random register values (every class,
// the exponents near 1, the denormals, overflow), each format and RC, OE and UE unmasked now and then; the
// stored bits (unless an unmasked exception keeps the store from being made), the exceptions and C1 compared. The host must be an x86 with an x87 (x86-64 has one): its FLD m80 and FST m32/m64 are the reference.
#include "Vx87_store_convert.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
struct reg80 { uint64_t m; uint16_t se; } __attribute__((packed));
static void host(reg80 v, int dbl, int rc, int unmasked, uint64_t &bits, int &sw) {
    uint16_t cw = (0x037F & ~unmasked) | rc << 10, s; uint64_t out = 0;
    if (dbl) __asm__ volatile("fninit; fldcw %2; fldt %3; fstpl %0; fnstsw %1" : "=m"(out), "=m"(s) : "m"(cw), "m"(v));
    else { uint32_t o; __asm__ volatile("fninit; fldcw %2; fldt %3; fstps %0; fnstsw %1" : "=m"(o), "=m"(s) : "m"(cw), "m"(v)); out = o; }
    __asm__ volatile("fninit");
    bits = out; sw = s;
}
static uint64_t rnd() { return (uint64_t)rand() << 62 ^ (uint64_t)rand() << 31 ^ (uint64_t)rand(); }
int main(int argc, char **argv) {
    long n = argc > 1 ? atol(argv[1]) : 1000000, bad = 0;
    Vx87_store_convert *c = new Vx87_store_convert;
    srand(2);
    for (long i = 0; i < n; i++) {
        reg80 v; int dbl = rand() & 1, rc = rand() & 3, kind = rand() % 16;
        uint64_t m = rnd();
        switch (rand() % 6) { case 0: m &= ~0ull << (rand() % 64); break; case 1: m |= (1ull << (rand() % 64)) - 1; break; default: break; }
        int e;
        if (kind < 4) e = 16383 + (rand() % 300) - 150;
        else if (kind < 8) e = (dbl ? 16383 - 1022 : 16383 - 126) - (rand() % 80) + 10;
        else if (kind < 11) e = (dbl ? 16383 + 1023 : 16383 + 127) + (rand() % 6) - 3;
        else if (kind < 12) e = rand() & 0x7FFF;
        else if (kind < 13) e = 0x7FFF;
        else if (kind < 14) e = 0;
        else e = 16383 + (rand() % 40) - 20;
        if (kind != 15 && rand() % 8) m |= 1ull << 63;
        v.m = m; v.se = (uint16_t)(e | (rand() & 1) << 15);
        int unmasked = (rand() % 4 == 0 ? 8 : 0) | (rand() % 4 == 0 ? 16 : 0);   // OE, UE now and then
        uint64_t hb; int sw; host(v, dbl, rc, unmasked, hb, sw);
        // x87_value_t {sign, exponent[14:0], significand[63:0]}: 80 bits, significand low
        c->value[0] = (uint32_t)m; c->value[1] = (uint32_t)(m >> 32); c->value[2] = v.se;
        c->m64 = dbl; c->rounding = rc; c->overflow_masked = !(unmasked & 8); c->underflow_masked = !(unmasked & 16);
        c->eval();
        uint64_t cb = sw & unmasked & 0x18 ? hb : c->stored;   // (no store made: nothing to compare)
        int flags = c->raised & 0x3F, c1 = c->raised >> 6 & 1;
        if (cb != hb || flags != (sw & 0x3F) || c1 != (sw >> 9 & 1)) {
            if (bad++ < 10) printf("%s rc %d %04X:%016llX host %016llX %02X %d core %016llX %02X %d\n", dbl ? "m64" : "m32", rc, v.se,
                                   (unsigned long long)m, (unsigned long long)hb, sw & 0x3F, sw >> 9 & 1,
                                   (unsigned long long)cb, flags, c1);
        }
    }
    printf("%ld of %ld differ\n", bad, n);
    return bad != 0;
}
