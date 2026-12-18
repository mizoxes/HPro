# The HPro book

How HPro works and why: the whole system, from the goal down to each block,
written for a reader who wants to study the design. The decisions are logged in
`docs/decisions.md` and the work, step by step, in `docs/notes/step4_plan.md`;
this book is their explanation, written as one story. A chapter is revised
whenever its part of the design changes (each milestone ends with its chapters
up to date), so the book always describes the machine as it is built. Where a
part is still to come, the chapter says so.

The names in `code` are the RTL's (`rtl/core/`), so each chapter can be read
beside its modules; every module's header comment says the same thing in
brief.

## Contents

**Part I: the goal and the method**
1. [The goal](01-the-goal.md): HSoC's ISA, the Pentium Pro's clocks, Quake
2. [Measuring](02-measuring.md): clocks a frame, the performance model, Fmax and area
3. [The design rules](03-design-rules.md)

**Part II: the machine**
4. [The machine at a glance](04-overview.md): the pipeline and a micro-op's life
5. [Micro-ops](05-micro-ops.md): the P6's split, forms and roles, the temporaries
6. [Fetch](06-fetch.md): the code cache, the fetch ring and predecode
7. [Branch prediction](07-prediction.md): the BTB, gshare, the return stack
8. [Align and decode](08-decode.md): two instructions a clock, the sequencer
9. [The string instructions](09-strings.md)
10. [Rename and the reorder buffer](10-rename-rob.md)
11. [Scheduling and the integer ports](11-integer.md)
12. [Loads and stores](12-loads-stores.md)
13. [The data side](13-data-side.md): the data cache, the fill buffer, the write buffer
14. [The bus](14-bus.md)
15. [Restarts](15-restarts.md): flushes, resteers, decode redirects, refetches
16. [Self-modifying code](16-self-modifying-code.md)
17. [Paging](17-paging.md): the TLBs, the walk, an instruction that faults midway
18. [The x87](18-x87.md): the stack at decode, the units, the transcendentals, the images

**Part III: proof and measure**
19. [Verification](19-verification.md)
20. [Area and timing](20-area-timing.md)

**Part IV: what comes next**
21. [Still to come](21-still-to-come.md): the system, recovery at the branch, Quake on the board

## Where the design stands

As of 2026-12-18: milestones M1 to M7 are built, and M8a (the x87's 108-bit
words). That covers the whole integer instruction set and the whole x87 out
of order, branch prediction with resteer at the branch, the write-back data
cache on the i486 bus, the code cache and self-modifying code, paging with
its faults exact, the system's events, debug, and every instruction at or
under the Pentium Pro's clocks. On the ZCU104 at 150 MHz the core runs Quake
at 45.4 fps (id's assembly renderer), with a network card, a keyboard and a
mouse of its own and its display streamed to a laptop (21.4). Next: the
microcoded x87's flows (M8b to M8d, 21.5), DMA beside the core (M6g's
remaining item), the generic chip (M7d) and 200 MHz.
