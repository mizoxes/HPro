# 2. Measuring

Every number that decides HPro's design comes from one of four instruments:
the performance model, the latency check, the FPGA tools and the FO4 flow.

## 2.1 Clocks a frame: the performance model

`perf/` is a trace-driven timing model in C (docs/notes/perf_model.md). Its
input is the trace of every instruction HSoC's model retired while Quake ran
80 frames: 350 million steps for the C build, 2.5 million instructions a frame
for the assembly build. It decodes each instruction into micro-ops as the
machine does. It then gives each micro-op the clocks of its life:
- fetch;
- decode, with the decoders' widths and the sequencer;
- rename, with the room in each queue;
- issue, with its operands and a free port;
- done, after the unit's latency, a cache miss or a store forward;
- retirement, in order.

Mispredicted branches, cache misses and the bus (an i486 line fill at the
SDRAM controller's timing) are modelled. Wrong-path work is not.

It is checked two ways:
- **The decoder against the trace:** every load reads and every store writes
  where HSoC's model did, and every direct branch goes to its decoded target,
  over all 350 million steps.
- **The timing against hand-worked loops:** dependent ADD, IMUL, load and FMUL
  chains, decode-bound ADDs, FADD and FXCH, the divider, and store forwarding
  each take exactly their expected clocks (`make perf_test`).

Every structure's size came from it, weighed against its area. A few of its
answers, on HPro's machine (3.67 M clocks a frame on the C build):
- one decoder costs 29%, two-wide rename 5%;
- a 24-entry ROB 4%, a 48-entry one gains 3%;
- every clock of mispredict penalty costs 0.8%;
- recovering a mispredict at retirement in place of at the branch costs 5%.

**HPro against the Pentium Pro, choice by choice** (build/perf/ablation; Quake's
frames 5-40 on the board's DDR4, the same pipeline depth in every row): the
Pentium Pro's structures take 3.96 M clocks a frame on the C build. Swapped in
one at a time, HPro's choices are worth: its predictor -5.1%, its 12-entry
micro-op queue -8.9%, its separate x87 port -0.2%; its split queues +0.9%, its
32-entry ROB +1.1%, two decoders +0.8%; 16-byte lines +6.3% (the data cache's,
nearly all of it), and no L2 +17.5%. HPro as built takes 4.36 M; with
32-byte data lines and a 1 MB L2 (M7c) 3.18 M.

## 2.2 The Pentium Pro's clocks: the latency check

`tools/latency.py` (`make core_latency`) runs each instruction on the RTL as
a chain of itself (each copy depends on the last), and as independent copies
for throughput. It compares the clocks a link with the Pentium Pro's. The
cases cover:
- every ALU form, the shifts and bit instructions, multiply and divide;
- loads, stores, PUSH and POP, PUSHAD and POPAD, ENTER and LEAVE;
- the string instructions with and without REP;
- every kind of branch, trained.

Clocks are taken as a difference of runs (2R iterations against R, 3K copies
against K), so start-up and training cancel. Each chain runs twice in a loop
and the first run is subtracted, so the code is in the code cache, as Agner's
figures assume. Trained branch runs are also checked for the flushes they may
cost. Any instruction slower than the P6 fails the run, and so fails `make test`.

## 2.3 The clock rate and the area

**FPGA tools at milestones.** Quartus (for the Cyclone V targets, until
2026-12-12) built each milestone's core alone and reported its ALMs, block
RAMs and Fmax. Vivado takes over for the Zynq UltraScale+ parts. Each block's cost was measured
before it was built (docs/notes/proposal.md): for example, a unified 16-entry
scheduler at 77 MHz against split 8-entry ones at 110 to 117. Those
measurements chose the split schedulers (D16).

**The FO4 flow on every change.** Yosys and ABC synthesize the whole core
into a standard-cell library (osu035), and the slowest path is reported in
FO4: the delay of an inverter driving four copies of itself
(`make core_fo4`, `tools/timing.sh`). That makes a design's speed comparable
whatever it is built in. The block RAMs and DSP multipliers are black boxes
timed as flops (`rtl/lib/fo4/`). The target is 20 to 25 FO4 a stage on the
whole core (D10). Whole-core synthesis is heavy, so the flow runs with a
memory cap.

## 2.4 Correctness is measured too

The lockstep testbench (chapter 19) runs:
- random programs in several modes, each on a bus whose waits, bursts and
  back-offs its seed chooses;
- HSoC's and h86's directed programs;
- HPro's own directed programs.

Each new mechanism is then checked by **mutants**: a copy of the RTL with that
mechanism removed or broken. A mechanism no test catches broken is a
mechanism no test checks, so a surviving mutant means a test is missing.
