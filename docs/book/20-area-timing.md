# 20. Area and timing

An out-of-order x86 with the Pentium Pro's widths is large for an FPGA. This
chapter tells where the area went, what brought it down, and what sets the
clock.

## 20.1 The first core and its growth

Quartus figures for the core alone, at each milestone:

| milestone | ALMs | Fmax |
|---|---|---|
| M1, the skeleton | 15,724 | 92.7 MHz |
| M2a, memory micro-ops | 24,768 | 89.2 MHz |
| M2b, the data cache and bus | 26,536 | 88.9 MHz |
| M2b, load-to-use 3 | 27,376 | 84.5 MHz |
| M4c1, the whole integer set and prediction | 54,447 | (130% of the DE10-Nano) |

Each milestone had a timing pass. The ones worth knowing, because they
shaped the design:
- a write stage after execute, with a second bypass level at operand read;
- commit a clock after retirement;
- the decoders' outputs registered;
- the aligner's head on stored instruction ends;
- the store queue's ages compared ahead and the youngest picked one-hot;
- every "room" a flop chosen late by the grants;
- rename comparing each source's own tag with the grants.

## 20.2 The big arrays into block RAM

At M4c1, 29,600 of the core's 75,129 ALUTs were four arrays held in flops
and read through wide multiplexers: the ROB, the memory queue, the integer
queue, the micro-op queue. Block RAM was plentiful (about 60 of 553 M10Ks
used). Measured alone, a 32 × 38 file with 3 writes and 15 reads took 5,559
ALMs in flops. Built as a block RAM copy per port pair with a **live value
table** (which port wrote each word last: `multiport_ram.sv`), it took 1,816
ALMs at about the same speed.

So the ROB's results, fields and targets, the queues' micro-ops and the
micro-op queue's ring all moved to block RAM. Each is read a clock ahead,
and the word written at that edge is passed from the writes kept a clock
(chapters 8, 10). The core went from 54,447 ALMs to 43,762. Half of it is
now the front end.

On the XCK26 the measure is different: LUTs are scarce, flops are
plentiful (234K), and a 32-deep LUT RAM holds 14 bits of a word in 8 LUTs.
A copy per port pair still pays off where there are few ports. The
micro-op queue had 24 copies (4 writes, 6 reads), so it went back to flops,
banked so that each entry has one writer (chapter 8).

Units that never work in the same clock can share their logic. In the
transcendental unit (since replaced by the microcoded flows, M8d) only one
method ran at a time, but each had its own leading-zero counts and shifters;
two normalizers and one shifter in the frame came to serve all four methods.
The sine and cosine's widest step became two clocks in a row (the bank took
new factors every clock, so nothing waited), so the bank needed four
multipliers, not six. The divider and the transcendental unit, one micro-op
at a time in the iterative slot, shared the port's normalize. Together these
took the transcendental unit from 23.8K LUTs to 16.4K, with the results bit
for bit the same and no clock longer.

## 20.3 The board follows the design

The DE10-Nano (41,910 ALMs) could not hold the core with the Pentium Pro's
widths. The user's decisions:
- 2026-12-11: stay out of order and keep D21 whole (an in-order core would
  need 1.3 to 1.8 times the clocks a frame, chapter 1);
- 2026-12-12: move to a larger part, a Cyclone V A9 (113,560 ALMs), where
  the first fit took 44,497 ALMs (39%) at 34.9 MHz;
- 2026-12-12: the Kria KV260 (XCK26: about 117K LUTs, 144 BRAM36, 64
  UltraRAMs, 1,248 DSPs, four Cortex-A53s with 4 GB of DDR4), cheaper than
  any A9 board, and 16 nm;
- 2026-12-14: at 138.9K LUTs, with the cuts that cost no clocks done, the
  user first chose to cut IPC to fit the XCK26, then, before any cut was
  made, a larger part instead (the ZU7EV's class) and a clock of 200 MHz
  with the Pentium Pro's clocks per instruction or fewer. A sweep had
  priced two cuts: rename and retire two wide saved 9.6K LUTs for 5.1% more
  clocks a frame, and a store queue of 8 saved 2.7K for 0.5%. The board is
  the ZCU104 (XCZU7EV-2), bought the same day.

## 20.4 What sets the clock

On the A9 the slowest paths were found and taken apart one at a time:
- a string's elements a clock, computed with a divider and a multiplier:
  replaced by small tables, since the values are at most four;
- fetch's turn, found by a chain through the BTB's eight ways: replaced by
  comparing every way's place with every other's at once;
- the decoders' calls and returns moving the return stack through every
  micro-op slot: now once an instruction, by its branch kind, with a decoded
  push written a clock later.

The core reached 48.4 MHz on the Cyclone V, the slowest path still in decode.
The figures from here on are Vivado's. z86, an open out-of-order x86,
reaches 105 to 115 MHz worst case on UltraScale+, which shows what the
fabric allows.

On the ZU7EV (the XCK26's fabric, large enough for the whole core while it
is too big), Vivado lists the thousand worst endpoints after routing, and
they are grouped by the blocks they join. From 53.8 MHz (2026-12-13) the
core went to 120.5 MHz (2026-12-14) with the same clocks for every
instruction. The fixes share one pattern: steps that ran in a row are made
side by side, and one is chosen at the end. Examples are FST's rounding
(each way rounded, the increment made beside the round-up), FILD's leading
zeros (counted beside the negate), a REP batch (four candidates, chosen by
the rooms' compares) and the routine and x87 image's order tables. Each was
checked against the module it replaced, or against the host's x87, on
millions of values. The worst paths left are about 8.3 ns, spread over many
blocks.

## 20.5 The FO4 flow

Yosys reads the whole core again (since 2026-12-12), after `sv2v`. Its block RAMs
and DSP multipliers are black boxes timed as flops (`rtl/lib/fo4/`). Run on
the whole core with ABC's choices, it needed more than the machine's 15 GB,
so `tools/timing.sh` now caps its memory, and a run past the cap fails
instead of freezing the machine. The FO4 figures are taken per block where a
path asks for one; the device figures are Vivado's.

## 20.6 Fps

The perf model's studies gave 3.3 to 3.7 M clocks a frame on the C build
and about 2.6 M on the assembly build (id's x86 renderer). The core itself,
measured over demo1's frames 5 to 80 with a memory that answers at once
(tb/quake), every screen the model's:

| build | unpaged | paged | fps at 150 MHz | fps at 200 MHz |
|---|---|---|---|---|
| C | 4.14 M | (+3% on its first frames) | 36 | 48 |
| assembly | 3.15 M | 3.37 M | 47.6 (44.5 paged) | 63.5 (59.4 paged) |

On the ZCU104's DDR4 a frame took about a third more (tb/quake_board's
first frames); with the L2 (M7c) about 6.5% more. On the board itself, over
all of demo1 and timed by the HIT: 34.0 fps (C) and 45.4 fps (assembly) at
150 MHz (chapter 21.4). A Pentium Pro 200 gives
42 to 45 fps on demo1 with the assembly renderer, about 4.5 M clocks a
frame.
