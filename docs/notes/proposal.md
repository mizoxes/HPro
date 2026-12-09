# The microarchitecture proposal (end of step 3, for the user's review)

The machine the performance model and the Quartus measurements point to. Once approved it goes into spec §4–5, and step 4 (RTL) starts.

## The figures behind it

**Clocks.** The model times Quake's trace, frames 5–80 (docs/notes/perf_model.md, `build/perf/sweep*.txt`).

**Frequency.** Quartus Prime Lite 25.1std builds each test block alone on the 5CSEBA6U23I7 (the DE10-Nano's FPGA, speed grade 7), and the slowest timing model is taken (`build/quartus/blocks*.txt`). For calibration, a registered 32-bit adder reaches 306 MHz.

| block | ALMs | MHz |
|---|---|---|
| scheduler, unified, 16 entries, 6 ports, one-clock wakeup/select | 2,436 | 77 |
| scheduler, unified, 8 / 32 entries | 1,173 / 8,101 | 97 / 62 |
| integer queue, 8 / 12 entries, 2 ports, 6 wakeups | 817 / 1,133 | **117** / 102 |
| memory queue, 8 / 12 entries, 3 ports, 6 wakeups | 835 / 1,333 | **110** / 89 |
| integer results, 32 × 32 bits, 9 reads, 4 writes | 3,526 | 174 |
| store-queue search, 8 / 16 entries | 231 / 467 | 114 / 84 |
| x87 adder, 80 bits, three clocks | 946 | 77 (needs four or five clocks) |

What these say:
- The scheduler's one-clock wakeup/select loop sets the clock.
- Splitting the scheduler by port class costs almost no clocks (+0.3 to +1.2%) and raises its Fmax by 40–50%.
- Giving up the one-clock loop costs +20% in clocks, too much to pay.

## The machine

| part | proposed | why |
|---|---|---|
| fetch | 16 bytes a clock, 8 KB code cache (HSoC's) | a bigger cache gains under 1% |
| decode | 2 decoders (one complex, up to 4 micro-ops), a microcode sequencer at 4 a clock, a 12-entry micro-op queue | 1 decoder: +29%; 3: −2.4% for one more decoder |
| prediction | 512-entry 4-way BTB, gshare with 14 bits of history (block RAM), an 8-entry return stack | −1.3% for block RAM only |
| rename / retire | 3 a clock; partial registers merge; the x87 stack renamed, FXCH free | 2 a clock: +6.5%; FXCH paid: +1.6% |
| ROB | 32 entries | 24: +4%; 48: −1.5% for 2,400 ALMs |
| schedulers | split: integer 8 entries (2 ALUs), memory 8 (load, store address, store data), x87 6 (1 port); one-clock wakeup/select | see above |
| integer units | 2 ALUs, the first with the shifter, LEA, the multiplier (DSP, 4 clocks) and the divider | a third ALU: −0.2% |
| x87 units | a pipelined adder (4 clocks), a pipelined multiplier (DSP blocks, 6 clocks), an iterative divider and square root; one issue port | a second port: −0.2% |
| loads and stores | load-to-use 3 clocks; 12-entry load queue; 8-entry store queue with forwarding; loads wait for older store addresses | 4 stores: +4%; disambiguation: −0.5%, not worth its risk |
| data cache | 32 KB, 4-way, 16-byte lines, write-through with HSoC's 8-entry write buffer | −2.0% for block RAM only; write-back gains nothing |
| L2 | none for now | −2.8% (256 KB of block RAM); reconsidered if the core outruns the SDRAM |
| bus and board | HSoC's i486 bus, chipset and MC (D5, D6) | |

**The result.**
- **3.71 M clocks a frame** on HSoC's C-only binary, 2.59 M on the assembly build (D12, D19; HSoC: 8.79 M on paged Quake), about **37,000 ALMs** estimated with board and framework (88% of the device).
- The blocks measured so far allow about 110 MHz. A whole design usually loses 10–20% to routing, so the realistic range is **90–110 MHz, about 24–30 fps** on this Quake binary.

## Open points

- **Frequency is still the larger lever.** The x86 length decoder and the bypass network are not measured yet. Step 4 measures each block as it is built, and the stage split is adjusted to the slowest.
- **The binary (D12).** HSoC's Quake build leaves id's hand-written x86 assembly out. A build with it would run fewer instructions a frame, but it would be a different binary, so the choice is the user's.
- **The ALM total is mostly guesses.** Only the scheduler, the result registers and the x87 adder are measured. The fit is confirmed only when the core is built.
