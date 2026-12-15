# HPro specification, draft 0.2

Status: draft (2026-12-09; the board D23, 2026-12-12). Decisions are in `decisions.md`; a **Proposed**
one changes only by a logged decision. Sections marked *(from the
performance model)* are filled in step 3 (D9).

HPro is an out-of-order CPU with exactly HSoC's ISA and behaviour (D1),
built to run Quake as fast as possible on the Kria KV260 (D2, D23).

## 1. Requirements

1. **The ISA and behaviour** (D1): HSoC's, restated in §2 so this document
   stands alone. HSoC's C model (`~/HSoC/model/`) is the reference.
2. **Performance** (D2): Quake 1 `timedemo demo1` as fast as possible on
   the Kria KV260 (D23): clocks per frame (frames 5–80) times the Fmax Vivado
   reaches, on Quake built with id's x86 assembly (D12); HSoC's C-only
   build is a second check. Baseline: HSoC in order, 8.79 M clocks a frame
   (frames 2–80), 11.4 fps at 100 MHz, on paged Quake with zero-wait memory
   (HSoC commit 1672635, D12).
3. **Latency floor** (D3): no instruction slower than on the Pentium Pro
   (Intel Architecture Optimization Manual, 242816).
4. **Area** (D2, D23): the CPU and the board fit the KV260's XCK26 (about
   117k LUTs; Vivado confirms the figures).
5. **Correctness:** every instruction and every fault as §2 says, in every
   sequence, interrupted or not, in lockstep with the model.
6. **Clean by construction:** one mechanism per problem; no patches; no
   rule that only works because of an incidental fact (RAM size, paging
   off, a particular test).

## 2. The ISA

HSoC's (`~/HSoC/docs/spec.md` §2, restated): the i486's programmer's model
and encoding, with these changes. Intel's i486 manuals define everything
else, as HSoC's decisions read them.

- **Modes.** Always protected mode: CR0.PE reads 1. No real mode, no V86.
  - Reset: flat, ring 0. The six segment registers hold selector 0 with
    flat descriptors (base 0, limit 4 GB; CS 32-bit execute/read, DPL 0).
  - GDTR and IDTR start with limit 0; TR is invalid; CR0.PG = 0, IF = 0.
  - EIP starts at the reset vector.
- **Segmentation.**
  - One descriptor table, the GDT: a selector with TI = 1 raises
    #GP(selector).
  - Code segments must be 32-bit, and SS must have B = 1.
  - The only system descriptor is the 32-bit TSS.
  - No call gates and no task gates; far JMP, CALL and RET name code
    segments directly.
  - The i486's checks on every access, and its rules for loading DS, ES,
    FS, GS and SS.
  - Setting the accessed bit is a locked read-modify-write.
- **Interrupts and exceptions** follow the i486: 32-bit interrupt and trap
  gates, its frame, its error codes, #DF, and shutdown.
  - A ring change takes SSn:ESPn from the TSS.
  - Nothing else in the TSS is used: no task switching, no I/O permission
    bitmap.
  - INTR is acknowledged with two INTA cycles; NMI is edge-triggered.
  - The STI and MOV SS shadows, and TF single-step, as on the i486.
- **EFLAGS:** NT, VM and AC read 0. RF, IOPL and ID as on the i486.
- **Debug registers** (HSoC D66): DR0–DR3, DR6, DR7 (DR4, DR5 their
  aliases), with the i486's instruction and data breakpoints, #DB, DR6's
  status, GD and RF. **Test registers:** TR3–TR7 hold what is written;
  their TLB and cache test functions do nothing.
- **CR0:** ET and NE read 1, AM is absent. No CR4: MOV to or from CR1 and
  CR4–CR7 raises #UD.
- **Paging:** two levels, 4 KB pages, with U/S, R/W, WP, A/D, PCD and PWT.
- **Removed, decoding as #UD:** LLDT, SLDT, LMSW, SMSW; the `67h`
  address-size prefix; DAA, DAS, AAA, AAS, AAM, AAD, BOUND. (The 16-bit x87
  images, 66h on FNSTENV, FLDENV, FNSAVE and FRSTOR, are the i486's.)
- **Added:** RDTSC (at any CPL), and CPUID: family 4, with the FPU and TSC
  features, detected by toggling EFLAGS.ID.
- **Ports:** IN, OUT, INS and OUTS, governed by IOPL alone.

HSoC decisions that fix behaviour the manuals leave open, kept as they
are: self-modifying code is guaranteed after a jump that follows the store
(D67); a fault in an instruction that stores several times keeps the stores
before it, registers restored (D84); the eight transcendentals are within
one ulp of the host's result, every other x87 result bit-exact (D78); the
undefined flags and results the model fixes (D21).

## 3. Design rules

From the brief and what HSoC, hcpu and h86 cost. For an out-of-order core:

1. **The whole CPU is the timing judge from the first module**, in FO4 on
   every change and in the FPGA tool (Vivado, D23) at milestones (D4). The loops to watch:
   wakeup/select, rename with its dependence checks, retirement, a load's
   speculative wakeup, the flush on a mispredict, and (D3) the dependent
   ALU operation back to back.
2. **Registered decisions.** A stage's hold or a structure's stall comes
   from flops; a miss, fault or mispredict is registered and acts in the
   next clock. No access is decided in its own clock.
3. **Ports:** one user per port per clock, decided a clock ahead. Where two
   users need an array, it gets a second port.
4. **Side effects only from retirement.** Nothing a held or squashed
   operation starts has a side effect. Stores leave for memory only after
   retirement; bus cycles to devices, uncached (KEN#-inactive) reads and
   I/O start only from the oldest instruction, at retirement.
5. **Precise state.** Every multi-access instruction (POPA, FLDENV,
   FRSTOR, FNSAVE, far transfers, event delivery) leaves registers intact if
   an access faults: the ROB restores them; stores before the fault stay
   (D84). Accessed and dirty bits go to memory at once, outside any
   rollback.
6. **TLB misses are a registered event** (a page-miss handler with
   replay), never handled inside an execute stage.
7. **Every shared port has an explicit owner**, set when a request is
   accepted and cleared when it completes or is abandoned. Every block is
   tested against a bus that accepts late, drops requests (BOFF#) and
   retries.
8. **No logic inside `ifndef SYNTHESIS`.** Zero undriven wires ("is used
   but has no driver").
9. **Measure before building:** every structure's size comes from a counter
   study on Quake's real instruction stream, weighed against its ALMs
   (step 3).
10. **Code is well designed, well named, minimal and easy to study** (D11):
    one small module per file with a single job, split when it passes a
    few hundred lines; shared types in packages; no copy-paste between
    blocks; descriptive names and a comment on every port, parameter and
    signal (no `a`, `b`, `s`, `ctl`); the least logic that does the job;
    a reader new to the design can follow a module from its header.
11. **FPGA-aware, not FPGA-specific:** structures map onto the FPGA's
    block RAMs, distributed RAMs and DSP blocks where that saves logic, behind small
    wrapper modules so the FO4 flow still synthesizes the same design.

## 4. The microarchitecture

From the step 3 studies (docs/notes/perf_model.md) and the Quartus
measurements (docs/notes/proposal.md); approved by the user, D16-D17.
The model times this machine at **2.59 M clocks a frame** on the assembly
build and 3.71 M on the C-only one (frames 5-80, paging off; HSoC: 8.79 M,
D12).

| part | the design |
|---|---|
| fetch | 16 bytes a clock from an 8 KB 4-way code cache (16-byte lines), into a ring of four blocks (M3d3: two let the decoders run dry on long instructions) |
| decode | 2 decoders a clock, one of them complex (up to 4 micro-ops); a microcode sequencer, 4 micro-ops a clock, for longer instructions and REP string elements (a string's last clock takes the next instruction of one micro-op; a REP's count read by a setup micro-op, or predicted and checked; MOVS and STOS eight bytes a pair of micro-ops when DF is clear and the pointers aligned by 8: M3d3); a 12-entry micro-op queue |
| prediction | a 512-entry 4-way BTB, gshare with 14 bits of history, an 8-entry return stack; a direct branch the BTB misses is redirected at decode |
| micro-ops | the P6's split: a load; the operation; a store address and store data |
| rename | 3 micro-ops a clock; one map entry for each GPR, the flags, the 8 x87 value names, and the x87 status and control words; a partial register write merges (reads the whole register); the x87 stack is renamed, FXCH costs no micro-op |
| ROB | 32 entries, retiring 3 a clock in order; events (faults, interrupts, #DB, page misses) act at retirement |
| schedulers | split by port class, each with a one-clock wakeup/select loop (dependent one-clock micro-ops back to back): integer, 12 entries (M3d3), port 0 its oldest ready, port 1 its youngest, an ALU micro-op going where it is picked; memory, 16 entries (M3d3: a load waits there for older stores' addresses); x87, 6 entries |
| ports | ALU 0 (with the shifter and LEA); ALU 1 (with the divider); each with branches and a multiplier (DSP, 4 clocks); load; store address; store data; x87 |
| x87 | a pipelined adder (3 clocks), a pipelined multiplier on DSP blocks (5 clocks), an iterative divider and square root; long operations in microcode (D21: no slower than the Pentium Pro) |
| loads and stores | load-to-use 3 clocks; a 16-entry load queue (M3d3); a 16-entry store queue (D22), a load taking the youngest older store that covers it; a load waits for every older store's address; stores are written after they retire |

## 5. Caches, memory, bus

HSoC's i486 bus and chipset (D6); memory is the KV260's DDR4 behind the
processing system's AXI ports (D23, over D5's MiSTer SDRAM board through
HSoC's MC). KEN# marks what may be cached; an uncached access or I/O goes out
only from the oldest instruction.

- **Data cache:** 16 KB, 4-way (a way a page), 16-byte lines, write-back with a dirty bit
  a dword, allocating on a store miss (the store waits for its line), one
  store a clock (D22, over D17's write-through). HSoC's 8-entry write
  buffer takes the dirty dwords of a line leaving, and the stores to the
  last four pages that gave a line KEN# didn't make cacheable.
- **No L2** for now: reconsidered with the KV260's memory, where a miss
  costs more than the model's (the model: an L2 of 256 KB gains 2.8 %; in
  UltraRAM, to be measured at M7).
- **TLBs:** HSoC's (a 32-entry 4-way TLB and a 4-entry code TLB, D13).

## 6. Verification

- **The model** (HSoC's, unchanged) runs one instruction at a time; the CPU
  is checked against it in lockstep at retirement.
- **Block testbenches** (Verilator), each against a small reference, on a
  bus with random delays, BOFF# and retries.
- **The whole CPU**: HSoC's directed tests, system programs, random
  programs (integer, x87, system stages A–E, self-modifying), random bus
  delays, BOFF# and interrupt injection; h86's programs (judged by Intel's
  documents); compiled C; Quake on the board.
- **Latencies** checked per instruction against 242816 (D3; Agner Fog's
  figures until it is found: `make core_latency`, tools/latency.py).
- **Green** means the full regression: lint, directed, random in several
  modes, random system, latency checks, assembler and programs, block
  testbenches and the board, whole-CPU timing with zero undriven wires.

## 7. Measurement

| | |
|---|---|
| timing | Yosys/ABC, osu035 cells, the whole CPU: `map -r` to compare changes, the average of several normal runs to report |
| FPGA | Vivado for the KV260's XCK26 (D23): Fmax, LUTs, block RAMs and DSP blocks, at milestones (Quartus for the Cyclone V parts until 2026-12-12) |
| area | transistors from the synthesized gates, beside the FPGA figures |
| Quake | clocks per frame over frames 5–80, and fps at the Vivado Fmax |
