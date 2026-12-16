# 1. The goal

HPro is an out-of-order x86 processor. It runs exactly the instruction set,
and behaves exactly as, HSoC: an i486DX4-class processor built before it in
`~/HSoC`. HPro does it at a Pentium Pro's speed per clock, and the measure of
the whole effort is Quake's `timedemo demo1` on a real FPGA board.

## 1.1 Three requirements

**The ISA and behaviour are HSoC's, exactly (D1).** That means the i486's
programmer's model and encoding, with HSoC's changes:
- always protected mode, flat at reset, with no real or V86 mode;
- one descriptor table, no call or task gates, no task switching;
- the BCD instructions, BOUND and the `67h` prefix removed (they decode as #UD);
- RDTSC and CPUID added.

HSoC's own decisions fix what Intel's manuals leave open, and HPro keeps them:
- self-modifying code runs the new bytes after a jump that follows the store (D67);
- a fault in an instruction that stores several times keeps the stores before it (D84);
- the undefined flags are as HSoC's model defines them.

HSoC's C model (`model/`) is the reference. HPro is checked against it after
every instruction it retires (chapter 19), and "the same as the model" is the
definition of correct.

**No instruction slower than on the Pentium Pro (D3, D21).** Every
instruction, in every sequence, takes at most the Pentium Pro's clocks. Agner
Fog's tables give the figures until Intel's Optimization Manual (242816) is
found. This is a floor under every design choice: a structure may not be made
cheaper by making an instruction slower than the P6. `make core_latency`
checks it on every change (chapter 2).

**Quake at high frame rates (D2, D24).** The measure is Quake 1's
`timedemo demo1`: clocks a frame (frames 5 to 80) times the clock rate the
FPGA reaches. It runs Quake built with id's x86 assembly (D12, D19), which runs
a third fewer instructions a frame than the C-only build. The C-only build is
a second check. HSoC, in order, takes 8.79 M clocks a frame (11.4 fps at
100 MHz). The performance model puts HPro's machine at about 2.6 M on the
assembly build. The core as built, measured on the C-only build with a
memory that answers at once, takes 4.14 M (36 fps at 150 MHz); on the
ZCU104's DDR4 about a third more, until the L2 (chapter 20.6).

## 1.2 The board

The target has moved as the design's size became known:
- **the DE10-Nano** (Cyclone V 5CSEBA6, 41,910 ALMs) at first;
- **a Cyclone V A9** (113,560 ALMs), once the core alone was found to need
  about 44,000 ALMs with the Pentium Pro's widths kept;
- **the Kria KV260** (Xilinx XCK26, a Zynq UltraScale+ MPSoC, built with
  Vivado), the user's decision on 2026-12-12;
- **a larger Zynq UltraScale+**, the ZU7EV's class (230K LUTs, as on the
  ZCU104 and ZCU106), the user's decision on 2026-12-14. The core came to
  138.9K LUTs once the cuts that cost no clocks were made, past the XCK26's
  117K. The user chose the larger part over making the core slower to fit,
  and on 2026-12-14 bought the board: AMD's **ZCU104** (XCZU7EV-2, 230K
  LUTs, 312 BRAM36, 96 UltraRAMs, 1,728 DSPs, with DDR4 and DisplayPort on
  its processing system).

With it the clock goal became explicit: **200 MHz, with clocks per
instruction the same as or fewer than the Pentium Pro's**, the paths
counted in FO4 block by block. The UltraScale+ parts also have an ARM
processing system that can serve the disk image and the keyboard. Chapter
20 follows the area and timing story.

## 1.3 Why out of order

An in-order core with the Pentium Pro's latencies would need about 1.8 times
as many clocks a frame on Quake (the performance model: 6.6 M against 3.6 M).
Even with the Pentium's short latencies it would need 1.3 times as many.
Beating that with clock rate alone would need a much faster FPGA clock than
the in-order design's. Out of order is the only way to keep both D21 and the
frame rate. The user chose it with these numbers (2026-12-11).

## 1.4 The lessons it starts from

Two earlier attempts at out-of-order x86 (hcore, and the Pentium Pro plan
before HPro) were dropped. Their scope was too big, they were too complex to
verify, and progress was too slow (D7). HPro answers each:
- it is one CPU with one fixed ISA (HSoC's, already verified);
- it is built in milestones, each green against the model before the next
  starts (chapter 19);
- the whole core is synthesized and timed from its first module (chapter 20).
