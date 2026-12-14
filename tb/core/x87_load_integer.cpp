// x87_load_integer (FILD's conversion) against the host's x87: random integers (every width of magnitude, both
// signs, the powers of 2 and their neighbours, 0, -1, the most negative); the register value compared. The host
// must be an x86 with an x87 (x86-64 has one): its FILD m64 and FSTP m80 are the reference.
#include "Vx87_load_integer.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
struct reg80 { uint64_t m; uint16_t se; } __attribute__((packed));
static reg80 host(int64_t x) {
    reg80 v;
    __asm__ volatile("fninit; fildll %1; fstpt %0" : "=m"(v) : "m"(x));
    return v;
}
static uint64_t rnd() { return (uint64_t)rand() << 62 ^ (uint64_t)rand() << 31 ^ (uint64_t)rand(); }
int main(int argc, char **argv) {
    long n = argc > 1 ? atol(argv[1]) : 1000000, bad = 0;
    Vx87_load_integer *c = new Vx87_load_integer;
    srand(5);
    for (long i = 0; i < n; i++) {
        uint64_t x = rnd() >> (rand() % 64);
        switch (rand() % 8) {
        case 0: x = 1ull << (rand() % 64); break;                         // a power of 2 (and -2^63)
        case 1: x = (1ull << (rand() % 64)) + (rand() % 3) - 1; break;   // ... its neighbours
        case 2: x = rand() % 3; break;                                    // 0, 1, 2
        default: break;
        }
        if (rand() & 1) x = -x;
        reg80 h = host((int64_t)x);
        c->integer_value = x; c->eval();
        // x87_value_t {sign, exponent[14:0], significand[63:0]}: 80 bits, significand low
        uint64_t m = (uint64_t)c->value[1] << 32 | c->value[0]; uint16_t se = c->value[2];
        if (m != h.m || se != h.se) {
            if (bad++ < 10) printf("%016llX host %04X:%016llX core %04X:%016llX\n", (unsigned long long)x, h.se,
                                   (unsigned long long)h.m, se, (unsigned long long)m);
        }
    }
    printf("%ld of %ld differ\n", bad, n);
    return bad != 0;
}
