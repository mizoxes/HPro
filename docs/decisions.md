# Decision log

Every architectural decision, with its reason and date. **Decided** entries were made or approved by the user. **Proposed** entries are working assumptions open to review; each says what would change it.

## Current

| # | Date | Status | Decision | Why |
|---|---|---|---|---|
| D1 | 2026-12-09 | Decided | **An out-of-order CPU with exactly HSoC's ISA and specified behaviour**: `~/HSoC/docs/spec.md` §2 and the HSoC decisions that define behaviour (among them D66 debug and test registers, D67 self-modifying code after a jump, D78 the transcendentals within an ulp, D84 stores before a fault stay). HSoC's C model is the reference; its tests, random generators, assembler and testbench come over as they are. The Pentium Pro plan of 2026-12-08 is superseded (below) | the user: "keep the exact ISA and spec of ~/HSoC but make it out of order ... I think this is more realistic" |
| D2 | 2026-12-09 | Decided | **Goal: Quake 1 `timedemo demo1` as fast as possible on the DE10-Nano.** The CPU and the board fit its Cyclone V (5CSEBA6, about 42k ALMs; figures to confirm in Quartus). Measured as clocks per frame (frames 5-80, HSoC's window) times the Fmax Quartus reaches | the user |
| D3 | 2026-12-09 | Decided | **No instruction slower than on the Pentium Pro**, from the Intel Architecture Optimization Manual (242816), which the user will provide; until then any figure used is flagged as from memory or Agner Fog. Quake fps is the main constraint | the user |
| D4 | 2026-12-09 | Decided | **The clock:** Quartus Prime Lite's Fmax and ALM count for the 5CSEBA6 at milestones (the user installs Quartus; Yosys here has no Cyclone V ALM mapping); the Yosys/ABC FO4 flow in osu035 on every change, judged with `map -r` and reported as the average of several normal runs | the user |
| D5 | 2026-12-09 | Decided | **Memory: the MiSTer SDRAM board** on the DE10-Nano's expansion header, through HSoC's SDRAM controller (MC) | the user |
| D6 | 2026-12-09 | Decided | **The bus and board are HSoC's** (the i486 bus with KEN#, the chipset of `~/HSoC/board/chipset.md`), as part of D1. KEN# marks the uncacheable ranges, so no MTRRs. Any change to the bus or the memory path is a fork for the user, brought with a measured gain | D1 |
| D7 | 2026-12-08 | Decided | **Lessons from the earlier out-of-order plan (hcore, dropped 2026-12-01):** its scope was too big, it was too complex to verify, and progress was too slow. This project stays one CPU, builds in small tested steps, gets Quake running on the C model early, and keeps the whole CPU synthesized and the regression green from the first module | the user |
| D8 | 2026-12-08 | Decided | **The repository is `~/HPro`, local only**, no remote. `~/HSoC` and `~/hcore` are read, never written | the user (kept on 2026-12-09) |
| D9 | 2026-12-09 | Decided | **Order of work:** (1) `docs/spec.md` for the new direction; (2) bring over the model, assembler, generators, testbench skeleton and timing flow, get Quake running on the model and capture its instruction and memory traces; (3) a trace-driven performance model, its studies sized within the DE10-Nano's ALMs, ending in a proposed microarchitecture with numbers, **brought to the user before any RTL**; (4) RTL in small tested steps, the whole CPU synthesized from the first module; (5) Quake on the board, then the timing and area push | the user (order confirmed 2026-12-09) |
| D10 | 2026-12-09 | Proposed | **No fixed FO4 budget per stage.** The FO4 flow is a relative check between Quartus runs; the stage depth is chosen in step 3 from fps (clocks per frame against Fmax), within D3's latency floor | D2, D4: the target is fps on the FPGA, not an ASIC clock; would change if the user sets a budget |
| D11 | 2026-12-09 | Decided | **All code is well designed, well named, minimal and easy to study** (RTL, model, tools, tests): `spec.md` §3 rule 10. Code brought over from HSoC is held to the same bar and cleaned where it falls short | the user: "all code should be well design well named and minimal and easy to study" |

| D12 | 2026-12-09 | Proposed | **Quake's binary is byte for byte the one HSoC measured** (MD5 `bfc89c2a...`), so HSoC's baseline (8.86 M clocks a frame, frames 5-80) compares directly: the same port (`tests/quake`, renamed files and comments only; its two console lines keep the word "hcpu", since changing them would move the data), the same compiler flags, the same id source commit, and `SOURCE_DATE_EPOCH` fixing the `__DATE__`/`__TIME__` Quake prints at the original build's. The Makefile checks the MD5 | the baseline must stay comparable; would change if the compiler or the port must change (then HSoC's baseline is re-measured) |
| D13 | 2026-12-09 | Proposed (for the user at step 3) | **The model's TLBs are HSoC's microarchitecture made visible**: a 32-entry 4-way main TLB with the i486's pseudo-LRU and a 4-entry code TLB, so that a page table changed without INVLPG reads the same in model and RTL. HPro's TLBs will be sized by step 3, so one of: (a) HPro reproduces exactly that visible behaviour, (b) the model's TLB is changed to HPro's (a change to the reference, the user's call), (c) tests never read a stale translation and the testbench compares no TLB state. Likewise the model's TSC counts instructions, not clocks | found porting the model (`model/model.h`, `model/mem.c`) |
| D14 | 2026-12-09 | Proposed | **Brought over in step 2 only what steps 2-3 use** (D11, minimal): the model, the host check, the test programs, the random generators, HASM and its check, the timing and area flow, the Quake port. HSoC's CPU testbench, microcode assembler, cone and clock tools, cache simulator and board come with the RTL (step 4), adapted then | D11 |

## Superseded: the Pentium Pro plan (2026-12-08 to 2026-12-09)

A Pentium Pro–class CPU written from Intel's Pentium Pro manuals, with the Pentium Pro's behaviour where it differs from the i486's. Dropped by the user on 2026-12-09 for D1-D6.

| # | Decision | Superseded by |
|---|---|---|
| D1 (P6) | P6-class CPU, Intel's Pentium Pro manuals the only authority | D1 |
| D2-D3 (P6) | HSoC's ISA plus CMOVcc, FCMOVcc, FCOMI family, UD2, RDPMC, RDMSR/WRMSR; CPUID family 6; no CR4; later answers added CMPXCHG8B, MTRRs and an own vendor string | D1 (HSoC's ISA exactly) |
| D4 (P6) | match or beat a real Pentium Pro per clock on Quake; 60 fps ideal | D2, D3 |
| D5 (P6) | about 20 FO4 of logic per stage on the whole CPU | D4, D10 |
| D6 (P6) | at most z86 FULL's LUTs, fewer transistors than the Pentium Pro, must fit the DE10-Nano | D2 (the DE10-Nano fit kept) |
| D7 (P6) | the P6 bus if faster | D6 |
| D13-D16 (P6) | the Pentium Pro's behaviour where it differs from the i486's; MOV TRn #UD; CPUID and MSR details | D1 |
