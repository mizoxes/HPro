// x87_bcd (FBLD's and FBSTP's unit) against the host's x87. FBLD: random ten-byte BCD operands (valid digits,
// now and then a digit A to F, the sign byte's other bits set or not, runs of zero and nine digits); FBSTP:
// register values of every class (zeros, denormals, the unsupported encodings, infinities, NaNs) and numbers
// around each power of 2 from 2^-2 to 2^63, with integers of 18 digits or 19 near 10^18 and halves, each RC;
// the result's bits, the flags and C1 compared, and its clocks: from the start to finishing FBLD's 9, FBSTP's 33
// (7 when it stores the indefinite), with the claim six clocks before finishing and the wakeup two. The host
// must be an x86 with an x87 (x86-64 has one): its FBLD, FBSTP, FSTP m80 and FNSTSW are the reference.
#include "Vx87_bcd.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <cstring>
struct reg80 { uint64_t m; uint16_t se; } __attribute__((packed));
enum { LOAD, STORE };                       // (x87_bcd_operation_t)
static reg80 host_load(reg80 bcd, int &sw) {
    reg80 r; uint16_t s;
    __asm__ volatile("fninit; fbld %2; fnstsw %1; fstpt %0" : "=m"(r), "=m"(s) : "m"(bcd));
    sw = s;
    return r;
}
static reg80 host_store(reg80 v, int rc, int &sw) {
    reg80 r; uint16_t s, cw = 0x037F | rc << 10;
    __asm__ volatile("fninit; fldcw %3; fldt %2; fbstp %0; fnstsw %1" : "=m"(r), "=m"(s) : "m"(v), "m"(cw));
    sw = s;
    return r;
}
static uint64_t rnd() { return (uint64_t)rand() << 62 ^ (uint64_t)rand() << 31 ^ (uint64_t)rand(); }
// a BCD operand: 18 digits, mostly valid, its runs of zeros and nines, the sign byte's other bits now and then
static reg80 bcd_operand() {
    uint8_t bytes[10];
    int kind = rand() % 8, length = rand() % 19;
    for (int d = 0; d < 18; d++) {
        int digit = d >= length ? 0 : kind == 0 ? 9 : kind == 1 && rand() % 2 ? 0 : rand() % 10;
        if (kind == 2 && rand() % 6 == 0) digit = 10 + rand() % 6;
        if (d % 2) bytes[d / 2] |= digit << 4; else bytes[d / 2] = digit;
    }
    bytes[9] = (rand() % 2) << 7 | (rand() % 8 == 0 ? rand() & 0x7F : 0);
    reg80 v; memcpy(&v, bytes, 10);
    return v;
}
// an FBSTP operand: a class, a value near a power of 2, or an integer near 10^18 (a half beside now and then)
static reg80 value_operand() {
    reg80 v;
    int kind = rand() % 16;
    v.m = rnd() | 1ull << 63;
    if (rand() % 4 == 0) v.m &= ~0ull << (rand() % 64);   // few bits: an integer, a half
    if (kind == 0) { v.se = 0x7FFF; if (rand() % 2) v.m = 1ull << 63; }   // an infinity, a NaN
    else if (kind == 1) { v.se = 0; v.m = rand() % 2 ? 0 : rnd() >> (rand() % 64); }   // a zero, a denormal
    else if (kind == 2) { v.se = rand() % 0x7FFF; if (v.se) v.m &= ~(1ull << 63); }    // unsupported, denormal
    else if (kind < 5) {                                   // 10^18 - 1 and around it, as 2^59.8
        uint64_t near = 999999999999999999ull + (int64_t)(rand() % 64) - 32;
        int zeros = __builtin_clzll(near);
        v.m = near << zeros;
        if (rand() % 2 && zeros) v.m |= 1ull << (zeros - 1);   // and a half
        v.se = 16383 + 63 - zeros;
    } else if (kind < 7) v.se = rand() % 0x7FFF;
    else v.se = 16383 - 2 + rand() % 66;                  // 2^-2 to 2^63
    v.se |= (rand() % 2) << 15;
    return v;
}
static Vx87_bcd *c;
static void tick() { c->clk = 0; c->eval(); c->clk = 1; c->eval(); }
int main(int argc, char **argv) {
    long n = argc > 1 ? atol(argv[1]) : 1000000, bad = 0, slow = 0;
    c = new Vx87_bcd;
    srand(7);
    c->reset = 1; tick(); c->reset = 0; c->flush = 0;
    for (long i = 0; i < n; i++) {
        int op = rand() % 2, rc = rand() & 3, sw;
        reg80 a = op == LOAD ? bcd_operand() : value_operand(), hr;
        hr = op == LOAD ? host_load(a, sw) : host_store(a, rc, sw);
        // FBLD's operand as the core's loads leave it: bytes 0 to 7 a's significand (its sign and exponent
        // anything), the word at 8 b's sign and exponent
        c->a[0] = (uint32_t)a.m; c->a[1] = (uint32_t)(a.m >> 32); c->a[2] = op == LOAD ? rand() & 0xFFFF : a.se;
        c->b[0] = 0; c->b[1] = 0; c->b[2] = a.se;
        c->operation = op; c->rounding = rc;
        c->start = 1; c->eval();
        int clocks = 1, claimed = -1, woken = -1;
        tick(); c->start = 0; c->eval();
        while (!c->finishing && clocks < 100) {
            if (c->claim) claimed = clocks;
            if (c->waking) woken = clocks;
            tick(); clocks++;
        }
        uint64_t cm = (uint64_t)c->result[1] << 32 | c->result[0];
        int cse = c->result[2] & 0xFFFF, flags = c->raised & 0x3F, up = c->raised >> 6 & 1;
        tick();                                           // (the write: the unit free again)
        int expected = op == LOAD ? 9 : flags & 1 ? 7 : 33;
        static const char *names[2] = {"fbld", "fbstp"};
        if (cm != hr.m || cse != hr.se || flags != (sw & 0x3F) || up != (sw >> 9 & 1)) {
            if (bad++ < 12)
                printf("%s rc %d  %04X:%016llX  host %04X:%016llX %02X %d  core %04X:%016llX %02X %d\n",
                       names[op], rc, a.se, (unsigned long long)a.m, hr.se, (unsigned long long)hr.m, sw & 0x3F,
                       sw >> 9 & 1, cse, (unsigned long long)cm, flags, up);
        } else if (clocks != expected || claimed != clocks - 6 || woken != clocks - 2) {
            if (slow++ < 12)
                printf("%s %04X:%016llX: finishing after %d clocks (%d), claimed at %d, woken at %d\n", names[op],
                       a.se, (unsigned long long)a.m, clocks, expected, claimed, woken);
        }
    }
    printf("%ld of %ld differ, %ld at the wrong clocks\n", bad, n, slow);
    return bad != 0 || slow != 0;
}
