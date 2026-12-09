# The performance model (step 3)

A trace-driven timing model in C (`perf/`) that answers the question D2 asks: how many clocks a frame Quake's `timedemo demo1` takes on a given out-of-order machine. It also estimates what that machine costs on the DE10-Nano. Every microarchitecture choice in spec §4–5 is to come from its studies (D9).

## What it reads

`build/quake/trace.bin` (`make quake_trace`, `tools/trace/trace.h`). It holds every instruction HSoC's model retired while Quake ran 80 frames: 350,737,891 steps, with each step's bytes and data accesses. The window is frames 5–80, as for D2.

## How it times

`core.c` takes the instructions one at a time in program order. Each micro-op gets the clocks of its life:

| stage | the micro-op waits for |
|---|---|
| fetch | its 16-byte block: one block a clock, a new one after a taken branch, the code cache (a miss is a line fill), a redirect, at most `PREFETCH_BLOCKS` (2) blocks ahead of decode |
| decode | `decode_width` instructions a clock, of which `complex_decoders` may have 2–4 micro-ops. Longer instructions, and a REP string's elements after the first, come from the microcode sequencer at `microcode_uops` a clock, with whole clocks to themselves. Room in the micro-op queue. |
| rename | decode + `front_end_depth`; `rename_width` a clock; a free ROB entry (freed at retirement), scheduler entry (freed at issue), load-queue entry (freed at retirement), store-queue entry (freed when the store is written) |
| issue | its sources' values, a free port in that clock (booked clock by clock, `calendar.c`). An unpipelined class also needs the shared divider for its whole latency. Without `memory_disambiguation`, a load also waits for every older store's address. A serial micro-op waits for everything older to retire. |
| done | issue + the class's latency. A load takes the newest older store that covers it (`forward_latency` after its data), waits for the store to be written if it covers the load only partly, or else goes to the data cache, then the L2 if there is one, then memory. |
| retire | done + 1, in order, `retire_width` a clock |
| written (stores) | retirement + 1, one a clock, in order. A write-through store goes through the write buffer to the bus; a write-back store allocates its line. |

A mispredicted branch holds the next fetch until it executes, plus `mispredict_penalty`. A decode redirect (a direct branch the BTB didn't know) holds it until the clock after decode.

The bus is one resource (`memory.c`). A line fill holds it for 8-1-1-1 clocks, or 6-1-1-1 on an open SDRAM row (HSoC's MC). A posted write holds it for `write_bus` clocks a dword, and an uncached access for `uncached_access`.

**What it doesn't model.**
- Wrong-path work: a mispredict only delays fetch; it doesn't pollute caches or take ports.
- Cache and predictor state is updated in program order, not in execution order.
- The x87's precision control (`FDIV` at extended precision throughout; the port's `Sys_LowFPPrecision` is empty).
- TLB misses (Quake runs with paging off).
- Self-modifying code.
- An instruction's micro-ops retiring apart.

## The decoder

`decode.c` (integer) and `decode_x87.c` turn an instruction's bytes into micro-ops in the P6's split: a load; the operation; a store address and store data.
- A partial register write merges, reading the whole register.
- The flags are one register.
- The x87 stack is renamed through eight value names. FXCH swaps two names, and costs no micro-op with `fxch_free`.
- System and rare instructions are left to microcode: one micro-op stands for them, and the decoders count their length.

`make perf_check` runs it over the whole trace against what HSoC's model did:
- every instruction with a load read memory, and every one with a store wrote it, and the other way round;
- every direct branch that was taken went to its decoded target;
- no opcode is unknown.

All 350,737,891 steps agree; 16,397 are microcoded. On average a step is 1.43 micro-ops (1.38 over the window).

## Validation of the timing

`make perf_test` (part of `make test`) runs small loops whose clocks can be worked out by hand:
- dependent ADD, IMUL, load and FMUL chains;
- independent ADDs limited by decode;
- FADD/FXCH chains with FXCH free and paid;
- two DIVs on the unpipelined divider;
- a read-modify-write chain through store forwarding.

Each must take exactly its expected clocks.

## Latencies

The P6's from Agner Fog's table (`~/hcore/docs/ref/p6-timings-agner.txt`), **to be checked against 242816** (D3):

| class | latency | notes |
|---|---|---|
| alu, shift, lea, branch, move | 1 | |
| imul | 4 | |
| div | 39 | unpipelined |
| load | 3 | data cache hit |
| fp_add | 3 | |
| fp_mul | 5 | Pipelined here; the P6 issues one every 2 clocks |
| fp_div | 38 | unpipelined, extended precision |
| fp_convert | 3 | after the load: FILD's 5 |
| fp_long | 60 | unpipelined, microcode loops |

## The cost estimate

`area.c` prints ALMs, M10K and DSP blocks structure by structure, with the board and MiSTer's framework included.
- Its constants are guesses, named in one table. Quartus replaces them block by block (D4).
- Until then it compares configurations; it does not promise a fit.
- `perf TRACE -area` prints it alone.

## Running studies

- `make perf PERF_ARGS="name=value ..."` times one machine.
- `tools/perf_sweep.py [--base "..."] name=v1,v2 ...` varies one setting at a time; settings joined with `:` step together. Each row prints clocks a frame, the change against the base, and estimated ALMs.
- A run takes about 30 s.

## First studies (2026-12-09)

One setting at a time from the starting machine (`build/perf/sweep1.txt`), then combinations (`sweep2.txt`). Clocks a frame over frames 5–80; ALMs are estimates (guesses until Quartus).

| machine | clocks a frame | change | est. ALMs |
|---|---|---|---|
| starting machine | 3,743,699 | | 37,010 |
| 1 decoder | 4,823,908 | +28.9% | 36,510 |
| 3 decoders | 3,653,756 | −2.4% | 37,510 |
| rename and retire 2 | 3,986,453 | +6.5% | 36,660 |
| ROB 16 / 24 / 48 / 64 | | +13.2 / +4.0 / −1.5 / −1.5% | ∓1,200 to 2,400 each |
| scheduler 8 / 12 / 24 | | +8.1 / +0.8 / −0.1% | |
| store queue 4 | | +4.0% | |
| load latency 2 / 4 | | −2.7 / +3.8% | |
| each front-end stage / mispredict clock | | about +1.3% / +0.8% | |
| data cache 32 KB / L2 256 KB | | −2.0 / −2.8% | M10K, not ALMs |
| memory 1.5×, 2×, 3× slower than the core | | +3.6 / +9.1 / +16.4% | |
| third ALU, second x87 port, perfect disambiguation, BTB size, write buffer, write-back | | within ±1% | |
| FXCH as a micro-op | | +1.6% | |
| P6-like: 3 decoders, ROB 40, scheduler 20, 256 KB L2, 32-byte lines, memory 3× slower, deeper front end | 3,868,513 | +3.3% | 40,390 |
| best near the budget: 3 decoders, ROB 48, scheduler 20, 32 KB data cache, 256 KB L2, 14-bit history | 3,356,803 | −10.3% | 41,264 |
| the same, deeper (front end 5, mispredict 6, load 4) | 3,788,930 | +1.2% | 41,264 |
| near-ideal (6 wide, ROB 256, perfect disambiguation, no front-end delay, 1 MB L2) | 2,181,064 | −41.7% | 120,842 |

What it says:
- The starting machine is near the knee: no single setting gains more than 3%.
- The structures that must not shrink are decode width, the ROB (24–32+), the scheduler (12+), rename width 3 and the store queue (8).
- Clocks grow slowly with pipeline depth, so Fmax is the larger lever; it needs Quartus.
- Even the near-ideal machine needs about 131 MHz for 60 fps on this binary.
