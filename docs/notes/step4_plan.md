# Step 4: the RTL, milestone by milestone

The machine of spec §4–5 (D17), built in small steps (D7: hcore's lessons on scope, verification and progress). Each milestone ends green before the next one starts:
- the CPU matches HSoC's model at every retirement (`tb/cpu`, HSoC's lockstep testbench brought over);
- its new blocks pass their own testbenches;
- Verilator, Yosys and Quartus Lite all accept them (D18);
- each new block's ALMs and Fmax are measured (`tools/quartus.sh`) and compared with the performance model's assumptions.

**Brought over from HSoC as they are** (proposed D20; verified there against the model): the ALU, the shifter, the multiplier/divider, the instruction length logic and predecode, the bus interface and write buffer, the TLB, walker and protection checks, the segment registers, the board, and the microcode tools. They are adapted only where the out-of-order core needs a different interface, each change noted in the file.

| milestone | what it adds | checked by |
|---|---|---|
| **M1: the out-of-order skeleton** | fetch from a preloaded code cache; a decoder for register and immediate integer instructions (MOV, the ALU group, INC/DEC, shifts, LEA without memory, Jcc/JMP); rename with the map table; ROB 32; the integer queue (8, one-clock wakeup/select); 2 ALUs and the branch unit; retirement to the architectural registers. A mispredict flushes at retirement (no predictor yet). | random register-only programs against the model. **Status (2026-12-10):** rtl/core, two instructions a clock through align and decode, three micro-ops renamed, allocated and retired a clock; `make core_random` passes 1,000 programs. Quartus, the core alone: 15,724 ALMs, 92.7 MHz, after a pipelining pass (64.5 MHz before it): a write stage after execute with a second bypass level at operand read; commit a clock after retirement (the architectural file, the map's clearing and the flush from registers); the decoders' output registered; the aligner's head loop on stored instruction ends; the decoder taking the aligner's length; issued bits in the rename map in place of a ROB lookup; operand read choosing the high byte, the immediate and the shift count, execute only the bypass (a shift's count register wakes a clock late, so it is never bypassed into execute). The worst paths, about 10.5 ns each: execute (a bypassed operand through the ALU's flags), the integer queue's select and wakeup loop, and rename into the queue's ready bits. Quartus Standard needs `genvar` declared apart and explicit `generate`/`endgenerate`; the fetch queue and the micro-op queue are rings (a shifting queue of bytes and predecode bits was 5,900 ALMs and the slowest loop) |
| **M2: memory** | the address units with segments; the load queue (12) and store queue (8) with forwarding; the memory queue (8); the 32 KB data cache; HSoC's bus interface and write buffer behind it; uncached accesses and I/O from the oldest instruction | random memory programs (HSoC's `mem` mode), random buses with BOFF# |
| **M3: the whole integer set** | the complex decoder and the microcode sequencer (HSoC's integer routines where they fit): strings, multiply/divide, BT*, SHLD/SHRD, CMPXCHG/XADD, PUSHA/POPA, ENTER/LEAVE, partial registers, flags | HSoC's directed programs, random programs in every integer mode |
| **M4: prediction** | the BTB, gshare and return stack; decode redirects; recovery at the mispredicted branch (not at retirement); code fetch seeing the write-back data cache's dirty lines (self-modifying code, D22) | the same programs; branch-heavy random programs; clocks against the model |
| **M5: the x87** | the renamed stack (FXCH free), the x87 queue (6), the adder, multiplier and divider, microcode for the long operations, the status and control words | the x87 random programs, HSoC's x87 directed tests |
| **M6: the system** | events at retirement (faults, interrupts, #DB, page misses), protection, paging with HSoC's TLB and walker, CR/DR registers, far transfers; the write-back cache's system side (D22): a snoop of a dirty line (HITM#), WBINVD, PWT and PCD pages | random system programs (stages A–E), interrupt injection, h86's programs |
| **M7: Quake** | the board; Quake in simulation against the trace; the whole design in Vivado (fit, Fmax); then the board (the Kria KV260: below, 2026-12-12) | Quake's frames and checksums; clocks a frame against the model |

## M2 in steps

M2 is the largest milestone, so it goes in three steps, each green before the next:

1. **M2a: memory micro-ops against an ideal memory.** The decoders take memory operands (ModRM, SIB, displacement, 66h) and split an instruction the P6's way into up to four micro-ops: a load, the operation, a store address, store data. A value passing between them goes through a temporary register (a ninth map entry, never architectural to software). PUSH and POP of 32-bit registers and immediates. Each byte of the fetch ring keeps the micro-op count of an instruction starting there, with its length, so the aligner takes the second instruction only when the two have at most four micro-ops between them; the micro-op queue takes four a clock.
   - The memory queue (8 entries): load, store-address and store-data ports, each granting its oldest ready micro-op.
   - The address unit: base + index × scale + displacement + the segment's base (the segment registers come with M6; until then every base is 0).
   - The store queue (8): allocated at rename, written by the store-address and store-data micro-ops, committed when the store data retires, written to memory in order, one a clock. A load waits in the memory queue until every older store's address is known, then takes the youngest older store that overlaps it: that store's bytes when it covers the load and has its data, else the load is blocked.
   - The load queue (12): allocated at rename and freed at retirement. A blocked load waits there for its store's data or its write, then retries through the load port.
   - A load wakes its consumers from its write stage, a clock after the store queue's search (load-to-use 5 clocks, for timing; the speculative wakeup after M2b brings it to 3).
   - The bench: data memory one clock away (the cache's timing), the model with its own copy, memory compared at the end; `make core_random` adds the `memory` mode.
   - **Status (2026-12-10):** done; `make core_random` passes 1,000 programs in each mode (reg, memory). The memory mode's mutants (forwarding without data, no store search, younger stores forwarding, loads passing unknown store addresses) each fail most of 40 programs. Quartus, the core alone: 24,768 ALMs, 89.2 MHz (62.1 MHz first). The timing work:
     - the load's outcome registered, with its wakeup and its block from the write stage, and its bytes chosen there from the store the search picked;
     - the store queue's search on ages compared ahead, the youngest picked one-hot, the load's neighbouring dwords from adders of their own;
     - rename's woken-now from the map's own tags, and a wakeup choosing among compares of the integer queue's entry tags made before the grant;
     - every room a flop, from compares of the free count made ahead and chosen late by the clock's grants, writes and retirements;
     - the flush a flop set at retirement;
     - the micro-op queue's head in flops, and the decoders' micro-ops placed after their register;
     - the memory queue checking a load's older stores in one lookup of a vector by store position.

     The worst paths, about 11.2 ns: the decoder (immediate), integer execute through the shifter, the integer queue's select into issue. Largest blocks: front end 8,800 (micro-op queue 3,400, fetch queue 2,570), ROB 5,360, integer queue 1,680, memory queue 1,520, store queue 1,190.
2. **M2b: the data cache and the bus.** The 32 KB data cache in M10K blocks, misses waiting in the load queue for the line, line-crossing accesses in two parts, HSoC's write buffer and bus interface behind it; the bench on HSoC's bus slave with random delays and BOFF#. As built (rtl/core/data_memory.sv and the blocks under it):
   - The cache (data_cache.sv) in two banks, the even and the odd lines, so a load or a store across a line's end reads both lines in one access (in place of two parts). Per bank, each way's 256 lines and tags are block RAMs (rtl/lib/block_ram.sv); the tags have a second copy for the write pipeline.
   - The load's lookup takes the address and memory stages: load-to-use stays 5 (3 from the speculative wakeup, below).
   - The write pipeline takes one operation a clock: S0 reads the tags, S1 writes a store's bytes into each way that holds one of its lines and pushes it into the write buffer, or installs a line. S2 releases the store: the store queue keeps it in the search until then, because a load that read the arrays at the store's write edge got the old bytes. A filled line's install goes before stores, and nothing enters S0 in the clock after an install's.
   - The fill buffer (fill_buffer.sv) holds one line at a time. A load that misses waits in the load queue until a fill ends; it asks for its line from the write stage, which is taken only when the buffer is idle. A store to the line that goes by during the fill cancels the install, because the bus may bring the line without the store's bytes.
   - The write buffer is HSoC's, with a store entering as a dword and the next. The bus interface is HSoC's, unchanged, with its other requesters idle.
   - The bench: tb/core/bus_slave.h, cut from HSoC's to memory cycles, with waits, RDY# or BRDY#, KEN# and BOFF# chosen by each program's seed. The `cache` mode of tools/random_program.py keeps the data among 8 regions 8 KB apart, so lines are evicted, a store meets its line's fill, and accesses cross lines.
   - Mutants each caught in 40 programs: no install cancel (15), a store released at S1 (21), S0 open after an install (3), a crossing load's second line taken as a hit (14), a store's second dword left out of the cache (17).
   - **Status (2026-12-10):** done; `make core_random` passes 1,000 programs in each mode (reg, memory, cache), each on its seed's bus. Quartus, the core alone: 26,536 ALMs (the data side 1,770: the cache's logic 1,136, the write buffer 337, the bus interface 201, the fill buffer 93), 50 M10K blocks, 88.9 MHz; the data side has none of the worst paths (still the decoder and integer execute). Quartus Standard infers no RAM from a loop over byte enables: block_ram.sv is a dword RAM in Intel's template, a line four of them.
   - Owed: the cache's tags rely on the FPGA's configuration clearing them; a walk that clears the valid bits at reset (needed by INVD in M6, by a reset without reconfiguration, and by any SRAM) comes with M6 or sooner.
   - **Load-to-use 3 (D21): the speculative wakeup.** A load wakes its consumers from its address stage, two clocks before its outcome, assuming it will have its value; a consumer granted then reads the value from the load's write stage (every port's read stage bypasses it). A ready bit set by a load, or by a micro-op granted on such a bit, carries its age, 1 or 2 clocks (one load wakes a clock, so the bits of age 2 are all that load's). When the load is blocked (a miss, or a store), its write stage clears the bits of age 2 in rename's map and in both queues, cancels in its read stage a micro-op granted on a bit of age 1, and the queues grant nothing on a bit it clears. A micro-op granted on a bit of age 1 stays in its slot one clock (held): freed when the load has its value, waiting again when it fails. A bit takes a wakeup only while clear: ROB tags are reused, so a stale tag's wakeup followed by a failure must not clear a confirmed bit.
   - The latency check (tools/latency.py, `make core_latency`): each instruction as a chain of itself, clocks a link against the Pentium Pro's (Agner Fog's figures until 242816 is found); each milestone adds its instructions. Today every ALU form, LEA, MOV and a load: all at the Pentium Pro's.
   - The `cache` mode adds a pointer loaded from a table (or through a second, of handles) whose slots share one set, so it misses, used at once as a load's or store's address or as store data. Mutants each caught in 40 programs: no cancel at an integer port's read (40), at the load port's (40), the store-data port's (14), the store-address port's (1: a wrong address matters only if a load passes in the clock before the replay); no hold, integer or memory queue (40, 40); a grant on a bit being cleared (40, 40); rename's map ignoring the failure (40); a shift count's late wakeup ignoring it (7). The stale-tag rule is not caught (too rare for random programs).
   - **Status (2026-12-11):** done; `make core_latency` passes (every case at the Pentium Pro's clocks), `make core_random` passes 1,000 programs in each mode. Quartus, the core alone (4 threads, which places differently from 1: compare on the same count): 27,376 ALMs, 50 M10K, 84.5 MHz (M2b 88.9 on 1 thread; this design 82.6 on 4 before the last round). The first build gave 76.2; the timing work:
     - rename compares each renamed source's own tag with the grants (the grant last, after an AND-OR), in place of choosing among each register's wakeup;
     - a ready bit's age updated by an OR (a clear bit has none), not a choice;
     - a held micro-op no longer valid (its slot kept apart), and a flop per entry for a source of age 2: the select's request back to one LUT of six inputs;
     - each room chosen last by the count of grants among compares made from the writes and the held slots (no adder after the grant);
     - the failure a flop of its own beside w_blocked (copies by each block, tried, gained nothing: the search into them lengthened).

     The worst paths now, within half a nanosecond of each other (about 11.8 ns): the failure into the queues' select, the data cache's hit into the failure, rename into the queues, the integer queue's select. Further gains belong to the timing push after Quake runs (step 5, D9).
   - **The whole core in FO4** (`make core_fo4`, spec §3 rule 1; the first run in step 4: until now only Quartus judged the whole core): 32.9 FO4 by ABC, in 3.5 minutes. sv2v converts the core first (Yosys's reader takes too little SystemVerilog); the block RAMs are black boxes (rtl/lib/fo4/block_ram.sv), whose outputs a probe showed are timed as a flop's. The slowest, without wires: the decoder's window into its micro-ops, the load's address into the cache's tag compare and the store queue's search, the queues' slot choice (from held). Quartus's order differs (the failure's fanout first): its wires count, FO4 has none. tools/paths.py puts the slowest at 37.4 FO4, beyond its usual few percent of ABC's: to look into.
3. **M2c: uncached accesses and I/O** from the oldest instruction (KEN#, PCD, IN/OUT). The design (2026-12-11):
   - **One engine at the head.** An uncached read and an I/O cycle go through the load port and the load queue: the load waits in its entry until its micro-op is the oldest (the ROB's head), then its retry misses and asks the fill buffer for the access instead of a line: an uncached read of the dwords it needs (the bus interface's dread_uncached: KEN# fills nothing), or an I/O cycle (io_req). The buffer holds what the bus brought until that load takes it, and the retry after the access's end finds its bytes there as a hit. So the early wakeup, the bypass, the value's forming and the ROB's write stay the load port's. (Nothing can squash the oldest: a flush comes only from a retiring branch, older than every micro-op left, so a held access always meets its load.)
   - **Learning a line is uncached:** only the bus says so (KEN#). When a fill ends with KEN# inactive, every load waiting on a miss waits for the head in place of retrying: conservative, but the board's only uncached memory is VRAM, which Quake writes and hardly reads, and nothing joins the memory stage's slow path.
   - **IN and OUT:** loads of function 1 (IN) and 2 (OUT), the port as the address (DX, or the immediate, segment base 0), the size AL/AX/EAX's. They never take the cache's bytes or a store's: blocked at once, they wait for the head and for every older store to be written (the store queue's head at the load's first younger store, and the write buffer empty: an I/O cycle starts after every older store reaches the bus, and OUT is not posted). An uncached read waits the same way, so at the head no store forwards to it, and its retry hits only on the held access. OUT's data is the architectural EAX: the oldest micro-op's every older writer has retired. No operand port, no store queue entry, so port addresses never meet memory addresses.
   - **The bench:** the bus slave makes reads in a window uncached (KEN# inactive: the top 8 KB of the bench's 64 KB, for some bus seeds), and answers I/O cycles from ports the model's `in`/`out` share. The `cache` mode's highest region and pointer slot fall in the window; an `io` mode adds IN and OUT.
   - Steps: uncached reads first, then IN/OUT.
   - **Status (2026-12-11):** done. `make core_random` passes 1,000 programs in each mode (reg, memory, cache, and the new `io`), each on its seed's bus; `make core_latency` passes. As built:
     - the oldest load's retry (at_head) hits only on its held access, never on the cache or a store; a load waiting for the head is ready once it is the oldest and every older store is written (the store queue's head at its first younger store, the write buffer empty);
     - the fill buffer's head access: a memory read (PCD, no line) of the first dword and, when the bytes cross, the next; or IN's I/O reads, OUT's I/O writes (EAX from the architectural file: every older writer of the oldest has committed), each dword's lanes enabled; held until taken, its end announced when held and again when taken (a miss refused meanwhile retries);
     - a port's address takes no segment base (registered at the load port's read stage) and is cut to 16 bits in its write stage.
     - The bench: an I/O read adds one to each port byte it reads (the model's IN too), and the two port spaces are compared at the end; no I/O cycle above port FFFF; at every head access's ADS# the bus's memory must equal the model's (every older store in, no younger). The `io` mode loads a port's address as data now and then, so its line is in the cache.
     - Mutants, 30 programs each: no second `ended` (6), the held bytes to any load (15), no wait for the head (15), no second dword (10), a head miss at the first missing dword (6); ports not blocked (30), the port not cut to 16 bits (30), every lane enabled (30), no second port cycle (30), OUT's data from ECX (30). Not caught: the wait for older stores (and for the write buffer): the bus interface starts no read or I/O cycle before the write buffer empties, and a committed store reaches it about 3 clocks before the head's retry can ask; the wait stays, so the order doesn't rest on pipeline depths.
     - Quartus (4 threads): uncached reads 27,422 ALMs, 83.6 MHz; with IN/OUT 27,470 ALMs, 13,239 registers, 83.0 MHz (M2b with the speculative wakeup 84.5): the same worst paths (the failure into the queues, the cache's hit into the failure, the integer bypass), within the fitter's spread; the head's held flag adds one select before the failure.
     - FO4: ABC's mapper crashes on this core with structural choices (`dch`), so the flow maps without them (tools/timing.sh): the M2b commit 58.9 FO4, M2c 58.4 (with choices M2b was 32.9: the two methods differ by far more than HSoC suggested).
4. **Next: the timing budget (D10, 2026-12-11).** 20-25 FO4 on the whole core with the Pentium Pro's clock counts (D21); if the DE10-Nano can't reach it within them, the Fmax goal (90-110 MHz) in step 5. First the FO4 flow must judge it: choices back (an ABC without the crash, or the netlist change that avoids it), since the 20-25 was set against the figure with choices. Then the known slow paths, none of which needs a clock more: the decoder's window into its micro-ops, the load's address into the tag compare and the store queue's search, the queues' slot choice, the failure's fanout.
   - **Decided (2026-12-11), the FO4 method:** the flow maps without choices for comparisons between builds (the user's choice when ABC crashed). With choices the crash isn't one output cone's (a bisection over the outputs found two halves that map alone), so at each milestone the flow with choices is tried again (a changed netlist may map); its figure judges the 20-25 budget when it runs, and meanwhile the budget is judged path by path. (ABC's other mapper with choices, `&dch -f; &nf`, maps this core: 48.3 FO4, a third method.)
   - **Done (2026-12-11): the queues' slot choice.** Each free slot counts the free ones below it (at most WIDTH), which names the write that lands there, in place of WIDTH priority encoders in a chain and the decode of their slot numbers; and the held access is found without comparing its address (only the oldest load retries at the head, and it stays the oldest until it takes it). FO4 without choices: the integer queue's slowest from held 8.2 to 7.0 ns, registers over 4.5 ns 90 to 56; the whole core unchanged at 58.8 (the decoder). Quartus: 27,458 ALMs, 82.9 MHz (its worst paths are the failure's fanout and the cache's hit, not the choice). 1,000 programs in each mode.
   - **Decided (2026-12-11): M3's decoders are built to the budget.** The decoder's window into its micro-ops is the slowest path by far (63 FO4 without choices, the rest at 40-44), and M3 replaces that decoder: its decoders take two stages if one can't fit, a clock more only on a mispredict (the front end's depth), never in an instruction's clocks (D21).
   - **Done (2026-12-11): the decoder's placement.** Each micro-op is built whole and a position takes the one the shape puts there (an AND-OR), in place of writes into the array at computed positions, in turn, that made a chain of selects at every position (ABC's slowest path: 44 gates, its last nine a ripple). The decoder alone (between registers, `build/fo4_decoder`): 58.8 to 39.6 FO4; of the rest, the branch target's add (EIP + length + displacement) is 12.7 FO4 (26.9 without it). The whole core: 58.8 to 46.7 FO4 (without choices), its slowest now the integer queue's wakeup/select loop (from valid: the request, the age matrix's grant, the wakeup, the next ready bits, with rename's wakeup of the micro-ops being written). Quartus: 27,392 ALMs, 86.7 MHz (from 82.9). 1,000 programs in each mode.
     For M3's decoders: no array writes at computed positions; the branch target's add on a path of its own, beside the micro-ops' assembly (M4's decode redirect needs it in decode).

## M3 in steps (planned 2026-12-11)

M3 brings the whole integer set. The model's decoder (perf/decode.c) gives each instruction's micro-ops, and its list of what compiled C uses; HSoC's model is the reference at every retirement. Four steps, each green before the next, each a random mode of its own (`full` grows step by step: `cache` plus the step's instructions):

1. **M3a: the decoder's remaining direct instructions** on the units already built: XCHG (registers; memory forms are locked: M3d), MOVZX/MOVSX, SETcc, BSWAP, LAHF/SAHF, TEST AL/EAX, imm, MOV with moffs (A0-A3), XLAT, PUSH r/m, POP m, LEAVE, CALL rel32, RET (and RET imm16), CALL and JMP r/m, JECXZ, LOOP/LOOPE/LOOPNE, NOP, WAIT, CLD/STD (DF), PUSHF and POPF of the arithmetic flags and DF (the system flags: M6), the 66h forms, and the prefixes (segment overrides, decoded and carried: their bases are 0 until M6; LOCK; REP and REPNE for M3d). An indirect branch's target is a source (a register, or the load's temporary), redirected at retirement as every branch until M4.
2. **M3b: the multi-clock units.** A pipelined multiplier on DSP blocks (IMUL and MUL, every form: 4 clocks, D21: the Pentium Pro's IMUL r32 is 4), and the divider (DIV, IDIV: iterative, no slower than the Pentium Pro's figures). The integer queue learns each micro-op's latency: a 4-clock result wakes its consumers 3 clocks after its grant, and no one-clock micro-op writes in its write-back clock; the divider holds the divides back while busy. (As built: a multiplier on each port, the divider on port 1: M3b's design below.)
3. **M3c: the bit and double-shift instructions:** BT, BTS, BTR, BTC (register and memory forms, the memory forms' bit offset into the address), BSF, BSR, SHLD, SHRD, CMPXCHG, XADD; HSoC's bit unit and shifter window where their latencies meet D21.
   - **Design (2026-12-11):** the forms of four micro-ops or fewer, decoded directly; the rest are M3d's (below).
     - **The bit unit:** HSoC's `bit_unit.sv` (and its `prefix_add.sv`), in both integer ports: KIND_BIT on a at bit b, modulo the size (BT r, r; BT* r/m, imm8: the immediate masked, so the memory forms touch only their operand: BT m, imm is a load and the test, BTS/BTR/BTC m, imm a read-modify-write); BSF and BSR of b at the size, a the destination's old value, kept for a source of 0 (the result is always written: a ROB entry has a value). The Pentium Pro: BT r 1 micro-op, BSF 2, BT m, imm 2, BTS m, imm 4 (Intel's Optimization Manual 242816-003, Appendix C).
     - **SHLD, SHRD:** the shifter's double shifts (ops 8, 9; HSoC's window). The operand shifted is the destination's old value, the third source (hpro_pkg's reads_destination: rename's third slot, the flags' otherwise), a the register the bits come from, b the count. By an immediate: one micro-op (a count of 0 decodes as a NOP: nothing changes, flags included; a nonzero count writes every flag and reads none). By CL: two, as the Pentium Pro: first FLAGS_WITH_COUNT puts the flags above CL into the temporary, then the shift takes its count from b's low bits (the bypassed count, as any shift's) and, for a count of 0, its flags from b's bits 13:8. SHLD m, r, imm is a read-modify-write (4).
     - **CMPXCHG r, r** (the Pentium Pro microcodes it): three micro-ops: CMP eAX, r/m; eAX takes r/m if not equal; r/m takes r if equal: KIND_SELECT (operand b if a Jcc's condition holds, else a), in order, so each merges into the register as the one before left it. 2 clocks a chain.
     - **XADD r, r** (the Pentium Pro: 4 micro-ops): r takes r/m, then r/m takes r/m + r, paired as MUL's halves (`paired` now names XADD's move too, MOVE_PAIRED): renamed in one clock, the add reads r as it was. 1 clock. A pair's second merges a narrow result into the register as it was before the first, so XADD r8, r8 on the two bytes of one register (AL and AH, ...) goes through the temporary (the sum first, then r, then r/m: three, 2 clocks; `byte_halves`).
     - **Decoding:** FORM_EXCHANGE becomes FORM_PRE_OPERATION_POST (XCHG, CMPXCHG, XADD's halves) beside FORM_PRE_OPERATION (SHLD by CL, XADD). The two-byte map's memory forms take the full operand size (bit 0 of 0F BA, BC, A4, AC is no byte flag).
     - **Deferred to M3d (past four micro-ops; the Pentium Pro microcodes them too):** BT, BTS, BTR, BTC m, r (the offset's upper bits move the address: a shift and an add before the load); SHLD, SHRD m, r, CL (5); CMPXCHG m and XADD m (the locked forms' kin).
     - **Targets (latency.py):** where Agner's P6 row is blank or missing, the chain of the micro-ops by Intel's counts: BSF, BSR, SHLD, SHRD 2; XADD 2 (4 micro-ops); CMPXCHG 2 (microcoded).
   - **Status (2026-12-11):** done. Latencies: BT, BTS, BTC 1; BSF, BSR 1 (2); SHLD r, r, imm 1 (2); SHRD r, r, CL 2 a chain through the destination (the count's micro-op reads the flags the shift before wrote: the Pentium Pro's 2), CL to the result 1.5 a link with a MOV (1.5); XADD 1, XADD r8 on one register's bytes 2 (2); CMPXCHG 2 (2). No instruction slower. 1,000 programs of `full` (now with every M3c form, BSF of 0, counts of 0), 300 of each other mode. Mutants (build/m3c: 60 programs dense with M3c each): 15 of 15 fail. Found by the random programs: SHLD by an immediate 0 decoded as an all-zero micro-op, which is KIND_ALU (an ADD writing the flags), and the two-byte memory forms loading a byte (opcode bit 0). FO4 (choices): 30.1. Quartus: 33,698 ALMs (+1,032), 6 DSP blocks, 81.2 MHz with seed 1 (M3b's 83.1). The worst paths: the load's write stage into the integer ports' read (the known one, -7.31 ns), and beside it (-7.28) the shift count bypassed from the other port's write stage through the shifter (this morning's D21 fix): step 5's. Quartus Lite takes no genvar declared in a loop: HSoC's bit_unit.sv and prefix_add.sv are brought over with their loops rewritten.
4. **M3d, split in three (decided 2026-12-11).** What is left of the integer set: prefixes beyond one and LOCK; the 66h forms still outside the set; the forms past four micro-ops (the sequencer); the string instructions. HSoC's other routines (segment loads, far transfers, interrupts) are M6's, and DAA, DAS, AAA, AAS, AAM, AAD, BOUND decode as #UD (spec).
   - **M3d1: prefixes and the 66h forms.** Any number of prefixes, at the Pentium Pro's cost (Agner: "There is always a penalty if an instruction has more than one prefix. This penalty is usually one clock per extra prefix"): a prefix directly before the opcode is counted with its instruction, as now; each prefix before that is an instruction of its own, length 1 and no micro-op, whose prefix the decoders pass on to the next (as DF), with the first prefix's address, the instruction's. LOCK (F0) joins the set; a locked instruction stays outside it until M3d2. Then the 66h forms of the direct instructions still missing (PUSH, POP, PUSHF, POPF, LEAVE, the jumps, CALL and RET with 66h, LEA r16, ...).
     - **Prefixes done (2026-12-11).** `instruction_shape.sv` works out, at each byte as its block arrives, what an instruction starting there would be: a prefix before another prefix is FORM_PREFIX (length 1, no micro-op; LOCK, F0h, joins the prefixes); else the length and shape, the prefix directly before the opcode counted with it. Each twice: as it is, and with a 66h passed on (66h changes an immediate's size, and some forms: MOVZX r32, m loads straight in, with 66h it loads and converts). The aligner takes the first instruction's by a flop (ahead66: a prefix alone before the head left a 66h) and pairs nothing after a prefix alone, so an instruction costs one clock for each prefix past one, the Pentium Pro's (no slower: the first try, which worked out a passed-on 66h again at the head, cost one or two clocks more and put that loop at 44.0 FO4 without choices; dropped). The decoders pass a prefix alone's prefixes on (prefixes_t, as DF): the last segment override and REP count, as the model's; the instruction's address is its first prefix's. A locked instruction stays outside the set (one unknown micro-op) until M3d2. `full` mode: runs of up to four prefixes, 66h anywhere among them, before instructions whose length or form 66h changes (written as bytes). Mutants (build/m3d, 40 programs dense with them): 6 of 6 fail. 1,000 programs of `full`, 300 of each other mode. FO4 (choices): 30.4 (30.1); the head's loop (which instruction is next) is now the second slowest path, beside the load port's. Still M6's: an instruction over 15 bytes (#GP).
     - **66h forms done (2026-12-11): M3d1 complete.** The stack's accesses are the operand's size (PUSH, POP, PUSHF, POPF, CALL, RET, LEAVE: a word, ESP stepped by 2; a popped word merges into its register); a branch with 66h takes a 16-bit displacement or register and its target wraps at 64 KB (the decoder's adder, the integer unit's jump: the model's); POP SP, by 5Ch or 8Fh C4h, loads into the temporary, steps ESP, then merges the word into ESP; LEA r16 merges into its register as the third source (`merges_into_third`, as a double shift); BSWAP r16, undefined, clears the low word (the model's): a BSWAP of nothing, merged. The model's aliases are in the set too: TEST r/m, imm by /1, MOV r/m, imm and POP r/m by any reg field. Outside the set now only M3d2's: BT*, XCHG, CMPXCHG, SHLD and SHRD by CL on memory, CALL m, CALL ESP. `full` mode: `operand16_form()` (as bytes where the assembler has no spelling; a skipped INC EAX shows a branch taken). Mutants (build/m3d/mutants66.log, 30 programs dense with them): 9 of 9 fail, once POP SP's test moves SP (with `push sp; pop sp` its data and ESP's agree) and BSWAP16's equivalent mutant gave the simpler form. 1,000 programs of `full`, 300 of each other mode; latency rows push r16; pop r16 (1.5, P6 2) and lea r16 (1, 1). FO4 (choices): 30.5. Quartus (seed 1): 34,828 ALMs (33,698: the ring's lengths and shapes twice), 77.4 MHz (81.2); the worst paths are the load port's (m_address to failed, -7.79 ns), which M3d1 does not touch: placement; the front end's worst is -6.81 ns (the arriving block into the ring's ends).
   - **M3d2: the sequencer and its fixed routines:** PUSHA, POPA, ENTER, BT* m, r, SHLD/SHRD m, r, CL, CPUID, RDTSC, and the locked forms (XCHG m; LOCK on the read-modify-writes, CMPXCHG m, XADD m), each locked access at the ROB's head with LOCK#.
     - **Decided (2026-12-11): in three steps.** (a) The sequencer and every form past four micro-ops: the decoder gives four a clock (`step`, `more`; the front end holds the instruction meanwhile, alone: a count of four or more never pairs). Fixed forms past four (CMPXCHG m, XADD m, SHLD/SHRD m, r, CL, CALL m, CALL ESP) are role lists of up to eight, the second four in the second clock; the irregular ones (PUSHA, POPA, ENTER at any level, BT* m, r) are `routine.sv`'s, built per clock. Each has no more micro-ops than the Pentium Pro's microcode by Agner's counts (PUSHA 17 against 18, POPA 8 / 10, ENTER i,0 4 / 14, ENTER i,L 3L+3 / 18+4L, BT m,r 5 / 8, BTS m,r 7 / 10, SHLD m,r,CL 5 / 6, CALL m 5 / 8), and they come four a clock as the P6's microcode does, so none decodes slower. A second temporary (register 9) holds BT* m, r's address beside its value and SHLD m, r, CL's count beside its operand. (b) CPUID and RDTSC. (c) The locked forms, at the ROB's head with LOCK# (the BIU has HSoC's locked read and unlocking write, D69).
     - **(a) built (2026-12-11).** The testbench's head-access check (an uncached read or I/O only with every older store in memory) now allows the bytes written since the model's last step: an instruction whose micro-ops retire over clocks (ENTER's push before its frame copies' loads) has its own earlier stores in memory by then. `full` mode: `sequenced()`, with a 66h alone passed on to an instruction written as 32-bit (the prefixes held over its clocks). Mutants (build/m3d/mutants_seq.log, 30 dense programs): 14 of 14 fail. 1,000 programs of `full`, 300 of each other mode, 100 dense. Latency: XADD m 5 (P6 chain 5), BTC m,r 5 (5), SHLD m,r,CL 5 (6), CMPXCHG m 6 (6), ENTER i,0; LEAVE 1.75 (3.5), POPAD 7 (8); **PUSHAD 16 (8): slower** (8 with the write-back cache, below).
     - **Found: stores sustain one per two clocks** (8 independent MOV m, r: 16 clocks; the P6's reciprocal throughput is 1). Every store goes through the write buffer to the bus (D17: write-through), and an i486 write cycle takes two bus clocks at least, with no write bursts; the store queue and the write buffer (8 each) take a burst, not a stream. PUSHAD (8 stores) shows it. No write-through design on this bus reaches one a clock; a write-back data cache does (the P6's). That changes D17 (the user's), so it was asked: **the user chose the write-back cache (D22).**
     - **Write-back built (2026-12-11).** `data_cache.sv`: a dirty bit a dword in the tag word; a store hit writes its line and sets its dwords' bits (a store's tag write passed from S2 to the next S1, the two sets compared a clock ahead); a store with a line not here parks, with the store behind it (already in S0; the store queue releases in order, and it keeps both, so loads still find their bytes there), and its line is asked for (the fill buffer's `miss_store`, behind any load's miss; no load waits on it, so its uncacheable end sends no load to the head); when the install ends the two run again, and bytes then in a line still not here go to the write buffer, as at once in a page among the last four that gave an uncacheable line (looked up in S0). An install over a dirty way waits: the way is read through the load's port for a clock (that load retries; no head access is held while an install is in flight), its dirty dwords pushed as two halves, then the install runs again. `data_memory.sv`: a held head access takes the cache's bytes for a line the cache has (a load across from a dirty line into an uncacheable one). Store queue 16 (8 held stores from rename to release: rename waited, 1.7 clocks a store); its widths now follow STORE_ENTRIES. The testbench sees memory as the bus's with the bytes stored into the cache (`cached`), dropped when their line leaves (`evicted`) or the bus writes them. `cache` mode: a store with another right behind it (the stack's line, which stays), a load of the first late (after a chain of multiplies), and a load across into KEN#'s uncached window from a dirty line. Mutants (build/m3d/mutants_wb.log, mutants_wb_fixed.log; 40 `cache` programs): dirty bits kept 40, not set 40, the victim's wait 40, the high half 40, the second rerun 40, the head merge 13, the tag forwarding 12, the stolen lookup's miss 12, the store behind not parked 3 (its window is the two clocks between the install and the rerun: a directed program shows it). A gate against stealing a head access's lookup survived because it can't happen (no head access is held during an install): removed. 1,500 programs (300 a mode), 100 dense sequenced. Latency: 8 stores 8 clocks (were 16), **PUSHAD 8 (P6 8)**, PUSHAD; POPAD 8 (8): no row slower than the P6. FO4 (choices): 31.2 (43.6 before the two compares moved to S0); the slowest is the store's hit deciding its push into the write buffer, in S1: a step-5 item (register the push). Quartus (seed 1): first 64.0 MHz, from three paths fixed since: ENTER's `bytes * (level + 1)` became a DSP multiply in the decoder's clock (now shifts, `stack_bytes`); the leaving line was captured through the tag RAM's output, the forwarding and the victim's mux (now the set's four tags are flopped and the way chosen a clock later); `parks` was in the tag RAM's write enable (now a parked store writes its lines here anyway, and writes them again when it reruns: the testbench's `cached` follows). Then **37,761 ALMs, 74.0 MHz** (M3d1: 34,828, 77.4): the worst paths now the store queue's search at 16 entries into the load port's block (-8.4 ns) and the failure's fanout, step-5 items (D10: the clock counts first; 16 entries is what one store a clock needs).
     - **(b) built (2026-12-11): CPUID and RDTSC.** **Decided:** both are routines of a new kind, KIND_SYSTEM, in the integer unit. CPUID is four micro-ops, EBX, ECX, EDX, then EAX, each a table of the leaf in EAX (HSoC's values: leaf 0 the highest leaf, 1, and "HSoC-486-CPU"; leaf 1 family 4 model 8, FPU and TSC; others 0): 4 against the P6's 23-48, and not serializing, as nothing here needs it (HSoC's ISA has no state CPUID must order). RDTSC is two: EAX takes the counter's low half, EDX its high half less one if the low half has wrapped since EAX's read (EDX's micro-op reads EAX, so it runs after: the two halves are one sample's), 2 against 31. **Decided: the counter counts clocks** (Intel's, a flop of 64 bits in core.sv). The testbench gives the model the value the core's RDTSC retired with (EAX's and EDX's micro-ops as they retire, in order with the model's steps), checked to lie between the last sample and the counter (HSoC's check); its optional third argument starts the counter at a value. `make core_system` (in `make test`): every CPUID leaf against the model (tb/core/cpuid.asm), and back-to-back RDTSCs with the counter started at each of the 40 values below a wrap of its low half (the first try caught the bench giving two RDTSCs retiring in one clock the second's value). Mutants (build/m3d/mutants_system.sh): 5 of 5 caught (EAX's value, the leaf read, leaf 1's EDX, ECX past leaf 0, the wrap: 8 of 40 counters). `full` mode has them too (CPUID around a saved EBX, the data pointer); 1,500 programs pass, latency unchanged. FO4 31.9.
     - **(c) Decided (2026-12-11): the locked forms keep HSoC's bus sequence (D69) under the write-back cache.** XCHG m, r is a form of four (FORM_EXCHANGE: the load into the temporary, the register stored, the temporary moved into the register; the P6's 7). LOCK is in the set on the i486's lockable forms with a memory destination (ADD..XOR but CMP, INC, DEC, NOT, NEG, BTS/BTR/BTC, XADD, CMPXCHG; XCHG m always locked); on others it stays outside until M6's #UD. A pass at the decoder's end marks the instruction's load LOAD_LOCKED and its store address as unlocking, so the routines' forms (BTS m, r) are marked the same way. The locked load waits for the head as IN does, and its head access is a locked bus read (LOCK# from its first clock), merged with the cache's bytes for a line the cache has (it may be dirty there: the merge M3d2a's head accesses already do). Its store writes the lines the cache has (so the cache stays current), and goes to the write buffer whole as the unlocking write, so it never parks (a store parks or pushes, never both; a fill would wait behind the unlocking write anyway, as every data read waits for the write buffer to empty), after which LOCK# is released. The bus slave checks HSoC's rules (a sequence starts with a memory read, holds only memory reads and writes, ends after a write's ready, and its writes cover the bytes it read).
     - **(c) built (2026-12-11): the locked forms, as decided above.** The store address carries the unlock bit (its function bit STORE_UNLOCKS) into its store queue entry and out with the write to the cache; the fill buffer's locked head access asks the bus interface for a read with LOCK# that enables only the instruction's bytes (a crossing operand reads both dwords so; enabling the whole dword would read bytes the unlocking write never writes back, which HSoC's rule forbids). **D21:** XCHG m, r 22 clocks, LOCK ADD m, r 25 (a plain ADD m, r 5); Agner gives the Pentium Pro no figure (XCHG r, m: latency "high", an implicit LOCK) and says a LOCK prefix typically costs more than a hundred clocks even on one processor: within D21. The bus slave checks LOCK# with HSoC's rules, and the testbench compares the locked instructions the model ran with the locked sequences on the bus (a locked instruction without LOCK# shows only so). Found by the dense lock programs: a testbench bug, not the core's: a locked store's bytes go into the cache and to the write buffer, so a later store can hit the line before the older write reaches the bus; a bus write now clears the testbench's copy of a cached byte only when they agree. `full` mode has the locked forms (LOCK on each lockable form, XCHG m, r); `make core_lock` (tb/core/lock.asm: lines held and not, clean and dirty, crossing a dword and a line, the uncached window) on 16 buses, in `make test`. 1,500 random programs (300 a mode), 100 dense with the locked forms, `core_system`, `core_latency` (no instruction slower) pass. Mutants (build/m3d/mutants_lock.sh, 40 dense programs; mutants_lock2.sh, core_lock): 9 of 10 fail; the survivor (a locked store parking on a missed line) behaves the same, its fill waiting behind the unlocking write as every data read waits for the write buffer, and is kept out for the cache's rule that a store parks or pushes, never both. FO4 not measured yet: the run was stopped by the host's low memory; it is taken with M3d3's.
   - **M3d3: the string instructions** with REP, REPE, REPNE (MOVS, STOS, LODS, SCAS, CMPS, INS, OUTS).
     - **Decided (2026-12-11): the sequencer reads the count, and moves eight bytes a micro-op pair when it can.** D21's figures for the strings (Agner: the P6 table gives micro-ops only, REP MOVS ca. 6n, REP STOS ca. 5n, REP LODS 10+6n, REP(N)E SCAS 12+7n, REP(N)E CMPS 12+9n, at the P6's three a clock; and his Pentium-family guide, section 26.3: REP MOVS and REP STOS move whole lines, "approximately 5 bytes per clock", when both pointers are aligned by 8, DF is clear, ECX >= 64 and EDI - ESI >= 32). Without a predictor (M4) a loop closed by a branch flushes at its end, and a dword a clock is 4 bytes a clock, so:
       - *The count is read, not guessed.* A REP string's first micro-op is a setup (KIND_SYSTEM): from ECX (and, for MOVS and STOS, whether the pointers are aligned by 8, an OR of ESI and EDI into the second temporary first) it makes the batch: min(ECX, 4096), whether more follows, the alignment. The integer port that writes it passes it to the sequencer (at most one is outstanding: the decoder waits for it, the P6 microcode's reading of ECX), which then gives exactly that many elements, and no loop branch. A batch past 4096 elements ends with its pointer and count updates and a new setup (M6's interrupts can come there).
       - *Elements without pointer arithmetic.* MOVS, STOS, LODS, INS and OUTS address element i at the pointer plus (or, with DF, minus) i times the size (the displacement), and the batch ends with ESI, EDI and ECX updated once: MOVS 3 micro-ops an element (load, store address, store data: one a clock, the load port's), STOS 2, LODS 1 (merged into eAX), INS and OUTS 3 and 2 (at the head, each I/O). REPE and REPNE (SCAS 5, CMPS 7) update ESI, EDI and ECX in every element and end each but the last with a Jcc on ZF to the next instruction (it flushes, as the P6's loop end mispredicts). Without REP an element and its updates.
       - *Eight bytes a pair (fast strings).* REP MOVS and REP STOS of any size, DF clear, the pointers aligned by 8: while eight bytes remain, a pair moves eight: STOS a store address of eight bytes (size 3) and its data (EAX repeated); MOVS a store address and a *copy*, a load of eight bytes whose value goes into its store's queue entry, not a register (the store queue's data becomes 64 bits). With the pointers aligned by 8, EDI - ESI is a multiple of 8, so no element of a pair reads a byte another element of it writes: the pair is the elements' order. Eight bytes a clock (the store-address port's), against the P6's 5 in its best case; at any count from 8 bytes (the P6's from 64 elements).
       - Built in two steps: (a) the setup, the elements and the REP forms; (b) the eight-byte pairs.
     - **(a) built, functionally (2026-12-11); D21 not yet met.** `string_sequencer.sv` (the front end takes its micro-ops for a string; the integer port that writes a setup passes its value back); OUT's data now goes through the temporary (OUT is two micro-ops, eAX into the temporary, then the port write, which takes the temporary at the head), so OUTS's load feeds the same port write; a redirect ends its instruction at retirement (a REPE's exit). Without REP an instruction is one element with its pointers' moves, in a clock when they fit (LODS, STOS, SCAS, INS, OUTS; MOVS and CMPS two: the P6 decodes one such instruction a clock). The testbench steps the model through a REP string (one step an element) as the core retires it once. `make core_string` (tb/core/string.asm: every form, DF both ways, ECX 0, a REPE stopping early, 5,000 elements: a second batch) on 8 buses; `full` mode's strings on their own buffers (string_instruction()); 1,500 random programs and 100 dense with strings pass. **Measured against D21** (tools/latency.py's new rows; a link sets the pointers and count): an element of MOVS 2 clocks (the P6's 2: ca. 6n micro-ops at three a clock), STOS 1 (1.67); but a fixed 8-9 clocks a REP (the setup's round trip: decode to the port's write stage and back), against no constant in Agner's REP MOVS and REP STOS (ca. 6n, ca. 5n): REP MOVSD 1 13 against 3, 8 26 against 17; and his fast strings beat an element a clock from 64 elements (REP MOVSD 256: 243). Also found: a load and a store a clock together run at one access a clock (8 MOV r, m and 8 MOV m, r: 16 clocks; the P6 1 a clock each): the memory queue (8 entries, writes taken while 3 are free) holds a load until every older store's address is known, and fills; at 16 entries REP MOVSD 32 drops from 73 clocks to 45.
     - **Decided (2026-12-11), to meet the figures as written:** (1) the memory queue to 16 entries (its select timed after); (2) the eight-byte pairs, (b) above; (3) the count predicted: the sequencer keeps a REP's last count (and alignment) by its address, and when the last two agreed it gives that many elements at once without waiting, its first micro-op a check of ECX (and the pointers' alignment for pairs) that redirects to the instruction itself when they differ, after which the true count, passed back as a setup's is, trains the prediction (so the restart predicts right: no mode bit); a REP seen first, or after a change, waits for its setup as now. A loop running the same REP (the P6's figures are such loops) then has no round trip; (4) the non-REP rows measured on lines the cache holds (they streamed through new lines: the bus's time, not the instruction's).
     - **Built (2026-12-11): D21 met by every string row.** As decided, with what the measurements added; where this differs from the entries above, this stands. *The setup* reads ESI and EDI (sources a, b) and ECX (its third source: it writes ECX, moving it past a batched form's batch, so no ECX micro-op ends the batch); its immediate (hpro_pkg's string_setup_t) says what the batch is made of; the port passes the batch (string_batch_t: count, more, pairs) beside its value. *The prediction:* a check (the setup with the prediction in its immediate) that redirects to the instruction itself when the batch differs (a prediction without pairs is never wrong), ending no instruction (the ROB ends one at a redirect only when the micro-op is marked `exits`: a REPE's or REPNE's exit); the sequencer remembers the last batch of 8 REPs by address and predicts one two setups agreed on; and the front end knows ECX, ESI and EDI after MOV r, imm32 until something else writes them, predicted first (the latency rows are unrolled, every REP at a new address; `mov ecx, n / rep movs` is the common idiom). *The pairs:* hpro_pkg's size 3; the store queue's data 64 bits, a second data write from the load port for a copy load (its store the one before its first younger: the store address comes first); the copy load retires as its store's data (it commits the store); a load overlapping an eight-byte store, and a copy load overlapping any, waits until the store is written (no forwarding of eight bytes, and no load waits for a copy load's bytes); a copy load at the head waits for the stores before its own (its own is written after it: found by the dense programs, a hang in the uncached window). *Found on the way, each a D21 miss:* the pointers' moves were LEAs, port 0 only (now adds that keep the flags); a load and a store together ran one access a clock (the memory queue's 8 entries: now 16); the integer queue gave a port at the write, leaving one idle beside two ready on the other (now port 0 takes its oldest ready, port 1 its youngest, picked side by side; 12 entries: 8 filled with a load's consumers); the load queue's 12 entries held 8 CMPS to 17.25 clocks (16); the fetch ring of two blocks ran the decoders dry on 17-byte links (four blocks); a string's last clock now takes the next instruction of one micro-op (it gives three at most then). **D21 (core_latency):** 8 MOVSD 17 (the P6's 17), 8 CMPSD 17 (17), 8 STOSD 8.5 (9), 8 LODSD 8.5 (9), 8 SCASD 9 (9), REP MOVSD 1 3 (3), 8 5.3 (17), 256 138 (243), REP MOVSB 16 4 (33), REP STOSD 8 5 (14), 256 128 (190), REP LODSD 8 8 (20), REPNE SCASD 8 18 (23.3), REPE CMPSD 8 22 (29); no instruction slower. **Verified:** `make core_string` (tb/core/string.asm, now also: pairs at each size with the rest one at a time, copies onto themselves, 8 on and 8 back, a source aligned by 1, a copy's halves read back while its stores wait behind a divide, a line not held, the uncached window on the odd buses, a predicted batch with pairs whose source then isn't aligned) on 8 buses; `full` mode's strings looped 1 to 4 times with ECX known, constant or changing, the buffers aligned now and then and overlapping by 0, 8, 16 or -8 bytes; 1,500 random programs, 800 dense string programs, `core_system`, `core_lock`, `core_latency` pass. Mutants (build/m3d/mutants_string.sh, core_string and 40 dense programs): 14 of 14 fail. Two rules first written into the store queue proved redundant (a load waiting on a store is freed by its write in any case) and were taken out. The timing of the integer queue's 12 entries and side-by-side picks, the memory queue's 16 and the ring's four blocks is step 5's (explore_scheduler.sv, the FO4 run).
   - **M3's other check (2026-12-11): HSoC's directed programs.** The milestone table checks M3 by HSoC's directed programs too; `make core_directed` runs those of the integer set on the core against the model, each to its end, on 4 buses: HSoC's tests/cpu fill_race, flags_store, io, lock, store_under_install; h86's agi, alu, atomic, bits, branch, loop, mdtime, mem, memstress, misc, shifts, string (from H86_REF, edited by HSoC's adapt.sed, as HSoC's cpu_h86: both read only). All 17 pass. What they needed: *the bench's memory* (tb/core) was 64 KB, its bus side wrapping and its model side reading 0 past it, while these programs reach 42000h: now 1 MB, the uncached window kept at E000h to FFFFh (bus_slave.h's uncached_to), so every earlier program runs as before; *an end at HLT* as at `jmp $` (the bench stops before it: HLT, a privileged instruction with its special cycle, is M6's); and *EFLAGS.ID*, which the spec keeps as on the i486 (CPUID is detected by toggling it) but PUSHF's image had as 0: an ISA bug (h86's stack, check 13). **Decided: ID goes as DF does** (it changes only by POPF, and only PUSHF reads it): the decoders keep it (front_end; a flush sets it from the committed ID), PUSHF's immediate carries it, POPF's function carries the DF and ID it was decoded with (FLAGS_POPF, 12 to 15) and redirects when the popped ones differ, POPFW keeping ID (its value is the image whole, not merged by its size), and CLD, STD and POPF carry both to commit (the ROB bit is now `writes_decoded_flags`; CLD's and STD's value is their immediate, ID with the new DF). The bench compares ID at every instruction; `full` mode's POPF images now set and toggle it. Mutants (build/m3d/mutants_id.sh): 6 of 6 fail. Left for later milestones, each named in the Makefile: h86's stack (POPF of IOPL and IF at CPL 0: M6's system flags), muldiv and ud (a fault with no handler), ucode (CLI), misspen and HSoC's cross_fill (FINIT: M5), bp_cross_store (LGDT), near16 (passes every wrapped transfer and its own check, then HLT).
5. **The microcode sequencer** (M3d2, M3d3) (spec §4: 4 micro-ops a clock, whole clocks to itself): the string instructions with REP (each element a short routine, ECX and the pointers renamed like any register, the loop's end predicted not taken, D21's REP MOVS rates), ENTER, PUSHA/POPA, INS/OUTS, locked XCHG and the other locked forms, and the long rare ones; HSoC's integer routines (ucode/integer.u) as the reference for what each does.

**M3a status (2026-12-11).** First part green: every direct instruction above but CLD/STD and PUSHF/POPF, and one prefix of 66h, a segment override, REP or REPNE (two prefixes, and LOCK, wait for M3d: the length logic reads one prefix ahead, and LOCK belongs with the locked forms). An instruction's *form* (hpro_pkg's form_t, from `instruction_form.sv`) lists its micro-ops' roles in order (load, pre, operation, post, store address, store data, adjust, branch); the fetch queue works it out once as a block arrives and keeps it in the ring with each byte (the *shape*: the form, the count, whether a prefix and 0Fh come first), and the decoder starts from it, a flop: it builds each role's micro-op once and places them by the roles, so the count and the micro-ops cannot disagree. The decoder alone (`build/fo4_decoder`): 50.0 FO4 when it found the form from the bytes itself, 35.2 with the shape from the ring and the branch target's three-input add as one carry-save step and one adder (M2's decoder: 39.6). New kinds: CONVERT (CBW..CDQ, MOVZX/MOVSX, BSWAP), SETCC, LOOP (on ECX and ZF), JUMP (to a source); FLAGS gains LAHF and SAHF. A dword write names no merge base (a MOV r32 had read its old destination: a false dependency). XCHG r, r is three moves through the temporary (the Pentium Pro's three micro-ops); CALL ESP is outside the set (its jump would read the moved ESP). `full` mode: `io` plus a third of these; 1,000 programs pass. Mutants (100 programs each): 17 of 19 fail; MOVZX r32, m as a load and an operation is only slower, and a segment override's base is 0 until M6. Second part: CLD/STD and PUSHF/POPF. **Decided: DF is not renamed** (it changes rarely; renaming it with the flags would make every flag writer read the old flags for DF, a false dependency on nearly every instruction). The decoders keep it in program order (front_end: each decoder takes it from the instruction before, CLD and STD change it) and put it in the micro-ops that need it: PUSHF's image takes it as an immediate, and M3d's string micro-ops will take their direction the same way. CLD, STD and POPF carry it at bit 10 of their value to the architectural DF at commit (a ROB bit, writes_direction; now writes_decoded_flags, with ID: below, M3's other check). POPF carries the DF it was decoded with in its function; if the popped DF differs, it redirects to the next instruction at retirement, and the decoders start again from the committed DF (HSoC's rule 4: an instruction that changes architectural state drains what follows). A POPF that keeps DF (PUSHF ... POPF around code) costs nothing. PUSHF: the image (bit 1 set; IF and TF clear until M6's system flags) into the temporary, pushed; POPF: the load, ESP's adjustment, then the flags operation, last because it may redirect. The bench compares DF at every instruction. Mutants: 8 of 8 fail. 1,000 `full` programs pass.

**The FO4 flow maps with choices again (2026-12-11, decided under D10's method item above).** On M3a's core `dch -f` maps without the crash: **33.2 FO4** (HSoC's flow, so the figure compares with HSoC's whole-CPU 28-30 and judges D10's 20-25; the same core without choices: the 46.7 line of figures). Its slowest path was the fetch queue's shape: the prefix test, then the opcode's and the ModRM's selects, then the opcode table, from the arriving bytes. Now every byte is decoded as an opcode in both maps, with and without 66h (`opcode_form.sv`, 72 small tables), and each position chooses among them by its prefix and 0Fh last (as HSoC's PLA reads the raw window, D36): **30.4 FO4**. The slowest now: the load port's address bypass into the cache's tag and the store queue's search (35.0 by paths.py), the decoder (33.4). `tools/timing.sh` maps with choices by default; TIMING_CHOICES=0 without (the decoder alone above was measured without). Quartus: 29,868 ALMs (+2,476 for M3a: the 72 opcode tables, the shapes in the ring, the decoders), 87.5 MHz (from 86.7).

**Open D21 item: narrow loads.** `tools/latency.py` (M3a's rows added): every new instruction at or under the Pentium Pro's latency but XLAT, 5 against 4. Its cause is any narrow load into a register (MOV r8/r16, m; XLAT; IN AL): the load writes a whole register, so the value goes through the temporary and a merge, +1 clock to a consumer of the narrow register, where the Pentium Pro writes AL itself (and stalls a later reader of EAX). The perf model with narrow loads written straight into their registers (the ideal): **3.9% fewer clocks a frame** (3,743,699 to 3,596,299).

**Done (2026-12-11): narrow loads merge.** A load into a register narrower than a dword (MOV r8/r16, m; MOV AL/AX, moffs; IN AL/AX; XLAT) is one micro-op that merges its bytes into the register's old value at its write stage: the old value is its third source (hpro_pkg's `merges`, marked by the decoder in function bit LOAD_MERGES; rename's third slot, the flags' for every other micro-op, since a load reads no flags), waited for in the memory queue (a third source column), read by the load port beside the base and index with the same bypasses, carried to the write stage, where the zero-extension's mux becomes the merge's (no added depth; a non-merging load merges with 0). A blocked load keeps the register and its producer's tag in its load queue entry and re-reads it by tag at its retry (its producer is done by then; ROB, else the architectural file, which no younger writer can have reached). XLAT: the index from AL, then the load into AL: **4 clocks, the Pentium Pro's** (was 5); `tools/latency.py`: no instruction slower. Found by the new POP ESP test: POP ESP had read its address from a ModRM it doesn't have, at a byte's size (now the stack's, a dword). Mutants: 9 of 9 fail. 1,000 programs in `cache` and `full`. FO4 (choices): 30.2. Quartus: 31,019 ALMs, 79.5 MHz with seed 1, 84.9 with seed 2 (87.5 before, seed 1: the change is within the fit's noise): its worst paths are the known ones (the store queue's search into the load's failure, 12.5 ns; the failure's fanout into both queues' select, now with the memory queue's third column), step 5's. The perf model, matched to the RTL (a narrow load reads the register it merges into): 3,711,983 clocks a frame, 0.85% fewer; the ideal's other 3% is the wait for that register's old value (a narrow load that waits on a long chain into its register). **Recorded for the perf push:** narrow consumers (AL, AX readers) could take a merging load's value without the merge's wait (rename naming the load for them), the Pentium Pro's partial-register renaming without its stall; measured in the model before it is built.

Built to D10: no array writes at computed positions; each new path timed alone first (as `build/fo4_decoder`); the decoder stays one stage unless its paths pass the core's slowest (the front end's added clock costs 1.4% of the clocks a frame, the model: front_end_depth 3 to 4).

**M3b's design (decided 2026-12-11).**
- *Two multipliers*, one on each integer port (DSP blocks: a 33×33 signed product, 3 registered stages; the FO4 flow sees a black box timed as flops, as the block RAM). D21 asks MUL and IMUL r (one operand, 1 micro-op on the Pentium Pro) for 4 clocks to EAX *and* EDX: MUL r16/r32 are two multiply micro-ops (the low half, the high half), on the two ports in the same clock. IMUL r, r/m (, imm) is one. Every multiply: 4 clocks (x, three multiplier stages, then the write stage); the product's half, the merge and the flags in the last stage (CF = OF = the product overflows its size, SF and PF from the result, ZF and AF clear: the model's mul_flags).
- *The divider* on port 1: radix 2, one quotient bit a clock, a setup clock (magnitudes) and a final one (signs, merges): r8 11 clocks, r16 19, r32 35 (the Pentium Pro: 19, 23, 39). DIV r16/r32 write two registers: the divide micro-op writes the quotient (eAX); a second micro-op, the remainder, reads EAX (so it is woken by the quotient) and takes the remainder the divider holds, into eDX a clock later (EDX: 20 and 36). The divider stays busy until its remainder is taken, so no divide overwrites it. #DE is M6's (events at retirement); the random programs keep their divides in range.
- *A third register source.* A micro-op that reads its destination's old value names it in rename's third slot (the flags' otherwise): the narrow load and the narrow multiply (their merge base) and the divide (EAX, the dividend's low half and the quotient's merge base; EDX is source a). hpro_pkg's `merges` becomes `reads_destination`.
- *Latency-aware wakeup.* A multi-clock result wakes its consumers three clocks before its write stage (a one-clock micro-op wakes them as it is granted, three clocks before its write stage): the wakeup gains each port's long wakeup and tag, a flop (the multiplier's first stage; the divider's count). A port's write stage takes one result a clock, so a long wakeup on a port this clock blocks its one-clock grants (whose write stage would be the same clock), and the divider's write six clocks ahead blocks port 1's multiply grants; nothing else can collide (a later grant writes later). The port's "finishing" stage (in the write stage next clock: a one-clock micro-op's execute, the multiplier's last stage, the divider's final clock) is what consumers' bypasses watch.

**M3b status (2026-12-11): built as designed above, green.** `multiplier.sv` (rtl/lib, DSP; rtl/lib/fo4's black box), `divider.sv`; the integer port's three multiply stages, its third register read and its finishing stage; the queue's latency classes (divides to port 1; a long micro-op's grant wakes no one: each entry tells the wakeup whether it is one-clock). Two findings while building:
- *A pair's sources.* MUL r16/r32's high half read the EAX its low half had just written. The low half is marked first of a pair (MULTIPLY_PAIRED, hpro_pkg's `paired`): dispatch renames the two in one clock, and rename gives the second the sources the first read (its producers are found past the first). The alternatives cost D21: the temporary (+1 clock to EAX), or the divider's way, the high half taken a clock later (EDX at 5).
- *A reused tag (an M3a bug the new programs found).* A micro-op renamed in the clock its producer commits was given the producer's tag; the IN AX that waited at the head long enough for that tag to come round to a younger micro-op re-read its merge base from the younger's empty entry. Rename now treats a register whose producer commits this clock as in the file (written as the clock ends, before the micro-op reads it). A source still named by tag after that clock has its producer in the ROB within 31 entries of it, so its tag can't come round while it waits.

Latencies (`tools/latency.py`): every multiply 4 (IMUL r,r; r,r,i; r,m; MUL r32; MUL EDX; MUL r16; IMUL r8: the Pentium Pro's 4); DIV r32 and IDIV r32 38 a link (Pentium Pro 39: the link waits for the remainder, then the divider frees as it is taken), DIV r16 22 (23), DIV r8 13 (19). No instruction slower. 1,000 programs each of `cache` and `full` (`full` now has multiplies and divides, each divide's operands set so the quotient fits); 300 programs dense with them (build/m3b). Mutants (60 dense programs each): 17 of 18 fail. The survivor is the divider's hold (busy until the remainder is taken). Without it, a lost remainder needs the remainder micro-op held off longer than the next divide takes (11 clocks or more). The random programs never get there, and the hold makes it impossible rather than unlikely. FO4 (choices): 30.3. Quartus: 32,666 ALMs (+1,647), 6 DSP blocks of 112, 83.1 MHz with seed 1 (M3a with narrow loads: 79.5 and 84.9 at seeds 1 and 2): its worst paths are the known ones (the load's failure fanout, the bypasses into execute), none in the multiplier or the divider. The perf model: a multiplier on each ALU port, the divider on the last at 36 clocks (EDX's): 3,702,010 clocks a frame (0.27% fewer).

**Done (2026-12-11): a shift's count from the bypass (a D21 miss found starting M3c).** M1 made a shift's count register wake a clock late, so execute took it as read: SHL r, CL waited two clocks for CL, the Pentium Pro one (one micro-op). `tools/latency.py` had timed only `shl r,i`; its new row `shl r,cl` (a chain through CL) measured 2. The count is now bypassed like any operand, without adding depth: what the shifter takes from a count (the amount, RCL/RCR's modulus, whether nothing changes) is HSoC's shifter_window's count half, now `shift_amount.sv`, decoded side by side from each place the count may come from (the read value or the immediate, each write stage's result); the bypass chooses among the decodes. The integer queue loses its late wakeup (late, soon). FO4 (choices): 30.4 (30.3); the shift's path 5.0 ns, under the load path's 5.4. A bypassed count without the side-by-side decodes: 36.3 FO4 (the shift became the core's slowest path). `shl r,cl`: 1. 1,000 programs each of `reg`, `cache` and `full`.

**Done (2026-12-11): store-to-load forwarding at the micro-ops' chain (D21).** `tools/latency.py` now times every instruction built so far (rotates, RCL/RCR, ADC/SBB, NEG/NOT, INC/DEC, CDQ, byte registers) and three store-to-load chains: MOV m,r then MOV r,m; PUSH then POP; ADD m,r. Agner gives no latency for MOV r,m or MOV m,r on the P6 (his tables split a write-then-read's latency arbitrarily, and leave the P6 rows blank), so the target is the chain of the micro-ops, as for every blank row: the store data micro-op (1) and the load (3), 4 a pair. HPro took 6: a load blocked on a store's data retried a clock after the data reached the store queue. Now the blocked load is freed when the store's data micro-op is granted (memory_queue's `data_granted`): its retry takes the port next clock, as a load granted behind a one-clock producer would, and its search, two clocks on, finds the data written. A data micro-op cancelled at read only makes the retry block again. A load that blocks catches the data on its way too (granted, read or arrived since its search). Measured: 2, 2 and 5 (the Pentium Pro's). FO4 (choices) 30.1. 1,000 programs each of `memory`, `cache` and `full`.

## M4 in steps (planned 2026-12-11)

**Where M4 starts.** `tools/latency.py` now times the branches (loops long enough to train a predictor; Agner's P6 table: a taken JMP, Jcc, CALL, RET each 2, his reciprocal throughput; a Jcc or J(E)CXZ not taken 1, one port-1 micro-op; LOOP's 11 micro-ops at three a clock). Without prediction every taken branch redirects at retirement: JMP 12.3, Jcc taken 12.3, JMP r 6.5 a pair, CALL and RET 14.2, LOOP 13.3: six D21 misses. So M4 is D21's as well as Quake's (the model: a mispredicted branch holds fetch until it executes, plus 2).

**The reference is the model's predictor** (perf/predict.c, the spec's table): a 512-entry 4-way BTB keyed by the branch's address, an entry made the first time a branch is taken (LRU); gshare over 2^14 two-bit counters, indexed by EIP xor the history of conditional branches; an 8-entry return stack; without a BTB entry the decoder predicts: a direct jump or call taken, a conditional branch taken when backward, a return to the stack's top. Predictor state changes in program order.

**Decided: four steps**, each green (the regression, the directed programs, D21) before the next:
1. **M4a: prediction at fetch and decode, recovery still at retirement.** (a1) A branch micro-op carries its prediction, and its immediate is *the other way*: a conditional branch predicted taken holds its fall-through, one predicted not taken its target; an indirect jump (JMP r/m, CALL r/m, RET: KIND_JUMP) holds the target predicted (its fall-through when none). The integer unit redirects only when the branch goes the other way (a conditional's condition differs from its prediction; a jump's target from its immediate), to the immediate or the jump's target: no adder, no new target field; the one new bit is a conditional's prediction (`predicted_taken`). The decoder predicts as the model's (a direct jump or call taken; a Jcc, LOOP or JECXZ taken when backward) and redirects fetch itself when it predicts a turn (a *decode redirect*: the front end's stages before decode are dropped and fetch starts at the target; the decoder's second instruction is dropped after a turn). (a2) The return stack: a CALL pushes its return address, a RET pops it, as decode sees them; a flush restores it from a copy that retiring CALLs and RETs keep (8 entries each). (a3) The BTB, read with the block asked for (block_ram: its answer comes with the block): the first branch predicted taken at or after the stream's start in the block (by the offset of its last byte, which each entry keeps, with its kind and target) turns fetch: the target is asked for the clock after the block arrives, the block asked for in between dropped: one taken branch every two clocks, the P6's (a zero-bubble loop would put the BTB's read, its compares and the next address in one clock: not needed by D21). Each ring quarter keeps where its stream jumps (the byte after the branch, and the next quarter's start), and the aligner follows the jump (a compare and a choice beside its two choices) and pairs nothing after a jumping instruction. The decoder checks what fetch predicted: a jump point that is not the end of a branch of that kind and target (a stale or aliased entry, or an instruction crossing it) is a decode redirect, and the entry is cleared. Entries are made and changed at retirement, in program order, from what the branch did (the ROB keeps a branch's kind, length and outcome).
2. **M4b: gshare** in place of each entry's two-bit counter (which M4a3 keeps meanwhile, the P6's own kind of per-branch history).
3. **M4c: recovery at the mispredicted branch** (the table's; each mispredict clock is about 0.8% of a frame): the map restored from a checkpoint taken at the branch (a tag names its entry only while it is valid with its wrap bit, so a restored map's committed producers read as the file), the ROB's tail and the load and store queues' tails moved back, younger micro-ops dropped from the queues and the ports by their age against the branch's.
   - **Order decided (2026-12-12): M4d, then M5 and M6, then M4c2.** M4c2 is a speed-up (1.6% of a frame) touching rename, the ROB, every queue and the ports; M4d, M5 and M6 are what Quake needs to run at all (code written through the write-back cache, the x87, paging and protection), so they come first, and M4c2 is built on the whole machine after them.
4. **M4d: self-modifying code** (D22): fetch sees the write-back data cache's dirty lines, and a store into code already fetched is caught as HSoC's model defines.
   - **M4d designed (2026-12-12): the code side made real, in two steps.** Fetch so far read a memory of its own (the testbench's, a clock later); data_memory says "code reads (fetch has its own memory until M4)". Quake runs from the board's memory, so M4d builds the code side the spec names (§: an 8 KB 4-way code cache, 16-byte lines), and the rule over it.
     - *M4d1, the code cache and its misses.* `code_cache.sv`: 128 sets of 4 ways, the lines in block RAM, the tags in a multiport_ram (written by installs and by M4d2's invalidations); a block asked for in one clock is there the next with `fetch_hit` (perf's: 8 KB, 4 ways, 16-byte lines; the way replaced as the data cache's, the first invalid, else in turn). A block that misses is asked for again (fetch_queue: as if it had not arrived; the BTB and gshare are read again with it), and the line is read over the bus by the BIU's code read (HSoC's, already there: one 16-byte read, installed when KEN# allows; an uncacheable line is served from the BIU's last code line). Before a code read, the data cache writes back the line if it holds it dirty (an operation in its write pipeline, behind the stores before it: the dirty dwords to the write buffer, the line kept, clean), and the read starts with the write buffer empty (reads never pass writes): fetch sees every store written. The same write-back without the keep is M6's snoop (HITM#), and WBINVD walks it. The testbench's bus serves code cycles; fetch's own memory goes.
     - *M4d2, stores into code (HSoC's rule, the i486's: the new bytes are run after a jump that follows the store; the model runs memory as it is, and the tests keep the rule).* Out of order, the instructions after the store and the jump may be fetched before the store executes, and may retire before it is written (a store is written after it retires). Three checks, together exact: (a) a store written into the data cache invalidates its lines in the code cache, and drops a code read under way that it hits (the BIU's `store_go`); (b) a block arriving whose line a store in the store queue (its address known) writes is turned away as a miss, and asked for again until that store is written; (c) a store whose address is computed compares its lines with the code lines in flight (a list of the lines fetched, in order, a line listed again only when fetch leaves it; the head leaves as retirement leaves its line; cleared by a flush; cut back by a resteer: M4d2 built, below): on a match its instruction refetches the next one after it retires, as a mispredicted branch does. An instruction fetched before (c)'s compare is in the list; one fetched after it and before the store's write is turned away by (b); one fetched after the write misses (a) and reads the written line. Linear addresses until paging (M6: the tags then physical, as HSoC's).
   - **M4d1 built (2026-12-12).** As designed. Fetch's code comes over the bus (the testbench's bus serves code cycles; fetch's own memory is gone). The tags are read in the asking clock (`code_cache.sv`: distributed RAM) and the line from the hitting way alone, so nothing is added on fetch's arrival path. A miss: fetch rewinds to the block that missed (a carried turn's block too), drops what it asked for meanwhile, and asks again until it hits; data_memory flushes the line from the data cache (a new operation, `flush`: an install whose way is the one holding the line, written invalid, a dirty line leaving as an install's victim does; asked only while no head access is held, as the leaving line's read takes the load's port), then reads it. Each miss pays the flush's three clocks before its read: about 0.001 misses a step on Quake's trace, so about 0.3% of a frame (the read could start as soon as the flush finds the line clean: later). HSoC's self-modifying test (smc.asm) fails, as it must until M4d2. **The latency tool times warm code now**: its chains ran once, straight, and every line missed (ADD r, r 1.62 clocks: a line's read over its eight links); Agner's figures are for code in the cache, so a chain is run twice in a loop less once (its counter in memory: POPAD writes every register), as the branch cases already were. All green: 1,000 random programs, every directed suite, no instruction slower.
   - **M4d2 built (2026-12-12), and what building it changed.** (a), (b) and (c) as designed, with these changes:
     - *(c)'s list is of the blocks written into fetch's ring, not of those asked for* (`code_lines.sv`, in the front end). An ask-time list kept the wrong path's lines: the blocks asked for after a turn (dropped), after a miss (dropped), and after a branch fetch went past. A tight loop of mispredicted short branches (random reg seed 10) filled it, fetch waited on it, and nothing in flight could empty it: a deadlock. Now each block written learns its line's place in the list, the ring keeps each quarter's (as it keeps each quarter's gshare history), and an instruction carries the place after its last block (front_state_t's `code_tail`, beside the history and the return stack's top). A resteer cuts the list back to its branch's, and a decode redirect cuts it back to its instruction's (an instruction crossing a turn: just after its first block, fetched again). The list then holds the lines of the instructions in flight and of the ring's blocks, and nothing else. A cut never drops a line still in flight; a block fetched again is listed twice, which is safe.
     - *The head is set by retirement, not found by matching*: the ROB keeps each micro-op's tail, and the head goes to the youngest committing instruction's last block. The design's rule (pop the entries before the retiring instruction's line, a few a clock) stopped at the first copy of that line: in a loop over two lines (A B A B …) retiring A, B, A in one clock, the head moved one entry while retirement passed two, and the lag only grew until fetch waited on a full list with nothing left to retire. Setting the head from the tail is exact and needs no compare. An entry is listed when it lies between the head and the tail (no valid bits).
     - *32 entries.* The ROB holds 32 micro-ops; a loop crossing a line lists two lines an iteration. The most seen was 27, in cache mode, where misses fill the window; fetch never waited on a full list in the random programs or the latency check.
     - *A store's lines are compared a clock after its address*, from flops (the address comes late in the clock). The block written in that clock is compared too: it was asked for in the clock the address came, before the store queue knew it, and (b) turns away only the asks after that.
     - *A code read is started again when a store writes its line* (data_memory): the store makes the line dirty in the data cache again after the flush, so the read must not use memory's old bytes. The state goes back to the flush, and no read starts in that store's clock.
     - *Every micro-op carries its instruction's length*, not only branches: a refetch's target is the instruction after the store's (the length of a REP's last micro-op, too).
     - *No ask in a missing block's arrival clock* (fetch_queue): the ask would be dropped, and the block that missed is asked for next anyway.
     - *Verification*: HSoC's smc.asm is in core_directed. `tb/core/smc.asm` (`make core_smc`, 8 buses) adds what out of order brings: a store whose address a divide gives, patching the instruction right after it, one past a taken jump, and an immediate crossing a line; a patch behind four stores that miss; code written into data lines and called, then written again in place (one routine crossing a line); and code written by REP STOSB, REP STOSD and REP MOVSB; a store crossing from a line never fetched (jumped over) into the patched one, late (a divide's address) and behind stores that miss with its patched code 48 instructions on (fetched as the store waits); and a decode redirect every iteration of a loop. Mutants (`build/m4d/mutants_smc.sh`, each against core_smc, HSoC's smc, 10 random cache-mode programs and the latency check): 12 of 14 caught: no invalidation, a code read not dropped, a code miss not started again, no turning away, a crossing store's second line in the store queue's compare, the arriving block not compared, the list not compared, the head past the retiring instruction's last line, the head never moving, a store's last line, no refetch, a refetch's target. The two cuts survive: with the head set exactly, retirement passes the wrong path's entries anyway, so the cuts keep the list short, not working. Without them the list fills all 32 entries in most cache and full-mode programs (fetch then waits), with them it peaked at 26: a cost in clocks where mispredicts meet misses, which neither the random programs (pass or fail) nor the latency check (no mispredicts among misses) time. Kept for that measured reason.
     - All green: `make test` (core_smc added), `make core_latency` (no instruction slower).
   - **M4b and M4c measured, decided (2026-12-11), perf on Quake's trace (`perf/`: a `recovery` setting, where a mispredict is recovered, and `block_history`, the gshare fetch can build; build/perf/m4b_sweep*.txt), 512 entries of 8 ways.** Clocks a frame: each entry's own counter (M4a3) 3.82M; the model's gshare, history 10, 3.70M; 14, 3.65M; each clock of mispredict penalty 28.7K (0.78%). Recovered at retirement (M4a) 4.01M; fetch at the branch with rename held until it retires 3.89M; at the branch 3.82M. *M4b: gshare as fetch reads it*: one row of 16 counters a block, read with the block (index the branch's first byte's block, bits 15:4, and its last byte's offset, xor the history: the model's eip xor history, a row's columns its offsets permuted), so a block's conditionals share the history from before it, and a block asked for in sequence as the block before arrives has the history from before that one (the history register as it is: no path from the arriving block's prediction into the RAM's address). Measured: history 14 3.657M, within 0.1% of the model's exact 3.653M; 16 3.620M; 18 3.597M. **Decided 16 bits**: 4K rows of 32 bits, sixteen M10Ks of 4K x 2 at their native depth (18 bits: 64 M10Ks and a 4:1 mux on the row, in fetch's turn path, for 0.6%; M10Ks are plentiful, 172 of 553, ALMs not, 88%). The history holds only conditionals fetch knows (a BTB entry: commit shifts by the carried note's hit, so fetch, a flush's restore and training agree): 3.638M, 0.5% lost. Giving every conditional an entry the first time it runs, taken or not (fetch then knows them all), measured 3.614M, and was built; then **reverted, decided: entries for taken branches only** (the model's and the P6's rule), 3.638M with the BTB's sets by block as the hardware's (perf now models them; the 3.614M held with them too). Why: a block's branches share one set of eight ways, and more conditionals in a block than ways evict one another forever (the latency loop's eight 2-byte JECXZ and its JNZ in one block: JECXZ not taken 2.58 clocks against the P6's 1, the history never settling); a not-taken conditional allowed only a free way keeps none of the gain (3.638M: sets fill with taken branches), so the gain needs evictions, and evictions allow the thrash. 0.66% of a frame for a predictor with no pathological case. Fetch shifts the history by the conditionals that hit before its turn (zeros: predicted not taken) and a one for a conditional turn (a count and one bit, no sorting); a decode redirect restores the history from before the turning instruction's block (each quarter keeps it, as the return stack's top), a flush commit's. Each branch carries the history its row was read with (16 bits in the note) and the counter read; training writes the counter moved, at commit (the RAM's one write port; its read port is fetch's). The BTB entry's own counter goes (gshare's). *Order*: M4b first (4.0% over M4a3 with recovery at retirement: 4.01M to 3.78M at history 14), then **M4c in two steps**: c1, fetch redirected when the branch executes, the back end still flushed at its retirement (the new path held at rename: 1.5% at history 14), then c2, recovery at the branch (a further 1.6%).
   - **Area found over the device (2026-12-11), M4c2 deferred.** The first Quartus build since M3d2 (each commit's core synthesized alone: `tools/quartus.sh` now has QUARTUS_SYNTHESIS_ONLY; Quartus needed three fixes first: no packed array of an enum, so `branch_t` is a 3-bit type with constants; no packed array of structs as a function's type, so the string sequencer names its arrays' types; no assignment pattern of variables): M4c1's core needs **54,447 ALMs, 130% of the 5CSEBA6U23I7** (75,129 ALUTs, 26,270 registers), and fails to fit. By commit, in ALUTs: M3d2c 52,641; M3d3 (the strings) 67,099 (the memory queue 8 to 16 entries +4,870, the integer queue 8 to 12 +3,150, the aligner +1,490, the sequencer 1,485, the fetch queue's registers +1,660); M4a and M4b 73,475; M4c1 75,129. The step-3 estimate (perf's area.c) was about 17,400 ALMs for the integer core and 36,936 for everything, the board and MiSTer's framework included; the core as built is three times its estimate. With the rest as estimated (the x87 6,610, TLBs and system state 2,900, the code cache 600, the board 3,400, MiSTer's framework 6,000) the integer core may have about 22,000. The question of the platform and the FPGA is put to the user. M4c2 (more area for 1.6%) waits.
   - **Area, first step decided (2026-12-11): the big arrays into block RAM.** Where the logic is (M4c1, own ALUTs and registers): the ROB 9,689 and 4,734, the memory queue 7,457 and 2,282, the integer queue 6,101 and 2,485, the micro-op queue 5,860 and 2,310: every field in flops, read through wide multiplexers, 29,600 ALUTs of 75,129. M10Ks are plentiful (about 60 of 553 used). Measured alone (build/area/exp, a 32 x 38 file with 3 writes and 15 reads, inputs and outputs registered): in flops 5,559 ALMs, 155 MHz; as a copy for each write and read port and a live value table (which port wrote each word last), 1,816 ALMs and 45 M10Ks, 147 MHz: Quartus put the copies in M10Ks only because the read addresses were registers it could take into the blocks; the same file read in the clock its address comes (as the core's ROB is read now) built no RAM at all, 15,068 ALMs. **Decided: synchronous RAMs written as such** (`rtl/lib/multiport_ram.sv`: a reader gives its address a clock ahead, and gets the word as it was before that edge's writes; the owner bypasses a word written then), not left to Quartus's register packing (which a mux on the address, or another use of its register, defeats, and whose failure is the 15,068). Order: the ROB (its values and flags read by the ports with the queues' select-time tags; the fields written at allocation and the target read at retirement with the next head), then the queues' micro-ops (read with the grant, into the issue registers), then the micro-op queue; each measured.
     - **The ROB's done (2026-12-11).** Three RAMs: the results (32 bits and the flags; the two integer ports and the load write, the 12 operand reads and retirement's three read: 45 copies), the fields given at allocation (three writes, three reads), the targets (two, three). The queues give their grants' source tags (`grant_source`, the issue registers' next value) and the core reads the ROB with them, and the merged register's from the retry when one comes (`retry_next`); retirement reads at the next head (`head_next`); the entry an edge's write reached is passed from the writes kept a clock. An entry retires three clocks after its allocation at the soonest, so the allocation's fields are always in the RAM by then. Synthesis: the ROB 9,689 ALUTs and 4,734 registers to 2,385 and 651; the core 75,129 to 64,485 ALUTs, 26,270 to 22,290 registers (591,723 bits of block RAM). A mutant passing no write (the bypass gone) fails the random programs.
     - **The queues' micro-ops done (2026-12-11).** Each queue's micro-ops in a multiport_ram (a write at its slot, each port's grant read into its issue micro-op the next clock: a slot is written a clock before its micro-op can be granted, so no bypass). Quartus makes no RAM of 12 words: multiport_ram's blocks hold the next power of two. Synthesis: the integer queue 6,097 ALUTs and 2,485 registers to 4,254 and 747; the memory queue 7,750 and 2,282 to 6,486 and 1,161 (the rest is the wakeup and the selection); the core 64,485 to 61,668 ALUTs, 22,290 to 19,430 registers.
     - **The micro-op queue's ring done (2026-12-11).** The ring in a multiport_ram read a clock ahead at the six entries from the head's third on: next clock's window takes three of them by this clock's read count (registered, `moved`), as that count comes late and must address no RAM; a write at that edge is passed from the writes kept a clock. Six reads of 156 bits cost 12 copies of 4 M10Ks, which the device has to spare. Synthesis: the micro-op queue 5,815 ALUTs and 2,310 registers to 4,266 and 1,146 (the rest is the window and its choice); the core 61,668 to 60,612 ALUTs, 19,430 to 18,266 registers. Mutants without the passed writes, or without the move, fail the random programs.
     - **Fit after the three (2026-12-11, build/quartus/area1).** The core alone needs 43,762 ALMs (was 54,447), 104% of the device, 18,010 registers, 669,819 bits of block RAM. By block (ALMs): the front end 20,581 (fetch 6,496, the micro-op queue 3,893, its own 3,622, the aligner 2,547, the decoders 1,611 and 1,376, the strings 906), the memory queue 4,316, the store queue 3,027, the data memory 2,807, the integer queue 2,760, the integer ports 2,054 and 1,916, the ROB 1,505, rename 1,250, the load port 1,001. The front end is half the core: the next steps are there.
     - **The user's decision (2026-12-11): stay on the DE10-Nano** (5CSEBA6U23I7, 41,910 ALMs), asked with the numbers above (the core alone 43.8K ALMs, the whole design about 65K). D21 stays whole (no instruction slower than the Pentium Pro), so the core must come to about 18K ALMs inside MiSTer's framework, or about 24K standalone: **standalone, the user's choice** (our own HDMI and the path to the HPS for the disk image and keyboard; no framework): less than half of now. Area is the work until then, ahead of M4c2, M5 and M6. Not a lever: fetch's second predecode (a 66h passed on from a prefix alone) worked out at the head instead, which costs a clock past the Pentium Pro's one a prefix (M3d1).
     - **In order measured (2026-12-11), for the user's question whether out of order is worth its area here.** perf's `issue_width` (0: out of order; else micro-ops issue in program order, that many a clock, each waiting for its operands and the ones before it, a load's miss stalling only its first use), on Quake's trace with M4b's predictor (build/perf/inorder_sweep.txt): out of order 3.638M clocks a frame; in order, two a clock, with the Pentium Pro's latencies 6.567M (+80%), three a clock 6.265M; two a clock with loads of 2 clocks 5.677M, of 1 clock 4.862M, and FMUL 3 (the Pentium's) 4.726M (+30%). So an in-order core needs 1.3x the out-of-order one's Fmax at the least (a load in one clock, address and cache, which is itself a slow path) to give the same frames a second, and 1.8x with the Pentium Pro's latencies.
     - **The user's decision (2026-12-11), on those numbers: out of order, its area cut** to the standalone budget (about 24K ALMs with x87), D21 whole: the expensive blocks rebuilt leaner, each measured against the budget; if a step shows the DE10-Nano can't be reached, stop and report.
     - **The user's decision (2026-12-12): a larger FPGA.** Asked whether the CPU needs a bigger part to sit comfortably: yes, as specified (the Pentium Pro's widths and clocks, x87 at its latencies), the whole design about 65K ALMs now and perhaps 45-55K after the area work, against the DE10-Nano's 41,910; on an A9-class part it fills about half, leaving the fitter room to duplicate for speed, SignalTap room for the bring-up, and room to grow. **Target: the 5CEFA9F23C7** (Cyclone V E A9: 113,560 ALMs, 1,220 M10Ks, 342 DSPs; speed grade 7 as the DE10-Nano's I7, so the Fmax figures carry over; the GX C9 and GT D9 are the same die, so the board is open among them, chosen at M7), Quartus Lite as before (tools/quartus.sh). The same family and speed: Fmax stays about 75-90 MHz, demo1 about 20-25 fps; more would take a faster family (Quartus Pro). So area is no longer the work: M4c2, M5 (x87) and M6 (system) come first again, and area and Fmax are worked where a fit or a path asks. The block-RAM conversions above stay (they cost nothing and help Fmax).
     - **What the A9's room buys in clocks (2026-12-12, perf on Quake, HPro's sizes as the base: 3.666M clocks a frame; build/perf/size_sweep.txt, build/perf/a9/).** Rename waits on the front end 0.45 clocks a step and on the ROB 0.29; the bus is busy 26%. Smaller: ROB 24 +3.9%, 16 +12%; micro-op queue 8 +2.0%, 6 +9.7%; load queue 8 +1.5%, 6 +6.2%; rename and retire 2 wide +5.1%; the integer queue 8 +1.0%, the memory queue 6 +0.6%, the store queue 8 +0.5%. Larger: data cache 32K -2.7%; both caches 16K -1.9%; an L2 of 256K -3.6%; ROB 48 with the queues to match -3.1%, ROB 64 -6.9%; ROB 48, caches 16K/32K and the L2 together -7.6% (3.387M); with three decoders -9.9% (3.302M). So clocks a frame stay near the Pentium Pro's whatever the room: fps is Fmax's.
     - **Fps against the Pentium Pro and z86 (2026-12-12).** A Pentium Pro 200 gives about 42-45 fps on demo1 (published: 41.9, 44.9; their document was not recorded, and a search on 2026-12-15 found only owners' reports on vogons.org, 45.9 and 47.3 fps with a 256 KB L2, resolution and settings unstated, and DOS Quake's assembly renderer, not D12's C-only binary: a rough figure, not a controlled one), about 4.5M clocks a frame (its 66 MHz bus makes a miss dearer than perf's memory at the core's clock). z86 (an open-source out-of-order x86 on Xilinx UltraScale+, the 4-1-1 decoders, ROB 40, 16K/16K L1 and 512K L2) gives 37.8 fps at 150 MHz on a ZCU104 (about 4.0M clocks a frame), 22.5 on a KV260 with its lite core; its worst-case Fmax is 105-115 MHz. HPro on a Cyclone V: about 22-30 fps at 75-100 MHz. The user keeps the Cyclone V A9 (over the KV260); the board stays open to M7 (Intel's A9-class kit about $1,300; the BeMicro CV A9 has our die, C8, price unknown).
     - **z86 read closer (2026-12-15, its README and blog of 2026-12-02).** v0.2 on the ZCU104: 37.8 fps at 150
       MHz (about 3.97M clocks a frame, on DDR4), 184,958 LUTs, 24 UltraRAMs, worst-case Fmax 104.7 MHz (150 run at
       room temperature). Its edge over us, clock for clock: (1) a 512 KB UltraRAM L2 (10-11 clocks, 4 MSHRs, a
       stride prefetcher) where we go to DDR4 on every miss (our +32% in tb/quake_board); (2) a 64-bit FDIV in
       13-14.5 clocks (radix-128 on three DSPs) where ours takes 38 (14% of D_DrawSpans8's lost slots); (3) a
       2,048-entry BTB, an 8K gshare/tournament and a loop predictor (ours: 512 and 16 bits of history), a 16 KB
       code cache (ours 8 KB), ROB 40 (ours 32). Ours is ahead in its data cache (32 KB) and in timing that closes.
       Decided: the L2 first (M7c), then a faster FDIV (D21 is a ceiling: faster is allowed), then the predictors,
       each measured on tb/quake. Their Quake build (assembly renderer or C) is not stated.
     - **First fit on the A9 (2026-12-12, 13 ns): 44,497 ALMs (39%), 289 M10Ks, 7 DSPs, 34.9 MHz.** The slowest path (28.2 ns): a string's prefixes into the string sequencer's elements a clock, `(4 - first) / batched_size` a divider and `taken * batched_size` a DSP multiply, into the decode's count and the return stack's top. Both are now small tables (`elements_fitting`, `slots`: the values are at most four): 35.2 MHz, the slowest then fetch's turn.
     - **Fetch's turn, side by side (2026-12-12).** The first taken way was found in a chain through the eight ways (each compared with the one chosen so far, whose place was then chosen for the next), and the conditionals before it counted after it: from the BTB's and gshare's RAMs into the history, 26 ns. Now each way's place is compared with every other's at once (`earlier`; `ahead` the lower way first among equals, so one is chosen), the first taken an AND, the history's count from the same compares (strict, as before: fetch's history must stay commit's). 39.4 MHz; the slowest then the decode into the return stack.
     - **The return stack a step an instruction, its decoded push a clock later (2026-12-12).** The decoders' calls and returns moved the top through every micro-op slot up to each one's count (the string sequencer's, late); an instruction has one branch at most, so the stack now moves once an instruction by the decoder's kind (`branch`, a new output), and a call's return address is the aligned instruction's address and length (flops). 48.4 MHz, the slowest still decode (its prediction choosing the redirect's places) into the write of the stack's entries; so the decoded push is written the clock after (`pending`), from flops. Nothing on the right path reads the entry in between (after a redirect that clock refetches; without one the push is an indirect call's that fetch went past, the wrong path behind it until it executes): a bypass was built and a mutant without it survived, so it was dropped. The prediction mutants' anchors brought up to date (three had gone stale): all caught. 1,000 random programs (200 a mode), every directed suite, no instruction slower.
     - **The Yosys flows read the core again (2026-12-12).** Since M3d3/M4c1, Yosys stopped reading the core after sv2v (so neither `make core_fo4` nor a Yosys estimate for the KV260 ran): a flush's `{returns, return_top} <=` (an array in a concatenation: now two assignments), a function reading module signals as its input (`setup_uop`: the setup is now its argument), and a cast of a module signal in a function (`store_data`: bits). rtl/lib/fo4/multiport_ram.sv: the FO4 flow's multiport_ram, each block RAM copy a black box and the live value table as it is. The whole-core run then took the 15 GB machine down (Yosys and ABC with choices on the M4 core): tools/timing.sh now caps their memory (TIMING_MEMORY_GB, 8), so a run past it fails; the device's figures are Vivado's (KV260) from here, FO4 per block where a path asks.
     - **The user's decision (2026-12-12): target the Kria KV260** (AMD/Xilinx, the K26 module's XCK26, Zynq UltraScale+: about 117K LUTs, 144 BRAM36, 64 UltraRAM, 1,248 DSPs, four Cortex-A53s with 4 GB of DDR4), in place of the Cyclone V A9: about EUR 310 with its power pack, cheaper than any A9 board found, and 16 nm, where z86 runs Quake at 150 MHz. The A53s take the HPS's role (the disk image, the keyboard, booting), memory is the PS's DDR4 behind its AXI ports (a miss dearer than perf's: the L2 in UltraRAM, as z86's, is the answer to measure). The risk is fit: the whole design about 85-100K LUTs by the rough rule of 1.5 LUTs an ALM, and z86's full core (185K LUTs) does not fit there (its lite one does, 96K): the first Vivado synthesis of the core decides how much room there is. The flow moves to Vivado (the free edition, its device support to be confirmed at install); Quartus stays for the A9 numbers until then. The paths fixed on the A9 (above, below) are the design's, not the device's, and stand.
   - **M4c1 built (2026-12-11).** *Decided: the front end's state in program order.* A resteer needs the history, the return stack's top and DF as they stood at the branch; fetch's own run ahead of decode, and M4b's per-quarter copies (from before a block) were approximate (a decode redirect lost its block's earlier conditionals and the turning branch's own bit). So the front end keeps the program order's history and top (front_end.sv `order_history`, `order_top`: the commit rule, a bit for each known conditional as predicted, a push or pop for each call or return, through the instructions decoded; restored with fetch's at a flush or resteer), and gives each micro-op its instruction's state with DF (hpro_pkg's `front_state_t`, the micro-op's `front`, 20 bits). A decode redirect now sets fetch's history and top to the order's after the instructions given (exact, and the quarter copies, six arrays, are gone; a turning call's push is written again at its place). *Carried in the micro-op*, not kept in the ROB by tag: the integer queue's 12 entries and two ports' two stages hold it (and the micro-op queue's), against the ROB's 32 entries and two 20-bit 32:1 reads; synthesis drops it from the memory queue, which never reads it. *The resteer* (core.sv): an integer port's write stage gives a branch that went where fetch didn't (a decoder's branch: not a POPF, a string check or a REPE's exit, which redirect at retirement as before), its next address (the port adds the length for a fall-through) and `front_after` its state (the history moved by its actual direction, the push or pop). The oldest such, unless a branch older than it resteered already (`steering`, `steered`: ages from the ROB's head) or a redirect is retiring, restarts the front end the next clock (a flush's clock for its completion's, as perf's recovery 2 models: a mispredict tight behind its retirement gains the one clock; one behind older work gains the refill). Rename waits while steering; the branch's retirement flushes the back end only (`flush_fetch` for the rest), and a flush ends the steering (an older redirect's drops the branch: the front end is flushed then). Coverage over 60 random programs and predict.asm: 1648 resteers, 12 with both ports at once, 194 younger branches refused, 9 older ones taken over a steering one, 10 steered branches dropped by an older redirect, 53 resteers over a pending decode redirect. A mispredicting LFSR loop: 6931 clocks to 6497 (435 mispredicts). *Decided: the return stack's entries at a resteer.* Restoring the top alone leaves fetch's path past the branch free to pop and then push over the entry at the top (a new trained row, `jmp r alternating`: an indirect jump whose BTB target is always the other, its wrong path a RET and then the next copy's CALL: two flushes a copy, not one). Carrying the entry in the micro-op (32 bits, captured in program order at decode: fetch's copy may be overwritten before decode) would repair it always, for about 1,000 flops (the micro-op queue's 12, the integer queue's 12, the ports'), with the core already at 90% of the device's ALMs (M3d: 37,761) and the x87 to come. Decided instead: at a resteer, when commit's copy of the stack stands at the resteer's top, its entry there replaces fetch's (no storage: the entry was pushed by a committed call, as the return address of the function a branch is in is, unless the branch follows its call within a few clocks); measured on the row, 1.42 flushes a copy with the copy's CALL three clocks before the jump, 1.00 when it has committed (the row now puts a multiply in the jump's chain, a call long before its branch). *Checks*: latency.py's trained rows allow a row its designed flushes a copy, and every trained program must refetch at no flush (the testbench counts `flush_fetch`: a steered branch's flush leaves the front end), which catches a resteer by a younger branch and a steered flush that refetches (both cost only clocks). The row is checked at its 20th run: the loop's own JNZ meets new histories until it has sixteen of its own outcomes, and the copies' timing moved its warm-up flush across runs 3 and 4. A test in the resteer's choice (no resteer as a redirect retires) went as redundant, which its surviving mutant showed: a branch's redirect retiring resteered already (and is older), and another's flush refetches in the resteer's clock, first. One mutant stands as near-equivalent: a decode redirect setting fetch's history to the program order's before its clock's instructions, not after (a known conditional decoded with the turning instruction is the difference; decode redirects happen in warm-up, and gshare trains to whichever history fetch uses: the exact one is kept, which a flush's restore agrees with).
   - **M4b built (2026-12-11).** gshare.sv: sixteen 4K x 2 columns, a row read with the block asked for (fetch_block's bits 15:4 xor the history's), a counter kept xor 01 so the RAM's zeros start it weakly not taken (the model's 1). The history (front_end.sv) is read as it stands when a block is asked for (fetch_queue keeps it with the block in flight and each quarter); an arriving block shifts in a zero for each conditional hit before its turn and a one for a conditional turn (fetch_queue's `history_shift`, `history_taken`); each quarter keeps the history from before its block, which a decode redirect restores (as the return stack's top, sharing its `redirecting`), and a flush restores commit's (`architectural_history`: a bit for each committed conditional whose note says fetch knew it). The note carries the history its row was read with and the counter at the branch's last byte (for every instruction: training moves a conditional's counter whether or not it had an entry, as the model's counters); a stale prediction drops the note's hit only. Training writes the oldest committing conditional's counter that moves. *A conditional's taken target at commit*: the integer unit now reports a relative branch's target always, with `fell_through` when not taken; commit adds the length (`commit_fall_through`, once, in the retire-to-commit stage, which the return stack and training share) and keeps `commit_taken`: the integer unit loses an adder; the BTB entry's target is always the taken one. The BTB's head word loses the counter (gshare's). *Checks*: every latency row still meets the P6. The trained rows changed: a taken Jcc's clean run is now its fourth (its first makes the entry; the history takes it from the second; the third's first copies meet a history still filling with them, 16 conditionals long); a new row, a JNZ by history (one way in a run, the other in the next: EBX flipped at each run's start), is predictable only through the history. Each row is now checked twice, a copy costing no flush (3K copies less K) and the run flushing no more than the loop alone (3K less none): mutants showed each measure blind where the other sees (a fetch history that never moves costs a flush a run, which the per-copy difference cancels: the flush restores commit's history, which then carries the run's direction; not-taken conditionals missing from fetch's history cost flushes a copy). Mutants: 17 (the entry-counter one gone with the counter; gshare never trained, a flush keeping fetch's history, conditionals before a turn missing from the history, a history that never moves), all caught.
   - **M4a1 and M4a2 built (2026-12-11).** The branch micro-op carries its prediction (`predicted_taken`; an indirect jump's target in its immediate), its instruction's length (the fall-through, eip + length: one adder on the redirect's target, so a conditional's immediate stays its target, which the BTB needs) and its kind (hpro_pkg's branch_t, the model's kinds; a REPE's exit is none). The decoder predicts as the model's and turns fetch (front_end's `decode_redirect`, registered: the next clock empties fetch, the ring, the aligned instructions and the sequencer's place, the decoded pair is dropped if decode moved, and DF, the prefixes and the known registers keep what the turning instruction left). The return stack (8, circular) is the front end's, a flush restoring the copy commit keeps (core.sv). JMP 5.3, CALL and RET 5.2 each (the decode redirect's clocks); the forward Jcc, JMP r and LOOP wait for the BTB. 60 programs a mode, the directed programs, the strings pass.
   - **M4a3's design (decided 2026-12-11).** *The BTB* (btb.sv): 128 sets of 4 ways in block RAM (a way two words: valid, kind, a two-bit counter, the offset of the branch's last byte, the tag, bits 31:11; and the target), set by the block's bits 10:4, read with the block asked for. An entry belongs to the block holding the branch's last byte. A way is replaced round robin in its set (a two-bit pointer a set, in flops). *Fetch*: as a block arrives, the ways that hit at or after its start (the stream's first byte), and of those the first predicted taken (any kind but a conditional; a conditional by its counter), turn fetch: the target (a return's: the return stack's top) is asked for the clock after (the decision registered, as spec §3 rule 2 asks), the block asked for meanwhile dropped. Each quarter keeps its jump (the offset after the branch, the target, the way, the kind), its start offset, and its ways' hits (the offsets and counters), for the aligner and the decoder. *The return stack at fetch*: a call fetch predicts pushes there (its return address: the block and the offset after it), a return pops; the decoder pushes and pops for the others; each quarter keeps the stack's top from before its block, and a decode redirect restores the top of the turning instruction's quarter (contents above the top are free, so only a wrong path's pop then push can spoil an entry: a prediction, and a flush restores commit's copy). *The aligner* follows a jump: an instruction ending at a quarter's jump goes on at the next quarter's start, once that block is there (a compare of the tail with the next quarter's first byte), with no second after it; an instruction crossing from a quarter with a jump into the next (its bytes would be the target's: a stale or aliased entry) is not given: the front end fetches again from it and clears the entry. *The decoder* takes, for each instruction, whether fetch turned at its end and the entry at its last byte: an instruction with an entry and no turn is predicted not taken (the model predicts by the counter when there is an entry, statically only without), one that turned is predicted taken to the jump's target (an indirect jump's immediate: that target); one that turned but is no branch of the entry's kind and target is a decode redirect to its static prediction, and the entry is cleared. *Training at retirement*, in program order, from the ROB (the branch's kind, length and target: taken is a target other than the fall-through, the model's own test) and what the branch micro-op carried from fetch (hit, way, counter): a taken branch without an entry makes one (a conditional's counter 2: the model's 1, then this taken); a conditional's counter moves; an indirect jump's new target is written; one write a clock (the oldest committing branch that changes something; a clear from decode first): a dropped write only delays training.
   - **M4a3 built (2026-12-11), and what building it changed.** *64 sets of 8 ways, not 128 of 4*: a block's branches share its set (fetch reads one set with the block), and a block of eight two-byte CALL r (the latency loop) thrashed four ways: CALL r; RET stayed at 9.7 clocks. The same 512 entries as the model's, its tag bits 31:10. *An entry is the block of the branch's first byte, not its last*: a branch crossing into the next block cost an extra fetch (its block, then the next, before the turn), CALL; RET 2.29 a clock over the P6's 2. The entry says it crosses, and fetch carries the turn (`carry`): the next block is asked for regardless (it holds the branch's end), the target right after, and the jump is that block's quarter's (`jump_crosses`: its entry is the block before's, for a clear). A carried turn asked for late (the ring full) is asked for when the block is. *`valid` dropped*: an empty way is kind BRANCH_NONE, which frees the bit for `crosses` in the 32-bit head word. *A dropped block in flight holds no room*: fetch's request counted it, and a turn's two blocks then stalled the third. With these every branch row meets the P6 (JMP, Jcc taken, CALL; RET, CALL r; RET, LOOP 2.00 or less; JMP r 1.00, Jcc and JECXZ not taken 0.50), in steady state: `tools/latency.py` now differences 2R iterations from R as well as 3K copies from K, so the first iteration's training cancels, and spaces a taken branch's copies 8 bytes apart (two a block, as code is). Also fixed: M4a2's edit had split the front end's step counter from its `if`, so a multi-clock instruction's step never advanced. *Verification*: `tb/core/predict.asm` (`make core_predict`, 8 buses, in `make test`) trains each wrong turn then takes it: jumps hidden in a MOV's bytes (its end past the jump's, at it, and crossing into the next block, at it and past it), carried CALL and Jcc and a RET ending a block, a conditional that turns, indirect targets that change, a return stack overflowed by recursion and a return address changed on the stack; it reaches the stale clear, the crossing refetch and the carried turn. The random programs now run their body three times (each pass from the prologue's pointers and stack, the data registers, flags and memory carried), so the predictor meets trained branches with other data (a late carry 107 times in 30 programs); CALL ESP runs in the last pass only, as its push writes over its own bytes: code written and run again is M4d's (fetch does not yet see the data cache's dirty lines, and the first attempt failed that way). core_random 60 a mode, core_directed, core_string, core_lock, core_system pass. *Mutants* (build/m3d/mutants_predict.sh): 14, all caught: the aligner's crossing check, a second after a jump, a jump before its target's block; a turn at no branch trusted, an indirect target not carried, an indirect jump that never redirects; a jump a byte late, a carried block dropped, a late carry not turned, a carried call's return address, a dropped block holding room; a decode turn that keeps the return stack, an entry made weakly not taken, training into the wrong set. The last but one and the return stack's first survived the steady-state timings (they cost a flush in a branch's second run, or after a decode turn, which steady state cancels), so the testbench now counts flushes (redirects at retirement, in its summary) and `tools/latency.py` checks trained runs by them (TRAINED: a copy may cost no flush in a taken Jcc's second run, nor in a RET after a decode turn whose wrong path turned at a trained CALL; each copy's CALL committed before the first turn, or its entry isn't there yet). The return stack's mutant first only disabled the turn's restore, and the crossing's (the head's quarter) then restored the same top; it now removes both.

## M5 in steps (planned 2026-12-12)

**Where M5 starts.** The core decodes no x87 instruction: an escape (D8h to DFh) is unknown and stops rename. HSoC's x87 (`~/HSoC/rtl/fpu`, its notes `docs/notes/x87.md`) is one microcoded datapath that runs one instruction at a time: FADD 7 clocks, FMUL 14, FDIV 39, FSQRT 69, FSIN 241 to 279. HPro keeps its ISA exactly, including every flag, the stack faults, the precision and rounding control, the images, and D78 (the eight transcendentals within an ulp). HPro takes HSoC's numerics (the rounding, the operand formats, the transcendentals' reductions and tables), but not its machine.

**What has to be met (D21, Agner's P6 table, `~/hcore/docs/ref/p6-timings-agner.txt`).**
- Simple operations:
  - FADD, FSUB 3, pipelined (1 a clock);
  - FMUL 5 (one every 2 clocks);
  - FDIV 38 at 64-bit precision, 32 at 53-bit, 18 at 24-bit (a power of 2: 9);
  - FSQRT 69, less at lower precision.
- Loads, stores and moves:
  - FLD r, FLD m32/m64, FST, FABS, FLDZ, FCOM, FTST 1;
  - FCHS 2;
  - FILD, FIST 5;
  - FXCH 0 (one micro-op, no port);
  - FNSTSW AX 7.
- Long operations:
  - FLDCW 10;
  - FPREM 23, FPREM1 33, FRNDINT 30, FSCALE 56, FXTRACT 15;
  - FSIN, FCOS 27 to 103, FSINCOS to 130, F2XM1 66, FYL2X 103, FYL2XP1 to 107, FPTAN and FPATAN to 143;
  - FNINIT 13, FNSAVE 141, FRSTOR 72.
- A range is met at its top, as HSoC's clock check meets the i486's.

**Quake's mix** (`build/m5/x87_mix`, the asm trace's frames 5-80): 15.1% of the steps are x87 instructions, about 382K a frame.
- FXCH 21%, FMUL m32 11.5%, FLD m32 11.2%, FADDP 9.4%, FLD ST(i) 6.2%, FMUL ST,ST(i) 5.9%, FILD m32 4.5%, FISTP m32 4.4%, FADD m32 4.2%, FSTP m32 2.7%, FNSTSW AX 2.7%, FSTP ST(i) 2.5%.
- Then FCOM, FSUB, FIMUL m16, the divides (about 2.5% together), FLDCW 0.8% (3,018 a frame), FSIN and FCOS 139 a frame, FSQRT 4 a frame.
- The register forms and m32 dominate, and FXCH most of all. The long operations are rare: they need to be exact, not fast.

**Decided, with reasons:**
- **The stack is resolved at decode** (perf's decode_x87.c, the model the clocks were sized on).
  - The decoders keep the x87 stack's state in program order, as they keep DF:
    - TOP;
    - each slot's value name (eight names, a permutation);
    - which names are empty.
  - A micro-op names its operands by value name, which rename maps as it maps the GPRs.
  - So these change only the decoders' state and a value never moves: FXCH (21% of Quake's x87), FSTP ST(i) (the slot takes ST(0)'s name and the popped one empties), FINCSTP, FDECSTP, FFREE, FNOP. Each gives one micro-op, done at allocation (the P6's FXCH: a ROB entry, no port).
  - Every instruction's last micro-op carries the state after it to the ROB (35 bits). Retirement takes the youngest committing one, as it takes the code lines' head (M4d2), and a flush gives it back to the decoders.
  - Emptiness is known at decode, so a stack fault (overflow or underflow) is known at decode too. Such an instruction takes the long path (below), and no unit checks for it.
  - Two x87 instructions decode in a clock: the second decoder starts from the first's state, as prefixes pass on.
- **A resteer holds the x87 decode, not the state.** A resteer (M4c1) restarts the front end from the branch's state, which a micro-op carries (front_state_t). Adding 35 bits there would cost about 1,000 flops in the queues and ports.
  - Instead, after a resteer the decoders stop at the first x87 instruction until the branch retires: rename waits for that flush anyway ("steering").
  - At the flush they take retirement's state, which is the branch's own.
  - The cost is only on x87 code just past a mispredicted branch, and at most the clocks between the resteer and the branch's retirement.
- **The values live beside the ROB.**
  - An x87 result (80 bits, the register format) goes into an x87 result RAM, 32 entries by ROB tag, written by the x87 port and the load port.
  - The architectural x87 file holds the eight names, written at retirement.
  - An x87 micro-op reads its operands from the RAM by tag, or from the file by name, as an integer micro-op reads the ROB's 32-bit values.
  - The 32-bit RAM stays as it is. An x87 memory micro-op's 32-bit value is its operand's offset, which retirement makes FDP. FIP is the instruction's EIP, and its last micro-op carries FOP.
- **The control word is renamed; the status word is not.**
  - FLDCW (3,018 a frame) is a load into the control word's register, an integer one. Every x87 arithmetic micro-op reads it as its third source, the slot the flags take for an integer micro-op (x87 micro-ops read no flags).
  - The status word's exception flags are sticky: an operation ORs its flags into the old word, which would chain every x87 operation to the one before. So a micro-op's flags, C0 to C3 and its C1 go into its ROB entry, and retirement folds them into the architectural word.
  - FNSTSW AX and FNSTSW m16 wait until every older instruction has retired, then read that word.
  - Measured in perf (a new setting, `status_waits`, an upper bound on waiting for the older x87 instructions alone): 2,520,043 to 2,536,791 clocks a frame, +0.66%.
  - Exact any other way, the flags would chain. FCOM plus FNSTSW AX stays inside the P6's 1 + 7.
- **One x87 queue (6 entries) and one x87 port,** as the spec says. The port has:
  - one-clock operations (moves, constants, FCHS, FABS);
  - the adder (3 clocks: add, subtract, compare, conversions to and from integers, rounding a store's value to m32 or m64);
  - the multiplier (5 clocks, on DSP blocks, pipelined, better than the P6's one in two);
  - the divider and square root (radix-4, iterative, stopping early at lower precision).
  - Two results finishing in the same clock are kept apart at grant by a short reservation of the port's write stage.
  - x87 results wake their consumers (the x87 queue's, and a store's data in the memory queue) through the same wakeup_t.
  - A load wakes x87 consumers early, as it wakes integer ones.
- **The long path is micro-op flows.** The transcendentals, FPREM, FPREM1, FRNDINT, FSCALE, FXTRACT, FBLD, FBSTP and the images are sequences of x87 micro-ops from the sequencer, as the P6's microcode is.
  - They use the pipelined adder and multiplier, plus a micro-op that reads a constant table (HSoC's tables and reductions, D78).
  - HSoC's 241 clocks for FSIN do not meet the P6's 103. With a 5-clock multiply in pipelined Horner steps they can.
  - The rare cases use the same path, as the P6's assists do: a stack fault, an unmasked exception (its #MF comes with M6's events), and later what the units leave out. The unit marks the micro-op; at retirement the instruction is refetched through its exact flow.

**Four steps**, each green before the next (the regression, the directed programs, D21's rows in latency.py, mutants):
1. **M5a: the stack and the moves**, in two parts:
   - **M5a1**: the register forms, with no memory operand: the plumbing, checked by FLD constants moved, exchanged and popped.
   - **M5a2**: the memory forms. The conversions go in the load and store data ports, where the P6 puts them: FST m32 is its store data micro-op, so a store and the load of it stay at 1 + 3. An m64 that is not 4-aligned takes the long path, as the cache gives a dword and the next.
   - Register numbers widened (the eight value names, the x87 temporary, the control word), the stack state at decode, through the ROB and back at a flush, and the resteer hold.
   - The x87 result RAM and file, the x87 queue and port with the one-clock operations, and the formats loaded and stored exactly (m32, m64, m80 into the register format, m80 out).
   - FLD, FST(P) to a register and m80, FXCH, FINCSTP, FDECSTP, FFREE, FNOP, FLDZ and the constants, FCHS, FABS.
   - FLDCW, FNSTCW, FNSTSW, FNINIT, FNCLEX, and FIP, FDP, FOP.
   - The testbench compares the x87 state at every retirement: the registers, TOP, the tags, the control and status words, FIP, FDP, FOP.
   - A stack fault stops rename (as unknown) until M5d.
2. **M5b: the adder and the multiplier.**
   - FADD, FSUB(R), FMUL with every form (register, m32, m64, the integer ones).
   - FCOM, FUCOM, FTST, FXAM; FILD, FIST(P); FST(P) m32/m64 rounding.
   - The precision and rounding control, and the masked exceptions' flags and results.
   - x87 random programs without the long operations.
3. **M5c: the divider and the square root.**
4. **M5d: the long path.**
   - The flows, the constant table, the rare cases refetched through them, and the images.
   - The whole x87 random mode and HSoC's x87 directed programs.
   - A book chapter.
   - **M5a1 built (2026-12-12).** The changes:
     - *Registers*: register_t's number widened to 5 bits. 0-7 the GPRs, 8-9 the temporaries, 10 the control word (an integer register, reset to 037Fh), 11-18 the x87's value names, 19 the x87 temporary (REGISTERS 20). Rename maps them all alike; its third source is the control word for an x87 micro-op that rounds (`reads_control`).
     - *Decode* (x87_decode.sv, in each decoder, the second starting from the first's stack): the micro-op, the stack after it, and its effect at retirement (`x87_effect_t`, on the instruction's last micro-op: the stack, the condition codes set, FIP and FOP, FNCLEX's and FNINIT's actions). A stack fault is unknown (rename stops) until M5d.
     - *No work at a port*: FXCH, FNOP, FINCSTP, FDECSTP, FFREE, FNCLEX and NOP itself are done at allocation (`done_at_allocation`; the ROB marks them done a clock later, so the fields given at allocation are in its RAM when they retire).
     - *Decided: FSTP ST(i) is a move and a pop, not a swap of names.* A swap would leave the popped slot holding ST(i)'s old bits where the x87 leaves ST(0)'s, and FNSAVE stores the empty registers' bits too.
     - *FNSTSW AX* (`KIND_STATUS_WORD`) is done at allocation. It retires only first in its clock; its value is the architectural status word (TOP from the committed stack) merged into EAX, made as it commits; it wakes its consumers then (wakeup_t's `committed`). Nothing has to wait for the head.
     - *The ROB* keeps the x87 results (80 bits) in a RAM of their own: written by the x87 port, read by its two operands and by retirement. Commit writes the x87 file (the names and the temporary), the stack, the status word, FIP and FOP.
     - *The x87 queue* (x87_queue.sv, 6 entries, the memory queue's age matrix) grants the oldest entry whose sources are ready and confirmed: a load's wakeup counts only past its age 2, so no x87 grant is speculative (looked at again in M5a2, when loads feed it).
     - *The x87 port* (x87_port.sv): read, execute, write, with the write stage bypassed at read and at execute. It wakes its consumers as it is granted (one-clock operations), so dependent operations go back to back. Operations: move, FCHS, FABS, and the constants (HSoC's table, each truncated with whether it is inexact and whether it rounds up to nearest; rounded by RC).
     - *The resteer hold* as decided above (`stack_stale`; the back end's flush is `stack_settles`).
   - **M5a1's checks.**
     - The core testbench now compares the x87 state at every whole instruction against the model's FNSAVE image: CW, SW, the tag word (from the core's empty slots and values' classes), FIP, FOP, FDP and ST(0)-ST(7) including the empty registers' bits. FCS and FDS wait for M6's selectors. A broken FCHS fails at its instruction.
     - tb/core/x87_moves.asm covers the constants, every M5a1 form, FNSTSW AX used at once (also in a tight loop), a loop with a mispredicting branch among FXCH, FLD ST(i), FCHS and FSTP ST(i), and a mispredicted branch held from retiring by an older divide whose wrong path changes the stack (FINCSTP, FXCH, FDECSTP) just before the right path's x87 code. `make core_x87` runs tb/core/x87_*.asm on 8 buses, in `make test`.
     - latency.py's x87 rows (clocks an instruction, against the P6): FCHS 1.01 (2), FABS; FCHS 1.01 (1.5), FLD ST; FSTP ST(1) 1.01 (1), FCHS with two FXCH 0.50 (0.67).
     - Mutants (build/m5/mutants_m5a1.sh), each caught by the build, core_x87, random reg-mode programs or core_latency: FXCH moving one name; no hold after a resteer; the decoders' stack not settled by the back end's flush; FNSTSW retiring other than first; FNSTSW waking no one; the constants never rounding up to nearest; done at allocation at once (its fields not yet in the RAM); FSTP ST(i) not popping; FNINIT keeping the tags; no write-stage bypass at read; none at execute. The hold and the wakeup first survived; the test's last two parts were added for them.
     - `make test` and `make core_latency` are green.
   - **M5a2 split (2026-12-12)**, as M5a1 left it: **M5a2a** the loads (FLD m32, FLD m64, FLDCW), **M5a2b** the stores (FST(P) m32 and m64, FNSTCW, FNSTSW m16, with the rounder, M5b's too), **M5a3** m80 and an m64 not 4-aligned (the cache gives a dword and the next: eight bytes from a 4-aligned address). Decisions:
     - *A converted load* (function bit LOAD_CONVERTS; the size says which): an x87 load of m32 or m64 into the register format, exact (a denormal normalized, DE; an SNaN quieted, IE), or FLDCW's control word, its defined bits kept: (m16 & 1F3Fh) | 0040h, as the host's x87 keeps them. One micro-op at the load port's write stage, as on the P6, whose loads convert.
     - *FLD m32's consumers are granted on the load's early wakeup*, as integer consumers are: the x87 queue grants on a ready bit of age 1 and holds the entry a clock (the memory queue's way), and the x87 port is cancelled at read by the load's failure. Its own wakeup at a speculative grant ages its consumers' bits as the integer queue's does. So a load to its x87 consumer is 3 clocks, the P6's. (M5a1's rule that no x87 grant is speculative is dropped.)
     - *ES and B follow the masks*: the host's x87 sets them while an exception flag is set whose mask bit is clear, and FLDCW can raise them. The core keeps the flags and derives ES and B from them and CW wherever the status word is read.
     - *The flags an execution raises* (IE DE ZE OE UE PE, and C1's round-up) go into a flags RAM beside the ROB, written by the ports that raise them (the load port now; the store data and x87 ports with M5a2b and M5b) and ORed into the status word as each micro-op commits.
     - *FDP*: an x87 memory micro-op (the load, or the store's address) of an instruction that is not a control one is marked `data_pointer`; its port writes the operand's offset (the linear address less the segment's base) into an offsets RAM, and FDP takes it as it commits (the youngest such of the clock). A RAM of its own rather than the 32-bit result RAM, which has thirteen reads: a write port there costs thirteen copies.
     - *Not yet*: an unmasked exception's response (the destination kept, #MF at the next waiting instruction) is M5d's; the tests run with the exceptions masked. An x87 m64 load is not forwarded a store's bytes (it waits for the store's write) until M5a2b, which forwards eight-byte stores to eight-byte loads.
   - **M5a2a built (2026-12-12).** FLD m32, FLD m64 (4-aligned) and FLDCW, as decided above:
     - *The load port* converts in its write stage (the exponent rebiased, the integer bit made explicit, a denormal normalized by its fraction's leading zeros: DE, an SNaN quieted: IE) and puts the x87 value on a bypass of its own, into the ROB's x87 RAM (now two writers: the x87 port and the load port). FLDCW's load keeps the control word's defined bits. The bit LOAD_CONVERTS rides the load queue for a retry; `copies()` tells a fast string's copy load from an m64 load (both size 3) in the store queue, the load queue and retirement.
     - *The x87 queue* grants speculatively (the memory queue's held slot), *the x87 port* is cancelled at read by the load's failure, and an x87 grant's wakeup is speculative when it is: FLD m32 to its consumer is 3 clocks (load grant at G, the consumer's at G+3, as an integer load's); the test's loads that miss cancel 33 such grants.
     - *The ROB* keeps `current_ram`s (a multiport_ram whose reads see the edge's writes, current_ram.sv) for the x87 values, the raised flags (taken at retirement only for a micro-op that raises them: `raises_x87`, the RAM's other entries being stale) and the operand offsets (FDP, the load port's; the store address port's with M5a2b).
     - *Commit* ORs each micro-op's raised exceptions into the status word, sets C1 from the instruction's round-up where it writes C1, takes FDP from a `data_pointer` micro-op, and derives ES and B (the testbench now reads the status word as FNSTSW does).
   - **M5a2a's checks.** tb/core/x87_loads.asm (in core_x87): each class of m32 and m64 (and m64 4- but not 8-aligned), the stack filled by loads with FDP from several address forms and a 66h prefix, FLDCW's bits and RC on the constants, ES and B raised by FLDCW, loads that miss with their consumers granted speculatively, a store forwarded to FLD m32, FLD m64 after stores, loads across a line. Mutants (build/m5/mutants_m5a2a.sh): 15 of 16 caught; the survivor (a retry writing its own offset again) is equivalent while every segment's base is 0, and is caught once M6 gives segments bases.
   - **M5a2b's rounder checked first.** build/m5/host/round.c, a C reference of FST m32 and m64 from the register format, agrees with the host's x87 on 3 million values (every class, every RC): *the x87 detects tininess after rounding* (a value just below the smallest normal that rounds up to it raises no UE), *FST raises no DE*, an unsupported value (unnormal, pseudo-infinity, pseudo-NaN) stores the indefinite with IE, and an overflow gives infinity or the largest by RC with C1 set when infinity. The RTL draft (x87_store_convert.sv, built in build/m5/draft against the host by a Verilator harness) agrees on 2 million.
   - **M5a2b built (2026-12-12).** FST(P) m32, FST(P) m64 (4-aligned), FNSTCW and FNSTSW m16:
     - *Decided: a converting store data takes its x87 value as source a and the control word as source b* (its usual integer read). So it needs a third read of the x87 RAM, and no new read of the 32-bit RAM (thirteen reads, each a copy per writer).
     - *The store data port* reads the x87 value as the x87 port reads its operands (the ROB, the file, the x87 port's write stage, the load's), takes it from the x87 port's write stage when its producer was executing at read (so FCHS; FST m32 go back to back), and converts it in its data stage: x87_store_convert.sv, the reference's rules. Its flags go to the flags RAM, whose writers are now the x87 port, the load port and the store data port.
     - *FDP*: the store address port gives an x87 store's segment base; its offset is written a clock later, beside its done.
     - *FNSTSW m16* is the status word micro-op into the temporary (done at allocation, its value made as it commits, its consumers woken then), then a store of it; *FNSTCW* stores CONTROL.
     - *Forwarding of eight bytes*: an eight-byte store's bytes go to an eight-byte x87 load (FLD m64) that it covers; a copy load still takes no store's bytes and a narrower load still waits for an eight-byte store's write. The forwarded data is 64 bits wide. Without it, FST m64 to FLD m64 was 5.5 clocks an instruction against the P6's 2.
   - **M5a2b's checks.** tb/core/x87_stores.asm (in core_x87): FST(P) m32 of values at every rounding edge under every RC, FST m64 of the 64-bit constants, each read back by integer loads; FST after FLD m32, after FCHS and after a missing load; FNSTCW, FNSTSW m16; forwarding of four and eight bytes and the overlaps that wait; stores across a line. latency.py: FSTP m32; FLD m32 and FSTP m64; FLD m64 at 2.00 clocks an instruction, the P6's 2.
     - `make core_x87_convert` (in `make test`) runs x87_store_convert.sv against the host's x87 on a million values (tb/core/x87_store_convert.cpp). Mutants (build/m5/mutants_m5a2b.sh): 13 of 13 caught, tininess before rounding once the test cleared the flags before each value (they are sticky: an earlier store's UE hid it).
   - **M5a3 planned (2026-12-12): m80, and m64 not 4-aligned.** The cache gives a dword and the next (eight bytes from a 4-aligned address), so a ten-byte access, or eight bytes from elsewhere, takes several micro-ops. Decisions:
     - *An x87 memory micro-op's format is a field of its own*, `x87_format_t` in uop_t (none, single, double, the control word, the significand's low or high dword, a double's low or high dword, the sign and exponent's word), in place of M5a2's LOAD_CONVERTS and STORE_CONVERTS bits and the size that chose among them. The 4-bit function code has no room for the pieces, and widening it touches 42 literals.
     - *FLD m80 is two loads and a join*: the significand's eight bytes into the x87 temporary, the sign and exponent's word into the pushed name, and an x87 micro-op (X87_JOIN) putting the first's significand under the second's sign and exponent. That is 3 micro-ops against the P6's 4. Loading the pieces as merges instead (the load port's merge with an x87 base) would need a fourth read of the x87 RAM with its bypasses; the join is a mux in the x87 port. *FSTP m80 is two stores*, the significand's eight bytes and the word, each store data taking its piece of the value: 4 micro-ops against the P6's 6. Both are forms of the existing roles (FORM_LOAD_PRE_OPERATION, FORM_TWO_STORES: the pre and post roles are the second access), so form_t grows to 6 bits (32 forms were full: 128 flops more in the fetch ring). An m80 not 4-aligned takes the assist, as an m64 does. Both copy the bits as they are and raise nothing (the host's x87: SNaNs, the unsupported encodings and the denormals included, build/m5/host/m80.c).
     - *An m64 not 4-aligned takes an assist*, found where its address is made (the load port, the store address port): the micro-op is marked, and at retirement it does not retire. The core flushes and fetches its instruction again, and the first decoder gives it in its long form: FLD m64 as two loads (the low dword into the x87 temporary, the high merged and converted); FST m64 as two stores, each store data converting and taking its half. The aligner gives that instruction alone. Deciding at decode instead would split every m64, and an eight-byte store would then no longer forward to FLD m64 (2 clocks, the P6's). The same assist is M5d's long path for stack faults and unmasked exceptions. On the P6, a load across a cache line costs a similar replay, and Quake's doubles are aligned.
     - Steps: M5a3a the format field (no change in behaviour, `make test` green); M5a3b FLD m80 and FSTP m80 (4-aligned); M5a3c the assist and the long forms (m64 and m80).
   - **M5a3a built (2026-12-12).** uop_t's `x87_format` (hpro_pkg's x87_format_t: none, single, double, the control word) replaces LOAD_CONVERTS, STORE_CONVERTS and the size that chose among them; the load port, the load and store queues and the store data port carry it. No change in behaviour: the x87 programs' clocks are the same, `make test` and `make core_latency` are green.
   - **M5a3b built (2026-12-12).** FLD m80 and FSTP m80 (4-aligned), as decided above: the load port gives m80's pieces as they are (x87_format_t's significand and sign-and-exponent), the x87 port joins them (X87_JOIN), the store data port stores each piece of the value; none raises. tb/core/x87_m80.asm (in core_x87): each class of m80 (the NaNs, the unsupported encodings and the denormals) loaded and stored again, through m64 and back, FSTP m80 forwarded to FLD m80, m80 across a line, FDP. latency.py: FSTP m80; FLD m80 3.00 clocks an instruction against the P6's 3.5, the chain of its micro-ops (Agner gives no latency for either). Mutants (build/m5/mutants_m5a3b.sh): 12 of 12 caught.
   - **M5a3c built (2026-12-12): the assist.** An eight-byte access not 4-aligned (only the x87's: a fast string's are 8-aligned) is found where its address is made: the load port's write stage and the store address port, each marking its done (`assists`). It is always its instruction's first micro-op, so nothing of the instruction has retired when retirement reaches it: retirement stops before it, and the core flushes to its instruction (`assist`, rob.sv; core.sv). The front end keeps `long_form` from that flush until the instruction moves on: the aligner gives the first instruction found but a prefix alone alone, shaped as FORM_ROUTINE (count four), and its decoder gives its long form, of dwords:
     - FLD m64: the low dword into the temporary, then the high dword merged with it and converted (2 micro-ops). *Decided: the merge takes its base from the temporary* (hpro_pkg's merged_register: an x87 load's third source is the temporary, not its destination), so the load port's existing merge carries the low dword and the conversion sees eight bytes, with no new read.
     - FST(P) m64: two stores, each store data converting the value and taking its dword (DOUBLE_LOW, DOUBLE_HIGH), both raising the same flags (4).
     - FLD m80: the significand so into the x87 temporary, then the word and the join (4). FSTP m80: the significand's dwords, then the word in a second clock (6).
     - Found on the way: an x87 load under 66h had the merge bit (the integer forms' narrow load), so it waited on its destination's old value; harmless until a merge base meant something, and now cleared.
   - **M5a3c's checks.** tb/core/x87_assist.asm (in core_x87): FLD m64, FST(P) m64, FLD m80 and FSTP m80 at each offset past a dword, FST m64's rounding flags from the halves, across a line, after a prefix alone, between paired neighbours, in a loop, FDP.
     Mutants (build/m5/mutants_m5a3c.sh): 14 of 14 caught.
   - **M5b split (2026-12-12).** Each unit is built and checked alone against the host's x87 first, as x87_store_convert was (a million operands, every class, each PC and RC, the masked responses and flags), then put in the port:
     - **M5b1**: the adder alone (x87_adder.sv): add and subtract with PC and RC, the classes (zeros, denormals and pseudo-denormals: DE; the unsupported encodings, SNaNs, infinity less infinity: IE; NaN propagation), masked overflow and underflow (tininess after rounding), C1's round-up. `make core_x87_adder`.
     - **M5b2**: the adder in the x87 port (3 clocks, pipelined, the write stage reserved at grant): FADD, FSUB, FSUBR and their popping forms on registers, m32 and m64 (the load into the x87 temporary, then the operation: 2 micro-ops, the P6's 2).
     - **M5b3**: the compares and the integers: FCOM(P)(P), FUCOM(P)(P), FTST, FXAM (the condition codes); FILD, FIST(P), FIADD and the other integer forms.
     - **M5b4**: the multiplier alone, then in the port: FMUL and FIMUL.
     - **M5b5**: x87 random programs without the long operations.
   - **M5b1 built (2026-12-12): the adder alone.** rtl/core/x87_adder.sv (combinational: the port puts its flops in with M5b2): the classes, alignment with three bits and a sticky one, the add, normalization as far as exponent 1, rounding at PC's last bit by RC (hpro_pkg's x87_round_up, now x87_store_convert's too), overflow by RC, tininess after rounding. Two facts from the host: of two NaNs with equal significands the positive one is the result; and PC's reserved 1 rounds as 64 bits. `make core_x87_adder` (in `make test`): 0 of a million pairs differ from the host (and 0 of 5 million once); mutants (build/m5/mutants_adder.sh) 13 of 13 caught.
     - *Found on the way*: `core_x87_convert` (since M5a2b) piped its result through sed, so make saw sed's status and the check could never fail. Both host checks now keep their program's status. M5a2b's converter mutants were caught by the x87 programs, so their result stands.
   - **M5b2 built (2026-12-12): the adder in the port.** FADD, FSUB and FSUBR: D8's ST, ST(i), DC's ST(i), ST (E0 is FSUBR, E8 FSUB), DE's popping forms, and m32 and m64 (FORM_LOAD_OPERATION: the operand loaded into the x87 temporary, then the operation: 2 micro-ops, the P6's 2). FSUBR is X87_SUBTRACT with its operands swapped at decode.
     - *The adder's stages* are flops in x87_adder.sv (`PIPELINED`; the host check builds it combinational): align in the port's execute stage, the sum and its leading zeros a clock later, normalize and round the clock after, then the write stage. A long micro-op (hpro_pkg's x87_long) reads the control word as its third source (PC, RC).
     - *Wakeup*: a long micro-op wakes its consumers from its first execute stage (wakeup_t's x87_long, so never speculatively: its read was not cancelled); they execute as it writes, 3 clocks after it is granted, the P6's FADD latency. The x87 queue wakes at grant only for one-clock micro-ops.
     - *The write stage*: a long micro-op writes two clocks after a one-clock one granted with it, so the queue grants no one-clock micro-op two clocks after a long one (`long_granted`). Long ones go one a clock, the P6's FADD throughput.
     - *FST of a sum*: the port's `finishing` stage (the one that writes next clock: a one-clock micro-op's execute stage or the adder's last) is what the store data port bypasses from.
     - *The assist's long forms* choose load or store by x87_decode's `memory_stores` (FCOM m64 and the like are loads with ModRM's bit 4 set); an operation's m64 gives its operation after the two dwords (3 micro-ops).
   - **M5b2's checks.** tb/core/x87_arith.asm (in core_x87): every form under each PC and RC on sixteen value pairs of every class, chains with one-clock micro-ops between, FST of sums, FADD m32 after the store of its operand, an m64 operand not 4-aligned. latency.py: FADD and FSUBR ST, ST(i) 3.00 (the P6's 3), FADD m32 and FSUB m64 3.00 (3), FADD ST(1), ST with FXCH 1.50 (1.5), FADD; FCHS 1.98 (2.5).
     Mutants (build/m5/mutants_m5b2.sh): 12 of 13 caught, the control word's renaming once the test put FADD straight after FLDCW. The survivor, the adder's second stage kept through a flush, is equivalent: a flush starts the ROB's tags again at 0 and the front end takes clocks to refill, so the stale write lands on an entry not yet allocated, whose done bit allocation clears.
   - **M5b3 split (2026-12-12)**: **M5b3a** the compares and FXAM; **M5b3b** the integers (FILD, FIST(P), the integer arithmetic and compare forms).
   - **M5b3a built (2026-12-12).** FCOM, FCOMP ST(i) (D8 D0-DF, and DC's, the aliases the model defines), m32 and m64; FCOMPP (DE D9); FUCOM, FUCOMP (DD E0-EF), FUCOMPP (DA E9); FTST; FXAM.
     - *Decided: the compares are one-clock micro-ops* (x87_compare.sv in the port's execute stage: an 80-bit magnitude compare and the classes), as the P6's FCOM is 1 clock. The register compares are one group across the escapes in x87_decode (their pops: none, one, or two for FCOMPP and FUCOMPP).
     - *The condition codes*: x87_raised_t gains `condition` ({C3, C2, C1, C0}), which the port writes with the flags; commit sets each code the instruction's effect masks to its decoded value ORed with the computed one (C1 also with the round-up). A compare's C1 is 0; FXAM's is the sign.
     - *FXAM of an empty ST(0)* is no stack fault: the decoder knows it is empty and says so in the micro-op's immediate; the class is 101 and C1 the register's old sign (the x87 keeps the bits).
   - **M5b3a's checks.** tb/core/x87_compare.asm (in core_x87): fourteen values of every class each against each by FCOM, DC's alias, FUCOM, FCOM m32 and m64, FCOMP, FUCOMP, FCOMPP, FUCOMPP; FTST and FXAM of each; FXAM of an empty ST(0) after each sign. latency.py: FCOM 0.98 a clock (the P6's 1); FCOM, FNSTSW AX, AND through EAX 2.33 (2.67).
     Mutants (build/m5/mutants_m5b3a.sh): 13 of 13 caught, FUCOM taken for FCOM once the test put FUCOM first after FNCLEX (behind an FCOM the sticky IE hid it).
   - **M5b3b built (2026-12-12): the integers.** FILD m16, m32, m64; FIST m16, m32; FISTP m16, m32, m64; FIADD, FISUB, FISUBR, FICOM, FICOMP m16 and m32.
     - *One operand per escape pair*: x87_decode's `operand_size` and `operand_format` come from the escape's bits 2:1 (D8/D9 m32, DC/DD m64, DA/DB m32 integer, DE/DF m16 integer; DF /5 and /7 m64 integer), so the load, store, arithmetic and compare forms each serve all four. opcode_form says the same with casez.
     - *X87_FORMAT_INTEGER*, its size the access's: the load port converts it exactly (sign-extended, its magnitude normalized by its leading zeros: one more 64-bit count beside the denormal's); the store data port converts by x87_store_integer.sv (rounded by RC; beyond the format, a NaN, an infinity or unsupported: the integer indefinite, IE alone). Checked against the host on a million values (core_x87_integer, in `test`).
     - *The assist*: FILD m64 not 4-aligned merges as FLD m64 does (a merged integer is a qword); FISTP m64's long form stores the integer's dwords (_LOW, _HIGH; hpro_pkg's x87_dword names an eight-byte format's dword).
   - **M5b3b's checks.** tb/core/x87_integers.asm (in core_x87): FIST and FISTP to each size of sixteen values under each RC, each forwarded to FILD, FISTP m64 and FILD m64 not 4-aligned; FILD of each format's edges and FIADD, FISUB, FISUBR, FICOM, FICOMP by each. latency.py: FISTP; FILD 2.00 a clock for each size (the P6's 5), FIADD m32 and FISUBR m16 3.00 (3), FICOM m32 1.34 (2).
     Mutants (build/m5/mutants_m5b3b.sh, the core's; mutants_integer.sh, x87_store_integer's against the host): 20 of 20, once two survivors were dealt with. A sticky bit lost survived until the host check drew significands with a half and only the last bits below it (0.5 + 2^-64 breaks a tie only by bit 0). Taking a denormal's exponent as 1 survived as no change: its every bit is a fraction's either way, so the module takes the exponent as it is.
   - **M5b4 split (2026-12-12)**: **M5b4a** the multiplier alone, against the host; **M5b4b** it in the port (FMUL in every form, FIMUL), the write-stage reservation and the wakeup made general over the latencies.
   - **M5b4a built (2026-12-12): x87_multiplier.sv, against the host.**
     - *Decided: five stages*, the P6's FMUL latency (5): unpack (the classes, the special results, the product's exponent), multiply over two clocks (the second a flop for the DSP cascade: 64 × 64 bits is twelve of the XCK26's 27 × 18 DSP48E2s, the partial products added in their cascade), normalize (the leading zeros, or a right shift to exponent 1 with sticky), round. Pipelined: one a clock (the P6's one every 2).
     - *Tininess after rounding, the exponent unbounded*, as the host's x87 does (x87_store_convert found it for FST): a result at exponent 0 when normalized is tiny unless rounding it there carries out.
     - *Checked*: core_x87_multiplier (in `test`): 0 of 1M differ (and of 5M once), the products aimed near underflow, overflow and the edge where rounding decides tininess. Its first run found the far right shift clamped at 256, which pushed the product out of the vector and lost its sticky bit (128 keeps every bit below). Mutants (build/m5/mutants_multiplier.sh) 13 of 14; the survivor, tininess's sticky bit, was a redundant term (n << 1 keeps n[0]), now gone.
   - **M5b4b built (2026-12-12): the multiplier in the port.** FMUL in D8's, DC's and DE's register forms, m32 and m64; FIMUL m16 and m32 (x87_decode's arithmetic forms by ModRM's reg: /0 add, /1 multiply, /4 and /5 subtract, /5 with its operands swapped).
     - *Decided: the latencies made general* (hpro_pkg's x87_latency: 1, the adder's 3, the multiplier's 5). A micro-op writes its latency and two clocks after its grant; the x87 queue's `writes` holds the write clocks taken by earlier grants, and grants none whose write meets one. So one micro-op writes a clock, and, each waking its consumers three clocks before it writes (a one-clock one at its grant, the adder in its first stage, the multiplier in its third), one wakes a clock: wakeup_t's one long channel serves both units.
     - *The port's long stages* e2 to e5 carry valid, tag and which unit; the adder's leave after e3, the multiplier's after e5; `finishing` (the store data's bypass) is the one-clock micro-op's e1, the adder's e3 or the multiplier's e5.
     - Pipelined, FMUL goes one a clock (the P6's one every 2); a multiply and an add granted two clocks apart write in the same clock, so the second waits a clock.
   - **M5b4b's checks.** tb/core/x87_multiply.asm (in core_x87): every form under each PC and RC on sixteen value pairs of every class, FIMUL by the FIST of each product, multiplies, adds and one-clock micro-ops dependent and side by side, FST of products, FMUL straight after FLDCW, an m64 operand not 4-aligned. latency.py: FMUL ST, ST(i), FMUL m64, FIMUL m16 5.00 (the P6's 5); FMUL; FADD 4.00 (4); FMUL; FCHS 3.00 (3.5).
     Mutants (build/m5/mutants_m5b4b.sh): 11 of 11 caught.
   - **M5b5 built (2026-12-12): random x87 programs.** random_program.py's `fastx87` mode: the base integer set with a third of the body x87 instructions of the fast path's (every form built so far; no divide, square root, transcendental, image, BCD), at the data pointers' values. The generator follows the stack (TOP and each slot's emptiness), so no instruction faults on the stack (a stack fault stops rename until M5d), and each pass starts from FNINIT. The testbench compares the whole x87 state at every retirement, so the end needs no FNSAVE (M5d's). In core_random's modes.
     - *What the first 300 programs found* (32 failed), each now in a directed test:
       - FCOMPP (DE D9) was decoded as the unordered compare: only DA E9 (FUCOMPP) and DD (FUCOM, FUCOMP) are. x87_compare.asm missed it because a FUCOM before it had set IE (sticky); FCOMPP and FUCOMPP of each pair now come first after FNCLEX.
       - FFREE clears C1 (the host's x87; C3, C2, C0 kept: build/m5/host/ffree.c). x87_moves.asm sets C1 before an FFREE.
       - *A denormal memory operand raises DE, but not beside a NaN* (the host's: FSUB m64 of a denormal with a QNaN in ST(0) raises none, beside zero or infinity it does). The load raised DE as it converted, before the operation saw the other operand. *Decided*: an operation's operand load has its own format (X87_FORMAT_SINGLE_OPERAND, _DOUBLE_OPERAND), converted the same but raising no DE; the operation micro-op carries that format, and the port finds the denormal from it (converted, a single below 2^-126 has an exponent field below 3F81h, a double below 2^-1022 below 3C01h) and hands it to the unit, which raises DE in its own order (after NaNs and the unsupported, as the x87 checks). No plumbing: the format already runs through the load queue's retry. x87_arith.asm has m32 and m64 denormals beside each class.
     - *The directed tests' blind spot*: tb/core compares once a clock, so an instruction's flags cleared by an FNCLEX retiring in the same clock are never seen; the FCOMPP and FFREE cases first survived their mutants so. Each such case now keeps its status word in memory (FNSTSW m16, compared at the end). Mutants (build/m5/mutants_m5b5.sh, each fix undone): 7 of 7 once the status words were kept, and the single's largest denormal and smallest normal added.
   - **M5c planned (2026-12-12): the divider and the square root.** To meet: FDIV 38 at PC 64, 32 at 53, 18 at 24, 9 by a power of 2; FSQRT 69.
     - *Decided: a radix-4 restoring digit recurrence, one unit for both.* Each clock subtracts three candidates from the partial remainder in parallel and keeps the largest digit whose difference is not negative: one carry chain a clock, no SRT tables, no redundant digits to convert. Division's candidates are D, 2D, 3D (3D made once); the root's are 8Q+1, 16Q+4, 24Q+9 for Q the root so far, from registers holding 3Q, 3Q+1 and 3Q+2, which each step updates by bit selection alone (no adder beside the subtracts).
     - *The first bit in the setup*: the dividend prescaled into [D, 2D) (the root's radicand into [1, 4)), the quotient's integer bit is 1 and its remainder the start; then 32, 27 or 12 digits by PC (65, 55, 25 bits: the precision, a guard bit, the remainder's sticky). Latency: unpack, setup, the digits, normalize, round: 36, 31, 16 clocks (the P6's 38, 32, 18). A divisor whose significand is 1.0 skips the digits (the P6's 9 for a power of 2); the special operands too.
     - *Its write*: its latency is known only once the control word is read (the PC), so the queue cannot reserve its write at grant. The divider claims its write clock seven clocks ahead (the longest grant-to-write, the multiplier's): every grant after sees the claim in `writes`, every grant before writes earlier. So its shortest latency is 7. It wakes its consumers three clocks before it writes, as the others, and it takes one micro-op at a time: the queue grants no divide while one is in the port.
     - *Rounding shared*: the multiplier's normalize (to exponent 1 at least, sticky) and round (PC, RC, tininess after rounding, overflow) become x87_normalize.sv and x87_round.sv, for both.
     - **M5c1**: x87_divider.sv alone, against the host (FDIV and FSQRT). **M5c2**: in the port; FDIV, FDIVR, FDIVP, FDIVRP, m32, m64, FIDIV, FIDIVR, FSQRT.
   - **M5c1 built (2026-12-12): x87_divider.sv, against the host.** As planned: unpack, setup, 32/27/12 radix-4 digits, normalize, round; 36, 31, 16 clocks from grant to a consumer, 8 for a special or a divisor of significand 1.0. The multiplier's normalize and round are now x87_normalize.sv and x87_round.sv, shared (the multiplier's host check unchanged: 0 of 1M).
     - *A host fact*: a finite number over zero raises ZE alone, no DE even for a denormal dividend (infinity or zero over a denormal does raise DE).
     - *Checked*: core_x87_divider (in `test`): 0 of 1M divides and roots differ (and of 5M once), every PC and RC, the quotients aimed near underflow and overflow, divisors of significand 1.0; each finishes at its planned clock with the claim six clocks before and the wakeup two. Mutants (build/m5/mutants_divider.sh) 14 of 14, once the harness expected each micro-op's exact clocks (it had taken either count, so a power of 2 on the long path passed).
   - **M5c2 built (2026-12-12): the divider in the port.** X87_DIVIDE and X87_SQUARE_ROOT (`x87_iterative`, long: woken by the port); FDIV and FDIVR in every form (D8 /6 /7, DC's register forms swapped, DE's popping ones, m32, m64), FIDIV and FIDIVR (m16, m32), FSQRT (D9 FA).
     - *The queue* grants a divide or root only while the divider is free (`divider_busy`), and reserves nothing for it: the divider's claim, seven clocks ahead, enters `writes` as its fifth bit and shifts down with the rest.
     - *Decided: a divide is granted two clocks before the divider frees*, in the clock before the running one finishes: its read comes in the finishing clock and its start the clock after. Freed only once it had finished, a chain of divides took two clocks more each (38 at PC 64, 33 at 53: over the P6's 32).
     - *Checked*: tb/core/x87_divide.asm (in core_x87): every form under each PC and RC on sixteen value pairs (zero over zero, infinity over infinity, a denormal over zero, the short path, negative radicands, ties by PC, NaNs, unnormals), the status word kept in memory beside each; divides behind each other and beside adds and multiplies; FDIV after FLDCW; an m64 not 4-aligned; a divide flushed on a mispredicted path. fastx87 random programs now divide and take roots: 300 seeds pass. latency.py: FDIV 36.00 at PC 64, 31.00 at 53, 16.00 at 24 (the P6's 38, 32, 18); FDIV m64 36 (38); by 1.0 8 (9); FSQRT 36 (69). Mutants (build/m5/mutants_m5c2.sh) 14 of 15: the survivor, FSQRT of an empty ST(0) taken as no stack fault, waits for M5d, which builds the stack faults (rename stops on one until then) and tests each form's.
   - **M5d planned (2026-12-12): the long path, in five steps.** What the ISA still lacks: the stack faults; the unmasked exceptions' responses; FRNDINT, FSCALE, FXTRACT, FPREM, FPREM1; the eight transcendentals (D78: within an ulp of the host's); FBLD and FBSTP; FNSTENV, FLDENV, FNSAVE, FRSTOR (32- and 16-bit). D21's figures: Agner's latencies where he gives them (FSIN, FCOS 27-103; FSINCOS 29-130; F2XM1 66; FYL2X 103; FYL2XP1 98-107; FPTAN 13-143; FPATAN 44-143), else his micro-op counts at three a clock (M3's rule): FPREM 23 (7.7 clocks), FPREM1 33 (11), FRNDINT 30 (10), FSCALE 56 (18.7), FXTRACT 15 (5), FBLD 38 (12.7), FBSTP 165 (55), FNSAVE 141 (47), FRSTOR 72 (24).
     - **M5d1: the exceptions' responses**, the stack faults with them. **M5d2: the long unit** in the x87 port and its first flows (FRNDINT, FSCALE, FXTRACT, FPREM, FPREM1, FBLD, FBSTP). **M5d3: the transcendentals.** **M5d4: the images.** **M5d5: the whole x87 random mode, HSoC's x87 directed programs, the book's chapter.**
     - *Host facts* (build/m5/host/unmasked.c: each case's state taken by FNSAVE, which does not wait): with IE, ZE or DE unmasked, the destination is kept, nothing is pushed or popped, and a store is not made, yet the condition codes are set (a compare's C3 C2 C0, a stack fault's C1: 1 for an overflow, 0 for an underflow), with the flags and ES; except FLD m32 or m64 of a denormal, which loads it with DE unmasked. With OE or UE unmasked, a register takes the rounded value with its exponent wrapped by 24576 (down for an overflow, up for an underflow) and is popped as usual (PE beside when inexact); a store is not made and nothing is popped, and its flag comes alone (no PE). PE unmasked changes nothing but ES. A masked stack fault writes the indefinite where the instruction writes (a store stores it in its format; FST ST(i) leaves ST(0) empty; FXCH makes each empty one the indefinite before exchanging), with IE and SF; an unmasked one is the response above.
     - *Decided: the units compute the unmasked results, retirement makes the response.* The x87 port reads the control word with every micro-op that rounds, so the units know OM and UM and give the wrapped value (M5d1a). Whether a response keeps the destination is retirement's: it has the architectural control word, and the flags each micro-op raised. A kept destination means its value and the stack's change are not committed, a store is dropped from the store queue, and everything younger is flushed (it read the new value, and was decoded on the new stack). Unmasked exceptions are rare (Quake masks them all), so the flush costs nothing that counts. #MF at the next waiting instruction is M6's (its events); until then a test clears ES with FNCLEX first.
     - *Decided: a stack fault takes the assist*, its emptiness known at decode (x87_decode's `faults`). It decodes first as one micro-op that takes the assist, so the common case's forms and counts stay as they are; retirement then flushes before it, and the instruction comes again as FORM_ROUTINE, in its fault form: its load first (into the temporary, for FDP), then X87_STACK_FAULT (one clock: the indefinite, IE, SF, the condition codes 111 with C1 an overflow's) written where the instruction writes (FXCH of two empty registers: both), then a store's data from the x87 temporary (eight bytes in two dwords, ten in two clocks). Stack faults are rare (Quake's code has none), and the flush costs about twelve clocks.
     - *Decided: the response keeps at retirement*: the ROB keeps the control word's masks as retirement leaves them (`retired_masks`, from each micro-op writing CONTROL, in its group too), and a micro-op's unmasked flags keep its instruction: IE, DE or ZE; a load's IE alone (FLD m32 or m64 of a denormal loads it); a store's data's IE, OE or UE. That and the rest of its instruction retire `retire_kept`: commit writes their flags, condition codes and SF but no value, no change of the stack, and no store (the flush drops them), and the instruction refetches the next, as a code write's does.
   - **M5d1a built (2026-12-12): the units' unmasked results.** x87_round, the adder, and through them the multiplier and divider take OM and UM: OE unmasked gives the rounded value, its exponent down 24576; UE unmasked normalizes fully (x87_normalize's `bounded` off), a tiny result raising UE even when exact, its exponent up 24576. Tininess is after rounding, the exponent unbounded, both ways. The store conversion raises OE or UE alone when unmasked.
     - *Found by the new edge cases*: the adder judged a masked tiny result by its denormalized rounding, so the smallest normal less a little, which carries into the normal there but not at the precision with the exponent unbounded, raised no UE (the host raises it). Its harness's edge cases had never reached it (their operand was an unnormal). The adder now judges as x87_round does.
     - *Checked*: core_x87_adder, core_x87_multiplier, core_x87_divider, core_x87_convert (OE and UE unmasked a quarter of the time each, the results read through FNSAVE; edge cases at the smallest normal for the adder and multiplier): 0 of 1M differ each. Mutants (build/m5/mutants_wrap*.sh) 15 of 15, after a redundant term in the adder's `carries` was taken out.
   - **M5d1b built (2026-12-12): the stack faults and the responses.** As decided above: x87_decode's `faults`, `fault_operation` (written where the instruction writes, its slot no longer empty; C1 set for a push onto a full stack) and `fault_second` (FXCH of two empty); the decoder's assist micro-op and fault form; the ROB's `assists` from allocation, `retired_masks`, the keep rule and `retire_kept`; commit skipping a kept instruction's value, stack and stores, and setting SF.
     - *Checked*: tb/core/x87_faults.asm (in core_x87): every stack fault (the arithmetic and compares in register and memory forms, FCHS, FSQRT, FTST, FLD ST(i), the constants, FLD and FILD of each size onto a full stack, the stores of each size and FST(P) ST(i) of an empty ST(0), FXCH of one and of two empty registers, m64s not 4-aligned), masked then with IM unmasked, each pass's stores kept apart; the units' unmasked responses (IE, ZE, DE kept; a load's DE loaded; OE and UE wrapped in a register, a store kept; PE; FLDCW just before). `make test` and core_latency pass. Mutants (build/m5/mutants_m5d1*.sh) 19 of 19 and M5c2's survivor (FSQRT of an empty ST(0)) now caught; four had survived at first: two because the test reused one pass's stores in the next and its FXCH of two empty found registers already the indefinite (both fixed); one a redundant reset of the keep at an instruction's end (its refetch's flush clears it: taken out); and one that can't be caught yet, an m16 operand read as a dword.
     - *For M6*: a faulting load's read only feeds FDP, so its size shows only through an address fault, which comes with M6. The fault form reads an m16 as a word, but an m64 or m80 only as its low dword. M6 must read the whole operand (a page or limit fault on its far bytes comes before the stack fault's response), and test it at a page's end.
   - **M5d2 planned (2026-12-12): the long operations.** M5d2a: FPREM and FPREM1 in the divider; M5d2b: the long unit (FRNDINT, FSCALE, FXTRACT); M5d2c: FBLD, FBSTP.
     - *Decided: D21 for FPREM and FPREM1, where Agner gives micro-ops alone (23, 33) and no source gives a latency* (InstLatX86's P6 dumps time neither). The P6 makes a remainder's quotient bits in its one divider, whose own times Agner gives: 18 clocks to 24 bits, 32 to 53, 38 to 64. So the P6's FPREM, which needs D + 1 bits (D the exponents' difference; a partial reduction's 33 to 64), takes at least the divide that makes them, and at least its micro-ops at three a clock. The target is the larger of the two: 7.7 clocks (FPREM1 11) for D below 0, else the divide of those bits (18, 32 or 38). HPro's radix-4 remainder takes D / 2 + 7 or so: below each. FRNDINT, FSCALE, FXTRACT, FBLD and FBSTP keep their micro-ops at three a clock, which the long unit reaches.
     - *Decided: the divider's four operations are one function*, X87_DIVIDER, the immediate naming which (x87_divider_operation_t: the quotient, the root, the remainder, the remainder to nearest). The 4-bit function_code had one value left, and M5d2 and M5d3 need about ten. The long unit takes one function the same way.
     - *Host facts* (build/m5/host/prem.c, prem_keep.c, prem_fault.c): a NaN result (an operand's, or the indefinite of x rem 0, infinity rem y, an unsupported encoding) clears C2 and C1 and keeps C3 and C0 (HSoC's PREM_KEEP). Zero rem y and x rem infinity give x with 0000. A partial reduction (D at least 64: N = 32 + D mod 32, HSoC's) writes C2 alone. Otherwise C0, C3, C1 are the quotient's bits 2, 1, 0. x rem 0 and infinity rem y raise IE alone (no ZE). FPREM1 with D = -1 rounds too: 0.75 rem 1 is -0.25, C1 1. A pseudo-denormal x by infinity comes back at exponent 1, and a zero remainder raises no UE even with UM unmasked. A stack fault of FPREM (ST(1) empty) writes 0000; only a compare's writes 111.
   - **M5d2a built (2026-12-12): FPREM and FPREM1, in the divider.** The divider's remainder: N + 1 quotient bits (N the exponents' difference D, a partial reduction's 32 + D mod 32, -1 below D 0), the first at the setup against 2D (the dividend halved when N is odd), then (N + 1) / 2 radix-4 digits on the divide's candidates, then FPREM1's adjustment (D from -1 to 63: above half the divisor, or at half with the quotient odd: the divisor less it, the sign flipped, the quotient one more). The residue goes through normalize and round exactly (at 64 bits; a zero bypasses them). X87_DIVIDER takes the immediate's operation; x87_raised_t gains `codes_kept` (C3 and C0 kept, read by commit); the stack fault's 111 is a compare's alone (the fault micro-op's immediate bit 1).
     - *Decided: a remainder claims its write at its start* as well, from the micro-op alone (no path from the operands into the queue), so one of three steps or fewer (D below 6) writes 6 clocks after its start: 7 to a consumer, under D below 0's 7.7. A longer one claims again seven clocks ahead, and the start's slot goes unused.
     - *Checked*: core_x87_divider (now the remainders too, the host's codes preset to 1101 so a kept code shows): 0 of 1M; tb/core/x87_remainder.asm (in core_x87: every class, D -2 to 64, ties, the partial reductions looped by FNSTSW, SAHF, JP over 260 and 520 reductions, behind a divide, an empty ST(1), a flushed FPREM) on 8 buses; 300 fastx87 seeds with FPREM and FPREM1 (which found the kept codes: the model is the host's x87); latency.py: FPREM below D 0 7 (7.7), FPREM1 7 (11), at D 20 with an FADD 17 and 18 (21), at D 61 38 and 38.6 (41). `make test` passes. Mutants (build/m5/mutants_m5d2a.sh) 23 of 23.
   - **M5d2b built (2026-12-12): FRNDINT, FSCALE, FXTRACT: the exponent unit.** x87_exponent.sv, three pipelined clocks in the adder's stages (X87_EXPONENT, the immediate's x87_exponent_operation_t): FRNDINT drops a's bits below the binary point and adds one at its last when RC rounds away (below 1: 0 or 1; PE, C1); FSCALE moves a's exponent by b truncated (held at 2^16 beyond), then normalizes and rounds it at 64 bits; FXTRACT is two micro-ops (FORM_OPERATION_POST: the significand into the pushed name first, then the exponent into ST(0)'s, so both read the old value), `second_operation` from x87_decode. A stack fault's second register (`written_second`) now serves FXTRACT as well as FXCH.
     - *Decided: a pipelined unit of the adder's latency*, not the iterative long unit: FXTRACT's 5 clocks (15 micro-ops) leave no room for an iterative unit's seven-clock claim, and the three need no loop. FBLD, FBSTP and the transcendentals take the iterative one.
     - *Host facts* (core_x87_exponent's mismatches): FSCALE ignores PC (rounds at 64 bits) and so does FRNDINT; scaling by zero returns a as it is (a denormal raises no UE even with UM unmasked), a pseudo-denormal at exponent 1; beyond even the wrapped range (OE or UE unmasked: a scale past 2^±24576 of it) the result is infinity with OE, PE and C1, or zero with UE and PE, whatever RC (build/m5/host/wrap_far.c; the multiplier's and divider's extremes stay inside it).
     - *Checked*: core_x87_exponent (in `test`): 0 of 1M (and 5M) against the host; tb/core/x87_exponent.asm (in core_x87: every class under each RC, the unmasked wraps and beyond, a chain through all three, each stack fault, FXTRACT onto a full stack) on 8 buses; 300 fastx87 seeds with the three; latency.py: FRNDINT 3 (10), FSCALE 3 (18.7), FXTRACT with FSTP ST(0) 5 (5.33). Mutants (build/m5/mutants_m5d2b.sh) 21 of 22, once the harness's b had its sign cleared each case (it had kept a sign set once, so no b beyond 2^16 was positive and nothing scaled past the overflow's wrap: the mutant dropping that response survived, and fixing the harness showed the host's infinity whatever RC). The survivor, FRNDINT's special from 2^64 rather than 2^63, is equivalent: at 2^63 no bit is below the binary point.
   - **M5d2c built (2026-12-12): FBLD and FBSTP: the BCD unit.** x87_bcd.sv (X87_BCD, the immediate's x87_bcd_operation_t), beside the divider in the port's iterative slot: one micro-op at a time in the two (`iterative_busy`), its write claimed seven clocks ahead (`iterative_claim`), its consumers woken three ahead. FBLD loads as FLD m80 (the significand's eight bytes into the x87 temporary, the word into the pushed name) and converts in the join's place: three digits a clock (the integer × 1000 and the next three's value; a digit A to F counts its value, as the host's), 6 steps, then normalized. FBSTP converts ST(0) into the x87 temporary, rounded by RC (x87_store_integer.sv's PE and C1), by the double dabble two bits a clock (30 steps), then stores it as FSTP m80 (a new form, FORM_OPERATION_TWO_STORES: the operation and FSTP m80's four); a NaN, an infinity, an unsupported value or one past 10^18 - 1 stores the BCD indefinite (the register indefinite's bits) with IE alone, after the least steps. The decoder's `m80` is now the significand's format (DF /4 and /6 among them), and FBSTP's assist long form is a stack fault's m80 store's, its operation first (`leading`).
     - *Decided: a unit of its own in the iterative slot*, not a general long unit: the conversions' datapaths (a × 1000 accumulate, an 18-digit dabble) share nothing with the divider's or the transcendentals', and one slot keeps a single claim and wakeup for all of them.
     - *Commit carries C1 through an instruction*: the condition codes come from its last micro-op, but FBSTP's rounding is its first's (its stores after). `committed_rounded_up` gathers the round-ups of the instruction's micro-ops as they commit, as the exception flags are, and its last takes it; a flush clears it (an assist's instruction runs again; M6's faults will need it).
     - *Host facts* (build/m5/host/bcd.c): FBLD takes digits A to F at their values (FF is 165) and ignores the sign byte's other bits, raising nothing; FBSTP of a denormal raises PE alone (no DE), of -0 stores -0, and of 10^18 - 0.5 rounded to 10^18 stores the indefinite with IE alone.
     - *Checked*: core_x87_bcd (in `test`): 0 of 1M (and 5M) against the host, with the clocks (FBLD 9 from its start to finishing, FBSTP 33, its indefinite 7; from 2026-12-13 10, 34 and 34: below, the paths over 7.5 ns); tb/core/x87_bcd.asm (in core_x87: FBLD of every kind of digits, FBSTP of every class under each RC, IE unmasked, both not 4-aligned with C1 from the long form, back to back with a divide, the stack faults) on 8 buses; 300 fastx87 seeds with both; latency.py: FBLD with FSTP ST(0) 11 (13), FBSTP with FLD ST(0) 34 (55.3), their chain through memory 24.5 a pair (33.85). Mutants (build/m5/mutants_m5d2c.sh) 23 of 24; the survivor, the round-up kept past a flush, is equivalent until M6: an assist's instruction runs again and rounds as it did. M6 must catch it (an interrupt or a fault between an assist and its refetch).
   - **M5d3 planned (2026-12-12): the transcendentals.** FSIN, FCOS, FSINCOS, FPTAN, FPATAN, F2XM1, FYL2X, FYL2XP1, within an ulp of the host's (D78).
     - *Decided: D21 for the transcendentals is per operand, and the Pentium Pro's measured figures set it where they exist.* Agner gives ranges (FSIN, FCOS 27-103; FSINCOS 29-130; FPTAN 13-143; FPATAN 44-143) and single figures (F2XM1 66, FYL2X 103, FYL2XP1 98-107). InstLatX86's Pentium Pro dump (GenuineIntel0000617_P6, and the same figures on six later P6 models) times FSIN and FCOS by operand: FSIN 0.0 28 clocks; with an FADD after it, 1.0 102, pi/4 102, pi/8 97, pi/2 89.5, and pi/16, pi/32, pi, 2pi, 4pi 85; FCOS 0.0 25, 1.0 98, pi/4 98, pi/8 104, pi/2 87, 0.739 105 (104 with the FADD), the multiples of pi 92. So Agner's low end is the zero operand's, and no general operand comes near it. The targets: FSIN and FCOS of zero 22 (FCOS's 25 less the FADD's 3), of any other operand 82 (the least general figure, 85, less the FADD). The six InstLat does not time keep Agner's figures, read the same way: FSINCOS and FPTAN of zero 29 and 13, of any other operand 82 (each does at least FSIN's work: Agner's micro-ops, 18-110 and 21-102 against FSIN's 17-97); FPATAN 44 for every operand (no data says its low end is a trivial operand's, so it binds all); F2XM1 66, FYL2X 103, FYL2XP1 98 for every operand. These bind every reduction too: |x| up to 2^63 within 82.
     - *Decided: a transcendental unit of its own in the iterative slot.* A flow of the port's micro-ops can't reach these targets. A Horner step through the multiplier and adder is 8 clocks, and FSIN's series alone is five of them. The unit keeps HSoC's method (D78's accuracy: a table point and a short series in the rest, 72-bit fixed-point products and sums, the sticky bit kept) and makes the parallel parts parallel: sin t and cos t at once, the series by Estrin's scheme, finer tables so the series are short, and FPATAN's quotient without a long division. Its design comes next, with a unit harness against the host within an ulp, and the core's check accepting an ulp (and C1 by its rounding) on these eight, copying the core's value into the model as HSoC's testbench does.
     - *The unit's arithmetic* (prototyped in C against quadmath: build/m5/host/trig_model.c). Fixed point with its lsb 2^-82; tables every 2^-9 (S_k = sin k/512, C_k = cos k/512, and the others' alike), 82 bits each, made by quadmath. FSIN and FCOS of a in [0, pi/4]: k = a rounded to 2^-9, t = a - k/512 (|t| <= 2^-10, exact), u = t^2, q_s = -1/6 + u/120, q_c = -1/2 + u/24; sin a = S + X + X u q_s + S u q_c, cos a = C + C u q_c - Y - Y u q_s (X = C t, Y = S t). At k = 0 t's significand stands in t's place (S 0, C 1) and the sine is scaled by t's exponent, so a tiny a keeps its relative accuracy. Within 0.022 ulp of the truth before rounding (2M cases). The host's FSIN and FCOS are within 0.67 ulp of the truth by its 66-bit pi/2 (build/m5/host/trig_host.c), so the unit, rounded, is within an ulp of the host. Its chain is three multiplies deep (u and X; X u and S u; the q terms) and two sums.
     - *The reduction*: x = q P + r by P, the x87's pi/2 truncated to 66 bits, q to nearest. It is exact: r's bits are all above 2^-66, and no x is a tie (P's lowest bit is odd). It is made without a long division: q from x times 1/P (to 140 bits) is right within one, then r = x - q P exactly (a 63 by 66 product), and one correction step. That is two multiplies and a sum, about 10 clocks for any |x| < 2^63 (|x| >= 2^63: C2 = 1, ST(0) as it was).
     - *Divisions*: FPTAN as sin a / cos a (cot: cos a / sin a in an odd quadrant) and FPATAN's w = (p - c q)/(q + c p), c = k/512 from an 11-bit quotient by a reciprocal table. Both by Goldschmidt in the unit's multiplier: a 2^11-entry reciprocal seed, then N R (1 + e + e^2 + e^3 + e^4) with e = 1 - D R. FPATAN's arctangent of w is w (1 - v/3 + v^2/5 - v^3/7), v = w^2, plus A_k. F2XM1 is E_k + (1 + E_k)(2^t - 1), and FYL2X and FYL2XP1 are log2 c + ln(1 + z)/ln 2 with z = (m - c) / c by a 1/c table (no division). All are series of five to eight terms in |t| <= 2^-10.
     - *Steps*: M5d3a, the unit with the reduction, FSIN, FCOS, FSINCOS (its second result held for a second micro-op, as the integer divider's remainder), and the core's ulp check; M5d3b, FPTAN; M5d3c, FPATAN; M5d3d, F2XM1, FYL2X, FYL2XP1.
   - **M5d3a built (2026-12-12): FSIN, FCOS, FSINCOS: the transcendental unit.** x87_transcendental.sv (X87_TRANSCENDENTAL, the immediate's x87_transcendental_operation_t), the iterative slot's third unit, with its tables in rtl/core/x87_tables.svh (written by tools/x87_tables.c; `make x87_tables` checks they match) and its products in x87_fixed_multiply.sv (three stages). As planned; where this differs from the entries above, this stands. *The reduction* takes q from the significand times 1/P to 72 bits, both truncated: below 2^63 the product is short of x/P by under 2^-9, so q is x/P's floor or one less, r = x - qP (fixed point, lsb 2^-65) lies in [0, P (1 + 2^-9)), and one step down brings it within P/2 (a mutant found the planned rounding of q, and a step up, redundant); 10 clocks for any |x| < 2^63; |x| below P/2 is a itself. *The evaluation* is the planned sums, six multipliers wide, three products deep; normalized, rounded once at 64 bits by RC (PC ignored, PE always, C1 the round-up): 23 clocks from the start for every general operand, 7 for a special. *FSINCOS* is two micro-ops, each through the unit (the cosine pushed, then the sine into ST(0)'s register), not one with its second result held: 48 clocks the pair, within 82 without a second output path. Its C1 is the cosine's round-up (the host's, build/m5/host/sincos_c1.c: FCOS's C1 in 99.9% of cases, FSIN's in 63%), so the sine runs as TRANSCENDENTAL_SINCOS_SINE, which raises no round-up. *Out of range* (|x| >= 2^63) raises a new bit of x87_raised_t, `unchanged`: C2, and the ROB keeps the instruction as an unmasked exception's (no value, no push). FCHS and FABS are now one function, X87_SIGN (the immediate's bit 0 clears the sign), to give the unit a function code.
     - *Host facts* (build/m5/host/trig_*.c): PC ignored, RC honored, C1 the round-up, C3 and C0 kept, C2 written; |x| >= 2^63: C2 alone, ST(0) as it was, FSINCOS pushes nothing; a tiny normal x gives x with PE alone (no UE, unmasked or not); a denormal: FSIN x with DE, UE, PE, FCOS 1 with DE, PE; a pseudo-denormal's sine its value at exponent 1 with DE, PE; zeros: FSIN itself, FCOS 1, no flags; infinities and unnormals IE and the indefinite; an SNaN IE, quieted; a QNaN itself.
     - *The checks against the truth* (tb/core/x87_truth.h, both benches): the function of x reduced exactly by P in quadmath; a general result must be the truth rounded by RC, the truth taken within 0.03 ulp (the unit's 0.022 before rounding), and C1 that rounding's direction where the 0.03 leaves it one way and the result is clear of the truth by more (else the host's C1 is its own error's: a tiny x's sine is x with C1 0). An ulp of the host's alone let a wrong RC and a wrong C1 through (mutants), and the copy of C1 hid FSINCOS's.
     - *The core's check* (tb.cpp): a transcendental's results are accepted within an ulp of the model's, checked against the truth (but a stack fault's), and copied into the model with the core's C1 (HSoC's testbench copies them so), unless it was kept.
     - *Found on the way*, each fixed: an m32 or m64 operand's SNaN was quieted by its load, so the operation chose between two QNaNs by the wrong significand (the host takes the larger, the SNaN's own); the load now passes an operation's operand as it is, and the operation raises IE (the random programs, a stack count off after an out-of-range FSINCOS). A stack fault cleared C3 and C0; the host keeps them but for a compare's (build/m5/host/fault_codes.c: FPREM, FPREM1, FSIN, FSINCOS, FSQRT, FLD, FADD alike); `codes_kept` now says so.
     - *Checked*: core_x87_transcendental (in `test`, with x87_tables): FSIN, FCOS and FSINCOS's sine, 0 of 1M (and 5M) beyond an ulp of the host (8.9% an ulp off) or off the truth by RC and C1, flags, C2 and `unchanged` exact, at its clocks; tb/core/x87_trig.asm (in core_x87: the three on every class under each RC, 2^63 and past it, IE unmasked, chains into adds and multiplies, one-clock operations beside the unit at every clock, the stack faults with their kept codes) and x87_arith.asm's new m32 and m64 SNaNs beside a QNaN, on 8 buses; 300 fastx87 seeds with the three; latency.py: FSIN of 0 8 (22), of 1 24 (82), FCOS of 0 with FSUB 11 (25), of 1 24 (82), FSINCOS of 0 with FSTP 16 (29), of 1 48 (82). Mutants (build/m5/mutants_m5d3a.sh, then mutants_m5d3a2.sh): every one that changes behaviour caught, 28 of 28 (the unit's against core_x87_transcendental, the core's against core_x87, fastx87 programs and core_latency). The first run's survivors made the checks above: RC and C1 against the truth, the claimed write beside one-clock operations, an operand's SNaN directed; two more (q rounded, a correction upward) were equivalent and taken out of the RTL.
   - **M5d3b built (2026-12-12): FPTAN**, and a bug of M5d3a's. As planned below; where they differ, this stands. The tangent runs 41 clocks in the unit: N and D normalized at E3+M+1 (the sine's scale moving the quotient's exponent), the seed at E3+M+2 (RECIPROCAL_TABLE: 2^11 entries of 13 bits, within 2^-11.43 of 1/D), Goldschmidt's G0 to G3 (four multiply steps in two of the bank's six), the quotient normalized and rounded through the stage the sine and cosine use. FPTAN's pushed value is CONSTANT_TANGENT_ONE, first, in one clock: FPTAN of zero 9 clocks with FSTP (13), of 1 43 (82).
     - *Found on the way*: an unmasked IE, DE or ZE comes before the operation's result, so the host raises none of the result's flags then: FADD of a denormal and 1 with DM unmasked raises DE alone, where the core raised PE too (and C1, UE, OE with them). Every unit's alike, since M5d1. The ROB, which knows the masks as the instruction retires, now retires such a micro-op without OE, UE, PE and its round-up (`before_result`), and x87_faults.asm has the cases (each unit's, RC up for C1).
     - *Checked*: core_x87_transcendental with the tangent (a quarter of its operands: 0 of 1M and 5M beyond an ulp of the host or off the truth, 41 clocks) and UM drawn (a quarter unmasked); x87_trig.asm with FPTAN on every class under each RC (an SNaN now among them), IE, UM and DM unmasked (the register it would push into holding pi), in the chain, beside one-clock operations through its 41 clocks, its stack faults; x87_faults.asm's unmasked DE beside inexact results; 300 fastx87 seeds with FPTAN; core_x87 on 8 buses; latency.py: FPTAN of 0 with FSTP 9 (13), of 1 43 (82). Mutants (build/m5/mutants_m5d3b.sh, then mutants_m5d3b2.sh): 21 of 21 caught; the first run's survivors, the pushed NaN not quieted and the pushed 1.0 without DE, made the SNaN and the pi in the push's register.
   - **M5d3b planned (2026-12-12): FPTAN**, and a bug of M5d3a's.
     - *M5d3a's bug*: the sine of a denormal with UM unmasked is the wrapped value (normalized, its exponent moved by 24576: 5FCE:91A0.. for 0000:..1234), with DE, UE, PE (build/m5/host/trig_unmasked.c); the unit gives the denormal. FSINCOS's sine and FPTAN's tangent alike; FCOS's 1 has no UE. The unit takes `underflow_masked` as the divider does; its harness draws UM and the trig program unmasks it (and DM: all four keep the instruction, as the ROB does on DE).
     - *Decided: two micro-ops, the pushed value first, a constant.* FPTAN pushes 1.0 after the tangent, but a special pushes what it writes (a NaN its quiet form, an infinity or unsupported value the indefinite, both with IE) and |x| >= 2^63 pushes nothing (C2). The pushed value is X87_CONSTANT's new CONSTANT_TANGENT_ONE (x87_constant_t's free eighth value), reading ST(0): one clock in the port, not a second pass through the unit, which would take 14 clocks for a zero against its 13. It raises what keeps the instruction as the tangent does (IE, DE, `unchanged` and C2), for the ROB keeps a raising micro-op and those after it, not those before, and the pushed register is not to be written when the host writes none (FNSAVE shows an empty register's bits). Then X87_TRANSCENDENTAL's TRANSCENDENTAL_TANGENT into ST(0)'s register: C1 its round-up, the pushed 1.0 raising none.
     - *The tangent*: q even, sin a / cos a; odd, -cos a / sin a (its sign x's ^ r's ^ q's lowest bit). Both from the sums at E3+M, normalized, then divided by Goldschmidt in two of the six multipliers: a seed of 1/D from a 2^11-entry table (12 bits), then N and D times F = 2 - D, four steps (2^-12 to past 2^-82), N's alone in the last. About 41 clocks from the start (82). No x is a multiple of P (P is odd at 66 bits, x has 64), so D is never 0, and |cot r| stays in range. Specials as FSIN's: zero itself, a denormal itself (or wrapped) with DE, UE, PE, a pseudo-denormal at exponent 1 with DE, PE.
     - *Host facts* (build/m5/host/tan_edges.c, tan_faults.c, tan_host.c): PC ignored, RC honored, C1 the round-up, C3 and C0 kept, C2 written; the host's FPTAN within 0.744 ulp of the truth by P; the 64-bit pi/2 gives -2^65 exactly (r = 2^-65 in an odd quadrant); the stack faults as FSINCOS's (both registers the indefinite, the push made, C1 the overflow).
   - **M5d5 built (2026-12-12): the whole x87 random mode, HSoC's x87 programs, the book's chapter.** core_random's modes gain `x87` (HSoC's: every x87 instruction, every exception masked, the stack not followed, so stack faults come too). core_directed gains HSoC's x87 programs that need no system: x87, x87_images16, x87_pending, x87_tininess. *Decided: the other four wait for M6*, as each needs the system: cross_fill and fld_m64 load a GDT and set CR0.CD, ext_converted raises interrupts, x87_reserved takes #UD and #NM. The book's new chapter 17, the x87 (Verification, Area and timing and Still to come move to 18, 19 and 20). M5 is complete but for M6's events (#MF, #NM, the reserved forms' #UD, FCS's and FDS's selectors, a fault inside an image).
   - **M5d4 built (2026-12-12): the images**, FNSTENV, FLDENV, FNSAVE and FRSTOR, 32- and 16-bit (x87_image.sv, the decoder's sequencer's), as planned below; where they differ, this stands.
     - *The upper halves are ones, not zeros*: the model stores the host's image, whose CW, SW, TW and FDS dwords have FFFFh above (build/m5/host/env_status.c); FOP's dword has bits 31:27 zero. So CW goes through the temporary (CONTROL ORed with FFFF0000h, KIND_ALU), and a state word made into the temporary takes ones above (core.sv's state_made; FNSTSW AX's is merged into AX).
     - *Decided: the made words go two at a time.* Each made word waits for its commit before its store data can run, and in order the next made word waits for that store: 5 to 6 clocks a word, FNSAVE 57.7 clocks against 47. So the header's six made words are made in pairs, into the temporary and the second temporary, then stored; a made word may retire first or second in its clock, after micro-ops of its own instruction only (rob.sv), and the committed wakeup is two wide (hpro_pkg's wakeup_t). FNSAVE 40.7, FNSTENV 20.
     - *Decided: no refetch after FLDENV and FRSTOR; the x87 instructions after them wait.* The refetch cost about 16 clocks. Instead, from an image load's first clock, the decoders hold any x87 instruction (the front end's `stack_stale`, as after a resteer) until its tag word's load commits, which gives them commit's stack (`stack_settles`); the integer instructions after it go on. The tag word is the image's third micro-op, so that often comes before the image's own last clock: the image's own clocks are not held (and none is paired with it: a routine counts four). FLDENV 14 clocks (24).
     - *Decided: FRSTOR loads its registers as eight-byte windows.* The load port takes a load a clock, so the dword form's 31 loads held FRSTOR to 31 clocks against 24. The 80 register bytes are loaded as ten eight-byte windows (eleven in the 16-bit image, from byte 12) from a dword at the image's address, and each register is spliced from the two windows it lies in by X87_JOIN with its immediate's JOIN_SPLICES bit (the ten bytes from byte 0, 2, 4 or 6 of b's significand above a's: a mux in the x87 port). A window goes into the name of the register it begins (else the x87 temporary), so each splice reads its own name and the next one's before either is overwritten: 17 loads and 8 splices, 19.3 clocks. An image not 4-aligned takes the assist on its first window, loaded first (before the header, so nothing of the instruction has retired then, M5a3c's rule), and its long form loads each register as FLD m80's long form does (the decoder's `long_form`, from the aligner).
     - *FCS and FDS are kept* (core.sv's architectural_fcs and _fds): FLDENV and FRSTOR load them as the model does (memory's), a non-control x87 instruction sets FCS, a memory form FDS, to its selector, 0 until M6 (every selector is 0 at the model's reset); FNINIT and FNSAVE clear them. The bench compares both now. **M6 must give them the selectors.**
     - *Host facts*: FLDENV's ES and B are derived from the flags and masks, not loaded (env_status.c); FOP keeps the dword's bits 26:16 (FFFF1234h gives FOP 7FFh, FCS 1234h).
     - *Found by the whole x87 random mode, and fixed*: FLD ST(i), FXTRACT, FPTAN and FSINCOS with their operand empty and the push's register full gave C1 1 (an overflow); the host gives the empty read's C1 0 (build/m5/host/fld_both.c). x87_decode's overflow is now the full push only when the operand is not empty.
     - **An obligation for faults** (M6's segments, M7's pages): an image's loaded words are applied as their loads commit, and its stores retire in order, so a fault inside FLDENV or FRSTOR after its header must not leave the header applied (the model reads the whole image before any of it takes effect), and FNSAVE's stores before a faulting one are kept, as the model's (D84).
   - **M5d4's checks.** tb/core/x87_images.asm (in core_x87, 8 buses): a stack of every tag class stored and read back, FNSTENV's masks, FNSAVE's FNINIT, FRSTOR of a written image with TOP 5 and empty registers then a push onto a full one and a read of an empty one, FLDENV's TOP, tags, flags, FOP's high bits, FCS and FDS, ES and B derived, the images forwarded, across a line, at 1, 2 and 3 past a dword (the assist), FNSTENV straight after FNSAVE, FRSTOR after FRSTOR and before a taken jump. latency.py: FNSAVE 40.67 (the Pentium Pro's 47), FRSTOR 19.34 (24), FNSTENV 20.00 (47), FLDENV 14.00 (24), FNSAVE; FRSTOR 31.66 and their 16-bit forms 32.50 (35.5), FNSTENVW; FLDENVW 15.50 (35.5). random_program.py's x87 mode now loads its images straight back too. tb/core/x87_faults.asm gains the push onto a full register that reads an empty one (FLD ST(i), FXTRACT, FPTAN, FSINCOS: C1 0). Mutants (build/m5/mutants_m5d4.sh, the whole x87 random mode): 27 of 30 caught; of the three that survived, "a denormal's tag valid" differed only for a pseudo-denormal, which x87_images.asm now stores (caught then); "the header before the first window" is equivalent until faults (the long form applies the same header again; kept for the obligation above); "an instruction paired with an image load" showed the guard dead (a routine counts four, so the aligner pairs nothing with it), and the guard was removed.
   - **M5d4 planned (2026-12-12): the images**: FNSTENV, FLDENV, FNSAVE, FRSTOR, 32- and 16-bit (66h), as the model (HSoC's model/fpu.c: the host's FNSAVE image, its pointers the model's).
     - *D21*: FNSAVE 141 micro-ops and FRSTOR 72 on the Pentium Pro (Agner), so 47 and 24 clocks at three a clock (M3's rule). Agner gives no FNSTENV or FLDENV; **decided: they are held to FNSAVE's and FRSTOR's**, whose work holds theirs (FNSAVE is FNSTENV's stores and more, FRSTOR FLDENV's loads and more).
     - *The image* (32-bit): CW, SW, TW (2 bits a physical register: 00 valid, 01 zero, 10 special, 11 empty), FIP, FCS with FOP at bits 26:16, FDP, FDS, a dword each, their upper bits 0; then FNSAVE's and FRSTOR's ST(0) to ST(7), ten bytes each. 16-bit: the seven as words (no FOP: FLDENV and FRSTOR clear it, loading word 4, the CS selector), the registers at 14. FNSTENV then masks every exception; FNSAVE then initializes as FNINIT (the pointers cleared). FLDENV and FRSTOR take FIP, FOP and FDP from the image. **FCS and FDS are 0 until M6**: every selector is 0 (the model's reset) until segment loads, which are M6's; M6 must keep them as FIP and FDP are kept.
     - *Decided: the stored state words are made at commit.* FNSTSW's micro-op (KIND_STATUS_WORD) already takes its value from the architectural state as it commits, retiring first in its clock, and wakes its store data then. It becomes KIND_X87_STATE, its function naming the word: the status word (FNSTSW's, merged into AX's register), or zero-extended for an image, the tag word (made from the architectural values' classes and the stack's empty bits), FIP, FOP with FCS, FDP. CW is the renamed CONTROL register; FDS an immediate 0.
     - *Decided: the loaded state words are applied at commit* by a new micro-op field, `image` (the status word: its flags and codes, and TOP into the stack; the tag word: the empty bits; FIP; FOP; FDP), from the load's value. The decoders cannot know the stack an image gives, so FLDENV and FRSTOR refetch the instruction after them (as a code write does), and the decoders take the committed stack.
     - *Decided: FRSTOR loads ST(i) into the fixed name i* (the stack's slots hold names, x87_stack_t), and its last micro-op's commit sets each slot's name from the loaded TOP: slot (TOP + i) mod 8 holds name i. So no micro-op needs the loaded TOP, and no second pass.
     - *The registers' bytes*: dword and word accesses at any alignment are the core's already. FNSAVE stores each register as its significand's two dwords and the sign-and-exponent word (formats SIGNIFICAND_LOW, _HIGH and SIGN_EXPONENT, as FSTP m80's long form); FRSTOR loads each as FLD m80's long form does (the low dword into the temporary, the high merged into the x87 temporary, the word into the name, then the join).
     - *Sequenced* as routine.sv's instructions are (the front end holds the instruction while the decoder gives its micro-ops, four a clock): a module of its own, x87_image.sv.
   - **M5d3d3 built (2026-12-12): FYL2X and FYL2XP1** (x87_logarithm.sv), as planned below; where they differ, this stands. Each is one micro-op, ST(1) := ST(1) log2 ST(0) (or log2(1 + ST(0))) and popped, FPATAN's shape, 32 clocks in the unit for every operand (latency.py: 33 in their chains, a special's 8; the Pentium Pro's 103 and 98). All eight transcendentals of the 486's x87 are now built.
     - *As built.* The argument a (x, or 1 + x formed in fixed point, exact) is normalized to 2^E m and m from 1.5 on halved; k = (m' - 1) to nearest 2^-9 (-128 to 256), R_k (LOG_RECIPROCAL_TABLE, 14 bits, R_0 exactly 1), T_k held as 1 + T_k (LOG_TABLE: positive for the fixed format), c_n (LOG_SERIES). The log is E + T_k + the series in a 100-bit sum (E to +-16446), normalized to [0.5, 1), and multiplied by y's significand (in [1, 2): the product below 2) in the bank; the scale is y's exponent plus the log's. Where E and k are 0, z's significand leads, normalized to [0.5, 1) (so the series' first term, the lead times 1/ln 2, stays below 2); FYL2XP1's x below 2^-10 is z itself, 1 + x never formed. Four of the bank's multiplies at the series' first level, seven levels with z's and y's. The series stops at c7 z^7: c8 z^8 is below 2^-81.5, under 2^-9 ulp of a log not in z's place (at least 2^-9.5) and below 2^-73 of one in it (the mutant that dropped it survived: it was dead weight). The result can overflow and underflow, so the unit now takes OM (the port's control[3]) into its rounding, as UM.
     - *Decided: an exact result is a power of two's log* (z 0: y times an integer, at most 79 bits, exact in the bank). The host gives 3 log2 8 = 9 exactly under every RC.
     - *Decided: FYL2XP1's 1 + x is x from 2^64 on*, as the host's: its y log2(1 + 2^e) is y e exactly under every RC, C1 0, for e from 64 (build/m5/host/big_plus_one.c), the 1 below x's last bit. 1 + x below that is exact in the fixed point (its 1 at or above x's lsb), so the logarithm needs no guard on its exactness; the truth takes the argument as the unit does.
     - *Decided: a denormal computed result raises UE even when exact.* The host raises PE on every result, so for it every tiny result is inexact (y denormal times log2 of a power of two: UE, PE). The unit raises UE wherever its rounded result is denormal, besides the rounding's own UE.
     - *Specials, as the host's* (build/m5/host/log_edges.c, log_edges2.c): an unsupported encoding IE (the indefinite), a NaN the arithmetic's; the log of a negative number (FYL2X's x below -0, FYL2XP1's x -infinity) and 0 times infinity IE; FYL2X's log2 0 ZE (y infinite: none), infinite with y's sign flipped; FYL2XP1's x from -1 down is x with PE (y 0 or infinite: 0 or infinity with y's sign flipped); a log 0 or infinite, or y 0 or infinite, their product (DE beside a denormal, but not beside ZE).
     - *Checked*: core_x87_transcendental with both (a quarter of the cases; x near 1 and powers of two, tiny, huge, FYL2XP1's near -1; y huge and tiny now and then; OM and UM now and then unmasked): 0 of 1M (5M) beyond an ulp of the host or off the truth. The truth (x87_truth.h) is y log2 a in quad, and for FYL2XP1's x below 2^-40 y x (1 - x/2) / ln 2 (y x first: quad's log1p of a subnormal x keeps only x's bits); it skips results from 2^16383 on (quad's range: the host's comparison stands) and C1 for a wrapped exact result. x87_trig.asm runs FYL2X over every pair of its 18 values and FYL2XP1 of each by F2XM1's 24 under each RC, ZE unmasked (kept), OE masked and unmasked (wrapped), UE unmasked, the chain, and their stack faults. core_x87 on 8 buses, 300 fastx87 seeds with both: 0 failed; latency.py passes. Mutants (build/m5/mutants_m5d3d3.sh): 25 of 25 caught, after the c8 term went and the harness drew FYL2XP1's x as a power of two up to 2^70 (to see the 1 kept past 2^64).
   - **M5d3d2 built (2026-12-12): F2XM1** (x87_exponential.sv), as planned below; where they differ, this stands. One micro-op, ST(0) := 2^ST(0) - 1, 24 clocks in the unit for every operand in [-1, 1] (latency.py: 25 with its chain, 8 of zero; the Pentium Pro's 66). Its table holds half of 2^(k/512) (EXPONENTIAL_TABLE: to 1, so the bank's signed factors take it, and G = H times 2u). Four of the bank's six multiplies, five levels.
     - *Decided: a function may say its value is exact,* and the unit's sticky bit is then 0. The host gives 2^1 - 1 = 1 and 2^-1 - 1 = -1/2 exactly under every RC (C1 0; build/m5/host/exact_rc.c), and 3 log2 8 = 9; with the sticky forced, RC up made 1 + ulp, within an ulp but off the host's C1. PE stays raised on every computed result, exact or not (the host's), now by the unit, not by the rounding. F2XM1 is exact at x = +-1 (t 0 at k = +-512); the logarithms' (M5d3d3) at an argument that is a power of two.
     - *Checked*: core_x87_transcendental with F2XM1 (a sixth of the cases: x mostly in [-1, 1], near k/512, tiny, +-1 and past): 0 of 1M beyond an ulp of the host or off the truth (x87_truth.h's expm1). x87_trig.asm runs it on 24 values of every class under each RC, with IE, DM and UM unmasked, in the chain and its stack fault. core_x87 on 8 buses, 300 fastx87 seeds with F2XM1: 0 failed; latency.py passes. Mutants (build/m5/mutants_m5d3d2.sh): 19 of 20 caught. Two of them first survived for bench bugs, now fixed. *The benches' ulp distance wrapped at 2^64* (both x87_transcendental.cpp's and tb.cpp's took a 128-bit difference to 64 bits), so values whose exponents differ by a multiple of 2 and whose fractions match read as 0 ulps apart: F2XM1 of -infinity giving -infinity passed against the host's -1. It saturates now, and every check passes with it. *The truth knew no exact value*: x87_truth.h's truth_exact says when the function's value is exact (F2XM1 at +-1), and the result must then be it, C1 0 (2^x - 1 from 1/2 on by exp2q, exact there); a truth that only looks representable is not enough, since quad's sin x is x itself for x below 2^-57. The third survivor, "exact wherever t is 0" (x = k/512), is equivalent only by the table: no 2^(k/512) - 1 at 82 bits has its bits under the 64th all 0 or a half, so the sticky never decides its rounding. The condition stays the true one (+-1).
   - **M5d3d1 built (2026-12-12): the shared bank.** As planned below. x87_transcendental.sv is the frame: its functions' modules (x87_trigonometric.sv, the sine's, cosine's and tangent's datapath moved out whole; x87_arctangent.sv, its two multipliers now the bank's first two) each give, at the start, whether the operands are special (the result and flags then) and their DONE clock, and as they run, the bank's six pairs of factors; the unit muxes these by the operation it holds, and normalizes and rounds the chosen value. The fixed-point type is hpro_pkg's x87_fixed_t. Checked: core_x87_transcendental gives the same results bit for bit (0 of 1M, the same 64710 cases an ulp from the host's); make test.
   - **M5d3d planned (2026-12-12): F2XM1, FYL2X, FYL2XP1** (D21: 66, 103, 98), in three steps, each committed green: M5d3d1, the unit's bank of six multipliers shared by every function (the sine's, cosine's and tangent's datapath moved into x87_trigonometric.sv, the arctangent's two multipliers folded into the bank); M5d3d2, F2XM1 (x87_exponential.sv); M5d3d3, FYL2X and FYL2XP1 (x87_logarithm.sv).
     - *Decided: one bank, function modules that ask it for products.* Each function is a module that sees the unit's clock count and the bank's products and gives its factors. The unit muxes them by the running operation, runs one micro-op at a time, and rounds. Two more functions would otherwise bring about twelve more 84-bit multipliers (some 240 DSP slices) to a unit that runs one operation at a time. And the unit becomes a frame (the specials, the timing, the bank, the rounding) beside four modules of one method each, easier to study than one file of four.
     - *Host facts* (build/m5/host/log_edges.c, log_edges2.c): PC ignored, RC honored, PE even on exact results (1 log2 2: 1 with PE), C1 the round-up, C3 C2 C0 kept. F2XM1: a zero itself; +infinity itself, -infinity -1, no flags; |x| > 1 finite: x with PE; a denormal x ln2 with DE, UE, PE (UM unmasked: wrapped); ±1 exact with PE. FYL2X (y log2 x): NaNs as the arithmetic's (an unsupported encoding first: the indefinite, IE); x negative (not -0), even -infinity or a denormal: IE; x ±0: y 0 IE, y infinite ∓infinity (y's sign flipped), else ZE and ∓infinity likewise; x +infinity: y 0 IE, else ±infinity; x 1: y infinite IE, else ±0; y infinite: ±infinity, y zero: ±0 (y's sign XOR the log's); IE, ZE and a NaN come before DE (none then); DE beside a zero or infinite result from a denormal operand; the result overflows (OE, PE, C1; OM unmasked wrapped) and underflows (UE, PE; UM unmasked wrapped). FYL2XP1 (y log2(1 + x)): x ≤ -1 finite: x itself with PE (y finite nonzero; DE if y is denormal; no ZE at -1), ±0 for y 0, ±infinity for y infinite (signs y's XOR x's); x -infinity IE; x +infinity: y 0 IE, else ±infinity; x ±0: y infinite IE, else ±0; y 0 or infinite otherwise as FYL2X's, by x's sign. A zero result's sign is y's XOR the log's.
     - *Decided: F2XM1's method.* x = k/512 + t (k = -512 to 512, |t| <= 2^-10), u = t ln 2; 2^x - 1 = E_k + G (1 + u Q) with E_k = 2^(k/512) - 1 (a 1025-entry table), G = (1 + E_k) u, and u Q = u (1/2 + u/6) + u^3 (1/24 + u/120 + u^2/720) by Estrin. At k = 0, G is x's significand times ln 2 with x's exponent as the scale, as the sine's lead keeps a tiny result's accuracy. Five multiply levels, about 27 clocks (66).
     - *Decided: the logarithms' method.* x = 2^E m', m' in [0.75, 1.5) (m at or past 1.5 halved: no cancellation of E against log2 m' for x just below 1 or 2); c = 1 + k/512 nearest m', R_k its reciprocal rounded to 14 bits, so z = m' R_k - 1 is exact (|z| < 2^-9.4); log2 x = E + T_k + log2(1 + z), T_k = -log2 R_k (a table), log2(1 + z) = z (c1 - c2 z) + z^3 (c3 - c4 z) + z^5 (c5 - c6 z) + z^7 (c7 - c8 z), c_n = 1/(n ln 2), by Estrin (z^9's term below 2^-87). At k = 0 (R 1, T 0) and E = 0, z's significand leads, as F2XM1's. Then times y in the bank, rounded by x87_round.sv with OM and UM (it overflows and underflows). FYL2XP1 forms 1 + x in fixed point for |x| >= 2^-10 (exact there), else takes z = x itself, its significand leading, so a small x's relative accuracy is kept without forming 1 + x. Seven multiply levels, about 36 clocks (103, 98).
     - *Prototyped* in C with the bank's truncated products (build/m5/host/fixed82.h, exp_model.c, log_model.c): F2XM1 within 0.0132 ulp of expm1 before rounding (2M cases, a quarter tiny), log2 x within 0.0085 and log2(1 + x) within 0.0095 (4M, near 1 and 2, tiny, huge, x near -1), all inside the truth check's 0.03.
   - **M5d3c built (2026-12-12): FPATAN**, and a bug of M5d3a's. As planned below; where they differ, this stands. FPATAN is one micro-op, ST(1) := atan(ST(1) / ST(0)) and popped, 35 clocks in the unit for every operand (latency.py: 36 with its chain, the Pentium Pro's 44; of zero 8).
     - *Decided: the arctangent in a module of its own with two multipliers* (x87_arctangent.sv), driven by the unit's clock count. The six of the bank sit idle meanwhile, but sharing them would thread its seven steps through the bank's case. Two 84-bit multipliers are about 40 of the XCK26's 1248 DSP slices; if Vivado finds DSPs short, they can fold into the bank.
     - *Decided: one rounding for all four functions*, the multiplier's x87_normalize.sv and x87_round.sv at 64 bits (PC ignored), its sticky bit forced. FPATAN's results can be tiny (a denormal with UE; with UM unmasked, wrapped), and the unit's own rounding had no denormals. *M5d3a's bug*: the sine of an x just above the smallest normal under RC down or toward zero fell below it, and the old rounding wrote exponent field 0 with the integer bit set, a pseudo-denormal, an encoding the x87 never makes. The harness never drew it (exponent field 1 is about one case in 500k).
     - *Decided: arguments below 2^-68 as the host takes them* (build/m5/host/small_args.c, tiny_rule.c): the host's FSIN and FPTAN give x itself, its FCOS 1, with PE and C1 0, under every RC. These are now specials (exact, 7 clocks), the denormal's rule extended. So a sine or tangent is never tiny.
     - *Decided: UE follows the unit's own result.* The host takes a small quotient as atan z = z rounded alone (z below 2^-40, build/m5/host/edge_tiny.c), so for y/x within an ulp of the smallest normal the two results can sit an ulp apart on either side of it. HSoC's datapath raises UE by its own result's tininess after rounding, and so does x87_round.sv. Where the results differ about the smallest normal, the harness and the core bench take UE (and ES and B) from the core's result, and the truth's rounding judges the value.
     - *Specials*: only a NaN, an unsupported encoding, and the exact zero (y 0 over x +0 or above; y finite over +infinity), as the host's (DE beside a denormal, none beside a NaN). Every other zero and infinity goes through the general path: z = 0 leaves the octant's base, pi/2 or pi, and two infinities give z = 1, pi/4 or 3pi/4. So these constants are rounded by RC with C1, as the host rounds them. The stack faults keep C3, C2 and C0: FPATAN writes only C1 (build/m5/host/atan_codes.c).
     - *Shared*: the operand classes and the two-NaN rule (x87_class_of, x87_nan_result in hpro_pkg.sv), which the adder, multiplier, divider and exponent unit each had a copy of. The reciprocal seed is now 2^13 entries of 14 bits, the tangent's too.
     - *Checked*: core_x87_transcendental with FPATAN (a fifth of the cases; y drawn near x and x scaled down): 0 of 1M beyond an ulp of the host or off the truth (the truth now rounds denormal and wrapped results, down to 2^-16420, below which quadmath's subnormals lack the bits). x87_trig.asm runs FPATAN over every pair of its 18 values under each RC, plus IE, DM and UM unmasked, the chain, one-clock operations beside it, and its stack faults with C3, C2 and C0 kept. 300 fastx87 seeds with FPATAN: 0 failed; core_x87 passes on 8 buses; latency.py passes. Mutants (build/m5/mutants_m5d3c.sh): 22 of 24 caught. The other two were equivalent and became the design. k is truncated, not rounded: |z - c| stays below 2^-11.5, so the w^7/7 term is below 2^-83. Two infinities need no case of their own: they order as equals, so z = 1.
   - **M5d3c planned (2026-12-12): FPATAN** (ST(1) := atan(ST(1) / ST(0)), popped), 44 clocks for every operand.
     - *Host facts* (build/m5/host/atan_edges.c, atan_rc.c, atan_host.c): within 0.637 ulp of atan2 (quadmath); PC ignored, RC honored, C1 the round-up. The special results are the constants rounded by RC (pi, pi/2, pi/4: ..C235, ..C234 down or toward zero; 3pi/4 ..91A8, ..91A7) with PE: y +-0 over +0 or a positive x: +-0, no flags; over -0 or a negative: +-pi; a finite nonzero y over +-0: +-pi/2; y +-inf: +-pi/2, or +-pi/4 and +-3pi/4 over an infinity; x +inf: +-0, x -inf: +-pi. NaNs as the arithmetic's (a QNaN through, an SNaN IE and quieted); an unsupported encoding IE and the indefinite. A denormal y over 1: y with DE, UE, PE (UM unmasked: wrapped); 1 over a denormal: pi/2 with DE, PE; DM unmasked: kept. The result can underflow (atan(1/huge): a denormal with UE and PE; UM unmasked, wrapped), never overflow; a tiny normal y over 1 is y with PE alone.
     - *Decided: the method, for 44.* p and q the smaller and the larger of |y| and |x| (z = p/q in [0, 1]; swapped: pi/2 - atan z; x negative: pi minus that; y's sign); c = k/4096 near z (k from p's top bits times a seed of 1/q, a 2^13-entry table within 2^-13.4, so |z - c| < 2^-12.1); w = (p - c q) / (q + c p) by Goldschmidt (num and den exact, normalized; den's seed from the same table: N2 within 2^-53.7, N3 past 2^-82); atan z = A_k + w + w v P, P = -1/3 + v/5, v = w^2 (|w| < 2^-12.1: the w^7/7 term below 2^-75 of w), v from N2 beside N3's step (N2's error times v is below 2^-78). Seven multiply levels (c p and c q; G0 to G2; G3 with v; v/5 with w v; w v P), about 40 clocks. At k = 0 w's significand leads, its exponent the scale (z's relative accuracy kept), as the sine's. Tables: A_k = atan(k/4096) for k = 0 to 4096 (84 bits); the seed's 2^13 entries of 14 bits (the tangent's seed too). Prototyped in C (build/m5/host/atan_model.c, each product truncated at 2^-82): within 0.0223 ulp of atan2 before rounding (2M cases, a seventh near pi/4), so within an ulp of the host's once rounded.
     - *The rounding* through x87_round.sv (PC forced to 64 bits): its denormal results, UE, and the wrapped result when UM is unmasked; a denormal operand normalized, DE raised, the general path giving the host's results (atan(den/1) rounds to den). The truth's rounding (x87_truth.h) gets denormal results.

## M6 in steps (planned 2026-12-12)

M6 is the system: everything HSoC's ISA has beyond the integer set and the x87 (spec §2). Its steps follow HSoC's
random system stages (tools/random_system.py's A to E, the order HSoC brought its CPU up in), each green before
the next: the directed programs of its stage (HSoC's tests/programs and tests/cpu, h86's), its random system
programs in core_random, D21's rows, mutants.

- **D21 for the system instructions** (decided 2026-12-12). Agner's table gives micro-op counts for few of them,
  and a latency for two: at three micro-ops a clock (M3's rule), far JMP 22 micro-ops (7.3 clocks), far CALL 33
  (11), RETF 26 (8.7), CLI 9 (3), STI 17 (5.7), PUSHF 16 (5.3), POPF 17 (5.7), POP Sreg 9 (3), LSS 11 (3.7),
  INTO 5 (1.7); MOV Sreg, r 5 clocks of latency (8 micro-ops), MOV Sreg, m 8. InstLatX86's Pentium Pro dump
  (GenuineIntel0000617_P6) times only the user-mode instructions, of which PUSHFD 7.1 and POPFD 15, so Agner's
  bind. *Decided: where no source gives the Pentium Pro's figure, the bound is the i486 data book's clocks*
  (HSoC's ucode/book.txt, which HSoC's CPU meets): INT 44 to the same level, 71 to an inner one; IRET 20, 36;
  LGDT 12; MOV CR, LAR, LSL and the rest as the book. It is the only measured figure for those instructions on
  the ISA's own CPU, and an instruction Quake runs often (the timer's interrupt and IRET) meets it. *Except the
  write-back cache's own work* (WBINVD, INVD), which the i486's write-through cache never had (its 4 and 5 clocks
  invalidate): there the bound is the Pentium Pro's least work, a walk of its 256 KB L2 (8,192 lines, a clock
  each at the least) with each dirty line written back, against HPro's 512 sets and its dirty lines.
- *Decided: INVD writes the dirty lines back, as WBINVD does.* The model has no cache (both do nothing), and on
  HSoC's write-through cache INVD lost nothing; dropping a dirty line would lose a store the model keeps.
- **M6a: the system registers, ring 0, no events** (stage A): CR0, CR2, CR3 (MOV to and from), CLTS, WBINVD and
  INVD, LGDT, LIDT, SGDT, SIDT, CLI, STI, PUSHF and POPF of every flag (IF, IOPL, ID; NT, VM and AC read 0).
  (HLT waits for M6d, which wakes it.)
  - **M6a built (2026-12-12)**, as planned; where it differs, this stands.
    - *The decoded flags* (hpro_pkg's decoded_flags_t): DF and ID, which the decoders already kept in program
      order, widen to DF, IF, IOPL and ID. CLI and STI change them at decode as CLD and STD do (FLAGS_DECODED,
      the flags after in the immediate); the front end's state a branch carries holds them, so a resteer puts
      them back. POPF carries the decoders' in its immediate, so its redirect to the next instruction is its
      eip plus its length (no longer the immediate), and it redirects when any decoded flag it pops differs.
      PUSHF's image takes them from its immediate. IF is let in at retirement (M6d); CLI's, STI's and POPF's
      privilege rules are M6c's (CPL is 0 until then).
    - *Decided: CR0, CR2, CR3, GDTR and IDTR are renamed registers*, as the x87 control word is (hpro_pkg's
      CR0 to IDT_LIMIT, between the control word and the x87's names; REGISTERS 27). MOV r, CRn is a move;
      MOV CR2, r a move; MOV CR0, r and MOV CR3, r a KIND_SYSTEM micro-op that keeps the model's bits
      (SYSTEM_CR0, SYSTEM_CR3); CLTS one more (SYSTEM_CLTS). SGDT and SIDT are two stores of the registers
      (routine.sv: the limit's word, the base's dword after it), LGDT and LIDT two loads into them. A
      descriptor's load (M6b) and a gate's (M6c) read GDT_BASE and IDT_BASE as sources. *Nothing serializes:*
      first built with a refetch after a write of CR0, CR3 or CLTS, the i486 book's 4 clocks (MOV CR, r) and 7
      (CLTS) ruled it out; the hardware that reads CR0 or CR3 itself will take the committed value where its
      effect is in order (#NM at retirement, M6g) or hold memory micro-ops behind an older write in flight
      (paging and caching, M6e).
    - *WBINVD and INVD*: one micro-op done at allocation whose `commit_action` (hpro_pkg's commit_action_t,
      what a micro-op does to the machine as it commits: M6's HLT, INVLPG and CR3's TLB flush will join it)
      starts data_memory.sv's walk, a flush of each way of each of the 512 lines in turn (the data cache's
      flush now names a way, `flush_named`), behind the instructions after it: the program sees memory as
      before, so nothing waits for it. Another WBINVD starts it over once its flush under way ends. *The walk
      takes the flush only while nothing waits for the bus* (no code miss, the fill buffer free, no store asking
      for its line, no load missing): first built sharing it with the code miss alone, its write-backs kept the
      write buffer from emptying, which a line read waits for, and a store's fill and a code read starved until
      the walk ended (stage A's seeds 11, 55, 59). *The flush's line and way follow its owner* (`walk_owns`),
      not whoever asks: a dirty line's leaving runs the flush again from the cache's inputs, after the code miss
      has stopped asking (core_smc found the code flush's second run taking the walk's line).
    - *The bench* compares CR0, CR2, CR3, GDTR, IDTR and the decoded flags with the model's at every
      instruction.
  - **M6a's checks.** tb/core/system_flags.asm (core_system, 8 buses): CLI, STI, CLD, STD read by PUSHF at once,
    POPF and POPFW changing each decoded flag and none, POPFW keeping ID, a mispredicted branch over CLI and STD,
    always-taken branches seen cold whose wrong path alone is a lone CLI, then a lone STI.
    tb/core/system_registers.asm (core_system, 8 buses): CR0 with every bit but PG written and read back, CR2,
    CR3, CLTS, LGDT and LIDT read back by SGDT and SIDT, one across a line.
    tb/core/write_back.asm (core_system, 8 buses): dirty lines in every way of 64 sets, WBINVD, loads and
    stores and a far code miss during its walk, WBINVD twice, INVD with dirty lines read back at once (a line
    dropped without its write-back would show: the bench's memory view drops a leaving line's cached bytes).
    `make core_random_system` (in `test`): HSoC's random system programs, stage A, 200 seeds. D21
    (latency.py): CLI 0.5 (the P6's 3), CLI; STI 0.5 (4.3), PUSHFD; POPFD 3 (5.5), PUSHFW; POPFW 3, MOV CR0,
    r 0.5 (the i486's 4), MOV r, CR0 and back 1, CR3 and CR2 1, CLTS 1 (7), SGDT; LGDT 2 (11), SIDT; LIDT 2,
    WBINVD 0.5 (5), INVD 0.5 (4). Mutants (build/m6/mutants_m6a.sh: the build, core_system, core_smc, 10 stage A
    and 10 `full` random programs, core_latency): 19 of 20 caught, after system_registers.asm, the cold-branch
    resteers and a stronger walk-drops-dirty-lines mutant (the first still wrote each line back) closed the gaps
    the first run found; the survivor, no walk at all, is equivalent (memory as the program sees it is the
    same, and the bench cannot see the cache).
- **M6b: segments** (stage B): the six segment registers with their hidden parts; MOV, POP and PUSH Sreg, LDS,
  LES, LFS, LGS, LSS; the address unit's base and the i486's limit and type checks on every access; far JMP,
  CALL and RET through code segments; LAR, LSL, VERR, VERW, ARPL, LTR, STR; the accessed bit by a locked
  read-modify-write; FCS's and FDS's selectors. POP Sreg's 3 clocks rule out a flush per segment load. *What the
  P6 did* (Microprocessor Report 9:10, 1995, on the P6): a segment write drains the instructions before it, and
  those after it wait for the segment register to be updated, not executed out of order; it has no descriptor
  cache. So holding the micro-ops that use a segment until an older write to it commits is the P6's own
  rule; Agner's figures (8 micro-ops, latency 5; POP Sreg 9) are what it must meet.
  - **M6b's design (decided 2026-12-12).**
    - *The selectors are renamed registers* (CS, SS, DS, ES, FS, GS), so MOV r, Sreg, PUSH Sreg and a far
      CALL's pushed CS read them from their writer in order (Agner's MOV Sreg, r latency 5 is a MOV Sreg, r;
      MOV r, Sreg chain: a wait for the write's commit would run past it). They take the integer domain's
      18 to 23 (a third temporary, 24, beside them), so register numbers widen to 6 bits (hpro_pkg's
      register_number_t, REGISTERS 34; Verilator 5.032 faults on one package function calling another in a
      struct's ternary, so merged_register spells its register out).
    - *The hidden parts (base, limit, attributes) are kept at commit*, not renamed, as the descriptor's two
      dwords (hpro_pkg's descriptor_t: the base and the attributes are wires from them). The address unit adds
      the committed base (SEGMENT_LINEAR's 0 for a descriptor's own load).
    - *A memory micro-op whose segment has an older write in flight waits at allocation* (rename holds it,
      and those after it, until that write commits: the P6's rule above). Quake loads no segments; a run of
      segment loads never waits on itself (the descriptor loads are linear, through GDTR).
    - *CS (M6b3, decided 2026-12-12): the front end and the ROB work in linear addresses.* Fetch, the
      ring, the BTB, gshare, the return stack and the micro-ops' addresses are linear, in the frame of one
      base, `fetch_base`: CS's committed base, taken at every flush (and reset) and at no other time. EIP is a linear address minus that base, worked
      out only where the architecture shows it: the return address a CALL pushes (the decoder), a register's
      target (the branch unit adds the base: an indirect jump, RET), an event's pushed EIP (M6c), FIP, and
      the bench's compare. Why: the self-modifying-code checks (the code lines in flight, the store queue's
      turn-away, the code cache's invalidation: chapter 16) and the code TLB of M6e all compare linear
      addresses, and stay exact by construction; fetching by EIP instead would need each rebased, and a
      byte rotation on the fetch path for a base not 16-aligned. A far JMP, CALL or RETF is predicted as a
      near one is, in the old base (a far CALL pushes the return stack, a RETF pops it). Its descriptor's
      load also writes the new base into a temporary, and its jump's target is that base plus the offset:
      the same as predicted in a flat system, which never refetches. A far jump that differs redirects at
      retirement only, never by a resteer as it executes (the instructions after it must not be fetched in
      a frame `fetch_base` doesn't name), and the flush takes the new base. CS's limit is checked at
      retirement (M6c), on each instruction's last byte.
    - *The micro-ops* (routine.sv): MOV Sreg, r 2 (Agner's 8), MOV Sreg, m 3 (8), POP Sreg 4 (9), LDS ... LSS 5
      (11). The selector (its register, else loaded into a third temporary, TEMPORARY3); *one load of the
      whole descriptor*, eight bytes linear at GDTR's base plus the selector masked to its offset (FFF8h) in
      the load port (X87_FORMAT_DESCRIPTOR: the eight bytes travel in the ROB's x87 value), staged as it
      commits (COMMIT_DESCRIPTOR); a far pointer's offset, read before the selector's move (so through the
      segment as it was); the selector's move, whose commit (COMMIT_SEGMENT) puts the staged descriptor in the
      hidden part (zeros for a null selector, the model's null segment); then POP's ESP or the far pointer's
      register. Nothing writes the machine before the descriptor's load, which checks (M6c's faults will be
      there too): HSoC's D28 order, so M6c's faults need no undo. *First built* with two dword loads, the
      offset's AND and a check micro-op (7 to 10 micro-ops): the one load port made MOV Sreg, m and LES 4 clocks
      (Agner's 2.7 and 3.7), and the chain load, offset, load, check filled the ROB at 2.5 clocks a load even
      where the ports had room; the eight-byte load and the load port's own offset and check cut it to 2.0
      and 3.0.
    - *The accessed bit:* the descriptor is read without a lock; when its accessed bit is already set (every
      load after a descriptor's first) nothing is written. When it is clear, the descriptor's load takes the
      assist (M5a3c's: not retired, its instruction fetched again in its long form), whose long form sets the
      bit with a locked read-modify-write of the high dword (core_lock's, the dword whole as the model
      writes it) and reads the descriptor as two dwords. A GDT not 4-aligned (the eight-byte load would span
      three dwords) takes the same long form: there the bit is written locked even when it was set, the
      value unchanged (HSoC's own design reads every descriptor locked; the bench counts these sequences).
    - *A null selector's* descriptor load reads a dword only and never assists (its size, which a retried
      load keeps, is the one bit that says so); the hidden part's zeros come as the selector commits.
    - *The hidden part's type is compared without its accessed bit* (the model keeps the bit as it read it;
      no instruction reads it from the hidden part).
    - *The checks:* M6c's (stage B's accesses keep to their limits; M6c2a checks them). LAR, LSL, VERR and VERW read the descriptor and set ZF in M6b (they
      never fault on a selector past the GDT).
  - **M6b2 built (2026-12-12): the segment loads** (MOV Sreg, POP Sreg, LDS ... LSS, MOV r/m, Sreg, PUSH
    Sreg), as designed above. Checks: tb/core/segments.asm (core_system, 8 buses): a GDT whose descriptors
    start with their accessed bits clear; each form; loads, stores and REP STOSD through a segment with a
    base right after its load; MOV r/m, Sreg and PUSH Sreg read back at once; a null selector; SS changed
    under the stack; runs of loads of one register, one base and two (the second load slow: its selector
    from a line read over the bus); a selector with RPL 3; a GDT not 4-aligned. Stage A's random programs
    pass with the bench's locked-sequence count taking the accessed bits set and the long form's writes.
    D21 (latency.py): MOV Sreg, r 1 (the P6's 2.7), MOV Sreg, r; MOV r, Sreg 1 (3), MOV Sreg, m 2 (2.7),
    PUSH SS; POP ES 1.55 (2.2), LES 3 (3.7), LSS 3 (3.7). Mutants (build/m6/mutants_m6b.sh,
    mutants_m6b_again.sh): 9 of 10 caught, after the two-base run and the slow selector closed the gaps
    (no wait, a wait ended by any load of the segment, a null selector's hidden part, no accessed-bit assist,
    a null selector read whole, the bit not set, LES loading DS, MOV Sreg, r reading the temporary, MOV m,
    Sreg storing another); the survivor, the selector unmasked as the descriptor's index, is equivalent: any
    RPL makes the eight-byte load unaligned, whose long form masks it (only slower).
  - **M6b3 built (2026-12-12): far JMP, CALL and RETF, fetch by linear address, FCS and FDS**, as designed
    above. The routine's far transfers (5, 10 and 6 micro-ops; the long form 7 more): the selector (moved
    from the instruction, or loaded), the descriptor's load (now leaving the base in the second temporary;
    the long form makes it of the two dwords, SYSTEM_DESCRIPTOR_BASE), the target into the temporary, a far
    CALL's pushes, CS's selector (a far JMP's or CALL's with the CPL's RPL: SYSTEM_CODE_SELECTOR), then the
    stack and a jump (JUMP_FAR) to the base plus the target, of the near branch kind it is predicted as (EA
    and 9A direct: the decoder's target is `fetch_base` plus the offset). `fetch_base` in core.sv; the
    decoder's pushed return EIP and 66h's wrapped relative target, the integer unit's jump target, FIP and
    the bench's EIP are moved by it. *FCS and FDS* (an M6b item): the selectors as each committing micro-op
    sees them (a segment load's commit in the same clock counted), FDS by the operand's segment, which the
    ROB now keeps beside the data pointer. Checks: tb/core/far_transfers.asm (core_system, 8 buses): far
    transfers among flat code segments, immediate and through memory, RETF and RETF 8, the conforming
    segment by a selector with RPL 3; a code segment based at 1003h, entered with retirement held behind a
    divide (the far jump runs long before it retires) and left, a near CALL first at each new base (its
    pushed EIP made as it is decoded), a loop, an indirect jump, x87 pointers stored there (FDS through DS
    and through ES, each its own selector), a far call out and its RETF back; 66h's far JMP, CALL and RETF;
    a 66h relative jump in code at 12000h, run in a segment based at 10000h. D21 (latency.py): JMP far 2
    (the P6's 7.3), CALL far; RETF 3.25 (9.8), CALL m16:32; RETF 3.17 (9.8), JMP m16:32 1.3 (3.1). Mutants
    (build/m6/mutants_m6b3.sh, _again, _wrap): 14 of 14 caught, after the test closed three gaps (a far
    transfer resteering needed the jump to run long before it retires and its descriptor's accessed bit
    set, else the assist's refetch hides it; FDS always DS's needed ES's own selector; 66h's wrap needed
    code past 64 KB).
  - **M6b4's design (decided 2026-12-12): LAR, LSL, VERR, VERW, ARPL, LTR, STR.** Agner gives the P6 no
    figures; the i486 book's are the bound (LAR, LSL, VERR, VERW 10; ARPL 9; LTR 20; STR 2, 3). A new
    kind, KIND_PROTECTION (KIND_SYSTEM's 16 functions are spent), for their own micro-ops:
    - *The probes* (LAR, LSL, VERR, VERW: 5 to 8 micro-ops) read no descriptor outside the GDT: the offset
      is the selector's when it names one (not null, TI clear, its eight bytes within GDTR's limit), else 0
      (PROTECTION_OFFSET, of the selector and GDT_LIMIT), so the reads stay in the table (M6e: the model
      reads nothing for such a selector; a page fault from a GDT whose limit is below 7 is M6e's to keep
      out). The descriptor's high dword (and LSL's low) are loaded at that offset; the level a descriptor
      must allow is max(RPL, CPL) (PROTECTION_LEVEL, of the selector and CS's), or none when the offset is 0
      (PROTECTION_REACH); then the probe's own micro-op sets ZF from the high dword and the level (and
      gives LAR's value: the high dword & 00F0FF00h; LSL's limit comes of both dwords, G applied:
      PROTECTION_LIMIT), and KIND_SELECT writes the register only when ZF is set (the model's).
    - *ARPL* is one micro-op (the value and ZF); its memory form a read-modify-write that writes the word
      back unchanged when ZF is clear (the model writes nothing then: equal in memory; M6e must keep a
      read-only page from faulting on it).
    - *TR*: its selector a renamed register (STR one micro-op, a move or a store), its descriptor kept at
      commit as the segments' are (staged, then taken as the selector commits: COMMIT_TASK). LTR reads the
      descriptor's high dword locked, sets the busy bit (PROTECTION_BUSY, whose value is also staged as the
      high dword: the hidden part's type is 11, the model's) and writes it back, then reads the low dword
      (M6c checks the type, presence and CPL 0).
    - *LTR's bound* (measured 2026-12-12): its locked read-modify-write is its whole cost, about 31 clocks
      on bus 0 (a LOCK ADD the same: the bus's locked read and write). The i486's 20 assumes a locked cycle
      at its 1x bus; on the P6, LTR serializes and its busy bit is a locked cycle, which Agner gives as more
      than a hundred clocks (the precedent of XCHG m, r and the LOCK forms, M3d(c)). So the bound is the
      P6's lock figure, 100: HPro's LTR is faster than the P6's.
  - **M6b4 built (2026-12-12): LAR, LSL, VERR, VERW, ARPL, LTR, STR**, as designed above. KIND_PROTECTION's ten
    functions in integer_unit.sv (`protection`); the probes and LTR are routines (opcode_form: 0F 00 /3 /4 /5,
    0F 02, 0F 03), STR and ARPL decoded (STR m a store of TASK_SELECTOR). TASK_SELECTOR is register 25 (the
    x87's names moved up one). The probe micro-op and ARPL read the flags they don't write. *Found on the way*:
    (1) a data read could start while the WBINVD walk held the cache's flush, after the flushed line had left
    the cache but before its dirty bytes reached the write buffer, so a locked read (back-to-back LTRs after a
    WBINVD) read stale bytes on the bus: data_memory.sv now holds the bus interface's data request while the
    walk owns the flush (tb/core/write_back.asm's start: the walk and locked adds side by side over dirty lines;
    the race shows on buses 0 and 4, at the timing that found it). (2) The bench's
    memory was 1 MB, and stage B's segments reach 202000h: 16 MB now, HSoC's CPU bench's. Checks:
    tb/core/protection.asm (core_system, 8 buses): the probes, register and memory, 16 and 32 bits, by
    every selector 0 to 67h (null, TI set, every RPL, past the limit with a valid descriptor there) against
    code, data, conforming, execute-only, read-only, not-present, ring-2, TSS and call-gate descriptors, each
    probe's ZF and value kept in memory; ARPL; LTR, STR (register, 16-bit and memory), LAR of the busy TSS. HSoC's stage B in core_random_system (CORE_SYSTEM_STAGES A B;
    60 seeds passed by hand). D21 (latency.py): LAR 2.5, LSL 3, VERR and VERW 2 (the i486's 10), ARPL 1 (9),
    STR 0.5 (2), LTR 12.5 (bound 50.5: the P6's lock figure, above). Mutants (build/m6/mutants_m6b4.sh,
    _again): 13 of 13 caught, after the tests closed three gaps (the probes' ZF was kept only in flags pushed
    and overwritten, and a clock's last instruction alone is compared, so VERW's writable check needed each
    result kept in memory and RPL 0 on the read-only descriptor; the limit check needed a valid descriptor
    past the limit; the walk's race needed its timing, above). The level's RPL-alone mutant is equivalent
    while CPL is 0; its CPL-alone twin is caught (M6c4 tests the other at CPL 3).
- **M6c: faults** (stage C): a micro-op's fault marked where it is found and taken at retirement (the flush, then
  the event's flow from the decoder's sequencer: the IDT's gate, the frame, CS:EIP); #DE, #UD (the removed
  instructions, 67h, the x87's reserved forms), #GP, #SS, #NP, #TS, INT n, INT 3, INTO, IRET; ring changes
  through the TSS's stacks; #DF and shutdown; a fault inside a string, and inside an x87 image (M5d4's
  obligation).
  - **M6c's design (decided 2026-12-12).** The model (HSoC's exec.c) runs an instruction whole: a fault restores
    every register and drops its stores, but for D84's instructions (PUSHA, SGDT, SIDT, the x87's multi-store
    forms and images), whose stores before the faulting one stay; an accessed bit's write stays too. Bounds
    (the i486 book's; Agner has no P6 figure but INTO's): INT n, INT 3 and an event's delivery 44 (71 to an
    inner level), INTO 46 taken and 5 not, IRET 20 (36 to an outer level).
    - *Found where it is checked, taken at retirement, as the assist is* (rob.sv): a micro-op carries a fault
      (its vector and error code) into the ROB from the port that finds it; the oldest such micro-op does not
      retire, the core flushes, and the front end runs the delivery (below) for the instruction's EIP. The
      micro-ops are ordered (D28's order, as M6b's are) so every check comes before the first write to the
      machine: its loads and descriptor checks before its register writes, and a store's address (which
      checks) before its data (whose retirement commits the store). A store's data must follow its address
      at once (the store queue's pairing), so an instruction with several stores that the model makes whole
      (a far CALL's, a delivery's frame) checks their whole range first, in one micro-op (M6c2), as the
      model checks a new stack's room; D84's instructions keep their earlier stores, each checked alone.
    - *Where each fault is found*: the address unit checks the access against the committed hidden part
      (null, type, limit, expand-down: #GP(0), SS's #SS(0)); the integer unit, a segment load's descriptor
      (#GP(selector), #NP, SS's #SS) and DIV's #DE; the decoder, #UD (the removed instructions, 67h, the x87's
      reserved forms; LOCK where not allowed is ignored, as the model ignores it) and an instruction whose bytes pass CS's limit (#GP(0), with
      the model's rule: the target's fetch faults, after the transfer). INT n, INT 3 and INTO (taken) are
      the delivery with the instruction's end as the pushed EIP.
    - *The delivery is a routine* (routine.sv, the sequencer's): the IDT's gate read as a descriptor load
      (IDTR's base plus the vector's offset, checked against its limit), its type, DPL (INT n) and presence
      checked, the target's code descriptor loaded as a far transfer's is, then EFLAGS, CS, EIP and the
      error code pushed (store addresses first), TF, RF (and an interrupt gate's IF) cleared, and the far
      jump. IRET is a routine too: EIP, CS and EFLAGS popped, the code descriptor loaded, EFLAGS by POPF's
      rules. A fault in the delivery is #DF (a fault in #DF's, shutdown), as the model's deliver().
    - *M6c1's mechanism (decided 2026-12-12)*. A micro-op that raises an event carries, from the port that
      finds it into the ROB, one bit (`events`); its value is the event (event_t: the vector, a trap's bit,
      whose pushed EIP is the next instruction's, by the instruction's length the ROB keeps, and an error
      code with its bit), read at commit as any value is (*as built*: the first design put the code or the
      trap's EIP in the value, the vector beside it; the value holds all, the ROB a bit an entry).
      INTO is one such micro-op (vector 4 when OF, a trap); #UD one the decoder
      makes for an instruction it does not know (no longer stopping rename); #DE the divider's. At the
      event's flush the front end is given the delivery (vector, code, EIP, kind) and puts a pseudo
      instruction into decoder 0 without fetching: its routine is the delivery's, as INT n's and INT 3's
      are (those decode straight into it, no flush: INT n's DPL check is the gate check's). The delivery's
      far jump always redirects at retirement (as a refetch does), so fetch and the decoded flags (IF
      cleared by an interrupt gate: FLAGS_LOAD, given the gate's type) start again from commit's.
      Why: one routine for every event, no fetch needed (a fetch fault, M6c2 and M6e, has no bytes), and
      the ROB's cost one bit an entry (the value path exists).
    - *Steps*: **M6c1** the mechanism, INT n, INT 3, INTO, IRET, #DE, #UD; **M6c2** the segment checks of
      every access and of the segment loads, far transfers and LTR, and CS's limit at fetch (stage C's
      random programs); **M6c3** a fault inside a string, a D84 instruction and an x87 image; **M6c4** ring
      changes (the TSS's stacks, #TS, IRET and RETF outward, the null-ing of DS to GS), #DF and shutdown;
      with rings, protection.asm runs its probes at CPL 3 too (PROTECTION_LEVEL's CPL is always 0 until then).
  - **M6c1 built (2026-12-12): the events' mechanism; INT n, INT 3, INTO, IRET, #DE, #UD**, as designed above.
    KIND_EVENT (its event_t as b: the decoder's #UD for an instruction outside the set, INTO's when OF), the
    divider's #DE (a zero divisor or a dividend's high half no smaller than the divisor, found at setup;
    IDIV's quotient past its sign at the end), the ROB's `events` (retirement stops before one: its value,
    EIP and length to commit), the front end's pseudo instruction (INT n's bytes, the delivery's own vector,
    error code and pushed EIP; put in again in its long form at its own assist's flush). The delivery is the
    segment sequence's (routine.sv): the dword at the gate's byte 2 (the selector, the gate's type above
    it), CS's descriptor (or its long form), the offset as the gate's two words, the handler's linear
    address, PUSHF's image (RF set by a fault), the frame (each store's data after its address: the store
    queue pairs them), FLAGS_LOAD (IF cleared by an interrupt gate), CS's selector, ESP, and a JUMP_ALWAYS
    to the linear address (17 micro-ops; 19 with an error code). IRET is the same sequence's: CS, its
    descriptor, EIP, the linear address, EFLAGS by FLAGS_LOAD (IF kept), CS, ESP, the jump (9). HLT now has
    its own micro-op flag (`halts`), as rename stopping at it is still M6d's. *Found on the way*: the
    decoder's turn target overwrites a routine jump's immediate (so JUMP_ALWAYS goes to a, no b); the
    integer unit merges a byte-sized value (the event's micro-ops are dword-sized); the model ignores LOCK
    on a form that cannot be locked (no #UD), so the decoder does too, and the bench counts a locked
    sequence only for the lockable forms (and none for an instruction whose event was delivered). The bench
    takes the model's STEP_EVENT as the pseudo instruction's retirement, fails a program whose OUT 84h
    reports a check failed (HSoC's testlib; with HPRO_VERDICT, as core_system and the random system programs
    run: core_directed's programs use port 84h for data), and traces retirement with HPRO_TRACE. Checks:
    tb/core/events.asm (core_system, 8 buses, through HSoC's testlib): #DE (a zero divisor, past the size,
    IDIV's range ends), #UD (UD2, DAA, LMSW, 67h), LOCK ignored, INT n, INT 3, INTO set and clear, IF set (an
    interrupt gate clearing it, a trap gate keeping it, IRET restoring it), a delivery
    through code descriptors whose accessed bit is clear (INT n's long form, a fault's pseudo instruction's),
    IRETW, IRET to the next instruction setting DF (the decoder's guess for its jump: it redirects anyway);
    the frames compared in memory. D21 (latency.py): INT n with IRET 21.7 an instruction (the i486's
    32), INT 3 the same, INTO 0.5 (Agner's 5), INTO taken with IRET 13.6 (17), #UD with a handler's ADD and
    IRET 18.5 (22.3). Mutants (build/m6/mutants_m6c1.sh, _again.sh): 11, all caught (#DE missing a quotient of
    exactly 2^n, #DE on IDIV's most negative word quotient, INTO with OF clear, a trap pushing its own EIP, a
    fault's frame without RF, a trap gate clearing IF, an interrupt gate keeping it, IRET clearing it, the
    long form not put in again, an event retiring; and the delivery's jump not redirecting, caught by IRET
    to the next instruction once events.asm had it).
  - **M6c2's design (decided 2026-12-12).** In three parts: **M6c2a** every access's check and the micro-op order
    it needs; **M6c2b** the segment loads' checks (#GP(selector), #NP, SS's #SS), a far transfer's and LTR's,
    and the delivery's gate checks (IDT limit, type, presence); **M6c2c** the frame's range check (a far CALL,
    a delivery: moved to M6c4) and CS's limit at fetch.
    - *An access's check* (segment_check.sv, the model's mem.c check()): the committed hidden part (rename has
      held the access until every older write to its segment committed, M6b) against the offset, the size and
      whether it writes: a null segment, a write to code or read-only data, a read of execute-only code, the
      limit (G scaling it), expand-down's range (below the limit or past 64 K / 4 G by B). The linear space
      (a descriptor's or a gate's load) and I/O are never checked. The offset (the base, index and
      displacement without the segment's base) has an adder of its own beside the linear address's, and the
      compare is the next stage's (the load port's memory stage; the store address's done stage, core.sv), so
      neither stage's path grows by an adder.
    - *A fault is one bit into the ROB* (`faults`, from the load port's write stage or the store address's
      done): every access fault is #GP(0), or #SS(0) when the segment is SS, and the ROB keeps each micro-op's
      segment already (FDS's), so it makes the event_t at retirement. A faulting load completes at once
      (never blocked or missing: it asks for no line), so a retry is never checked: a load that waits passed.
    - *Every check before the first write* (decided, D28's order made whole): an instruction's store address
      now comes right after its loads, before its operation, its moves and its ESP's adjust; its data still
      last (the data takes the store queue entry of the latest store address before it, so only another store
      address may not come between). The read-modify-write forms (ADD m, r ...; SHLD, SHRD, XADD, CMPXCHG m),
      SETcc m, FNSTSW m, PUSHF and POP m change order; POP m's address, which the i486 forms with ESP after
      the pop, adds the step to its displacement when its base is ESP. LEAVE becomes the load of [EBP] into
      the temporary, ESP from EBP plus the step, then EBP from the temporary (it wrote ESP before its load).
      The x87's two-store forms (FSTP m80, FBSTP) keep their first store's data before the second's address:
      D84's, whose earlier stores stay.
  - **M6c2a built (2026-12-12): every access's segment check; every check before the first write**, as designed
    above. Checks: tb/core/faults.asm (core_system, 8 buses, through HSoC's testlib): #GP(0) for a null
    segment (a byte within its zero limit too), SMALL0's limit by a byte, word, dword and an eight-byte x87
    load (not 4-aligned: the fault before the assist), a flat dword across 4 G, DOWN0's expand-down range
    (and its 64 K top without B), every store form to RO0 with ZF set (MOV, ADD, INC, XADD, CMPXCHG, SETcc,
    POP m, FST: the bench compares the flags and registers after each delivery), a write through readable
    code, a read and a write through execute-only code; #SS(0) by MOV, POP and LEAVE past STACK0LIM; POP m
    through ESP. D21 (latency.py): unchanged (ADD m, r 5; XADD m 5; CMPXCHG m 6; ENTER; LEAVE 2.5 against
    3.5). Mutants (build/m6/mutants_m6c2a.sh, _again.sh): 15, all caught (the null check, a write to code,
    a read of execute-only code, G, the expand-down limit and top, the size, the 33rd bit, a faulting load
    waiting, #SS as #GP, the assist before the fault, the read-modify-write's, POP m's and XADD m's order,
    POP m's address); four survived the first run, each a gap in faults.asm (a null segment's zero limit
    faulting a dword anyway, only execute-only code written, no 16-bit expand-down, flags unchanged by the
    operation), closed.
  - **M6c2b's design (decided 2026-12-12): the descriptors' checks.**
    - *A descriptor's load checks it* (descriptor_check.sv, the model's load_segment, stack_segment,
      code_segment and load_tr), in the load port's write stage, as the bytes arrive: the micro-op says what
      the descriptor is for (uop_t's `descriptor_use`: a data segment's, SS's, a far JMP's or CALL's CS, a
      return's (RETF, IRET), a handler's (an exception's or an interrupt's: EXT set in the error code; INT n's,
      INT 3's, INTO's: clear), TR's, or none: LAR, LSL, VERR, VERW, which never fault). The selector (the
      load's index, before its FFF8h mask) and the use go with the load, through the load queue for a retry.
      The GDT's limit is the load's third source (rename's fixed third register, as reads_control's CONTROL),
      so an LGDT just before needs no wait; whether the selector is outside the GDT (TI, or past the limit) is
      found in the memory stage and kept with the load. CPL is the committed CS selector's RPL (CPL is 0 until
      M6c4, which will make every change of CPL redirect at retirement, so the committed CPL is always the
      instruction's).
    - *A fault is the load's event* (its value the event_t, as KIND_EVENT's: #GP(selector), #GP(0) for a
      null selector where one is refused, #NP, SS's #SS), raised only when the eight bytes are 4-aligned: a
      GDT not 4-aligned takes the assist, whose long form checks with its own load of the high dword (the
      locked read, the selector its index, masked; the use beside it), before the accessed bit's write. An
      event comes before the assist (as a segment's check does), so a descriptor that faults never has its
      accessed bit set: the model's order.
    - *The gate's checks* are one more micro-op of the delivery (KIND_PROTECTION, PROTECTION_GATE): the gate's
      loaded dword (its type, DPL and P above the selector) and the IDT's limit as operands, the vector,
      whether the event is software (INT n, INT 3, INTO: the gate's DPL against CPL) and EXT in its immediate
      (#GP(vector*8+2+EXT) for past the limit or the wrong type, #NP for not present). event_t and delivery_t
      gain `software`.
    - *A fault in a delivery* is an event like any other: the front end delivers it in turn, with EXT set
      for an exception's (the model's deliver() loop). The double fault's rule (a contributory fault in a
      contributory one's delivery is #DF) is M6c4's; until then the checks keep to a benign first event.
  - **M6c2b built (2026-12-12): the descriptors' and gates' checks**, as designed above, and:
    - *A long form's check is an unlocked read* of the high dword before the locked one (and LTR's): first
      built checking the locked read itself, a faulting LTR left the bus locked (its unlocking store never
      came) and the core hung. One more micro-op on paths that are slow anyway (LTR 15.5 clocks, its bound
      50.5).
    - *The model reads every operand before its descriptor's check*, so the short form reads a far pointer's
      or a return's offset first (the long form after: it clobbers the temporary, and its short form read
      the same first), and IRET checks its EFLAGS read there too (a load with no destination: the
      temporaries are all in use).
    - *The bench* counts a locked sequence for LTR and for a long form only when the model's step finished
      (a faulting one never locks), and through a GDT not 4-aligned for a CS load (a far transfer, INT n,
      IRET) and for each delivery's handler too.
    - Checks: tb/core/descriptors.asm (core_system, 8 buses): each segment load's refusals (#NP, past the
      GDT, TI, execute-only code, a system descriptor, RPL above DPL; by MOV, POP and LFS; LFS's offset
      outside DOWN0 before its selector's #NP); SS's (null, read-only, RPL or DPL not CPL, code, #SS); CS's
      by far JMP, CALL, RETF and IRET (null, data, 16-bit code, a gate, RPL above CPL; IRET's EFLAGS past
      SS's limit first); LTR's (null, data, busy); the gates (not present, not a gate, past the IDT's limit,
      the handler data, null or not present; #UD's delivery through such a gate, its fault delivered with
      EXT); some again through a GDT not 4-aligned. D21 (latency.py): MOV Sreg 1 to 2 (the P6's 2.7), LES
      and LSS 3 (3.7), far JMP 2 (7.3), far CALL with RETF 3.25 (9.8), INT n with IRET 22.2 (32), #UD with a
      handler 18.8 (22.3), LTR 15.5 (50.5). Mutants (build/m6/mutants_m6c2b.sh, _again.sh): 19, all caught
      (a data segment's privilege, execute-only code as data, SS's RPL and type, 16-bit code, a transfer's
      RPL, a busy TSS (its first mutant was wrong: it still refused 0Bh), EXT, a null CS, SS or TR, outside
      the GDT, SS's #SS, a retry's outside, a misaligned descriptor's bytes, the assist before the event,
      the gate's type, the IDT's limit, a gate not present, the offset's and IRET's EFLAGS's order).
  - **M6c2c's design (decided 2026-12-12): CS's limit.**
    - *Checked at retirement* (rob.sv): an instruction whose last byte is past the committed CS limit (its
      EIP and length, less fetch_base: every address in flight is in that one frame) raises #GP(0) at its
      first micro-op, a fault, so nothing of it commits and its own EIP is pushed: the model's fetch, which
      faults at the first byte past the limit (a far transfer's target too, after the transfer). A limit of
      4 G never faults, even for an instruction that wraps (the model's EIP wraps). Retirement stops after
      an instruction that commits CS, so the next is compared with the new limit (a far transfer that keeps
      the base does not redirect, M6b3). The front end's pseudo instruction (`delivers`: its bytes were not
      fetched) is never checked. Why at retirement: at decode the limit might be stale (an older far
      transfer to the same base and another limit in flight), and making such a transfer redirect would cost
      a flush (a far JMP's 2 clocks against the P6's 7.3).
    - *The frame's range check moves to M6c4* (decided): a far CALL's or a delivery's push that faults at
      CPL 0 is #SS, whose delivery pushes on the same stack and faults again: #DF, M6c4's. Only there can a
      check see what the frame wrote.
  - **M6c2c built (2026-12-13): CS's limit**, as designed, and as built:
    - *Each micro-op carries `fetched`*, the bytes of its instruction the model has fetched by it, and the
      ROB keeps their last one's offset (eip less fetch_base, plus fetched, less 1: 33 bits; 0 checks none).
      The model fetches as it executes, so the first micro-op checks the whole instruction but for two
      kinds: one that reads its memory operand before it fetches its immediate (the ALU group's, IMUL's, a
      shift's, TEST's: the model's exec.c), whose first micro-op checks the head and the next, after the
      load, the immediate (a memory fault comes first; a displacement across the limit comes before it); and
      an unknown instruction, whose #UD the model raises after its opcode (an opcode it has no case for:
      opcode_form's new `known_opcode`, kept in the shape) or after its ModRM and displacement (BT's group's
      imm8 not yet fetched). A string's micro-ops all check the whole (a string never loads CS).
    - *The limit is a register* (core.sv's `code_bound`, the committed limit a clock late, for timing: 4 G a
      bound past any byte), so retirement stops after a micro-op that loads CS and pauses the next clock: a
      far JMP 2 to 3 clocks (the P6's 7.3), INT n with IRET 22.2 to 23.7 (32).
    - *Checked done or not* (an I/O read or a locked one past the limit must not run at the head first), so
      it skips an entry allocated the clock before (`born`): the allocated fields' RAM is read a clock ahead,
      and its word is stale then (found by the first run: a delivery's new entries raised the old ones'
      fault).
    - *82h* (80h's alias, which the model runs) was outside the decoders' set, so the core raised #UD:
      found comparing the model's cases with opcode_form's; now in. The rest of the model's cases are in
      the set but MOV to and from DRn and TRn (M6f).
    - Checks: tb/core/code_limit.asm (core_system, 8 buses): an instruction across the limit, one ending at
      it, a jump's target past it; the read-before-immediate forms (#SS first, a displacement across first,
      nothing written); #UD against the limit (UD2, BOUND, BT's group /0, LEA's register form, 67h, 66h
      D6h); far JMPs (a target past, a lower limit loaded with its target just past, into a flat CS); REP
      STOSB; INT n to a handler past the limit, IRET past it; a 4 G limit wrapped across. events.asm: 82h.
      The bench counts only accessed bits an instruction sets (a store may clear one). Latency within every
      bound (latency_c2c.log). Mutants (build/m6/mutants_m6c2c*.sh): 15, all caught; three only after the
      test grew: a locked RMW across the limit (the check waiting for done let its locked read run), two
      prefixes before an unknown opcode (one passed on), and the lower-limit far JMP predicted and after a
      DIV and two NOPs, so its selector's move retires first in a clock with its target last (without the
      stop after a CS load, the target was checked against the old limit).
  - **M6c3's design (decided 2026-12-13).** In parts: **M6c3a** a fault inside a string; **M6c3b** D84's
    instructions (their earlier stores kept) and the eight-byte stores; **M6c3c** the x87 images (FLDENV,
    FRSTOR: none of the image applied).
    - *A REP string's batch ends before its first element that would fault* (integer_unit.sv): the model
      steps a REP string an element at a time, so at a fault ECX, ESI and EDI are the faulting element's and
      the elements before it are done. A batch moves ECX at its setup and ESI and EDI after its last element,
      and its elements' stores commit as they retire, so a fault inside a batch would leave its earlier
      stores written with the registers as they were before it, and running the batch again is not the same
      (MOVS over itself, INS, OUTS). So the setup (and a predicted batch's check) clips the batch to the
      elements whose checks pass, against the committed hidden parts of the source's segment and of ES (the
      bound in the direction of the pointers: the limit, an expand-down segment's top, 0 going down, or an
      expand-down segment's limit; at 4 G's wrap it ends too, conservatively, the next setup counting on).
      A batch then faults only at its first element, after the registers moved for the batch before; when
      that first element's check fails, the batch is that one element and ECX stays (its own micro-op raises
      the event, by the same check). A clipped predicted batch differs from its prediction, so its check
      redirects and the setup runs (the prediction forgotten). The setup reads two segments' hidden parts,
      so it waits at rename while any segment load is in flight (as a memory micro-op waits for its own).
      Why: the batches keep their speed (D21's strings), and nothing is undone; the alternatives (an
      element's own register moves, or undoing committed stores) cost every element or cannot be done.
      SCAS and CMPS with REP move their registers in each element already; clipping them changes nothing.
      For paging (M6e) a batch will end at a page boundary too.
  - **M6c3a built (2026-12-13): a fault inside a string**, as designed. The setup's immediate (string_setup_t)
    gains the element's size, DF, which pointers address what (the source's segment; whether the destination
    is written), and the integer unit (given the committed hidden parts) checks the first element with two
    segment_checks and counts the elements within each segment's bound; a string's setup or check waits at
    rename while any segment load is in flight (`sets_up_batch`). Latency: every string row as before.
    *Found on the way*, by stage C's random programs (now in core_random_system: M6c covers what they raise):
    the delivery's EFLAGS image (FLAGS_PUSHF in routine.sv) did not read the flags (`reads_flags`), so INT n
    pushed the committed flags, not those in flight (an M6c1 bug: events.asm's flags were committed by
    then; it now has a slow flag writer just before INT 20h).
    Checks: tb/core/string_faults.asm (core_system, 8 buses): REP STOSD across SMALL0's limit (and predicted,
    after three runs that fit), REP MOVSB from FS, REP STOSB down DOWN0, REP MOVSD from SS (#SS), REP LODSD,
    REPE CMPSB, REP MOVSD in pairs, a first element past the limit (ECX kept), ECX 0, ES loaded just before
    its REP, a read-only destination, down past offset 0, up a 16-bit expand-down segment; stage C's 200
    random programs. Mutants (build/m6/mutants_m6c3a.sh, mutants_pushf.sh): 11, all caught (no clipping,
    ECX moved past a faulting first element, an element with ECX 0, expand-down going down, a 16-bit
    expand-down top, the destination's write check, the source's bound and first element, the setup's wait,
    the bound's direction; the delivery's EFLAGS without the flags in flight).
  - **M6c3b built (2026-12-13): D84's stores, the eight-byte accesses, a suppressed store.** The model writes
    an instruction's stores in order, dword by dword (or word by word), and a fault keeps those before it with
    the registers and the x87 state restored; the bench compares the two whole memories at the end, so HPro
    must write exactly the model's bytes. *Decided*, each the smallest change that gives the model's bytes:
    - *An eight-byte access is the model's two dwords*, each checked (segment_check.sv's `second_faults`,
      the second at offset + 4 wrapping at 4 G, as the model's offset does: eight bytes at FFFFFFFCh of a
      4 G segment pass). A load faults if either does; a store whose second alone fails takes the assist, as
      one not 4-aligned does, and its long form's dword stores keep the first. (FST, FISTP m64; FSTP m80 and
      FBSTP, whose word after the eight bytes is its own store.)
    - *FNSAVE's registers are stored as the model's dwords*: a register pair's twenty bytes as five dwords,
      ST(2q)'s significand as it is, then two dwords cut from ST(2q)'s sign and exponent and ST(2q + 1)'s
      significand, and one from ST(2q + 1)'s upper six bytes (X87_JOIN's new cut: `{b, a}` from a's byte
      2 × immediate[7:5], into the x87 temporary). The pieces as they were (two dwords and a word a
      register) sit two bytes off the model's dwords for every odd register, so a limit inside the register
      area kept other bytes. Five stores and two cuts a pair against six stores: FNSAVE 40.67 -> 36.67 clocks
      (bound 47).
    - *An instruction's raised flags and data pointer apply as its last micro-op commits* (core.sv's held
      `committed_raised`, `committed_pointed`, as C1's round-up already was; a flush drops them), so a fault
      after the first store leaves the x87's state as it was.
    - *A store its own unmasked exception suppresses is not checked* (the model's `suppressed` writes nothing
      and so checks nothing; found reading fpu.c: it predates M6c). rob.sv: a store address's fault is
      nothing once its instruction keeps (FBSTP's conversion first, a long form's first data), and waits for
      the converting data right after it (FST, FIST), whose unmasked IE, OE or UE suppresses it; at the last
      retire slot it waits a clock to see that data.
    SGDT and SIDT (the word, then the dword) and FNSTENV (its words in order) already stored as the model.
    PUSHA's mid-fault case needs a stack other than the handler's: M6c4's. Checks: tb/core/multiple_stores.asm
    (core_system, 8 buses). Mutants (build/m6/mutants_m6c3b.sh, _again): 13, all caught (two after
    multiple_stores gained FLD and FILD m64 with their second dword past the limit, and the suppressed store's
    address in each retire slot behind a DIV).
  - **M6c3c's design (2026-12-13): an image loaded across a limit applies none of it.** The model reads
    FLDENV's and FRSTOR's whole image first (dwords, or words for a 16-bit image), each checked, so a fault
    applies nothing; HPro applies each word as its load commits. *Decided: one check over the image before
    any load* (PROTECTION_IMAGE in the integer unit, after a LEA of its offset), not a checking load per
    unit (27 of them would take FRSTOR past its bound, 19.3 of 24 clocks). The image is within its bounds as
    the model's units each are when its first and last units are and it does not cross 4 G; across 4 G only
    a flat segment (expand-up, limit FFFFFFFFh) passes, and only with no unit straddling 4 G (the offset
    aligned to the unit). The integer unit's two segment_checks (M6c3a's string checks) check the two units;
    the check waits at rename while a segment load is in flight, as a string's setup does. *Found on the
    way*: the 16-bit FRSTOR's last window (eight bytes at 92) reads six bytes past its 94-byte image, so an
    image ending at the limit faulted where the model's doesn't (M5d4's); its last window becomes a word.
    For paging (M6e) the image's pages must be touched first too: a checking load of its last unit before the
    first that applies (the image spans two pages at most; the first unit's own load comes before any
    applied word).
  - **M6c3c built (2026-12-13)**, as designed: x87_image.sv's loads begin with a LEA of the image's offset
    and PROTECTION_IMAGE (image_check_t: its extent, its units dwords or words); the integer unit's two
    segment_checks take the first and last units (`reads_hidden_parts` makes it wait at rename as a string's
    setup does); `expands_down` joins `limit_of` in hpro_pkg. Latency: FRSTOR 19.32 -> 21.00 clocks (bound
    24), FLDENV 14 -> 12. Checks: tb/core/image_loads.asm (core_system, 8 buses): images ending at SMALL0's
    limit (the 16-bit FRSTOR's too), crossing it in the header or the registers, 4-aligned and not, ES
    loaded just before; through SS (#SS); expand-down DOWN0, at and below its limit and across 4 G; across
    4 G in a flat segment, with every unit within and with one across. The flat test fell away (its mutant
    survived as an equivalent): an image across 4 G whose first and last units pass is in a flat segment, as
    an expand-up limit below FFFFFFFFh fails its first unit and an expand-down one its last, so the check is
    the two units and a unit across 4 G. Mutants (build/m6/mutants_m6c3c.sh, _again): 10, 9 caught and the
    equivalent one gone (the 16-bit last window's after image_loads gained a 4-aligned 16-bit FRSTOR near the
    limit: the image at FA2h had taken the long form).
  - **M6c4's design (2026-12-13): ring changes, CPL's checks, the frames, #DF and shutdown.** The goal's
    measure: HSoC's own system.asm and int_fault.asm run on HPro against the model (today system.asm
    passes up to its IRETD to ring 3; int_fault reaches its #DF case). In the model CPL changes only by a
    delivery inward (the TSS's SS and ESP for the new level) and by IRET or RETF outward (the outer SS and
    ESP popped; DS to GS that the outer level may not use nulled); far JMP and CALL keep CPL (no gates).
    *Decided*:
    - *A change of CPL refetches as it commits*: CS's selector move whose RPL differs from CPL (rob.sv),
      so every younger micro-op runs with the committed CPL, and the decoders may read it.
    - *A ring change is the assist's*: the same-level forms stay as they are (fast); the short form's CS
      descriptor load (its eight bytes) takes the assist when the transfer changes level (a return's RPL
      above CPL; a handler's DPL below it, not conforming), its value saying so, and the front end decodes
      the instruction again in its ring-change form (the long form's descriptors, the outer or inner stack).
      Why: whether the level changes is known only from the selector popped or the gate read; a transfer
      that changes it is rare (an interrupt from ring 3 and its IRET), and its form is long.
    - *Two more temporaries* (TEMPORARY4, TEMPORARY5): a ring change holds five values at once (IRET's
      offset, CS, EFLAGS, outer ESP and SS, all read from the old stack before SS changes).
    - *The stacks' checks*: PROTECTION_STACK_LEVEL (the new SS's RPL against the level: #GP, or a delivery's
      #TS with EXT), the descriptor's uses USE_OUTER_STACK and USE_INNER_STACK (the RPL as the level),
      PROTECTION_TASK_STACK (TR present, its SS and ESP field within its limit: #TS; its value the field's
      linear address), PROTECTION_FRAME (the inner frame's room against the new SS's dwords: #SS(SS)).
      DS to GS are nulled as an outward CS commits (core.sv: no micro-ops; the refetch follows).
    - *CPL's checks at decode*: HLT, LGDT, LIDT, LTR, MOV CRn, CLTS, INVD, WBINVD at CPL > 0, and CLI,
      STI, IN, OUT, INS, OUTS at CPL > IOPL, decode as #GP(0) (as an instruction outside the set decodes
      as #UD); POPF's and IRET's flags keep IF and IOPL by the model's rules (the integer unit: CPL and the
      decoded flags it has).
    - *A frame is checked whole before its first store* (PROTECTION_IMAGE's check, on the stack: a delivery
      at the same level, a far CALL, ENTER with a level), as the model writes none of a faulting frame (they
      are not D84's); a delivery's fault is #DF by the model's classes, and one in #DF's shutdown (rename
      held, as HLT's, with no event to end it; the bench ends there as the model's runner does).
    - *Steps*: **M6c4a** the refetch, the assist's ring-change form, the temporaries, IRET and RETF outward
      (rings_out.asm: to ring 3 with IOPL 3, the outer stack's checks at CPL 0); **M6c4b** the delivery
      inward through the TSS (#TS, the frame's room); **M6c4c** CPL's checks (system.asm whole); **M6c4d**
      the frames, #DF, shutdown (int_fault.asm), PUSHA's mid-fault case on a ring-3 stack.
  - **M6c4a-c built (2026-12-13): ring changes both ways, CPL's checks**, as designed, with these settled in
    the building:
    - *The assist's value is the transfer's form* (hpro_pkg's transfer_form_t: the ring change, and which of
      CS's and the new stack's descriptors is long), from any assisting load (load_port.sv: a descriptor
      read's, else 0; rob.sv takes it from a load). A descriptor whose accessed bit is clear takes the assist
      again inside the ring-change form, for its own long form only: the other's bit, already set, is not
      written again (the model writes none that is set; under paging a write would set a page's D bit). A
      GDT not 4-aligned makes both long, every time (as its long form already writes every bit it reads). A
      handler's level is read from its descriptor, unknown while its eight bytes are not 4-aligned: its long
      form's dword check finds it (USE_HANDLER's dword read assists too).
    - *The inward form* (routine.sv): the handler's selector made its level (SYSTEM_HANDLER_SELECTOR); the
      TSS's field from TR's hidden part (PROTECTION_TASK_STACK, the integer unit given TR's descriptor;
      rename waits while LTR is in flight, as for a segment load); the new SS's level, then its descriptor
      (USE_INNER_STACK: #TS for null, outside, type; #SS not present); the frame's room from its two dwords
      (PROTECTION_ROOM: its third source the low dword), raised as a level check's TI difference (PROTECTION_
      STACK_LEVEL compares RPL and TI, with the immediate's event: the protection functions are 16, full);
      then the frame stored linear at the stack's base plus the new ESP, before SS, ESP and CS move (the old
      SS and ESP read as they are). 41 micro-ops (56 with both long); INT n from ring 3 is within the i486's
      71 clocks.
    - *Two descriptor uses more* (USE_OUTER_RETURN, USE_OUTER_STACK, USE_INNER_HANDLER(_EXTERNAL),
      USE_INNER_STACK(_EXTERNAL): descriptor_use_t is four bits): the ring-change form's reads check as the
      short form's but do not take the level's assist again.
    - *CPL's checks at decode* (decoder.sv's `refused`): MOV CRn, DRn, TRn at CPL > 0 are #GP(0) before
      their #UD (CR1, TR0: the model's order), LGDT's, LIDT's, INVLPG's register forms #UD first; REP INS and
      OUTS take the check in their setup (string_setup_t's `refused`: #GP(0) unless ECX is 0, the batch
      empty), as the model checks in its first element. POPF's and IRET's IOPL and IF kept by the integer
      unit (its CPL, the decoders' IOPL in the immediate).
    - *The bench* ends a program at an HLT only at CPL 0 (above, HLT raises #GP: system.asm's check 53 had
      ended it there, unseen), and counts a ring change through a GDT not 4-aligned as two locked sequences.
    - Tests: rings.asm (both ways at levels 0 to 3, the 16-bit forms, the nulling, the long forms, a GDT not
      4-aligned, the outward faults; the TSS's stack refused or taken, from ring 3 with conforming handlers),
      cpl_checks.asm; HSoC's system.asm passes whole.
  - **M6c4d built (2026-12-13): #DF, shutdown, RF, frames whole, the inward prediction.**
    - *#DF and shutdown in core.sv's event commit*: while an exception's delivery is in flight (the front
      end's pseudo instruction for an event not INT n's, INT 3's or INTO's; from its event until the first
      instruction retires whole, an assist's flush keeping it), an event it raises meets its vector by the
      model's classes (contributory twice, or #PF then any but benign: #DF, code 0); one raised delivering #DF
      shuts down: no event is delivered, fetch restarts at the instruction (harmless) and rename holds
      (`shutdown`, until reset; M6d: NMI). No special bus cycle yet, as HLT has none (M6d).
    - *RF is a decoded flag* (found by int_fault.asm: an INT n after the #TS handler's IRET pushed RF clear;
      the model's is set). POPF and IRET load it; the decoders clear it after every instruction, and commit
      clears it at an instruction's end unless the instruction wrote the decoded flags (`decoded_written`);
      a frame pushes it as it stands (a fault's set); PUSHF's image has it clear; a handler starts with it
      clear (FLAGS_HANDLER, split from IRET's FLAGS_LOAD: the gate's IF rule and RF's clearing are the
      handler's alone).
    - *A frame checked whole before its first store* (found by frames.asm's marked bytes: the end compare
      had missed it, PUSHAD overwriting them): PROTECTION_IMAGE through SS, its image_check_t given `below`
      (the frame's bytes under ESP) so the check is one micro-op on ESP: a delivery at the same level, a far
      CALL, and ENTER with a level (the frame below ESP and, from level 2, the copies' reads below EBP: a
      copy's read past the limit would otherwise leave EBP's push written). The delivery's long form now has
      29 micro-ops (segment_uops 32, every step's four in range).
    - *An inward delivery is predicted* (found by the latency row "retf out; int in", 12.89 a link against
      12.56: the INT inward took 64 clocks, then 12 to the handler, against the i486's 71, most of it the
      short form's trip to its assist). Above CPL 0 a delivery decodes in the ring-change form at once while
      the front end's `inward_expected` holds; a handler that keeps the level (conforming, or DPL = CPL) takes
      the assist back (transfer_form_t's `level_kept`), which clears the bit until the next ring change's
      assist. INT inward now 48 clocks.
    - *The bench* ends at a shutdown, as the model's: the model must shut down there too, and the program
      must have said so (OUT 86h, EAX 5Dh, HSoC's runner's rule); a shutdown not announced fails. It names
      the first byte that differs at a head access.
    - Latency (tools/latency.py, new rows): INT n inward with IRET outward 44.2 an instruction (bound
      (71 + 36) / 2 = 53.5; 52.4 before the prediction); RETF outward and INT inward with the CALL, PUSHes, ADD
      and RET around them 11.1 (bound 113 / 9 = 12.56; 12.89 before it: slower, the bug). Every row within the
      P6's.
    - Tests: frames.asm (both edges of a page-limited ring 3 stack, every frame kind, ENTER's copy, PUSHAD's
      D84, ring 3 handlers keeping the level); HSoC's int_fault.asm passes (its end the announced shutdown).
      core_system now runs rings, cpl_checks, frames and HSoC's int_soft, system and int_fault on 8 buses.
    - Mutants (build/m6/mutants_m6c4.sh, _again): 24. Caught 19 at first; of the rest, two were dead code,
      now removed (CS's descriptor long for a stack's misaligned read, which never comes: CS's assist makes
      both long first; and the delivery's end in its event's clock, which never comes: its jump always
      redirects); and two more, found dead by tests made to catch them (cpl_checks.asm's 82-85: a RETF out
      with no redirect, CLI after it; an INT in, predicted, to a handler whose first instruction is CLI; a
      RETF out to code not yet accessed): the ROB's refetch at a change of CPL (a jump that always redirects
      at retirement follows every one: a delivery's, IRET's, a ring change's) and CS's long form choosing the
      instruction's long form (the ring-change form reads its descriptors itself), both removed.
      `inward_expected` survives every check but the clocks: without it an INT n and IRET at ring 3 take 31.3
      clocks an instruction, with it 23.2 (bound 32, the new row "int n; iret ring 3"): kept.
  - **Vivado on this machine (2026-12-13).** Vivado 2026.1 (installed by the user, ~/Xilinx, the Zynq
    UltraScale+ and Kria devices only) needs a licence even free: the Basic tier, node-locked to WSL's MAC
    (if WSL's adapter changes MAC, the free licence is made again). Two system pieces missing, met without a
    system package: en_US.UTF-8 (a user copy by localedef, found by LOCPATH) and libncurses.so.5 and
    libtinfo.so.5 (links to the .so.6 in ~/.local/lib/vivado-compat). tools/vivado.sh: a design out of
    context on xck26-sfvc784-2LV-c, 4 threads, 12 GB, its LUTs, registers, BRAM, URAM, DSPs and Fmax.
    **The user's direction (2026-12-13): room left on the XCK26 may go to more of the core (a larger ROB, more
    integer units and the like), but only once everything else is finished**: the sweeps above (build/perf/
    size_sweep.txt: ROB 48 -3.1%, ROB 64 -6.9%, three decoders, the L2) are where that work starts.
    **The core on the XCK26, first synthesis (2026-12-13, build/vivado/core): 174,231 LUTs (149% of 117,120),
    50,984 flops, 13 RAMB36 and 73 RAMB18 (35% of the block RAM), 207 DSPs (17%): it does not fit.** By block
    (LUTs): the front end 57K (the routine 14K, the fetch queue 12K, the micro-op queue 11K, decoder 0 4.5K),
    the x87 44K (the transcendental unit 30K and 183 DSPs: FPATAN alone 10K), the integer queue 11K, the ROB
    9K, the code cache 9K (was 14K: below). Synthesis flattened needs one process (each forked process took
    4 GB more: with four, out of memory) and 26 minutes. The A9's 44.5K ALMs (2026-12-12) were before most
    of the x87 and M6. **Decided: area work to fit the XCK26, D21 whole**, as the user chose the KV260: first
    the routine into a ROM, and the x87 transcendentals rebuilt to the Pentium Pro's latencies (FSIN up to
    about 100 clocks, FPATAN 150: one iterative unit, shared, fits them in a fraction of 30K); Fmax meanwhile
    from place and route on the XCZU7EV (the same fabric and speed grade, 230K LUTs).
    **The core's Fmax, first (2026-12-13, placed and routed on the XCZU7EV-2LV at 7 ns, build/vivado/core_zu7):
    48.8 MHz** (173,484 LUTs, 207 DSPs, 49.5 BRAM36), so about 13 fps (3.67M clocks a frame). The worst path
    20.5 ns, 49 levels (16 CARRY8), 65% routing: the decode clock, aligned_window into the return stack
    (`returns`), the decoded micro-ops, `known_value`, the order history. By the synthesized netlist's
    3,000 worst endpoints (paths/paths.txt, estimates at 7 ns): the decode clock to -10.5 ns; then the aligner
    (aligned_window into itself) -4.4, the store data port's x87 bypass into the store queue -4.3; nothing
    else among them. So 35 fps on the KV260 asks about 2.7 times this Fmax (128 MHz or more) and 40% less
    area. **Decided: the decode clock split first** (its paths now nearly twice the next; the plan's rule
    above: the front end's added clock costs 1.4% of the clocks a frame), then timing and area worked block
    by block against the XCK26, each step measured.
    **Why the decode clock grew unseen (the user's question, 2026-12-13):** D10's budget (20-25 FO4) was last
    measured on the whole core at M3a (33.2 FO4, already over); from M3d3/M4c1 the whole-core FO4 flow could
    not run (Yosys, then the machine's memory), and the plan moved to "FO4 per block where a path asks": M4's
    return stack, M5's x87 stack and M6's strings and routines all landed in the decode clock with no
    whole-core check. **Decided: the depth gate back, at every milestone, measured on the target**: the
    synthesized core's worst paths in Vivado (the XCK26's speed grade, build/vivado), each under the stage
    budget for 128 MHz or more (about 7.5 ns); no milestone commits with a path over it. **Decided too (the
    user, 2026-12-13): FO4 counted again, block by block** (`make blocks_fo4`, tools/fo4_blocks.sh: each of
    the core's blocks through tools/timing.sh alone, its inputs at the clock, its outputs due at it), so the
    depth carries to silicon as well as to the XCK26: Vivado's nanoseconds are the FPGA's (two-thirds of a path
    routing), FO4 the gates'. Both gates at every milestone: Vivado for the paths between blocks, FO4 for each
    block's own, against D10's 20-25.
    **Built (2026-12-13): the routine's lists as tables (D10).** The 18.4 ns path was the routine's: each long
    list (a segment load's, a ring change's, a protection instruction's) placed its micro-ops at `n++`, an
    `int` bumped item by item under each condition, 15 adders in a row, then every place compared with the
    clock's. Each list is now named items, each made from the instruction as it stands, and its order a
    function of its form alone (which instruction, the assists' long forms, an error code), evaluated for
    every form as the design is built: a table looked up, then the clock's items chosen. Alone in Vivado: 11.6
    ns (42 levels) and 17,018 LUTs before, 4.1 ns (14 levels) and 4,468 LUTs after. Narrowing `n` alone gave
    9.0 ns at 34,399 LUTs (measured, dropped). x87_image (FNSAVE, FRSTOR, FNSTENV, FLDENV) likewise: every
    micro-op made at its fixed place, the clock's chosen by step (FRSTOR's splices made for each image size,
    then chosen). Both checked against the old modules on random inputs, every clock (build/routine_equivalence,
    build/x87_image_equivalence: 0 of 1,000,000 instructions and 0 of 300,000 images differ). Measured with the
    new routine (the old x87_image still in): 83.9 MHz routed on the ZU7EV (from 53.8), 166,015 LUTs (from
    175,352); the worst path then x87_image's, its micro-op's place divided by 6 and 12 as it decodes (11.9 ns,
    41 levels), which the rewrite removes. FRSTOR's splice order is a table too (Yosys took over five minutes
    on the loop that searched it, 38 s on the table). With both: 86.6 MHz, 162,543 LUTs.
    **Measured (2026-12-13): FO4 block by block** (`make blocks_fo4`, osu035, 157 ps an FO4; a block's inputs at
    0): rename 25.2, integer_queue 30.4, memory_queue 38.8, integer_port 64.9 (65.3 with the divider), load_port
    46.3, store_address_port 23.2, store_data_port 60.3, x87_queue 19.1, store_queue 24.4, load_queue 21.8,
    code_cache 29.8, data_memory 29.8, rob 40.1; front_end and x87_port past Yosys's 8 GB (to be counted by
    their parts). The integer port's: its execute stage, 73.8 by paths.py; integer_unit alone 63.9, of which a
    REP string's batch 24 (39.8 without it: then `raises`, the protection checks, 45.3, and the ALU's flags
    33.3).
    **Decided (2026-12-13): the paths over 7.5 ns, worst first, each without a clock more where D21 has no room**
    (vivado.sh now lists the 1000 worst endpoints, TOP.paths: grouped by the blocks they join):
    - *FST m32/m64's conversion* (x87_store_convert.sv; the store data port, 11.5 ns): no clock more (FSTP m32
      forwarded to FLD m32 is the P6's 2 a pair, measured 2). Its steps ran in a row (exponent, shift, round,
      increment, the exponent again, overflow, packing); now a normal number rounds from its significand
      unshifted, its bits packed as stored so one increment also carries into the exponent, overflow decided
      from the exponent beside it; only a tiny one is shifted. Alone: 9.3 to 6.2 ns. Checked against the old
      on 5,000,000 values biased to the limits (0 differ; a mutant at the overflow bound found).
    - *Store forwarding's shift* (store_queue.sv): the bytes from the store's first to the load's, made with the
      pick in the memory stage and registered with it, so the write stage selects one store's data and shifts
      it once (it subtracted each entry's offset and shifted each, then ORed them).
    - *FBSTP's integer* (x87_bcd.sv, 11.5 ns): the operands registered at the start and the integer made in the
      setup clock, which was idle; then (still 10.2 ns: the rounding, the negate, the compare with 10^18) in two,
      the rounded integer registered between. The step count is then FBSTP's 30 for an invalid operand too:
      FBLD 10 clocks to its result (9 before), FBSTP 34 (33; its indefinite 7). D21's rows have the room: FBLD
      + FSTP 11 against 13, FBSTP + FLD 34 against 55.3.
    - *The x87 adder's round stage* (11.4 ns): the shift's limit made from the exponent in the align stage; the
      rounded significand made both ways (truncated, incremented) and chosen by the round-up; the carry out
      (every truncated bit one) and both exponents made beside them, overflow and tiny chosen from both.
      Checked against the host (1,000,000).
    - *The known ECX, ESI, EDI* (front_end.sv, D1's 11.1 ns path through the branch targets' adders into a
      micro-op's immediate): the value is the instruction's last dword as the decoder finds it, for MOV r32,
      imm32 (B8h-BFh, C7h to a register: the decoder's `immediate_move`), no longer the micro-op's immediate.
    - *A REP string's batch* (integer_unit.sv, 11.0 ns, the FO4 above): four candidates made side by side, each
      with ECX after it and whether it is the one predicted (ECX's count, each pointer's room, the first
      element alone), then chosen by the rooms' compares: no adder after the choice. Checked against the old
      unit on 2,000,000 micro-ops, half string setups and checks near their limits (a mutant at the bound
      found).
    - *A descriptor load's index mask* (load_port.sv, into the cache's tag RAM address): whether the load is a
      descriptor's, registered at read.
    - Measured with the first four (the store conversion, the forwarding shift, FBSTP's first setup clock, the
      adder): **97.5 MHz** routed on the ZU7EV (from 86.6), 162,147 LUTs. integer_unit with the string batch's
      candidates: 49.8 FO4 (from 63.9).
    - *FIST's conversion* (x87_store_integer.sv, the store data port's 10.2 ns after the FST change): the
      integer part and one more, each negated (-(w + 1) is ~w), and the range's check each way, all made beside
      the round-up and chosen by it, in place of the round's increment, then the negate, then the compare.
      Checked against the host (1,000,000).
    - Left for now: the bus interface's 128 code_bytes enables (HSoC's unit, 8.7 ns of route on the large
      ZU7EV: placement), and the x87 port's write claims into the queues' wakeups (a scheduler change: next).
    - Measured with FIST, the second BCD setup clock, the known values' last dword, the string candidates and
      the descriptor flag: **118.8 MHz** routed on the ZU7EV (from 97.5), 162,056 LUTs. The worst left: the
      known values again (8.4 ns: the decoders' destination into them), the x87 loads' conversion (8.4: store
      forwarding's data, then FILD's negate, then its leading zeros, then the shift), FST's conversion (8.3),
      the gshare into fetch (8.2), the integer port's ALU loop (8.2), the x87 port's claims into the integer
      queue (8.2).
    - *The known ECX, ESI, EDI, again* (front_end.sv): taken from D2's registered instructions as D2 drains,
      and given to the sequencer with D2's applied (`known_now`), so a MOV just before a REP still counts and
      no decoder is in the path.
    - *FILD's conversion* (now x87_load_integer.sv, out of load_port.sv): the leading zeros counted beside the
      negate, from the complement of a negative integer (as many as its magnitude's, but for -2^j: its
      significand then 2^63, one zero fewer, a constant chosen). Checked against the host (1,000,000; a mutant
      at that exponent found), a test of its own (`core_x87_load_integer`).
    - *FST's conversion, again*: the exponent no longer remapped (a register denormal's 0 is tiny as its 1 was,
      every bit shifted out by either); a tiny value's bits below the half from a mask of the shift, beside
      the shift; the normal and tiny values each made with its increment beside its round-up, and chosen at
      the end. Checked against the host (1,000,000) and the first form (5,000,000).
    - *Area: the transcendental unit's tables in block RAM* (they were LUTs: the arctangent's 11.7K): each table
      read alone into a register (a block RAM's read), its use after it: sin 0 and cos 0 from the table's row 0
      (no mux before the register), the seeds' shifts after it, atan 1 (row 4096) a constant so the table is
      4096 rows (8192 with it: 24 RAMB36). Values and clocks unchanged (1,000,000 against the host).
    - Measured with these four: **120.5 MHz** routed on the ZU7EV, 154,670 LUTs (7.4K fewer: the tables), 72
      BRAM36. The worst paths are now a flat band at 8.1 to 8.3 ns over many blocks: a REP batch's rooms from
      the descriptors chosen in execute (the integer port), D1's direct target into the micro-ops' immediates,
      the divider's normalize, store forwarding into the ROB's x87 values, the x87 result into the store
      queue.
    - *A REP batch's segments* (integer_port.sv, integer_unit.sv): the two descriptors its checks and rooms read
      (a string's source segment's and ES's, an image's segment's) chosen at read and registered, not chosen
      from the six in execute. None changes while the micro-op is in flight: it waits at dispatch while a
      segment load is (core.sv's segment_waits). Checked against the old unit (2,000,000 micro-ops).
    - *A direct branch's target* (decoder.sv, decode_prediction.sv): put in its micro-op in D2, from the target
      D1 registers for the prediction, as a jump's prediction already was; the decoder leaves it out, so D1's
      target adder no longer feeds the immediates' muxes.
    - *x87_normalize's limit* (the divider's 8.3 ns, the multiplier's and the transcendental unit's too): the
      shift as far as exponent 1 allows counted, not compared: the leading zeros of the value with a 1 put at
      exponent 1's bit, so no compare sits between the count and the shift. The divider's short path (a divisor
      of 1.0) has its exponent made at setup, no adder before the normalize. Checked against the old module
      (3,000,000, the exponent near the floor; a mutant at it found) and the host (multiplier, divider).
    - Measured with these: 109.0 MHz, 154,290 LUTs. The three groups fixed are gone from the 1000 worst (the
      integer port's, the divider's, D1's target), but the rest are slower by placement alone: store
      forwarding into FILD's conversion is the same 15 levels and 2.3 ns of logic as in the run before, with
      6.8 ns of route against 5.7. **Decided: a fix is judged by its paths' logic (levels, logic delay), which
      placement leaves alone; Fmax is taken as the band the runs give** (on the ZU7EV, four times the core's
      size, Vivado's default placement spreads it, and the route varies by a nanosecond from run to run).
    - *An instruction's branch kind* (decoder.sv, D1's worst after the target fix: the placed micro-ops' kinds
      mapped to the branch's kind after the placement's AND-OR, then searched): the kind is put in the
      operation and the closing jump (the micro-ops that branch) before placement, so placing carries it.
      Checked against the old decoder on 1,000,000 random inputs, 176,000 of them decoding a branch (a
      mutant at CALL's kind found).
    - *Area: the micro-op queue in banked flops* (uop_queue.sv, 14.3K LUTs, the core's third largest block):
      its ring was a multiport RAM of 4 writes and 6 reads, 24 copies of a 254-bit micro-op; now flops in four
      banks (entry e in bank e mod 4), so a clock's four writes, at consecutive entries, are one to a bank and
      each entry takes one bank's micro-op, and the ring is read at once (no read a clock ahead, no bypass of
      last clock's writes). Alone: 6,968 LUTs, against the old's 11,997. Checked against the old queue clock by clock (1,000,000 clocks
      of random writes, reads and flushes; a mutant found).
    **Area (2026-12-14), by module, the hierarchy kept (synthesis alone, build/vivado/core_area): 148,943
    LUTs.** The x87 port 39.0K (the transcendental unit 23.8K: its trigonometric 5.7K, logarithm 6.0K,
    arctangent 4.8K, exponential 2.1K, its six multiplies 2.1K and their factors' choice, normalize 1.5K; the
    divider 4.6K, the exponent unit 2.9K, the multiplier 2.5K, BCD 1.7K, the adder 1.5K), fetch 12.8K (each
    byte's shape twice, 66h passed and not, kept for the ring's 64 bytes), the first decoder 10.4K (its
    routine 3.1K and x87 image 2.4K), the core's own 9.3K, the ROB 9.1K, the memory queue 7.0K, the micro-op
    queue 6.7K, the integer queue 5.9K, rename 5.4K. The XCK26 has 117,120 LUTs; a core routes at speed near
    100K. **Decided by the user (2026-12-14): the cuts that cost no performance first (no instruction's
    clocks past D21, no queue or decoder made smaller), then measure and decide again** (the other ways: cuts
    that cost IPC, each brought as a choice; or a larger part).
    **Decided (2026-12-14): logic shared where it never works in the same clock, first in the transcendental
    unit** (one method runs at a time, each with its own leading-zero counts and shifters): the operands'
    normal forms made once in the frame; two normalizers in the frame (a magnitude moved to its top bit at
    2^0, and where it was) for the methods' normalizations (r's in the reduction, the tangent's and the
    arctangent's N and D, the logarithm's argument, z and log); one funnel shifter (131 bits, a signed count)
    for their variable shifts (the reduction's |x| and q, a's fixed point, F2XM1's x, the logarithm's |x| 2^e
    and small z, the arctangent's p 2^d, w^2 and w (1 + v P); the logarithm's small z a clock later, its
    other shift there); the sine and cosine's E2 split over two clocks (S u and C u the clock after: their
    products come at E3 itself, the factors taken from the bank's outputs), so the bank is four multiplies,
    not six; and the divider's and the unit's x87_normalize one, the port's (one micro-op at a time in the
    iterative slot: the unit gives its value in the clock it normalizes, the divider each clock; the benches
    run each with it through tb/core/*_bench.sv). Measured alone, synthesis only: 23,750 -> 21,502 (the
    normalizers) -> 18,522 (the shifter: the trigonometric's own shifts were 1.6K of its 5.4K) -> 17,875 (the
    bank) LUTs, the normalize a further 1,460 out. Each step bit for bit the same on the host bench (0 of a
    million differ, 58,194 an ulp from the host's, 0 at the wrong clocks); the divider's bench 0 differ.
    The core with the hierarchy kept: 148,943 -> 141,762 LUTs (the unit 16,344 in place).
    **Decided (2026-12-14): one opcode_form a byte and map gives both forms, without 66h and with** (66h
    changes three: a 16-bit MOVZX from memory, POP SP, POP SP's r/m form; the fetch queue had a whole
    opcode_form for each size, 3.4K LUTs for the 34 kept). Exhaustively the same as the old pair
    (build/form_equivalence: 0 of 131,072 opcode, ModRM and map differ; a mutant 192).
    The core with the hierarchy kept: 138,874 LUTs (fetch 12.8K -> 10.4K).
    **Decided by the user (2026-12-14), asked at 138.9K with the free cuts left about 3-5K: keep the KV260 and
    cut IPC** (over a larger part, a ZU7EV board, or more free cuts first); then, the same day, before any cut
    was made: **undone. The target is a larger FPGA, and the goal 200 MHz with clocks per instruction the same
    as or fewer than the Pentium Pro's, FO4 counted.** The cuts' sweep had measured two before it was stopped
    (the whole core, hierarchy kept: rename and retire two wide 129,316 LUTs, -9.6K, +5.1% clocks; the store
    queue 8 136,207, -2.7K, +0.5%); none is taken. Timing stays on the xczu7ev-ffvc1156-2LV-e (the ZCU104's
    and ZCU106's part: 230K LUTs), now at 5 ns.
    **Measured (2026-12-14): FO4 block by block at the new goal's start** (`make blocks_fo4`, osu035, 157 ps an
    FO4, a block's inputs at 0): integer_port 57.2 (56.9 with the divider; 64.9 on 12-13), load_port 44.3
    (46.3), store_data_port 44.3 (60.3: FST's conversion), rob 40.9, memory_queue 37.7, integer_queue 30.2,
    code_cache 30.0, data_memory 29.4, rename 25.2, store_queue 24.4, store_address_port 23.2, load_queue
    21.8, x87_queue 19.3; front_end and x87_port past Yosys's 8 GB again (to be counted by their parts).
    **Measured (2026-12-14): the core at 5 ns on the ZU7EV** (build/vivado/core_zu7_200): 142,217 LUTs (62%),
    157 DSPs, 72 BRAM36, **110.1 MHz** (worst 9.085 ns), 71,427 endpoints failing. By the block each ends in
    (tools/vivado_blocks.tcl on the routed checkpoint, core.blocks: worst ns, failing, past 6/7/8 ns):
    transcendental 9.09 11,630 (9,385/2,218/232); the x87 port's own 8.87 (its multiplier into w_result);
    divider 8.73; store queue 8.65 3,115 (870 past 8: w_result's FST into store_data); front end 8.58 5,079
    (gshare into the history and the return stack); integer queue 8.52 (the x87 port's e_uop into its young
    bits); the ROB's x87 values 8.51 1,957 (store forwarding into FILD's conversion); data cache 8.50; the
    integer ports 8.47 (w_result into w_result); load port 8.43; rename 8.41; memory queue 8.33 (its micro-ops
    8.13, 3,525 past 7); the core's own 8.28 4,925; fetch 8.26 4,000; BTB 8.25 4,772; the ROB's results 8.18;
    the micro-op queue 8.02 6,097; the integer queue's micro-ops 7.80 6,192; the code lines 7.43; the write
    buffer 7.22; everything else under 7.1.
    **Decided (2026-12-14): the way to 200 MHz.** (1) First the loops D21 allows no clock in, which decide
    whether 200 MHz can be reached at the Pentium Pro's latencies at all: an ALU result bypassed into the next
    ALU micro-op, the integer queue's wakeup and select, the load's three clocks, rename's chain within a
    clock. Each is cut to what the loop itself needs; anything a loop carries that its next clock doesn't
    need (a fault, a rare micro-op's result) goes beside it or a clock later. The integer port's worst (8.47
    ns, 23 levels) is not the ALU: the bypassed operand goes through the REP string's batch and the segment
    limit check (destination_faults) into the redirect, and that into the result's mux. (2) Then the units
    with room in D21 (the transcendentals, the divider, BCD, the conversions, the front end within the
    Pentium Pro's mispredict penalty) take more stages; a unit shared between methods takes registered
    inputs, since a path through the shared shifter or normalizers from one method into another's register
    (x_q through F2XM1's shift into the arctangent's sum, 38 levels) never carries data but is timed. (3)
    Each change is checked as before (an equivalence bench or the host, make test, core_latency), and perf
    measures clocks a frame wherever a clock moves. Fmax is taken as a band (placement noise, about 1 ns
    run to run at 7 ns); a fix is judged by its paths' logic levels and delay.
    **Done (2026-12-14): the integer port's checks in three stages of their own** (integer_check.sv). KIND_SYSTEM's
    and KIND_PROTECTION's micro-ops (a REP string's setup and check, the protection checks, the probes, CPUID,
    the counter, a control register's or descriptor's piece) take a multiply's timing (hpro_pkg's writes_sixth:
    written the grant's sixth clock, woken from the first stage, so the queue's rules hold unchanged: a long
    wake blocks the port's one-clock grants, the divider's write blocks port 1's): the operands registered
    (c1), every check, room and value beside the others (c2), the batch chosen and the result merged (c3).
    D21 holds: REPE CMPSD 8 22.67 (29; 22 before), REP MOVSD 1 3 (3), every other string row as before; CPUID
    and RDTSC 4 (23-48, 31). make test green. FO4: integer_port 57.2 -> 40.9; its one-clock execute now about
    5 ns in osu035 (w_flags 5.07, w_result 4.97), the checks' c2 7.7 (an image's two adds into the segment
    check: to rebalance with c3 if Vivado ranks it).
    **Found (2026-12-14): the transcendental unit at 5 ns** (tools/vivado_registers.tcl: a block's failing
    registers, each with its worst path's levels and start). Its worst run through the shared units from one
    method into another's register (x_q through the operands' normal forms, F2XM1's shift input, the function
    mux and the shifter into the arctangent's sum, 38 levels; the arctangent's split numerator through the
    shared normalizer into the logarithm's lead, 36), and the bank's multiplies fail inside at 7.4-7.7 ns
    (the step's factor mux, decoded from `elapsed`, into the DSPs). The way: the operands' normal forms made
    at the start, the shared units' and the bank's inputs registered, the multiply given more stages. Every
    method has room for the clocks this adds but FPATAN (12 + 7M: seven dependent multiplies; 36 against 44),
    which needs an evaluation with fewer dependent multiplies first.
    **Decided (2026-12-14): the part is xczu7ev-ffvc1156-2-e**, the ZCU104's (the common ZU7EV board), at 0.85 V;
    the runs before used -2LV-e (0.72 V, slower). tools/vivado.sh defaults to it.
    **Measured (2026-12-14): the one-clock loops make 5 ns** (each block alone on the -2 part, its ports timed as
    registers, VIVADO_COMBINATIONAL): integer_queue 230.7 MHz (wakeup and select, 9 levels, 5,568 LUTs),
    integer_port 240.8 MHz (the bypass into the ALU into w_result, 11 levels; after the checks moved out). So the
    work is the paths between blocks and the units with room, not the loops D21 fixes.
    **Measured (2026-12-14): the core at 130.7 MHz on the -2 part** (build/vivado/core_zu7_2e: the checks in their
    own stages, the x87 e stage's classes from flops; 141,646 LUTs), worst 7.65 ns, none past 8. Its slowest now:
    FST's and FIST's conversions into the store queue (7.65, 22 levels); the load's write stage, where a forwarded
    store's data is chosen (`w_forward_store`), aligned, merged, converted for FLD, and taken into every
    consumer's read registers (the integer ports' operands 7.27, the x87 port's 7.45, the store data's 7.41, the
    ROB's x87 values 7.03); the transcendental unit (7.55); the front end's given micro-ops (7.41, 19 levels from
    the aligner's count); the load's failure (7.36, 13); the integer queue's young bits (7.13).
    **Decided (2026-12-14): the load joins the bypass as an integer port does.** A load's value was made in its
    write stage and taken, in the same clock, into each consumer's read registers (the integer and store ports'
    operands, the x87 port's, the store data's, the ROB's x87 values): the forwarded store's choice, its
    alignment, the merge, FLD's conversion and every consumer's read mux in one clock, across the blocks (7.0 to
    7.45 ns). Now its write stage is its finishing stage, and the value is registered in the load port (its write
    stage a clock later, as an integer port's): a consumer reading in the finishing stage takes the value from
    that register in its execute stage (hpro_pkg's producer_in and bypassed, the load one more producer), one
    reading a clock later takes it as it reads, as an integer port's write stage. No clock moves for a consumer
    (load to use stays 3); the load's ROB write and completion move a clock later, which only retirement sees.
    Every path between the blocks then starts at a register. The ROB's done bit for a load stays at its write
    stage (a flop), and a load retiring the next clock takes its outcome (value, assist, fault, event, x87 value
    and flags) from the load's result registers as they are written: with the done a clock later, retirement
    waited a clock on every load, and "retf out; int in" (at its bound, 113 clocks) took 114. Built
    (2026-12-14): make test green, every latency row as before.
    **Measured (2026-12-14): 134.6 MHz with the load in the bypass** (build/vivado/core_load_bypass, worst 7.43 ns;
    52K endpoints past 6 ns). Then three changes that move no clock: the x87 port's operand bypass chosen at read
    (a registered bit, as the integer ports', not a tag compare in the execute stage ahead of the adder's
    alignment: 7.00 ns, a compare fanning out to 1,328 loads); the iterative units' claims from flops (`claimed`:
    the count reaching 7 next clock), as the x87 select reads them; the address stage's adds of three, not four
    (address_unit.sv: the segment's base added to the displacement as the operand is read), the dependent load's
    bypass into the cache's address (7.15). Next: the aligner's second instruction (its window's 64:1 byte muxes
    from `ends[first]`, a fanout of 915: 7.12), rename's commit into a dispatch's in_rob (7.17), the load's x87
    conversions, the x87 units.
    **Measured (2026-12-14): 150.7 MHz** (build/vivado/core_batch2, worst 6.64 ns: the transcendental unit alone,
    then a pack at 6.35-6.44; 2,299 endpoints past 6 ns, from 52K). In that pack the integer port's own loop (the
    bypass into the ALU into w_result, 13 levels) takes 6.35 ns, against 4.13 alone: the whole core's placement
    spreads it, so the loops D21 fixes will want a region of their own (a Pblock) once the logic is done.
    **Measured (2026-12-14): 160.6 MHz with Vivado's strongest directives** (build/vivado/core_explore, the same
    RTL as 150.7: Explore, ExtraTimingOpt, AggressiveExplore, and a physical optimization after routing:
    tools/vivado.sh's VIVADO_EXPLORE, about twice the time). Decision: milestones measure with it (the board's
    build would use it), the default flow kept for quick comparisons. No retiming: the FO4 counts are the RTL's.
    **Decided and built (2026-12-14): the transcendental unit's shared shifter and normalizers take registered
    inputs** (a value given in a clock back the next), and the operands' normal forms are made as the operands
    arrive. Its worst paths (7.43, then 6.64 ns) ran a function's step, the shared shift or normalize and the
    next step's add in one clock. Each function gives a value the clock it makes it where it can (p as it is
    ordered, num and den as they are split, the sine's r and the tangent's N and D as they are summed: no
    clock), else a clock more: the sine and cosine 24 (from 23), the tangent 42, the arctangent 37, the
    exponential 25, the logarithms 34. D21's rows: FSIN 25 (82), FPTAN 44 (82), FPATAN 38 (44), F2XM1 26 (66),
    FYL2X 35 (103); Quake's frame barely uses them. core_x87_transcendental 0 of 1M differ; make test green.
    **Measured (2026-12-14): 164.9 MHz** (build/vivado/core_shared, VIVADO_EXPLORE, worst 6.07 ns; 173 endpoints
    past 6 ns, 25.7K past 5). The worst paths are now a wall at 6.0-6.07 ns in every block, so each group must
    be cut to reach 5 ns, by its logic where it is deep (levels): the x87's rounding into w_result after the
    multiplier (26) and the shared normalize (25), the exponent unit's shift (23), the predictor's history and
    return stack from the gshare block RAM (16-18), the decode into `given` (14-18), the load's x87 conversion
    (17); then the shallow ones by placement (the queues' spec and young from commit_destination and the
    divider's count, 13-15; the ROB's results from the store queue, 13). FADD (3) and FMUL (5) are at the
    Pentium Pro's clocks, so the x87 paths are cut by their logic, never by a clock more.
    **Built (2026-12-15): the x87's rounding and normalize, and the return address, cut by their logic** (no
    clock moves). x87_round.sv: each precision's last, guard and rest bits found beside the others and chosen by
    PC; the overflow, tininess and wrapped exponents made for the exponent and the exponent + 1, the
    significand's carry choosing (no add, compare and wrap after the carry). x87_normalize.sv: the floor's bit
    and the right shift from the exponent with no subtract before their compares, the sticky bit the value's
    low bits masked (not a 256-bit shift then a 128-bit OR). decoder.sv: the return address one carry-save add
    (eip + length - fetch_base), as the branch target's. The x87 units 0 of 1M differ each; make test green.
    **The work list (2026-12-14, tools/vivado_registers.tcl over the ten largest blocks; each worst path read
    cell by cell):**
    - *x87 select into every queue* (8.5 ns, 19 levels; the integer, memory and x87 queues' ready/spec/young and
      rename's woken bits): the iterative units' claims, decoded from the x87 port's e_uop (6 levels), into the
      x87 queue's select, its wake, and a written entry's ready. Free: the e stage's classes decoded as the
      micro-op issues (done), the claims from flops.
    - *Store data* (8.6 ns, 22 levels, 1,975 bits): FST's and FIST's conversions after the x87 bypass mux, in the
      data stage. Not free: FSTP; FLD is at its bound (2 an instruction), so a clock more there is a D21 miss; the
      conversion needs two halves with the second still in the data stage, or the bypass given up for one more
      clock after an x87 producer where no D21 row sees it.
    - *History and returns* (8.6 ns, 19): the gshare's read through the BTB's eight ways' hits into the history
      shift (the front end's loop: the next fetch's index).
    - *Load failure* (8.4 ns, 13): the cache's index through the store queue's search (16 entries) into the
      load's block and failure (the load's own loop: its 3 clocks).
    - *ROB assists* (8.4 ns, 13): a done load's segment check (two carry chains) into its assist.
    - *Front end's given micro-ops* (8.3, 21): the aligner's count into the micro-ops' fields.
    - *Store queue's room, wrap, tail* (8.0, 15) and the queues' writes (7.7): from the micro-op queue's head
      (its commit_action decoded in the write).
    - *Data cache's words* (8.5, 9): an integer result's write into the line (the store's data into the RAM).
    - *Rename's woken and spec bits* (8.4, 16): the same x87 wake as the queues.
    - *Transcendental unit* (9.1): as above.
    **Found on the way: what Yosys can't read** (the FO4 flow, after sv2v): a field selected from a call's
    result (now a local), an untyped assignment pattern in a port connection (now typed), numbers of tens of
    thousands of digits (the x87's tables: tools/split_literals.py splits them), and a call with constant
    arguments that reaches a function reading the module's signals (Yosys folds it, and fails): the routine's
    and x87_image's helpers now read only their arguments.
    **Built (2026-12-13): decode in two clocks, D1 and D2** (the Pentium Pro's DEC1 and DEC2). The decode
    clock's 15-17 ns were two halves in a row: a direct branch's target added, its 64K wrap, `backward` and
    fetch's target compared (15 CARRY8s), then whether the first turns fetch deciding whether the second is
    given, which the flags, the x87 stack, the return stack, the order state and the queue all waited on. D1:
    the decoders (and their target adder) and the string sequencer, each passing the decoded flags, the x87
    stack and the prefixes on as if both were given; registered. D2: the prediction (decode_prediction.sv,
    out of decoder.sv), giving, the decode redirect (an instruction crossing a turn now a pseudo entry the
    aligner registers, so every redirect is D2's), the order state, the return stack; registered. A redirect
    restores D1's flags and stack from D2's (after the turning instruction, or before the crossing one), and
    empties D1 and D2 at its clock whether or not the queue has room (found: a D2 kept by a full queue gave its
    younger instructions after the redirect). A decode redirect costs a clock more; no latency changes.
    Its first `make test` runs found three more, all bugs the old timing hid: (1) an x87 instruction waiting
    in D1 for FLDENV's stack froze D2 too, with FLDENV's last micro-ops in it: a deadlock; D2 now drains on
    its own (`drains`: the queue's room; D1 `advance`s with it unless an x87 instruction waits). (2) A second
    `stack_settles` (a later resteered branch retiring, the stack settled at the first) put commit's x87 stack
    over one an FNINIT decoded since: commit's stack is now taken only while stale. (3) Two RDTSCs back to
    back read the counter out of order (the younger's read, sourceless, granted a clock before the older's on
    the other port: HSoC's check wants each sample after the last): RDTSC's read is now port 0's alone, which
    grants its oldest. (4) core_latency's FNSAVE; FRSTOR loop: the loop's branch, decoded while the stack was
    stale after FRSTOR, redirected after the stack had settled, and the redirect put its stale stack back:
    each entry now carries whether its stack was known, and a redirect from one that wasn't restores the
    stack as last settled (or, unsettled yet, leaves it stale for the settle to come).
    **Measured (2026-12-13): 53.8 MHz** routed on the ZU7EV at 7 ns (175,352 LUTs, 52,952 registers), not the
    ~75 the synthesized netlist's next paths suggested: the worst path is now D1's alone, 18.4 ns, 38 levels
    (aligned_shape → about 5 ns of decode → nine adders in a row, 5.2 to 12.3 ns → a micro-op's destination
    → `known_value`'s enable). Next: name those adders (the front end synthesized alone, its hierarchy kept:
    vivado.sh now writes the synthesized netlist's worst paths, net by net, $top.synth.paths) and take them
    off D1's path.
    **Found: Vivado rejects a flop written from two always blocks** (x87_exponential.sv's `negative`;
    Verilator takes it): now one block.
    **Found: the code cache's tags were flops** (one memory of four ways written at a computed way: 10,752
    flops); a memory for each way, each distributed RAM.
    **Found: block_ram.sv was flops in Vivado** (8,224 registers, no BRAM: Vivado infers no RAM from a packed
    array's bytes); its words are now flat vectors written by byte slices: one RAMB18.
- **The order from here (the user, 2026-12-15: continue, then run Quake's demo on the board and take a
  screenshot).** The ZCU104 is bought (arrives about 2026-12-16). Decided: (1) the timing cuts in test,
  committed; (2) first light: the core in the fabric at a clock that closes, running the test programs on the
  board against their expected results (a hardware test loop, far faster than simulation); (3) M6d, (4) M6e
  (Quake's DOS extender may page), (5) M6f and M6g; (6) M7: the system on the ZCU104 (DDR4 through the
  processing system's ports, video, keyboard, the SD card), Quake's demo1, and a screenshot read from the
  frame buffer by the ARM side; timing toward 200 MHz alongside throughout.
  **The user's direction (2026-12-15), for after M7: an Ethernet controller in the chipset (its requests
  through HIC, M6d's INTR), and a small NT4-like operating system of our own with a driver for it.** Not
  scheduled yet. To weigh then: the ZCU104's RJ45 port is wired to the processing system's Ethernet MAC, so
  the controller's back end is either that MAC served by the ARM side, or a MAC in the fabric on another port.
  **Decided (2026-12-15): Quake on the core in simulation (M7a) before M6e.** Quake's port (tests/quake) runs
  flat at CPL 0 with no paging, interrupts, timer or keyboard (HSoC's quake_paged is a variant: paging off
  against on cost it 0.8% of the clocks); it needs only memory, the console and frame ports and the display
  controller's palette and VRAM. So the core can run it now, and it is both the shortest way to the user's
  screenshot and the largest test the core has seen (a hundred million instructions against the model).
  tb/quake (`make quake_core`): the core with tb/core's bus slave at seed 0 (its new high window places
  E0000000h's VRAM at 64 MB, uncached), the model beside it at every retired instruction, each frame's screen
  written as a PPM and compared with the model's. M6e to M6g follow it, for the ISA; Quake doesn't wait for them.
  **Built (2026-12-15): M7a, Quake's demo1 on the core**, all 80 frames, 343.7M instructions in 393.6M clocks,
  every frame's screen the model's to the pixel (the transcendentals' ulp never parted them). Over frames 5-80
  (perf's range): **4.144M clocks a frame**, 0.94 instructions a clock (frames 13-80, the 3D view alone: 3.957M);
  the 3D frames 0.86-0.94 a clock, the console's 1.05-1.08. That is on the bus at seed 0 (no waits: memory at
  its best), so a ceiling: 36.2 fps at 150 MHz, 39.8 at 164.9, 48.3 at 200. Perf's estimate for HPro's sizes
  was 3.666M with its slower memory: the core takes 13% more than the model of it, to be found (perf's
  simplifications against the RTL's stalls) before trusting perf's sweeps again. The first screens:
  build/quake_core/screen_NNN.ppm (tools/ppm_to_png.py). Next for fps: the bus given DDR4's latency through
  the processing system (the board's memory), and the 13% found.
  **The 13%, first findings (2026-12-15).** tb/quake now prints each frame's model steps (a REP's each element,
  as perf's trace counts them), micro-ops, line fills and dword writes. Perf given the RTL's sizes and its bus
  (dcache 32K write-back, the queues 12/16/16/16, BTB 512 in 8 ways, 16 bits of history, memory 2-2-1;
  build/perf/gap) still gives fewer clocks: frames 13-14 (the 3D view) 2.826M against the RTL's 3.087M, frames
  5-12 (the console) 5.122M against 5.737M. Not the work: the RTL retires 1.25 micro-ops a step against perf's
  1.33, and fills and writes are within 9% of perf's. Partly perf's recovery: the RTL resteers fetch at the
  branch and renames again only after it retires (perf's recovery=2, not 0), and its front end is deeper than
  perf's default; with recovery=2, a penalty of 5 and a depth of 3, perf gives 2.879M, still 7% short. A profile
  of the RTL (build/gap_profile, a scratch copy of tb/quake reading the ROB's and load queue's state) over frames
  13-14, in retirement slots lost a step (of 3 a clock): the ROB empty 0.11, done but held 0.03, the oldest not
  done 1.92: a load that missed 0.55 (about 11 clocks a fill at the head, on a bus with no waits), a load in
  flight 0.09, blocked by a store 0.002, any other micro-op 1.30. By instruction (the lost slots charged to the
  next instruction retired, build/gap_profile/lost_at.txt): D_DrawSpans8's three FDIVs 14% (Quake's perspective
  divide, 38 clocks in RTL and perf alike: the port's Sys_LowFPPrecision is empty, so PC stays at 64 bits,
  where x86 Quake's sets 24 for its rendering and FDIV takes 18: an option, as it changes the binary measured,
  not taken), VID_Update's REP MOVSD into the uncached VRAM 4% (16,000 dwords a frame at 4.9 clocks each, where
  the bus at seed 0 needs 2: the write path's own clocks, about 46K a frame, and as many on the board, whose VRAM
  answers at once), memcpy's REP MOVSD 5%, the texture fetch's misses 6%, IMUL with its load 5%, the span
  drawers' IDIVs 4%. The VRAM copy's 4.9 clocks a dword are HSoC's bus rule that a read waits for the write
  buffer to empty (biu.sv): each of the source's line misses (its 64 KB doesn't stay in the cache) waits for
  the writes before it, 4 dwords at 2 clocks each, then fills; kept, as the bus's order is HSoC's spec. Next:
  the miss's clocks from the load to its retry, against perf's.
  **Decided (2026-12-15): M7b, Quake on the ZCU104, before M6e**, as Quake needs nothing of M6e-g, and the board
  arrives now. No ARM software: xsdb (installed with Vivado) programs the bitstream, runs the processing system's
  psu_init (its DDR4 controller up), and loads Quake, its pak and its argument line straight into DDR4 over the
  board's JTAG; it then starts the core and reads the screen back.
  - *rtl/bringup/quake_board.sv*, the board as Quake's port sees it, on the core's i486 bus: memory reads and
    writes as an AXI4 master of 128 bits into the processing system's S_AXI_HP0_FPD (DDR4 from DDR_BASE: a line
    is one beat, each read the line's 16 bytes, served in the burst order with BRDY#; a write one beat with its
    lane's strobes, ready when its response comes, so no read passes it); the VRAM (E0000000h, 64 KB, uncached)
    in block RAM; the ports: the console (B0h) into a ring, the frame count (B4h), the palette (144h, 148h),
    the display controller's other registers accepted, an IN all ones; special cycles answered.
  - *The host's side*, an AXI4 slave on M_AXI_HPM0_FPD: control (run: the core out of reset), the clocks, the
    instructions, the frame count, the console's ring and its count, the palette and the VRAM, for xsdb's reads.
  - *One clock*: the core's (the MMCM from the board's 300 MHz, 150 MHz first, as first light), driving both AXI
    ports too; the processing system alone in a block design, its two ports made external.
  - *Checked in simulation first* (tb/quake_board): the same RTL with a C++ DDR4 behind the AXI master at a
    chosen latency, Quake's frames against tb/quake's screens, which also gives demo1's clocks a frame with
    DDR4's latency: the board's fps before the board.
  - **Built (2026-12-15): M7b in simulation** (`make quake_board_sim`, tb/quake_board: rtl/bringup/quake_board.sv
    and quake_system.sv with a C++ DDR4 answering QUAKE_DDR_LATENCY clocks after each address, its host port
    driven as xsdb will drive it). Frame 5's screen, read through the host port at the pause, is tb/quake's to
    the byte. *Found:* `16'(~bus_be_n)` inverts after widening, so every write's strobe covered the rest of
    its line (Quake's hunk corrupt: the write streams of the two benches, compared, showed it at the BSS
    clear's fifth write). *Decided: posted writes.* With a write ready only at its response, each dirty
    dword the write-back cache sends out cost the latency again, with the store pipeline parked behind the
    victim (0.06 instructions a clock through Quake's start); now a write is ready once its address and data
    are taken, up to 8 await their responses (one ID: in order), and a read waits only while one of them is to
    its line, as AXI orders no read after a write (start 2.25 times faster). *Measured* at 30 clocks (200 ns
    at 150 MHz, about the processing system's DDR4 through HP0): frames 2-5 take 7.8M clocks against 5.9M
    with no waits (+32%), about 27 fps at 150 MHz when scaled to frames 5-80's average; an L2 in UltraRAM is
    the next lever (decided after the board's own figure). tb/quake also takes HPRO_BUS_SEED (waits, RDY#,
    BOFF#): Quake ran on seeds 2 and 3 beside the model past 58M clocks, which put the hunk's corruption on
    the board's side.
- **Built (2026-12-15): first light, in simulation** (`make first_light`, part of `make test`). Decided: a test
  board that serves the core as tb/core's bus slave does at seed 0, so the core needs no change and a program's
  end on the board is the model's: rtl/bringup/test_board.sv (256 KB of block RAM, the 64 K ports with IN's
  add-one, KEN# a control bit: off, every store reaches memory, which then compares exactly; on, lines fill),
  its host side an AXI4 slave, which the FPGA gives to Vivado's JTAG-to-AXI master (rtl/bringup/first_light.sv,
  zcu104.xdc; tools/first_light.sh builds the bitstream, tools/first_light.tcl drives it) and the simulation to
  a C++ host doing what the JTAG does (tb/bringup/tb.cpp). Why JTAG and not the ARM: no software on the
  processing system to write or boot for the first light, and the board's one USB cable does it. The ends come
  from the model (tools/first_light/expect.c: a program's first `jmp $`), leaving out what can't compare (RDTSC,
  the transcendentals' last ulp). The runs: reg, memory, io and full, each uncached and cached, as the model's.
  *The bitstream (2026-12-15)*: tools/first_light.sh at 150 MHz (the MMCM's 1200 MHz VCO divided by 8) met
  timing, worst slack +0.077 ns, on 142,370 LUTs (62%), 154.5 BRAM tiles, 157 DSPs. The board's steps:
  docs/notes/first_light.md (JTAG to WSL through Vivado Lab's hw_server on Windows, or usbipd-win).
- **M6d: external interrupts** (stage D): INTR (two INTA cycles) and NMI taken between instructions, the STI and
  MOV SS shadows, HLT woken; the testbench's injection told to the model at the same instruction.
  - **M6d's design (decided 2026-12-15).** The model (exec.c's model_step) looks at each instruction boundary:
    NMI first (an edge, held pending; blocked from its delivery until an IRET), then INTR when IF is set,
    neither in a shadow (STI from IF clear, MOV SS, POP SS: the boundary after them); either wakes HLT, and
    NMI ends a shutdown. Built as follows.
    - *Taken at a boundary, before the head instruction, through the faults' path.* The ROB says when its
      head is an instruction's first micro-op (`boundary`: no micro-op of the head's instruction retired yet);
      an external event is taken there, before the instruction runs, as a fault at its address is: the flush,
      then the front end's pseudo instruction delivers it (its pushed EIP the head's; EXT in any error code
      its delivery raises, as USE_HANDLER_EXTERNAL already gives). Resting (HLT retired, or a shutdown),
      the ROB is empty and the address is the one kept as the core came to rest: the HLT's next
      instruction, or the shutdown's.
    - *Only where the model could take it, never in doubt.* IF is the committed decoded flags' and taken
      only when no committing micro-op writes them (CLI, STI, POPF, IRET, a delivery: that boundary is let
      go, the next one is exact); the shadow is a flag the retiring instruction sets (the micro-op's
      `shadows`: STI from IF clear, MOV SS and POP SS) and the next instruction's retirement clears; not
      while an exception's delivery is in flight (the model delivers within the faulting step, so no
      boundary lies between). A boundary let go costs only the clocks to the next one.
    - *A head access is never flushed.* IN, OUT, an uncached or locked read happen once, when their
      micro-op is the oldest; one under way makes the boundary unusable until its instruction retires, and
      while an event waits at a boundary none starts (the load queue's head accesses wait).
    - *INTR's vector from the INTA pair, before the flush*: at a usable boundary retirement holds (the ROB's
      hold), the bus unit runs the locked INTA pair, and the vector at its second cycle's ready is the
      event's. Holding at the boundary keeps the state the model takes it in exact while the pair runs
      (nothing commits); NMI needs no pair. Once INTA starts, INTR is taken whatever the pin does then.
    - *HLT retires*: rename stops after it (nothing younger is renamed until a flush), and its commit
      rests the core with its next instruction's address; a halt special cycle goes out on the bus (and a
      shutdown's at a shutdown), as the i486's (the data book: BE2# low for HLT, BE0# for shutdown, at
      address 0). `halted` replaces `decode_halted` as the core's output.
    - *Why this way*: no new delivery (one routine for every event, as M6c1 decided); a boundary is where the
      model can stand, so the bench tells the model the event at the very boundary the core took it at
      (HSoC's bench had to guess among orders); the hold costs only the INTA pair's clocks, and only when
      an interrupt is taken. Interrupts within a REP string's batch wait for its end (at most 4096
      elements), as the plan's batches allow (the bench then tells the model at the element the batch
      ended).
    - *The bench*: HSoC's schedule (tb/cpu/irq_schedule.h: INTR held with a vector from 20h-2Fh until the
      second INTA, NMI a pulse, one at a time, nothing before the program first sets IF) and its directed
      requests (a dword OUT to FFE4h), the bus slave answering INTA pairs and special cycles; when the
      core takes one, the model is given it (its pin) at that boundary, and an event the model could take
      must be taken within 16 instructions. HSoC's stage D random system programs (with HLT) and its
      directed programs that raise interrupts.
  - **Built (2026-12-15): M6d, the external events**, as designed above (rtl/core/interrupts.sv, the ROB's
    `boundary`, `after_t` on each micro-op, the rest and its special cycles in core.sv, `heads_held` in the
    load queue, the INTA pair and special cycles in data_memory and the BIU). *Found on the way, all in the
    bench:* its event checks ran before the bus slave's pins for the clock settled; an event is owed to the
    first retirement after the clock it was taken in (those seen in that clock are older), and a delivery's
    retirement carries the EIP it pushes, so the RDTSC and transcendental checks skip it; the end rule
    allows the verdict's OUT and the HLT retiring together; the watchdog counts clocks at rest apart (an
    event wakes the core); HSoC's 20,000-clock INTR drop is shorter than a batch of 4,096 dwords on the
    slowest bus, so the bench waits 100,000; a shutdown is the end only when no event can wake it.
    *Decided:* the bench may raise NMI and INTR together (bit 17 of a request), its taken events queued for
    the model, so an event taken inside another's delivery shows (a lost NMI); with one event at a time an
    event at a delivery's head is invisible, the delivered instruction running again.
    **Verified:** `make core_interrupts` (tb/core/interrupts.asm's 20 checks: IF and STI's shadow, HLT woken
    by INTR and NMI, NMI blocked to its IRET, POP SS's and MOV SS's shadows, events between REP batches with
    ECX not yet 0, STI then HLT with INTR waiting, NMI's delay swept over an HLT, NMI ending a shutdown, NMI
    and INTR together, a sweep over an INTO trap, head accesses, CLI/STI/POPF and MOV SS; HSoC's
    sti_rep_irq and ext_converted) on 8 buses; stage D's random programs (HLT, about 20 random events each;
    200 seeds in `make test`), the whole `make test` and core_latency. Mutants (build/m6/mutants_m6d*.sh):
    15 of 15 fail, four only after the checks above were added (an event during a delivery, no boundary
    between batches, an event at rest before its special cycle, NMI not ending a shutdown).
- **M6e: paging** (stage E, docs/notes/paging.md): CR0.PG, the TLB and the walker (HSoC's), #PF with CR2, A and
  D bits, U/S, R/W, WP, PCD and PWT, INVLPG; code fetch translated; stores into code through another mapping.
  - **M6e's design (decided 2026-12-15)**, HSoC's visible behaviour (~/HSoC/docs/notes/paging.md) kept:
    - *The TLBs are HSoC's*: the main TLB 32 entries, 4 ways of 8 sets (linear 14:12), pseudo-LRU, in flops,
      read by the load port and the store address port each (two read ports; a wrong-path lookup may touch the
      tree, as HSoC's may: tests rely on no victim); the code TLB 4 entries, true LRU. Stage E's programs
      always INVLPG or reload CR3 after writing a PTE, so the TLBs need hold nothing stale the model wouldn't.
    - *The lookup beside the cache's, no clock added* (the load stays at 3, D21): the address stage reads the
      TLB's set by linear 14:12 (a short carry from the adder's low bits), registered with the arrays' read;
      the memory stage compares the set's four linear tags and, at once, each cache way's tag with each TLB
      way's frame (16 compares of 20 bits), the hit the OR of both agreeing (HSoC's tlb_cs form, as its
      dcache's paged compares). Without PG the frame is the linear page.
    - *Walks only for the oldest* (the model sets A and D only for instructions it runs, so no walk may be
      speculative): a load or store address that misses the TLB is done with `page_miss`; at retirement the
      ROB stops before it, as for an event, and the walker (page_unit) runs as a head access: the directory
      and table entries read single (no line filled, the table's PCD and PWT on the pins), A and D set by a
      locked read-modify-write each where they change; a fault is #PF (CR2, the error code); else the TLB is
      filled and the instruction refetched (the assist's flush). A write to an entry with D clear, and a
      locked read (checked as a write), walk again the same way. The cost, a refill of the window, falls only
      on misses (HSoC measured paging at +0.8% on its in-order core; Quake's port runs without it).
    - *Data cache aliases* (its 8 KB ways index by linear 12:4, so a physical line could sit in two sets):
      the tags become physical 31:12; a line is installed only after its other set (linear bit 12 flipped)
      is flushed of it, through the existing flush (a dirty copy written back first). So a physical line is
      in one place at a time, and a store or load through the alias misses, fills, and moves it. Only under
      PG; rare outside stage E's aliases. (8 ways of 4 KB would avoid it at twice the compares on the load's
      path; the PPro's 8 KB L1 had none to avoid.)
    - *The store queue's forwarding* compares linear addresses, as now, and under PG also blocks a load
      whose dwords match an older store's in page offset (11:2) but not in page: it waits until the store is
      written (the Pentium Pro's 4K aliasing, the same clocks). Stores carry their frame from their lookup
      for the cache's physical compares and the code side's invalidation.
    - *Fetch*: the code cache's tags (2 KB ways: no alias) become physical 31:11, compared in the asking clock
      against each code TLB entry's frame at once (the target is registered before it is asked); no entry
      for the page: neither hit nor miss, and the page is looked up in the main TLB, or walked only when the
      ROB is empty with fetch waiting at an instruction's start (HSoC's exactness: no A bit set for a fetch
      the model never makes). A fetch #PF rides with the bytes, as CS's limit fault does. The code lines in
      flight and the code cache's invalidation compare physical lines under PG, so a store through another
      mapping is seen (stage E's patched routines).
    - *INVLPG and a CR3 write* drop the page or all from both TLBs and refetch (serializing, as now for CR
      writes); PG's change refetches too. PCD and PWT go out with every cycle (D88), CR0.CD forcing PCD.
    - *Order of the work*: the walker and #PF with the main TLB on the data side first (stage E's loads and
      stores, aliases included), then fetch translated, then the SMC compares physical; mutants and stage E
      throughout.
    - *M6e1's steps (2026-12-15)*: HSoC's tlb.sv and walker.sv are in rtl/core, unchanged (the TLB gives its
      storage out, so the store address port's lookup reads it beside the load port's). Then: (1) the committed
      PG, WP, CR3 at the data side (an access waits while an older CR0 or CR3 write is in flight); (2) the load
      port's and the store address port's lookups in their memory stages, a miss (or a write to an entry with D
      clear, or rights the entry refuses) done with `page_miss`, never blocked; (3) the ROB stops before such a
      micro-op as for an assist, giving its linear address, write and user; (4) data_memory runs the walker as
      a head access (its reads on the bus unit's dread path, uncached, locked for A and D, its table's PCD
      and PWT; its writes as unlocking entries of the write buffer), then fills the TLB and the instruction is
      fetched again, or the event is #PF (CR2 the linear address, the error code {U, W, P}); (5) the cache's
      tags physical (31:12, the frame from the lookup), the fill buffer, write buffer and bus at physical
      addresses, the alias set flushed before an install; (6) INVLPG and CR3 writes drop and refetch. Checked
      by HSoC's paging, paging_data programs on the core, then stage E's random programs.
      *Step 2's details (decided 2026-12-15).* Each bank of the load's lookup has its own line, so each looks up
      its own page (an access crossing a page needs both: either missing stops it, and the refetch walks the
      other); a bank's hit is any cache way whose tag equals the frame of a TLB way that hits its page (the
      16 compares), without PG its linear 31:12. The privilege is the committed CPL's (user at 3), but
      supervisor for a linear access (SEGMENT_LINEAR: the GDT's, the IDT's and the TSS's reads, a ring change's
      frame on the inner stack, as the model's `supervisor` accesses; carried through the load queue for a
      retry) and the walker's own reads: a micro-op that survives to use a
      hit has no older instruction in flight that changes CPL (those redirect), so the check is exact where it
      matters. A load needs U when user; a store needs W when user or WP, and D set (else the walker sets it).
      Stores take their frames (of their two lines' pages) from the store address port's lookup into the store
      queue, for the cache's S1 compare and the write buffer's physical address. The fill buffer carries a
      miss's physical line for the bus and its linear bit 12 for the install's set. The interface: in the
      memory stage data_memory gives the cache each bank's candidate frames (a TLB way's frame where it hits
      the bank's page; without PG the linear 31:12 alone), and the load port each dword's `mapped` (its page
      hit with the rights the access needs); a miss's dword is made physical with the frames registered from
      the same pass (a retry passes the memory stage again, so a TLB fill between can't stale it). A page
      miss travels as the segment fault does (the load port's done, the ROB's bit for each entry), its linear
      address as the micro-op's result value (it has none else), as a descriptor load's assist passes its
      form. *Built so far (2026-12-15):* the refetch after CR0 and CR3 writes; the cache's tags at 31:12; the
      TLB in data_memory with the load's lookup (candidate frames into the cache's compare, `mapped` out,
      the privilege the committed CPL's and a linear access's supervisor); no fills yet (the walker is
      step 4), so nothing runs paged on the core yet.
      *Steps 3 and 4's design (decided 2026-12-15).* A micro-op done with a page miss stops at the ROB's head (as
      a fault does) and gives `page_walk`: its linear address (its value), whether it writes, its privilege. The
      ROB flushes behind it and fetch starts again at its instruction, as an assist's does; rename holds while
      the walk runs, so nothing younger reaches memory. The walk starts once the committed stores are written
      (`stores_written`: the store queue and the write pipeline empty), so the tables it reads hold every older
      store. HSoC's walker (unchanged) asks for its dword reads and its locked write; data_memory serves each
      read as the code miss serves its line, because the data cache is write-back (D22) and may hold an entry
      dirty: the cache's flush of the entry's line first (written back if dirty, dropped), then the fill
      buffer's head access (uncached, LOCK# for the locked read), its held dword taken by the walker; the
      locked write goes to the write buffer as its unlocking entry (`push_unlock`), as a locked instruction's.
      A walk that succeeds fills the TLB and rename goes on (the instruction runs again and hits); one that
      faults raises #PF there (its error code {U, W, P}) with CR2 the linear address, delivered as the ROB's
      events are. Why not microcode the walk: the walker exists and is checked (HSoC), its reads need no
      renamed registers, and the PPro walks in hardware too. Why flush rather than look the entry up in the
      cache: no second read path into the cache; a program rarely touches its tables, so their lines leaving
      costs nothing measurable (Quake doesn't page). The WBINVD and INVD write-back of every line, which
      data_memory called its `walk`, is renamed its `sweep`, so `walk` means the page walk alone.
      *The data cache's ways and paging (2026-12-15).* With 4 ways a way is 8 KB, its set address bits 12:5:
      bit 12 is above the page, so under paging one physical line could sit in two sets (each store, install and
      flush, the walker's own and a code miss's, then needs the linear bit beside the physical line, and an
      install the other set flushed first). Ways of a page have no alias (the Pentium Pro's L1D: 8 KB in 2 ways).
      Perf, frames 5-40 (build/perf/geometry): at a 2-clock memory 32 KB in 4 ways 3.416M clocks a frame, in 8
      ways 3.421M, 16 KB in 4 ways 3.432M; at 30 clocks (DDR4's) 4.400M, 4.417M (+0.4%) and 4.642M (+5.5%).
      8 ways was taken and then dropped: the user keeps 4 ways, and chose 16 KB in 4 ways of 4 KB over 32 KB with
      the alias logic (their decision, 2026-12-15): no alias, z86's L1D size; the 5.5% at DDR4 is the L2's to
      take back (M7c). Measured on the RTL (tb/quake, a memory that answers at once): frames 2 and 3 take 6.20M and
      6.16M clocks against 32 KB's 5.96M and 5.92M, +4.0% (perf said +0.5%: the RTL's fill costs more, about 11
      clocks, no early restart). Asked again with that figure, the user keeps 16 KB in 4 ways of 4 KB
      (2026-12-15): the L2 and the fill's early restart are to take the loss back. To frame 14
      (build/quake_core_16k.log, every screen the model's): frames 5-12 5.975M clocks a frame (32 KB: 5.737M,
      +4.2%), frames 13-14 3.146M (3.087M, +1.9%).
      *The order from here (2026-12-15, with the user).* M6e1's load side to a green commit (nothing changes
      without paging); then the measurements made board-true before more paging: HSoC's HIT (timer, I/O 40h) and
      HIC (interrupt controller, I/O 20h), unchanged, onto the Quake board, so Quake can time itself on the board
      (its Sys_FloatTime reading the HIT: a change of the measured port, the user's to approve, D12), and the L2
      in UltraRAM (M7c) with a next-line prefetch on a miss, measured on tb/quake_board. Beside the L2: the fill's
      early restart (a load now retries only after its line's install ends: about 11 clocks a fill at the head,
      the review's point), and the forward path's x87 conversion off the worst path (w_forward_store to
      result_x87_value, 17 levels). Then M6e1's store side and the code side, then HSoC's paging programs.
      *A unified scheduler, tried (asked by the user, 2026-12-15): adopted only if it keeps the same or better
      performance, else the split queues stay.* (1) Perf on Quake: unified sizes 20, 24, 32, 36 against the
      split 12/16/8, clocks a frame; (2) Vivado on the XCZU7EV: the smallest unified size that matches,
      alone (its wakeup and selection, its ports), against today's integer and memory queues built the same
      way: it must reach 200 MHz, or not be slower than the core's worst path; (3) only then the RTL, the full
      suite, tb/quake and the bitstream's timing. D16's figures were Quartus's on the Cyclone V (unified 16:
      77 MHz; the split queues 110-117 MHz; +1.2% clocks split).
      *The ablation table (2026-12-15, the user's ask: measure programs, not instructions).* Perf given a
      Pentium Pro configuration (a unified 20-entry station, ROB 40, 8 KB caches of 32-byte lines, the code
      4-way and the data 2-way, 4 misses in flight, its L2, and its predictor: two-level, 4 bits of local
      history, to be added to perf), then HPro's choices swapped in one at a time, on Quake's two builds.
      *The Pentium Pro's BTB and predictor, tried (asked by the user, 2026-12-15): adopted only if as good or better,
      else ours stays.* Ours: 512 entries in 8 ways, a fetch block's branches in one set, gshare of 16 bits. The
      PPro's: 512 entries in 4 ways by the branch's address, each entry its own 4 outcomes choosing among its 16
      counters (perf's new `local_history=4`, from Agner Fog's description, recalled). Perf on Quake: ours; the
      PPro's whole; its 4-way BTB with our gshare; our BTB with its local history. Then, if it holds, fetch's turn
      with the entry's counter chosen by its own history, in Vivado at 200 MHz, before any RTL.
      *Measured (build/perf/p6, frames 5-40, 16 KB data cache, split queues): ours 3.144M clocks a frame; the
      PPro's whole (4-way BTB, local history 4) 3.328M (+5.8%); our BTB with local history 3.328M; a 4-way BTB
      with our gshare 3.128M with the model's idealized history (block_history 0), 3.145M with fetch's (ours 8-way:
      3.128M and 3.144M): the ways make no difference on Quake, the history's timing the 0.5%.* Decided: gshare
      stays (local history loses 5.8%), and 8 ways stay: our BTB keeps a block's branches in one set (fetch reads
      them with the block), and M4a3 measured four ways thrashing on a block of eight two-byte CALL r (CALL r;
      RET 9.7 clocks: against D21). The PPro's 4 ways work there because it indexes by each branch's address,
      which here would take several reads a block. *Schedulers:* unified 20 3.138M (-0.2%), 24 to 36 the same:
      the clocks pass. *The loop alone in Vivado* (rtl/explore/explore_scheduler.sv on the XCZU7EV, at 4 ns,
      build/vivado/scheduler; tools/vivado.sh now takes VIVADO_GENERICS): unified 20 entries for 6 ports 250 MHz,
      11 levels, 4,475 LUTs; the integer queue's 12 for 2 ports 290 MHz, 9 levels, 1,237; the memory queue's 16
      for 3 ports 270 MHz, 9 levels, 2,275. Decided: the split queues stay. The unified loop's ceiling is 7-14%
      below theirs, and every block loses some of its own figure inside the whole core, so it would have the least
      margin against 200 MHz; 0.2% of clocks doesn't pay for that, nor any LUTs saved.
      *HIT and HIC on the Quake board (2026-12-15).* HSoC's hit.sv and hic.sv copied unchanged into rtl/chipset
      (its commit named); quake_board decodes I/O 20h-3Fh and 40h-7Fh to them, answers the INTA pair (the first at
      address 4) with the HIC's vector, and the HIC's INTR is the core's; the HIT's reference is 1 MHz
      (quake_top: the core clock divided, 75 clocks a half period at 150 MHz; the bench the same). Checked by
      `make board_timer` (in `test`): tests/board/timer.S reads both IDs, takes five of channel 0's interrupts
      at 100 us through the HIC with HLT between, and times four periods by RDTSC, 60000 clocks within 1000 (a
      copy expecting 50000 fails, as it must). The bench now ends at a halt only if no instruction retired since
      its last check (a HLT waiting for an interrupt is not the end), and its EXPECTED "-" prints the console in
      place of a screen. *Quake's time, decided:* the default binary keeps its 1/72 s a frame: it must stay
      D12's, byte for byte (QUAKE_MD5, checked: unchanged), and the board's clocks a frame already give its
      real rate on the hardware. (This corrects what I told the user: reading the HIT at timedemo's start and
      end would have changed the default binary.) `make quake_real_time` builds sys_board.c with
      QUAKE_REAL_TIME: Sys_FloatTime counts the HIT's microseconds, Host_Frame is given the time since the
      last, and timedemo's closing line gives the real seconds and fps; for the board, not for comparisons.
      Quake on the board's simulation with them (`make quake_board_sim QUAKE_BOARD_FRAME=2`, DDR4 at 30
      clocks): frame 2's screen tb/quake's to the byte; frame 1 139.2M clocks, frame 2 8.75M (7.8M before on the
      32 KB data cache: the 16 KB cache costs 12% at DDR4's latency, against 4% with no waits). The real-time
      build on the same bench to frame 6 (build/board/real_time.log): it boots, plays demo1 with its time from
      the HIT, frames 2-6 8.17M-8.70M clocks.
      *The board's bitstream for its first day (2026-12-16):* tools/quake_board.sh with the HIT, the HIC and the
      16 KB data cache met 150 MHz with 0.047 ns to spare, 146,369 LUTs (63.5%); kept in
      build/vivado/quake_board_m7b. (Its script ended with a syntax error after Vivado had finished: I edited
      tools/quake_board.sh while it ran, and a shell reads its script as it goes. A running script is not to be
      edited, as the RTL a running build reads is not.)
      **M7c built (2026-12-16): the L2 on the board, and a miss bringing 32 bytes.** rtl/bringup/l2_cache.sv
      (and rtl/lib/ultra_ram.sv), between quake_board's bus and its AXI port: its line reads ask the L2, its
      writes go to DDR4 and into the L2 (handed over while it is idle), a 32-byte line posted to holds back the
      L2's read of it; the AXI read gives arlen, arburst and arsize (two WRAP beats of 16 bytes), the bench's
      DDR4 serving bursts. fill_buffer.sv: after a cacheable line's install, its partner (bit 4 flipped) as a
      second burst. Checked: make l2_cache (three seeds of 200,000; a copy whose write update is broken fails),
      board_timer, core_directed, core_random (7 modes), core_string, core_smc; Quake on the board's
      simulation to frame 5, its screen tb/quake's: frames 2-5 6.73M, 6.60M, 6.55M, 6.53M clocks (8.75M and
      about 8.7M before; 6.20M-6.13M with memory answering at once), frame 1 106.6M (139.2M).
      **The Pentium Pro's bus, measured (the user, 2026-12-16: "a bus similar to that of pentium pro if it will
      boost speed significantly").** perf's new bus_bytes (4 the i486's, 8 the P6's), fills_in_flight (1: a fill
      holds the bus from its address to its last transfer; more: a pipelined bus, only the transfers held) and
      l2_on_bus (1: an L2 hit is a transfer over the bus, as on our board; 0: the P6's back side);
      build/perf/bus. HPro as built (32-byte data fills, 1 MB L2 on the bus at 5 clocks), frames 5-40: 3.277M
      and 2.306M. A 64-bit bus -1.9 / -3.6%; pipelined with 4 fills -1.5 / -2.4%; both -3.2 / -5.6%; the L2 on a
      bus of its own alone -5.2 / -8.7%; all three -5.4 / -9.0%. (Frames 2-5: perf 5.23M against the board
      simulation's 6.53M-6.73M: perf runs about 20% under the RTL, as M7a found.) **Decided: the L2 moves to the
      core's side, the i486 bus stays.** The gain is the L2's place, not the bus: as the P6 has its L2 in its
      package on a back-side bus, HPro's L2 goes beside its fill buffer on a wide path of its own, and only its
      misses go out on the i486 bus (HSoC's, spec §5, kept). With it, the P6's wider and pipelined bus would add
      0.2-0.3%: not worth changing HSoC's bus. To build: the L2 between the fill buffer (and the code cache's
      fills) and the bus interface, a hit a line in about three clocks, a miss two i486 bursts; written through,
      as now; and snooped with the L1 when M6g's snoop comes.
      **Paging finished before the board (the user, 2026-12-16: "I want it fully working and ready before
      deploying our bitstream on the FPGA", with HSoC's programs to test against).** So the order is now: M6e's
      store side, INVLPG, the code side, then HSoC's paging, paging_data and paging_code on the core and stage
      E's random programs (with mutants); the L2's move to the core's side after. *And Quake paged (the user,
      2026-12-16: "we could test quake paged as hsoc did"):* `make quake_paged` on tb/quake with HSoC's
      tests/board/quake_paged.asm and tools/quake_paged.py, read in place (the stub turns paging on before
      Quake's start, its hunk and malloc area on shuffled frames, A and D clear), every frame's screen the
      unpaged run's and the core the model's at each instruction; then on the board's simulation and the board.
      It needs the code side (every fetch translated), so it is paging's last check; its clocks against the
      unpaged run's give paging's cost (HSoC's: +0.8%).
      *The store side's design (decided 2026-12-16).* (1) The lookup in the store's done stage (core.sv's, a
      clock after its address, where the segment check is), from the TLB's flops as the load's, for each of
      its two lines' pages: mapped when a way hits, U for a user's, W for a user's or under WP, and D set; else
      the store address is done with a page miss (its walk a write's: D set by the walker, W checked). No
      clock added: the done stage exists. Its linear address for CR2 and the walk is the first byte not
      mapped (the store's own, or its next page's first). (2) The ROB keeps it beside the entry (a store
      address has no result value): `page_writes` and the address in a small table written by the done port,
      read at the head; walk_write from it. (3) The store queue takes the two frames at the done stage and
      gives the cache physical dwords; a store crossing a page under PG is sent as two writes, its bytes in
      each page with that page's frame (the head freed at the second's release), so nothing past the queue
      sees a store across a page and every `dword + 1` there (S0's second line, the parked store's, the write
      buffer's, the fill buffer's touch) stays right. Such stores are rare, and the i486 and the P6 write them
      in two bus cycles too. (4) Forwarding stays linear; under PG a load whose dwords match an
      older store's in page offset (11:2) but not in page is blocked until that store is written (two pages
      may map one frame: the P6's 4K aliasing), made by comparing the low and high bits apart, the low alone
      choosing under PG. (5) The code cache's tags stay linear until the code side (step after INVLPG), so a
      store into code through another mapping waits for it.
      *A frame's stores and a later fault (found 2026-12-16, reading the model before the store side).* A store
      commits as its data retires, so a page miss found later in the same instruction (its next store, or ENTER's
      next copy's load) comes after earlier stores are written. The model (exec.c's write log) drops them unless the
      instruction is one of D84's (PUSHA, SGDT/SIDT, the x87's multi-store forms: kept). D84's need nothing; a
      delivery's frame, a far CALL's and ENTER's must lose them. HSoC's RTL writes each push as it goes and its
      random stage E never puts a stack in the paged window, so this was never checked there. (6) *A frame's stores
      commit together at its instruction's end*: the frame's check micro-op (routine.sv's `frame_checked`) commits
      as COMMIT_FRAME, and the core holds the store queue's commits from it to the instruction's last micro-op
      (the held count added then; a flush drops them, as every store not committed). Exact by construction: the
      walks run at the head in program order (the model's A and D order), a walk that succeeds runs the
      instruction again from its start with none of its stores written, and one that faults leaves none. No clock
      added: a frame's stores retire together anyway. The store queue holds at most 13 (16 less the rename's three
      free entries): a delivery's frame is at most six, a far CALL's two, ENTER L=1's two. (7) *ENTER with copies
      (L >= 2) touches its pages first*: up to 33 stores can't be held, so its routine first makes every access in
      the model's order, each copy's read a load into a temporary and each push's write a load that checks as a
      write (W for a user's or under WP, D set, else a walk that sets it: the same flag a locked read needs, HSoC's
      paging.md), then copies as now with nothing left to fault (its at most four pages, two a range, in at most
      two ways of a set: no fill of the instruction's evicts another). The book's bound is 18 + 4L clocks: the
      touch pass is 2L loads on the load port, the copy L clocks (core_latency checks it). ENTER L>=2's checks
      don't hold. (Both superseded by x86's rule, (5) below.)
      *The code side (decided 2026-12-16, HSoC's paging.md read first).* Fetch never walks. (1) A 4-entry code TLB
      (code_tlb.sv, true LRU as the model's) translates fetch's block in its asking clock; the code cache is
      physical (its tags 31:11, its misses, its installs, the bus interface's last code line), and without PG the
      linear page is the frame. (2) A block whose page the code TLB lacks is turned away while the main TLB's
      plain lookup fills the code TLB (a clock); one the main TLB lacks too (or a user's without U) is answered as
      a *faulted* block: NOPs (90h) marked faulted in the ring, no bus read. Predecode gives the instructions before
      it their lengths (a length reads four bytes on), so code that ends at a page's end runs without touching the
      next page, as the model's. (3) An instruction using a faulted byte decodes as one micro-op, born done with a
      page miss and whether its first faulted byte is its first or its next block's first; at retirement it walks
      as a load's miss does (the flush, the walk, the refetch of its instruction; or #PF, CR2 that byte, its code
      {U, 0, P}), so walks stay in program order, and a wrong path's faulted block walks nothing. HSoC walked from
      fetch when exact (D1 waiting at an instruction's start, the pipe empty): its prefetch could walk a next page
      the model never fetches. (4) Self-modifying code compares physical lines: the code lines in flight take each
      arriving block's frame, a store's done stage gives its lines with its frames, and the store queue turns
      fetch away by its entries' frames (an entry not yet framed, by its page offset alone). A store through
      another mapping (stage E's alias call) is caught as one through the same. (5) INVLPG drops its page from
      both TLBs and refetches after itself; a CR3 or CR0 write empties the code TLB.
      *An instruction that faults midway (decided 2026-12-16, built with the code side).* The model changes
      nothing of an instruction that faults (its registers as before, its stores dropped but D84's), and HSoC's
      paging_data.asm checks it. (1) A locked read checks its page as its store will (W, D), in two steps as the
      model's: a read walk while the page is unmapped, then a write walk; so the lock it takes never waits on a
      walk (XCHG m deadlocked: its read held LOCK#, its store's walk needed the bus). (2) A *touch*
      (hpro_pkg's LOAD_TOUCHES): a load micro-op with no value that checks the pages of its first byte and of its
      last (its immediate on), a miss at the first unmapped byte, the model's CR2. POPA's first micro-op touches
      its 32 (16) bytes, so its pops can't fault after one has written a register; FLDENV's and FRSTOR's after
      their segment check touch the image (a word of the x87 state was applied before); (7) puts the segment's
      check and the touch in the model's order. Chosen over holding an instruction's retirement until all its micro-ops are done (a scan
      of the ROB at retirement, for an instruction that may not fit in it). (3) A REP string's batch also ends,
      under paging, before its first element beyond the pages of its first element (the setup's rooms, beside
      the segment's: M6c3a), and ECX moves with the pointers after the batch's elements (the setup writes it back
      unchanged): a page miss then comes only at a batch's first element with nothing of it moved, and the
      instruction restarts exactly. (4) The data side's page rights are per dword (a touch's two lines may share
      a cache bank), and a copy load never searches its own store (under paging the 4K alias held it on it).
      (5) *Frames: x86's rule (decided 2026-12-16, the user: where x86 is simpler, follow x86, not the model
      to the letter).* x86 asks only that an instruction that faults can be restarted: its registers as before,
      while the stores it made before the fault may stay (the restart writes them again; they lie below ESP).
      The model's log drops them (but D84's). So a frame's pushes (a far CALL's, an event's, ENTER's) each check
      their own segment and page and commit as they retire, the faults coming in the model's order, and ESP
      (ENTER's EBP too) moves only after the last push: ENTER makes its new frame pointer in TEMPORARY2 ahead.
      A ring change still checks its inner stack's room up front (RING_ROOM: x86's and the model's order). The
      testbench gives the model a faulting instruction's committed stores before it steps the fault (tb.cpp:
      read from the store queue as they retire; a REP string's elements are the model's own steps), and
      frames.asm and frame_pages.asm check registers and faults, the bench every byte. This replaced, the same
      day, a design that held a frame's stores in the store queue to the instruction's last micro-op
      (COMMIT_FRAME, a 4-bit commit count, at most 13 held) and, for ENTER past level 12 (up to 33 stores),
      touched each later access first in the model's order (COMMIT_FRAME_END, an access touch with a write
      form, a 6-bit sequencer step): all removed. ENTER L is 3L + 4 clocks at any level (Agner: ca. 18 + 4L
      micro-ops on p01, so at least 9 + 2L). (6) (merged into (5).) (7) *An image's segment and pages in the model's order.* The model reads POPA's
      pops and FLDENV's and FRSTOR's units one by one, each checked by segment, then page. PROTECTION_IMAGE now
      raises for the first unit alone and gives the reach, the bytes of the units before the first that fails;
      the range touch after it (base, the reach as its index) checks the pages within the reach, then raises
      the later unit's segment fault itself when the reach falls short of the image (`short_reach`). POPA is
      the check, the touch, 7 pops and ESP's move: 10 micro-ops (the P6's 10), 8 load-port ones (Agner's 8).
      POPAD running past SS's limit had written EDI, ESI and EBP before its #SS (found by a test written for
      this: it never depended on paging). tb/core/frame_pages.asm checks each case. (8) The WBINVD sweep
      yields to a load waiting for a line or its retry (a dirty line's flush takes the load port's lookup: the
      retry missed, its line read again, round after round: stage E seed 2), and a null selector's descriptor
      read reads nothing (no line, no store, no walk: the model reads none; stage E seed 21's walk of an
      unmapped GDT page), and so does one outside the GDT (TI set, or past its limit). LAR, LSL, VERR and VERW read
      their descriptor by the selector as such a read (USE_PROBE, unchecked), not at PROTECTION_OFFSET's offset,
      which is 0 when the selector names nothing: that read of the GDT's base walked its page (seed 185's VERR
      of an LDT selector set the A bit the model never sets). LSL's low dword goes to TEMPORARY4, read before
      PROTECTION_LEVEL overwrites the selector of the memory form. Stage E of HSoC's random system programs runs in core_random_system.
      (9) *A CR write refetches only when it changes how memory is reached (decided 2026-12-16).* The refetch
      after every CR0 and CR3 write (built with step 2) put MOV CR0, r at 16.3 clocks, CR0 read and write and
      CR3 write and read at 8.6, CLTS at 16.3: over D21's 4 and 7 (the i486 book's, M6a), in the last commit
      too. Now the ROB refetches after a CR3 write only under paging, and after a CR0 write only when PG, CD, NW
      or WP change (hpro_pkg's CR0_MEMORY; WP too, as a younger store may have been checked under the old one),
      tracking CR0 through the clock's retirements as it tracks the x87's masks: 0.5, 2.5, 2.5, 4 clocks. Under
      paging a CR3 write still refetches (what follows is fetched through the new tables, as the model fetches
      it; the P6 serializes MOV CR3, SDM 8.3), and the i486 book's 4 clocks count no TLB refill either.
      (10) *A REP string's ECX without paging (decided 2026-12-16).* Under paging the setup can't foresee a page
      miss at a batch's first element, so ECX moves after the elements, a micro-op more; that put REP MOVSD 1
      at 3.91 clocks, over the P6's 3. Without paging no element page-faults, so the setup moves ECX itself as
      before (string_setup_t's moves_ecx, the sequencer given the committed PG, which a write that changes it
      refetches): 3.00 again.
      (11) *At rest only once the special cycle has ended (found 2026-12-16, core_interrupts on bus seed 1).*
      The core counted itself at rest from the clock after its halt cycle was accepted, the clock that cycle's
      ADS# goes out, so an NMI could be taken in the same clock (the i486 runs the halt cycle first). Now
      `special_ending` holds it from the request to the cycle's ready (the bus interface's special_done).
      And the testbench, with external events, compares memory at testlib's verdict at once (its OUT waited for
      every store) rather than after the stores drain, when an interrupt taken after the end could store (stage D
      seed 119: an NMI's handler counted once more during a WBINVD's sweep).
      (12) *Quake paged (run 2026-12-16, `make quake_core_paged`, HSoC's quake_paged.asm and its page tables):*
      5 frames, every screen the model's. Frame 3 6.358M clocks against 6.165M unpaged (+3.1%); tb/quake now
      prints each frame's page walks and code TLB fills: 5,466 and 774 (frame 3), so a walk costs some 35
      clocks (each table read a head access after its line's flush from the data cache, then the locked A/D
      write). *Decided: not now.* D21 counts instructions, the board's Quake runs flat, and the paged frame
      loses 3%; queued for step 5: walks that read through the data cache (the P6's page miss handler does) and
      the P6's 64 data TLB entries (ours the i486's 32), each measured on this run.
      *The assembly build on the core (run 2026-12-16, `make quake_core_asm`, `make quake_core_asm_paged`: id's
      x86 renderer, build/quake_asm, 227M instructions to the C build's 344M):* all 80 frames, every screen the
      model's, both runs. Frames 5-80: **3.151M clocks a frame** unpaged (0.79 instructions a clock; the C
      build's 4.144M at 0.94), **3.367M paged** (+6.9%: some 12,000-13,000 walks a frame, the C build's 5,500;
      the renderer's spans and surfaces reach more pages). With memory at its best: 47.6 fps at 150 MHz, 63.5
      at 200 unpaged; 44.5 and 59.4 paged. Perf had 0.70 of the C build's clocks, the core 0.76: why the
      assembly retires fewer instructions a clock is not yet known, and is for step 5, with the paged walks.
      *The ablation table, measured (build/perf/ablation: run.sh, split.sh, settings.sh; perf's new `p6_ports`,
      the PPro's binding of multiplies, divides and the x87 to port 0).* Quake's frames 5-40, clocks a frame, C
      build and assembly build, every row on the board's DDR4 (30 clocks to a line's first dword), HPro's
      pipeline depth and latencies in all. The Pentium Pro (decode 3, a 6-entry micro-op queue, ROB 40, a
      unified 20, its ports, 512 4-way BTB with local history 4, a return stack of 16, loads 16 and stores 12,
      32-byte lines, 8 KB code 4-way and data 2-way, a 256 KB L2 at 6 clocks): 3.960M and 2.681M. Each of HPro's
      choices alone in it: without the L2 +17.5% / +28.9%; the split queues +0.9 / +0.4%; HPro's ports -0.2 /
      -0.1%; HPro's predictor -5.1 / -0.7%; a return stack of 8 0.0%; two decoders +0.8 / +0.3%; a 12-entry
      micro-op queue -8.9 / -7.3%; ROB 32 +1.1 / +1.0%; stores 16 -0.3%; 16-byte lines +6.3 / +9.6%; a 16 KB
      4-way data cache -0.5 / -0.7%. HPro whole: 4.362M and 3.426M (+10.1 / +27.8%); with 32-byte lines 3.944M
      and 2.997M; with the PPro's L2 3.744M and 2.752M; with both 3.469M and 2.477M (-12.4 / -7.6% against the
      PPro). (perf's figures run 13% under the RTL's, M7a: the differences are its, not the board's.)
      **Decided: the L2 (M7c), then a miss bringing 32 bytes.** The L2 is worth 14% to HPro, 32 bytes a miss
      another 7% with it. The bus stays the i486's (spec §5: a burst is 16 bytes), so 32 bytes a miss is either
      a 32-byte line filled by two bursts back to back, or the next 16-byte line prefetched into the cache
      after each miss; the RTL's fill path decides. *Which cache gains (perf's new `code_line_bytes`,
      build/perf/ablation/lines.sh):* 32-byte data lines alone 3.983M and 3.043M (-8.7 / -11.2%), 32-byte code
      lines alone 4.323M and 3.379M (-0.9 / -1.3%); with the L2, data lines 3.469M and 2.477M, code lines 3.697M
      and 2.704M. Decided: the data cache brings 32 bytes a miss; the code cache stays at 16.
      *The L2's size, ways and latency (build/perf/ablation/l2.sh; HPro with 32-byte data lines; C build):*
      128 KB 4-way at 6/10/14 clocks 3.539M/3.574M/3.614M; 256 KB 3.469M/3.508M/3.554M; 512 KB 3.303M/3.354M/
      3.413M; 1 MB at 10 3.184M (assembly 2.176M). Direct-mapped at 10: 256 KB 3.513M (+0.1%), 512 KB 3.391M
      (+1.1%), 1 MB 3.257M (+2.3%). Each 4 clocks of latency about 1.3%.
      **M7c's design (decided 2026-12-15).** *1 MB, 4 ways, 32-byte lines, the first dword within 10 clocks of
      the bus's ADS#.* The PPro 200 was sold with 256 KB, 512 KB and 1 MB L2s; 1 MB is its largest and Quake's
      textures and BSP want it (-5.1% against 512 KB); 32 of the ZU7EV's 96 UltraRAMs (a way 256 KB: 8 of them,
      128 bits wide by 16K, so a line is two words). *Where:* on the board's side of the i486 bus (as a 486
      motherboard's external cache), in front of the AXI port: quake_board's line read asks the L2 first, and
      on a miss the L2 asks DDR4 for the 32-byte line (one AXI burst of two 128-bit beats, WRAP so the asked-for
      half arrives first) and serves the bus from the first beat. *Write-through, no allocation on a write:* a
      write updates a line it hits and goes on to DDR4 as now (posted), so DDR4 is always current: the host's
      reads, and its loads while the core is held, need no flush; the tags are cleared at the core's reset
      (a sweep of the tag RAM, the core held until it ends). Tags in block RAM (8K sets x 4 ways, tag bits
      25:18 of the 64 MB and a valid bit), the way replaced round robin per set. *And in the core:* a data miss
      brings 32 bytes, the missed 16-byte line (critical dword first, as now) and then its partner in the other
      bank (address bit 4 flipped: the same set, the cache's two banks already even and odd), as a second burst
      the fill buffer asks for once the first ends; a load waiting on either takes its line when it is in.
- **M6f: debug**: TF's single step, DR0 to DR7, #DB, RF, the instruction and data breakpoints, the test
  registers (HSoC's D66, the model's rules: exec.c's model_step, mem.c's breakpoints). **Decided (2026-12-16),
  the design:**
  (1) *The registers.* DR0-DR3, DR6, DR7 and TR3-TR7 are renamed system registers, as CR0-CR3 are: MOV to and
      from them are the moves MOV CRn's are (DR4 and DR5 name DR6 and DR7; TR0-TR2 #UD after the CPL's #GP; a
      DR6 write masked to E00Fh, a DR7 write to FFFF23FFh, by an AND that writes no flags). Why: no new
      mechanism, and reads take a write in flight from its writer. The hardware reads the committed DR0-DR3
      and DR7 (the breakpoints), so a write to one of them refetches what follows (rob.sv, as a CR3 write).
  (2) *GD* at decode, from the committed DR7 (its writes refetch): MOV DRn with GD set is one micro-op raising
      #DB, a fault, BD set (the event's code carries DR6's bits), after the CPL's #GP; the core clears GD as it
      takes it, as it writes CR2 on a #PF.
  (3) *TF* becomes a decoded flag (with DF, IF, IOPL, RF, ID): PUSHF's image has it, POPF and IRET load it
      (a change redirects, as theirs do), a delivery clears it with RF.
  (4) *One micro-op a clock while debugging.* While TF is set or DR7 enables a breakpoint, retirement takes one
      micro-op a clock (rob.sv's `one_at_a_time`), and a REP string one element a batch (the setup's): every
      instruction (and element, the model's steps) then starts at the head, at a boundary, and ends alone in
      its clock. Why: each breakpoint and trap is then decided where the model decides it, by one comparator set
      and one accumulator, not per slot; and D21's clocks are measured with no debugging on.
  (5) *The debug trap* (single step's BS, the data breakpoints' B0-B3): an instruction's or a batch's end, as
      it commits, sets it pending when TF was set at its start (not MOV SS's or POP SS's, not HLT's) or when an
      enabled data breakpoint matched one of its accesses; it is taken at the next boundary, before NMI and
      INTR, as they are (interrupts.sv: its pushed EIP the head's, RF as it stands), so a branch's, a far
      transfer's and a REP's next EIP come for free. A delivery (the front end's) is no instruction: neither
      stepped nor watched (the model's deliver).
  (6) *An instruction breakpoint* is taken at the head's boundary (interrupts.sv), after NMI and INTR (the
      model's order), unless RF is set or the boundary is MOV SS's or POP SS's shadow: #DB, a fault (RF in its
      frame), B0-B3 every execute breakpoint at the head's first byte, enabled or not. Why there, not at
      decode: RF and the stack's shadow are then the committed ones, with no decoder state to keep in order.
  (7) *Data breakpoints* are matched where the access's linear address is (the load port's write stage, the
      store address's done stage), through a segment only (the model's mem_read and mem_write: no system
      table's, port's or touch's), against byte lanes of DR0-DR3's dwords; the matches ride in the ROB's offset
      RAM (FDP's) to retirement, and gather to the instruction's end there.
  (8) *The shadow* of MOV SS and POP SS is kept apart from STI's (after_t's AFTER_STACK_SHADOW), and a delivery
      taken at a boundary leaves the shadows as they stood (the model clears them at an instruction's start, and
      a trap's delivery comes before the next).
  (9) *RF* clears as a REP batch ends too (the model's step per element), not only as an instruction does.
  **M6f built (2026-12-16).** HSoC's debug, debug_more, tf_steps, tf_shadow and paging_code and bp_cross_store
  pass on 8 buses (core_system); random_system.py's `debug` option on stages C, D (with HLT and the injected
  NMI and INTR) and E, 200 seeds each (core_random_system, CORE_DEBUG_STAGES). The bench's fixes the stages
  found, none the core's: (a) the model's step delivers a trap with its instruction, the core in two
  retirements, so the bench pairs them (`trap_owed`), counts a #DB's delivery from the clock after, reads no
  RDTSC's value from a delivery at its address, and checks no memory at the head while it is owed (its walks
  at the head: a MOV CR3 before it empties the TLB); an NMI's or INTR's step leaves the model's debug_trap as
  it was, so only an instruction's step owes one; (b) a line evicted past the bench's 16 MB (a wrong path's
  fill, aliased by the bus) clears no byte of the bench's memory; (c) a page walk's flush is no fault: its
  instruction is fetched again and ends, a whole step of the model's, so the stores it retired before the walk
  aren't given to the model (a far call's accessed bit given so left the model's page clean of D).
- **M6g: the x87's events and the cache's system side**: #MF, #NM (CR0's EM, MP, TS, WAIT), the snoop of a dirty
  line (HITM#), PCD and PWT on the bus. Then HSoC's remaining directed programs and h86's (muldiv, ud, ucode).
  **Surveyed (2026-12-16, each run once on bus 0 by the M6f core):** of HSoC's tests/cpu not yet in a target,
  call_far_m, code_tlb_order, cs_base, cs_limit, fresh_code, near16, cross_fill, fld_m64 pass, and cache_disable
  and code_pcd pass as far as the bench sees (it checks no pin: PCD and PWT on the bus are M6g's); of h86's
  (HSoC's H86_CPU and H86_LOCKSTEP), cs, far, interrupts, misspen, paging, seg, segld, stack, segtime, ud87img,
  cache and ucode pass. To fix: (1) *tlb_miss_irq*: after a page walk the core takes NMI or INTR at the boundary
  before the walked instruction's restart, the model (and HSoC's CPU: "the walk can't be cut") after it, so the
  walk's A bit is the core's alone. Decided: NMI and INTR wait while a walked instruction is unfinished (as a
  shadow does), as HSoC's CPU. (2) *nt*: an INT's gate on a page not present gives CR2 gate+2, the model's
  gate+0: the delivery's first gate access is the dword at byte 2 (the check's). Decided: the gate's two dwords read first
  (their values unused), as the model reads them, so the first byte not present is the model's in every
  straddle; reordering the reads in place would leave the check between them, or cost a temporary the ring
  change's sequence holds. (3) *fpu*, *x87_reserved*: #NM (M6g's). (4) *muldiv*, *ud*, *ud87*: they end in a shutdown the
  model shares (HSoC runs them in lockstep to it); the bench takes a shutdown as the end only after OUT 86h,
  5Dh: it is to take the model's shutdown in step as an end too (h86's programs have no OUT 86h).
  **Found on the buses (2026-12-16), core_directed's new programs on 4 buses:** (5) *near16* on the odd buses
  (the uncached window E000h-FFFFh): the bench wanted a code read there to be a single transfer; HSoC's bench
  reads every code read as a line, KEN# deciding only its install, as the core does: the bench's bug, fixed
  (bus_slave.h's `code`). (6) *h86's paging* on 5 buses of 24: IRET to ring 3 took CS's hidden part as zeros.
  The core's bug: IRET's second read of CS's descriptor (X87_FORMAT_DESCRIPTOR, no descriptor_use) is a
  descriptor's load to load_port, which tests its selector against the GDT limit (its third source), but
  rename looked up no third source for it (reads_gdt_limit counted checked loads only), so the "limit" was
  EAX as committed, and when EAX happened to be small the load read nothing and gave zeros. Fixed: one rule,
  reads_gdt_limit, for both (every descriptor's load reads the limit).
  **Built (2026-12-16): (1) and (2).** (1) core.sv's `restarted` (set by an instruction's page walk, cleared at
  an instruction's or batch's end or an event) holds NMI and INTR as a shadow does (interrupts.sv);
  tlb_miss_irq passes on 8 buses (core_interrupts). (2) Every delivery reads the gate's two dwords first
  (routine.sv's gate_read, values unused): two micro-ops more (20, 22 with an error code; INT n and IRET
  measured 25.2 clocks against D21's 32), the ring order's room 60 items; nt passes on 8 buses
  (core_directed).
  **(3) Decided (2026-12-16): #NM at decode, #MF at retirement.** The model raises #NM after an escape's
  opcode is fetched and before its ModRM (fpu_exec), WAIT's after its byte (fpu_wait); #MF after the whole
  instruction's bytes and its #UD, before its operand. *#NM:* the decoders take CR0's EM, TS and MP committed,
  as they take DR7.GD, and a CR0 write that changes them refetches what follows (rob.sv's `presence`, as
  CR0's memory bits do); under them an escape (or WAIT) is refused, one micro-op raising #NM whose bytes
  checked are those through its opcode, so a later byte's page miss or CS limit comes after it, as in the
  model. Only MOV CR0 and CLTS change those bits (LMSW is #UD in HSoC; there's no task switch), so nothing
  else pays: D21's CLTS and MOV CR0 measure writes that change nothing. A check at retirement instead would
  need the opcode's place beside `fetched` in every entry, for those two faults' order. *#MF:* ES isn't
  known at decode; an instruction that waits (an x87 one in the set, but a control one: the model's
  is_control, x87_decode's `pointers`; and WAIT) marks its first micro-op `waits`, and retirement raises #MF
  there while ES as commit leaves it (core.sv's `unmasked`) is set: done or not, after a fetch's fault, before
  its own fault, assist or page walk. Commit is two clocks behind retirement, so an instruction that may
  change ES refetches what follows (rob.sv's `moving`): one raising an exception unmasked while ES is clear,
  changing the masks, or writing the status flags (FNCLEX, FNINIT, FNSAVE, an image's load) to another ES.
  All are rare (Quake's FLDCW changes only the rounding; D21's x87 entries raise none unmasked), so ES at
  commit is exact whenever a waiting instruction retires. Per-slot ES at retirement was the alternative: it
  would copy core.sv's status rules (raised flags applied at the instruction's end, dropped by an event) into
  the ROB.
- **The board's first day (2026-12-16/17).** First light's bitstream (2026-12-15) on the ZCU104: reg's 20
  programs as the model's; memory's and io's hang (the core stops retiring at a load behind a store: memory_2 at
  29 instructions, every time, a freshly programmed FPGA too). The Quake board's bitstream runs Quake's start
  (its banner printed, its data wrong: "Quakee", a wrong argument count, Sys_Error). Found so far: the board's
  logic is not it (an ILA, the free license's five probes, shows every bus cycle answered and the bus idle after
  the hang); simulation of the same RTL (Verilator, random X too) runs it to the model's end; board and
  simulation agree clock for clock to sample 130, then the board reads 1FF4 (ESP before a PUSH) where the
  simulation fetches and reads 12C8. So the synthesized logic differs from the RTL's meaning.
  *Found (2026-12-17):* the front end's placement indexed the second instruction's micro-ops with
  `2'(i - int'(count))`. A size cast keeps its operand's signedness, so that index is signed: 2 and 3 read as -2
  and -1, out of range, and Vivado (rightly, by the LRM) dropped `decoded[1][2]` and `[1][3]`; Verilator reads
  the bits unsigned. After a one-micro-op instruction a push's third micro-op (its ESP update) became its first
  again, so the next POP read the old ESP. Found by simulating Vivado's netlist of one module at a time in place
  of its RTL (build/netsim: gates.py, exact primitive models; xsim's free license takes 50,000 instances, and
  its elaborator crashes on the core) until the front end's reproduced the board, then diffing the micro-ops it
  gives; a ten-line module reproduces it (the whole story: docs/notes/board_hang.md). The same mistake in x87_logarithm's table index (k + 128, entries
  256 to 384 lost). *Decided:* no narrowing cast of a signed value where its sign counts (an index, a signed
  compare or extension): unsigned arithmetic, or the value named in an unsigned variable. Vivado's elaborator
  also refused 50 uses of a net before its declaration (legal to Verilator, warned by synthesis): each now
  declared first. A synthesis audit with every message kept (build/netsim/audit) checks for more of either.
  *Confirmed on the board (2026-12-17):* first light rebuilt with both fixes (150 MHz, slack +0.032 ns): all 76
  programs as the model's (reg, memory, io, full, fastx87). Two full programs had differed at first for the
  bench's own fault: expect.c took the first instruction that keeps EIP for the end (`jmp $`), and a REP
  string's step keeps it too; the end is now the `jmp $` itself (EB FE).
  *The Quake board with M7c's L2, built for the first time (2026-12-17), overflowed the chip* (340,197 LUTs of
  230,400; 349,874 flops): Vivado makes an array of packed structs flops, not RAM (Synth 8-11357), and the L2's
  tags (4 ways of 8,192 9-bit tags) were one. *Decided:* a RAM's words are plain vectors (`logic
  [$bits(tag_t)-1:0]`), the struct applied as they are read; the L2 alone is then 8 block RAMs, 32 UltraRAMs and
  233 flops.
  **Quake on the board (2026-12-17):** the Quake board rebuilt (150 MHz, slack +0.049 ns, 153,106 LUTs, 66%) runs
  the C build: frame 70's screen as demo1's (build/quake_board/fix_frame70/screen.png), and the whole timedemo
  timed by the HIT (build/quake_timedemo: `quake +timedemo demo1`, its line NUL-ended as args.txt must be):
  **969 frames, 28.5 seconds, 34.0 fps**, about 4.41M clocks a frame over all of demo1. The same build with
  memory at its best is 4.144M a frame (36.2 fps) and with DDR4's latency and no L2 was about 27 fps: the L2
  brings the board within 6% of a perfect memory. The assembly build (id's x86 renderer), so timed (`make quake_asm_real_time`,
  build/quake_asm_timedemo): **969 frames, 21.4 seconds, 45.4 fps**, about 3.31M clocks a frame over all of demo1
  (frames 5-80 in simulation, paged, at a perfect memory: 3.367M).
  *The suite (2026-12-17) stopped at core_random_system stage D seed 162* (memory at 101DDh, IDT gate 29h's type
  byte: core 00, model EEh). The bench's fault, not the core's: at a verdict's HLT with external events it
  compares at once (an event taken later would store), and the gate's dirty line had left the cache 8 clocks
  before, its write-back still on its way (drained, it is written 3 clocks later and the run passes). *Decided:*
  the bench keeps a leaving line's dirty bytes (`leaving`) until the bus writes them; a verdict's end counts them
  as memory's, any other end, after the drain, reports one still leaving as a lost write-back.
  *core_latency then failed one case:* `retf out; int in` at 12.78 clocks to the P6's 12.56 (D21). The gate's two
  probe reads (M6g's, so a #PF on a gate has the model's CR2) cost every delivery a clock: INT n; IRET 24.69 to
  25.69. *Decided:* the gate's offset is its second dword with the word at byte 0 merged (two loads, the shift
  gone): same-level deliveries take back half a clock (25.19), the inward one nothing. *Tried and dropped:* the
  gate read as one eight-byte load (all eight bytes in the model's order, its value the dword at byte 2, an IDT
  not 4-aligned keeping the probes): an eight-byte load with no format is already a fast string's copy, which
  the core counts as a store, so the delivery committed a store it never allocated (a younger instruction's
  store written early: core_random_system stage D seed 4, caught by the bench). *Measured* (experiment trees):
  the probes after the gate's dword, or none, give 12.56: the clock is their place on the one load port, older
  and ready with the dword the delivery waits on. *Decided:* the gate read as its first dword, the dword at byte
  2, its second dword, then the check (each read faults only on bytes past those before it, so CR2 is still the
  model's first byte not present); the first's index a zero a move makes the micro-op before (`gate_pace`), so
  the dword at byte 2 takes the port first. core_latency passes: retf out; int in 12.56, INT n; IRET 25.69. *The user's order (2026-12-17): fix it, then Quake on the board, screenshots
  and the real fps by the HIT's timer, then on with the microcoded x87 and the rest.*
- **M7d: the chip, generic (the user, 2026-12-16: "why are calling it quake board though? it should be generic
  no? like HSoC, a simplified PC chip that we can run an NT4 like OS later").** Decided: after M6g, before the
  board's bring-up, so the board starts on the chip and not on a Quake rig. rtl/bringup's quake_board, quake_system
  and quake_top become the SoC (its chipset and its top, named as HSoC's board_top and chipset are), with HSoC's
  remaining devices at HSoC's maps (rtl/board: dc, the display controller, of which VRAM and the palette are part
  already; kbc; sdc, the SD card, the disk; sysc), each checked by HSoC's own device tests; HIC and HIT stay. Quake
  is then one program on it, and tools/quake_board.* become the chip's loader and runner (Quake one use of it).
- **The x87 microcoded, as the Pentium Pro's (the user's decision, 2026-12-16; after the tasks before it).** The
  long units (the transcendental unit, FBLD/FBSTP's, the divider's iterative slot where it applies) become flows of
  micro-ops from the sequencer on shared hardware, the Pentium Pro's way, with no instruction's clocks worse than
  now (D21 kept: every figure in core_latency at or under today's). The flows can't be built of the architectural
  micro-ops alone (each rounds and normalizes: a Horner step is 8 clocks, M5d3), so the micro-op set grows the
  internal operations the P6's microcode has: wide fixed-point multiplies and sums without rounding (the 84-bit
  bank's), table and constant reads, and independent multiplies issued together; its design comes when it starts.
  *The user's decision (2026-12-17): the bound is D21's,* each instruction at or under the Pentium Pro's clocks
  (core_latency as it is), not today's: a flow's dependent steps each pay the x87 queue's select, the read and
  the bypass beside the multiply (FSIN about 30-35 clocks against the unit's 25 and the P6's 82). Quake's frame
  barely uses them; the gain is the P6's structure and the area of the unit's private state.
  *Design (2026-12-17, first draft; each step measured before the next):*
  1. *The values.* A flow's intermediates are the unit's: fixed point, lsb 2^-82, 84 bits signed (x87_fixed_t:
     the products' and sums' form) times 2^scale (18 bits: the unit's d, w's exponent, the sine's scale, which it
     keeps beside its values and a flow can't keep elsewhere), not x87 values. The x87 domain's results widen to
     carry one (102-bit words, hpro_pkg's x87_scaled_t, in the ROB's x87 results, the bypass and the file: an x87
     value is the low 80), and the domain grows internal
     temporaries, registers 48 to 63 (register_t's 6 bits already name them; REGISTERS 64), renamed as
     X87_TEMPORARY is: the sine needs about ten live at once (q, r, a, t, u, S, C, X, Y, q_s, q_c).
  2. *The internal micro-ops* (x87_operation_t's, function codes of a new X87_FIXED kind): MULX (an 84-bit
     fixed product, the bank's multiply as a pipelined unit of the x87 port, a micro-op a clock), ADDX/SUBX
     (fixed sums, one clock), TABLE (a table's entry by an index: S_k, C_k, the arctangent's, the logarithm's,
     the reciprocal seed), FIX (an x87 value to fixed point at a given scale: the shifter) and FLOAT (fixed to an
     x87 value: x87_normalize.sv and x87_round.sv, as the unit's last two clocks), with REDUCE's quotient and
     the quadrant steps as their own small codes.
  3. *The flows* from the sequencer (x87_decode.sv's long instructions, as the integer routines are), the
     unit's schedules turned into dependence chains: FSIN, FCOS, FSINCOS, FPTAN first (x87_trigonometric's
     method, unchanged in its arithmetic, so its checks hold: core_x87_transcendental's 1M against the host),
     then FPATAN, F2XM1, FYL2X, FYL2XP1, then FBLD/FBSTP's. Each flow's clocks into core_latency (D21).
  4. *Removed then:* x87_transcendental.sv and its functions' private state and schedule counters; the
     tables and the multiply bank stay, as the port's.
  The specials (an operand that is a NaN, infinite, zero, denormal, or out of range) stay a single micro-op's
  decision up front (the unit's today), as the P6's microcode checks its operands first.
  *Measured (2026-12-17, build/m8/flow_schedule.py: the flows renamed 3 a clock into the x87 queue's 6 slots,
  the oldest ready granted one a clock, one write stage).* FPATAN, x87_arctangent's method as micro-ops (an
  ORDER each for q and p, the seeds and A_k as TABLE reads, k a small one-clock product, the sums ADDX, the
  normalizations NORM, MULX 3 clocks as the bank's stages, FLOAT 2): 31 micro-ops, critical path 34, but 44
  scheduled (the single port takes the unit's pairs, c q and c p, N and D, a clock apart, and Goldschmidt's F =
  2 - D is a micro-op of its own) - over D21's 44 with the loop's FLD. *Decided:* MULX's forms fuse what the
  unit does in a multiply's clock: N and D times (2 - D) (b's form an immediate), P = v/5 - 1/3 and 1 + v P
  as products with a constant factor and addend (a constant table by the immediate); the flow's order is its
  critical path's (D before N, the specials' CLASS and the base late). Then 26 micro-ops, critical 33,
  scheduled 38 (the queue's size changes nothing: 6, 8 or 12 alike): within 44 with the FLD and the pipe.
  MULX at 4 clocks fails (50): the fixed multiply is 3, its operands bypassed.
  *The specials' bounds* bind the trigonometric flows, not their general case (82): FSIN and FCOS of zero 22,
  FSINCOS's 29, FPTAN's 13. A flow's whole chain (about 30 clocks) can't be the zero's, so those flows branch
  on their operand's class: *decided,* the sequencer stops after the flow's CLASS until the x87 port sends
  its class back (a wire, the micro-op's tag with it), then gives the special's short flow or the general one,
  as the P6's microcode branches. The general case pays the front end's depth (decode to the x87 grant) once,
  inside 82; FPTAN of zero's 13 is the tight one, to be measured on the first flow: if the depth misses it,
  the sequencer predicts the class by the last one (a bit a flow) and a wrong guess restarts the instruction.
  FPATAN, F2XM1, FYL2X and FYL2XP1's bounds bind every operand, so their specials ride the general flow (as in
  the unit now), its FLOAT taking CLASS's result where it says so: no branch.
  The branch's cost, from the pipe (chapter 4's stages: the sequencer's micro-op is queued, renamed and granted
  three clocks on): CLASS granted at g gives its class at g+2, the special's micro-op is given at g+3 and
  granted at g+6, its value at g+8; the next instruction's micro-ops, given behind it, wait in the queue
  meanwhile. So FPTAN of zero about 10 with its FSTP (13), FSIN of zero about 9 (22), and FSIN's general case
  about 30 (82). FSIN and FCOS are one flow: the quadrant swaps the table's pair (S, C for the sine; C, -S for
  the cosine), sin a = S' + C' t + C' t u q_s + S' u q_c; about 20 micro-ops, FSINCOS about 30, FPTAN about 40
  (the ROB's 32 hold the flow's oldest as its chain retires them).
  *Decided: the steps (M8).* M8a, the domain: x87 words of 102 bits (a value in the low 80, or a scaled
  fixed point whole: hpro_pkg's x87_word_t), registers 48 to 63 the flows' temporaries, renamed and committed as the x87 temporary is; no
  behaviour changes (`make test`, core_latency, and the board's LUTs). M8b, the fixed micro-ops in the x87
  port (KIND_X87_FLOW's codes, the bank's multiply as a pipelined MULX), checked alone against a C model (the
  unit's arithmetic, build/m5/host/trig_model.c's). M8c, the sequencer's flows: FPATAN first (no branch), its
  clocks against 44, the transcendental check's 1M against the host; then the class branch and FSIN, FCOS,
  FSINCOS, FPTAN; then F2XM1, FYL2X, FYL2XP1; then FBLD and FBSTP's BCD. M8d, the unit removed: its LUTs
  against M8a's.
  *Decided (2026-12-17): the flows follow the unit's method, not its bits* (docs/notes/m8_flows.md, the words,
  micro-ops and flows). Bit for bit would need the unit's private flags in the words (w's sign apart from its
  magnitude, the octant beside the base) and three-source micro-ops; the flows keep the method and the widths, a
  truncation where a micro-op ends (about 2^-82, against the unit's 2^-69.5 bound), and are checked as the unit
  is, against the host and the truth (D78). The word's fixed point is the unit's widest kept value, 86 bits
  (its sums to +-8), with 4 bits of notes (the unit's private flags: the octant, the quadrant, a special's
  mark), so a word is 108 bits; wider ones (the reduction's 131, the log's 100) stay inside one micro-op.
  *Checked (build/m8/atan_flow.c, the unit's model build/m5/host/atan_model.c with w's numerator kept signed
  through Goldschmidt's steps, as ATAN_NORM gives it):* worst 0.0223 ulp before rounding over 2M operands, the
  unit's own figure; the other truncations are the model's already (each product at 2^-82). M8a passed `make
  test` and core_latency at 102 bits (suite_1217g); the 108-bit word (notes, scale, an 86-bit fixed point) is
  in its suite.
- **The display on the user's laptop, as a monitor sees it (the user's wish, 2026-12-17; after M7d).** Not the
  VRAM's contents copied by software: HSoC's display controller (dc.sv, its VRAM, palette and timing, brought in
  by M7d's generic chip) scans out as on a VGA cable, and a bridge in the fabric sends each active line (DE, the
  syncs) as UDP packets: a virtual cable (640x400 at 70 Hz, 24-bit: about 54 MB/s of the gigabit link), so the
  laptop's viewer sees what a monitor would, at the display's own refresh, tearing and palette changes included.
  The ZCU104's gigabit PHY is the processing system's (GEM3 on MIO), so the PS sets up the MAC and PHY once; the
  bridge then writes the packets and their descriptors into DDR and starts each transmission itself (S_AXI_LPD),
  no software a frame. The viewer may send the keyboard back (HSoC's kbc.sv): Quake playable.
  *The user's decision (2026-12-17): the chip gets its own network controller* (over driving the board's GEM
  from x86 code, or the virtual cable alone): a new device in the generic chip's chipset (M7d), HSoC's style
  (its registers in I/O space as HSoC's devices', descriptor rings in the core's memory, its own DMA on the
  board's bus, an interrupt line on the HIC), whose back end hands each frame to the ZCU104's GEM3 (the PHY is
  the PS's), the fabric driving the GEM itself (its rings in DDR, its registers through S_AXI_LPD) once the PS
  has set up the MAC and PHY. Then a driver in C, and Quake's port sending each frame (a separate build: D12's
  binary and the timedemo's stay as they are), and later Quake's own UDP. Its register and ring design, as
  HSoC's devices' are specified (board/chipset.md's form), comes when it starts: after M7d.
  *The user's order (2026-12-17): build it now, with an ARM program that moves the Ethernet frames, so the chip
  has networking and Quake streams its frames to the user's computer.* So the back end is the ARM's, not the
  fabric's: a bare-metal program on an A53 (in the OCM, loaded by xsdb as everything else is) brings up GEM3 and
  its PHY, and relays frames between the GEM and our NIC. *Decided: a shared-memory NIC, as the WD8003's*: its
  64 KB of packet memory in the fabric (F0000000h, in HSoC's reserved device window F000_0000-FFEF_FFFF: first
  put at E0010000h, inside the DC's 1 MB VRAM window, which M7d's display controller fills; uncached like the
  VRAM: KEN# off), 16 transmit and 16 receive
  slots of 2 KB (a length dword, then the frame), rings of slot positions in its registers (I/O 160h-17Fh, HIC
  line 6: HSoC's free ones). The core copies a frame into a slot and moves the tail; the relay sees it through the
  host window (20000h-3FFFFh), sends it, and moves the head. No DMA into the core's memory yet, so no snooping
  is needed (M6g's HITM# not built): DMA, as decided above, comes with M6g. The driver and Quake's streaming are a
  separate build (D12's binary and the timedemo's unchanged); the frames go as UDP broadcasts, so the user's
  computer receives them on an ordinary socket.
  *Decided: the relay built without a linker.* This machine's clang targets the A53 but has no aarch64 linker;
  the relay is one C file whose state lives on its stack (no .data or .bss), compiled -mcmodel=tiny so every
  reference is PC-relative and resolved by the assembler, and the object's .text is the image
  (tools/relay/build.sh fails if a relocation or a data section is left). No toolchain to install; 2.4 KB in
  the OCM, run with the MMU and caches off so every access reaches the GEM and the NIC as written.
  *Decided: the GEM's speed clock from psu_init's own setting.* psu_init sets GEM3's reference to 125 MHz; the
  relay keeps that word and divides by 5 more for 100 Mb/s and 50 for 10, so it needs no knowledge of the PLLs.
  *Decided: the stream at the end of VID_Update, every frame, the core's own work* (45 broadcasts of 1456
  bytes, about 66 KB a frame, through the uncached packet memory): the honest cost of networking on this
  chip, seen in the HIT's fps; skipped while the link is down, so the timed runs without a cable are
  unchanged. The viewer (tools/quake_stream.py) is the standard library's alone, so Windows's own Python runs
  it at the cable's end. The relay's loopback mode (the GEM's local loopback, the link reported up) checks the
  whole path on the board with no cable; tests/board/nic.S checks the NIC on the board's simulation, the
  bench playing the relay (an echo, every byte inverted).
  *The user's order (2026-12-18): no more long test runs in the way; Quake with the NIC and the keyboard soon.*
  *Decided:* work outside the core (the board, the chipset's devices, the relay, Quake's port) is checked by
  the board's simulation checks (board_nic, board_timer, the keyboard's: minutes) and lint, then goes to the
  bitstream and the board; `make test` runs only when the core changes, in the background. M8b (the flow unit
  in the x87 port) waits until Quake runs with the NIC and the keyboard, so the core stays as M8a left it.
  *Decided (2026-12-18), with the board off for the day:* M8b goes on in its own worktree (build/wt_m8b,
  branch m8b), main's core untouched, merged only after the keyboard's run on the board. *Decided: the suite
  runs four checks at once* (`make -j4 -O test VERILATOR_JOBS=1`): it had grown to about three hours, one
  check at a time on one thread (core_random and core_random_system most of it, the 108-bit x87 about 15%
  more). The checks are independent: each writes only its own files (the board checks' shared screen file was
  the one exception, now one each), and the benches they share (Vcore, Vquake_system, hasm, run) are targets,
  built once. Each Verilator build then compiles on one thread, so the run keeps to four. The two random
  checks, nearly all of the time, are a target a mode (core_random_reg ..., core_random_system_A ...,
  core_random_system_debug_C ...), their names kept as the targets of them all, so that they too run four at
  once. From a fresh tree the whole suite passes in 64 minutes (119 with the random checks whole; about 184
  one check at a time). The debug stages D and E, the slowest, now set its length.
  *The user's wish (2026-12-18): the laptop's keyboard through our keyboard controller.* *Decided: a virtual
  PS/2 cable*, as the display's: HSoC's kbc.sv (I/O E0h, HIC line 5, unchanged) goes into the Quake board, its
  CLK and DATA driven by a PS/2 device in the fabric (rtl/chipset/ps2_device.sv: a device's side of the wire,
  the bytes clocked out at 12.5 kHz, the host's commands answered: FAh, AAh after a reset). The viewer
  (tools/quake_stream.py) sends the browser's keys as scan codes in UDP broadcasts to port 29051; the relay hands
  each such datagram's bytes to the fabric keyboard (a relay register), and every other frame to the NIC. So
  the core sees a real keyboard on a real controller (its driver as kbd.asm's: the interrupt, set 2 decoded),
  not a network protocol; the keys' latency is the network's, about a millisecond. Quake then runs a playable
  build (a map, not the timedemo: Key_Event from the controller's interrupt). After the stream works on the
  board.
  *Decided: HSoC's pieces reused.* kbc.sv comes over unchanged (as hic.sv and hit.sv did), wired as HSoC's
  chipset.sv wires it (the lines a wired AND of both sides' pull-downs, HIC line 5); the fabric keyboard follows
  HSoC's keyboard model board/sim/ps2kbd (its timing, its 50 us idle rule, its inhibit abort, its answers: FA AA
  after FF, FA FA for ED, EE, FA AB 83 for F2, FE on a parity error). HSoC has no mouse port: the mouse's is a
  second kbc.sv at I/O 180h, HIC line 7 (the NIC has 6), its device with a mouse's answers (FA AA 00 after FF,
  FA 00 for F2, reports only after F4). tests/board/ps2.S (make board_ps2, in `test`) checks both on the
  board's simulation: the resets, the mouse's identify and enable, a key and a mouse packet pushed by the bench
  as the relay, all taken by interrupt. Quake's driver: tests/quake/in_board.c (the port's, as id's in_dos.c
  was DOS's; id's sources untouched), in the playable build `make quake_play`.
  *The user's choice (2026-12-18): the laptop sees the display, not frames Quake sends.* *Decided: the relay
  streams the framebuffer.* The VRAM gets a second copy written alike, the display's scan-out copy, which the
  host window reads at any time (as a display controller scans its framebuffer while the CPU draws; before, the
  host shared the core's read port and could read only while the core was paused). The relay reads it and the
  palette each time the board's frame count moves on and broadcasts them (the same HPRO datagrams, so the viewer
  is unchanged). So the laptop shows what Quake drew into the VRAM, Quake runs clean (the assembly build, no
  network code), and the core's frame time carries no streaming. Quake's own stream (QUAKE_STREAM,
  NET_StreamFrame) goes once the relay's runs on the board; the NIC-only bitstream brings up the cable and the
  viewer with it first. Later the same scan-out copy feeds a monitor: the ZCU104's DisplayPort is the processing
  system's controller, which takes live video from the fabric (our display controller's timing: 320x200
  doubled in 640x480 at 60 Hz), the ARM setting up its link once.
  *Decided (2026-12-18): the stream's ports 29050 (the frames) and 29051 (the keys and mouse)*, not 5050 and
  5051: on the user's laptop another program held UDP 5050, and Windows refused the viewer's bind (WinError
  10013). Ports below Windows's dynamic range (49152 on) and away from Hyper-V's reserved blocks.
  *Decided (2026-12-18): M7d starts with HSoC's display controller* (rtl/chipset/dc.sv, unchanged: registers at
  I/O 120h-15Fh, a 512 KB VRAM mirrored in E0000000h-E00FFFFFh, START, PITCH, the timings, DBL, the vblank
  interrupt on HIC line 4, a pixel-clock scan-out with RGB, the syncs and DE: what the ZCU104's DisplayPort live
  input takes). Quake's port already programs it (mode 13h's 640x400 doubled at 70 Hz). It replaces the board's
  64 KB VRAM and its scan-out copy: a 512 KB copy would not fit (the VRAM's two clocks need block RAM, about
  114 of the 312 tiles, with 120 used), so the host reads the VRAM through the controller's bus port in the
  clocks the core leaves it (each host word now asked, then taken, then presented), and the palette from a copy
  the board keeps by the controller's index rules (it holds its own inside, readable only by moving the
  core's index). Its pixel clock is the board's own until a monitor needs one; the scan-out waits for
  DisplayPort. *Built (48d5024):* Quake's frame 2 in the board's simulation the reference's to the byte (6.73M clocks);
  the bitstream at 150 MHz meets timing (slack +0.065 ns, hold +0.010), block RAM 216.5 of 312 tiles (69%),
  LUTs 71%. `make quake_play` (in_board.c's IN_Init: its GDT, its IDT, the mouse enabled, interrupts on) runs on the
  board's simulation to frame 3, the mouse's FAh taken (2026-12-18).
  *Next, decided:* HSoC's SD controller (sdc.sv, the disk) is a bus master (DMA), so it waits for M6g's snoop
  in the core, which waits with M8b for the keyboard's run on the board (the user's order). The ZCU104's SD slot
  is the processing system's, so the card behind sdc.sv will be a device in the fabric that the ARM serves (as
  the PS/2 devices), from a disk image in DDR4 first, the board's SD card later.
  *Decided (2026-12-17): DMA beside the core, snooped.* A device is its own bus master (first-party DMA, as
  HSoC's SD controller and a PCI NIC; no central 8237-style controller), but on this board it reaches DDR4
  through its own port of the interconnect, at the same time as the core, not by HOLD/HLDA on the core's bus
  (HSoC's 486 board's way, which stalls the core's misses for each line): the P6's way, other agents beside the
  CPU. The core only snoops: EADS# drops a line a device wrote, HITM# writes back a dirty line a device reads
  (M6g's remaining item, now the first step: the SD controller's DMA in M7d and the NIC need it).
  *The user's wish (2026-12-18), after everything else is done:* the RTL rewritten in plain Verilog and
  simplified, its behaviour kept exactly. The suite, core_latency and the board's runs then check the
  rewrite (every check as it stands passing unchanged); the package's types and functions become plain
  declarations and modules. HSoC's blocks, brought over unchanged, are rewritten with the rest.
  *M8b built (2026-12-18, branch m8b, merged after the keyboard's run on the board):* x87_flow.sv in the x87
  port beside the adder, the exponent unit and the multiplier: ADDX, SHIFTX, NORMX, SELECTX and TABLEX in one
  clock, MULX and FLOATX in three, the adder's (docs/notes/m8_flows.md). core_x87_flow checks it alone against
  a C model and the host's x87 on a million micro-ops, combinational and pipelined: none differ. No decoder
  gives the kind yet (the flows are M8c's), so the core's behaviour is M8a's: the whole suite passes, and
  core_latency (no instruction slower than on the Pentium Pro).
  *M8c, step 1 built (2026-12-18, branch m8b): FPATAN's steps in the flow unit* (docs/notes/m8_flows.md). The
  flow's own steps are FLOW_STEP micro-ops, the immediate naming the step (x87_step_t), so the function codes
  stay the general micro-ops' as the flows add theirs; FPATAN's eight: ATAN_CLASS (the specials, raising IE and
  DE: an unmasked one keeps the instruction, rob.sv's rule), ATAN_P, ATAN_Q, ATAN_K, ATAN_NUM, ATAN_NORM,
  ATAN_BASE, ATAN_DONE. Decided on the way: p 2^d at scale 0 where d >= -18 (exact), else p at scale d (k is 0
  then, so c p is 0), so ADDX's single scale holds and no shift costs a micro-op; the octant rides the notes
  from ATAN_P to A_k (TABLEX's second table, ARCTANGENT_TABLE); w's magnitude and its sign as a note, as the
  unit; the base signed by y's sign, so ATAN_DONE gives the result's sign and FLOATX stays general; FLOATX's
  FLOW_INEXACT, the unit's rounding (a bit below the truncated value, PE always, UE when denormal), the bit
  ORed in after normalizing (before, a short value carried it into its significand: x87_flow.cpp found it).
  29 micro-ops, scheduled in 40 clocks (build/m8/atan29_schedule.py's best order; critical path 33) against
  D21's 44. ATAN_P and ATAN_DONE are deep for one clock: the bitstream measures them. Checked: core_x87_flow,
  every micro-op and step bit for bit against the C model (a million, both forms), and the whole flow on a
  million operand pairs (x87_operands.h, the transcendental check's, now shared): none differ from the truth
  rounded, flags the host's; core_x87_transcendental and core_x87 as before. Next: the sequencer's FPATAN.
  *M8c, step 2 built (2026-12-18, branch m8b): FPATAN from the sequencer.* x87_flows.sv gives its 29 micro-ops
  four a clock (the decoder's sequencer, as x87_image.sv's; FPATAN's form FORM_ROUTINE), in the scheduled order,
  its values in the flows' temporaries (build/m8/atan_names.py: each name reused once its value is dead, at
  most five live), the result FLOATX's into ST(1), the pop and C1 the instruction's effect on its last micro-op
  as before. *Decided:* the stack fault's rule reads `!long_form` (was `!routine`): the same for every other
  instruction (an image raises no stack fault; an x87 routine was only ever the long form), so an FPATAN of an
  empty register still takes the assist and its masked response. x87_decode's FPATAN operation stays unused
  until M8d removes the unit. Measured: core_latency's `fpatan + fld` 39 clocks (the unit's 38) and its zero's
  39 (the unit's 8), both within D21's 44; no instruction slower than on the Pentium Pro. Checked: the whole
  suite (core_x87's programs: x87_trig.asm's FPATAN of every pair of the specials under each RC), every check
  passing.
  *M8c, step 3 (2026-12-18, branch m8b): FSIN's and FCOS's micro-ops in the flow unit.* The steps TRIG_CLASS
  (the unit's specials, their flags; out of range `unchanged` with C2), TRIG_X, TRIG_T, TRIG_LEAD; REDUCEX, a
  three-clock micro-op of its own (q P in MULX's multiplier, the exact 131-bit remainder, the step down, the
  notes); TABLEX's sine and cosine tables (swapped by the note FLOW_USES_COSINE: the cosine as the sine's
  formula); FLOATX's FLOW_NOTED_SIGN; MULX's constant 2/P. *Decided:* q is a general MULX by 2/P and a SHIFTX to
  scale 82 (an integer, truncated: x/P's floor or one less, 0 below 2^-1, as the unit's), so only the remainder
  needs a micro-op of its own; and the specials ride the general flow (FLOATX takes TRIG_CLASS's value, as
  FPATAN's), so the class branch is a shortcut for the zero's 22 clocks alone, not for correctness. The steps'
  numbers widen to five bits (FLOW_STEP's immediate[4:0]: room for F2XM1's and the logarithms'). Checked:
  core_x87_flow, a million micro-ops in each build, a million FPATAN, FSIN and FCOS flows each: 0 differ (FSIN
  and FCOS 8% an ulp from the host's, each the truth's rounding).
  *Measured (step 2's bitstream, quake_board with the dc):* worst slack -1.259 ns at 150 MHz, 78% LUTs (main's
  71%, +0.065 ns), with Vivado's congestion: two thousand failing endpoints across the core and the dc, not the
  flow's alone. The flow unit was 19.8K LUTs, more than the transcendental unit's 15.1K: its tables' reads were
  packed in one register, and Vivado made the 4097-row arctangent table of LUTs. *Fixed:* each table read alone
  into its own register (as the unit's are): out of context 10.2K LUTs and 27.5 BRAM36, 203.7 MHz between its
  registers. Its deepest one-clock step, ATAN_P (both operands' normal forms, their order, the shift by d: 29
  levels from the bypass to the port's write), is measured again in the next bitstream; split if it still fails.
  *M8c, step 4 (2026-12-18, branch m8b): FSIN and FCOS from the sequencer, with the class branch.* x87_flows.sv
  gives them (FORM_ROUTINE, as FPATAN): the first clock the branching TRIG_CLASS into a temporary and the general
  flow's first three; the next waits in D1 for the x87 port's answer (`classed`, front_end.sv's class_known); a
  special x ends with TRIG_CLASS again into ST(0), a general one's flow goes on (21 micro-ops). *Decided:*
  TRIG_CLASS writes an x87 value (the special's result, or x), never a word with notes, so an x87 register
  holds a value or a flow's intermediate as before; the special's end is a second TRIG_CLASS (its flags the
  same again, ORed) because commit takes the condition codes, C2 here, from the instruction's last micro-op,
  and making them accumulate would change FBSTP's (its codes from its last); only the branching one answers
  (FLOW_BRANCHES), so the second's write can't answer a later flow. Measured (core_latency): FSIN of zero 9
  clocks against 22, FSIN 33 against 82 (the unit's 25), FCOS of zero with FSUB 12 against 25, FCOS 33 against
  82; no instruction slower than on the Pentium Pro. Checked: core_x87 (x87_trig.asm's FSIN and FCOS of every
  special under each RC), on 8 buses.
  *Measured (step 4's bitstream, 2026-12-18):* worst slack -1.434 ns at 150 MHz, 80% LUTs, still 220 BRAM: in
  the whole design, unlike out of context, Vivado made the arctangent's, sine's and cosine's tables of LUTs (the
  flow unit 23.2K LUTs), giving no reason. *Fixed:* the table registers marked `rom_style = "block"`: the core
  synthesized alone then maps all four to block RAM (26 RAMB36, the flow unit 15.5K LUTs against the
  transcendental unit's 15.4K in the same synthesis; so M8d's removal frees the unit's 15K, the flows costing
  about as much). The worst path is now a one-clock step's: the bypass, the shared magnitude (an 86-bit
  negation, eleven carry chains), the leading one, the shift, into the port's write (30 levels). The one-clock
  steps are timed input to output at 200 MHz out of context (vivado.sh's VIVADO_COMBINATIONAL), to find every
  deep one and make it shallow, before the next bitstream.
  *M8c step 5 (2026-12-18): FSINCOS as a flow.* 34 micro-ops (x87_flows.sv's sincos): |x|, q, t, u, q_s and
  q_c once, the rest each function's (REDUCEX by its function: the notes differ), the cosine's FLOATX into the
  pushed name (x87_decode's, below the top), then the sine's into ST(0). *Decided: FLOATX's FLOW_QUIET_C1* (the
  sine's round-up not raised), so that C1 is the cosine's, as the host's FSINCOS gives it (checked against the
  host's FSINCOS itself, a million operands: 0 differ). A special operand ends with two TRIG_CLASS (the cosine's,
  then the sine's, its C2 last). core_latency: 46 clocks with its FSTP (the unit's 50), a zero 11 (16), against
  82 and 29.
  *The table registers marked `rom_style = "block"`* (step 4's bitstream: see above), in the same commit.
  *Decided (2026-12-18, the user's wish: less time in testing, the machine kept safe): the suite runs six checks
  at once* (`make -j6 -O test VERILATOR_JOBS=1`; the user allowed six for the suite, Vivado and Quartus stay at
  four), *the random checks dealt into four parts each* (CORE_PARTS: part p the seeds p, p + 4, ...; 60 targets,
  core_random_reg.1 and so on), so that no one check sets the suite's length (the debug stages D and E did, about
  45 minutes each), *and each Verilator build's C++ cached by ccache* (OBJCACHE: a rebuild of unchanged sources
  in seconds). Measured on the FSINCOS commit: 40 minutes (64 before), 223 job-minutes in all (so six jobs give
  at best 37), the longest part 14 minutes, memory at most 4.7 GB of 15.
  *The flow unit's one-clock depth (2026-12-18).* Timed input to output out of context at 200 MHz (vivado.sh's
  VIVADO_COMBINATIONAL, VIVADO_CLOCK_NS=5): worst -0.984 ns, 154 paths, three kinds: REDUCEX's third clock (the
  remainder, the step down when 2r > P, the magnitude: three 131-bit carry chains in a row), ATAN_P (both
  normalizations, the order, the smaller chosen, d, the shift by -d) and NORMX (negated, normalized, negated
  again). *Decided: shallower, each result bit for bit as before, no clock added*: REDUCEX's x - P and
  x - floor(P/2) - 1 formed the clock the product is, so that r, r - P, their negations and 2r > P are
  subtractions from the product side by side (one carry chain); ATAN_P's order from the encodings (order_key:
  the exponent, 0 read as 1, then the significand, beside the normalization; an unsupported operand's order is
  free, its class a special's, the bench's model the same) and d's two differences side by side; NORMX's sign
  kept by shifting x itself (left exact; right, one to three places, x's floor and one on where a negative x's
  bits shifted out are not all 0). core_x87_flow: 0 of a million differ in both builds. Then worst -0.257 ns,
  84 paths, all one: ATAN_P's a normalized (its leading zeros), d, the shift by -d (22 levels, 5.22 ns). At
  150 MHz the unit has 1.4 ns to spare; the 200 MHz step (the whole core's) takes this path up with the rest.
  *Measured (the bitstream again, 2026-12-18, with the tables in block RAM and the shallower steps):* worst
  slack -2.027 ns at 150 MHz, LUTs 76.9%, 244 BRAM tiles. The worst path starts at the arctangent table's block
  RAM (its word unregistered), goes through TABLEX's choice of table, the port's write, the bypass into the next
  micro-op's magnitude and normalization, and ends at the port's write again: 30 levels, 8.58 ns. A block RAM
  read and its word used in the same clock is too much. *Decided (2026-12-19): TABLEX three clocks, MULX's*
  (hpro_pkg's x87_latency): the read, the block RAM's output register, the long result's choice, so the word
  feeds nothing in the clock it is read; the port's own one-clock table path (w_table) is gone. The cost, by
  core_latency: FPATAN 39 to 44 clocks, the Pentium Pro's 44 exactly (no margin left: a later change on its chain
  must take clocks from elsewhere); FSIN, FCOS 33, FSINCOS 45 with its FSTP, unchanged within a clock (their
  tables read beside other work). core_x87_flow: 0 of a million differ, combinational and pipelined.
  *M8c step 6 (2026-12-19): FPTAN as a flow.* 44 micro-ops: FSINCOS's to its two sums (the sine's N, the
  cosine's D: tan x = N / D, its sign their notes' together), then FPATAN's division: D normalized at scale 0
  (NORMX AT_ZERO), N by a new step, TAN_NORM (N's magnitude normalized, its scale N's less D's and its top less
  D's), D's reciprocal seed, Goldschmidt's three steps, then the pushed value (x87_decode's X87_CONSTANT
  CONSTANT_TANGENT_ONE: 1.0, a NaN's quiet form, the indefinite, a denormal's DE, or |x| >= 2^63 unchanged with
  C2) and FLOATX of N3 into ST(0) last. *Decided: the pushed value before the tangent*, as FSINCOS's cosine and
  the unit's order: x87_decode's stack effect takes the instruction's first write as the push and its last as
  ST(0)'s (the other order left the tangent on top: core_latency's chain caught it), the 1.0 reads x before
  ST(0)'s register is written, and C1 is the tangent's rounding, from the last micro-op. A special x ends as
  FSINCOS's: the pushed value, then TRIG_CLASS of the sine into ST(0). The sequencer's count fixed in the same
  step: a flow whose micro-ops are a multiple of 4 gave an empty last step. core_x87_flow: a million FPTANs, 0
  differ (60073 an ulp from the host's FPTAN). core_latency: 61 clocks with its
  FSTP against 82, a zero 11 against 13.
  *Done (2026-12-19): the board's frame count gone* (as decided above): quake_board.sv without the stop frame,
  the count and its clock, OUT B4h ignored; the host reads the screen once the core has halted for good. The
  board's bench (tb/quake_board) runs to that halt: a board check (tests/board) passes when the console's last
  line ends ": ok", Quake (`make quake_board_sim`, its QUAKE_BOARD_FRAMES timedemo frames) by the screen of the
  frame it ended on, its console's "N frames in all", against tb/quake's. tools/quake_board.tcl runs until the
  halt, printing the console as it comes (a timedemo's rate with it); its live mode and tools/quake_view.py are
  gone (the relay's stream replaced them). board_timer, board_nic and board_ps2 pass.
  *Decided (2026-12-19): the display stream at a monitor's steady rate; no frame count on the board.* The relay
  sent a picture each time the board's frame count (the core's OUT B4h after each Host_Frame) moved on, so a
  screen Quake drew outside its frame loop never reached the laptop: a new game's "are you sure?" question,
  which waits for a key, looked like a hang. The relay now sends the display 60 times a second by the A53's
  system counter, whatever the core does, as a monitor refreshes; Quake has no network code (the bring-up
  build that streamed its own frames, `make quake_stream`, net_board.c, is gone). The user's decision: the
  board's frame count (the host window's 18004h-1800Ch: the stop frame, the count, its clock) goes too, in the
  next bitstream; the board's rate is Quake's own, its console's `timedemo demo1`. The testbenches keep B4h
  (D12's clocks a frame are the simulation's).
  *Fixed (2026-12-19): progs.dat.* A new game stopped on "progs.dat has wrong version number (0 should be
  6)": sys_board.c's pak_size took the pak to end with its directory, but id's pak0.pak keeps progs.dat after
  it, so the read was cut to nothing (the demos never load progs.dat). The size is now the furthest end the
  directory lists (696d9b7), in the board's builds (QUAKE_REAL_TIME) only: D12's binary keeps the first form,
  so it stays byte for byte the one measured (QUAKE_MD5, checked), as its timedemo loads nothing past the
  directory.
  *Measured (2026-12-19): the bitstream with the flows (4ad499d: FPATAN, FSIN, FCOS, FSINCOS, FPTAN microcoded;
  TABLEX three clocks):* worst slack +0.002 ns at 150 MHz (timing met), LUTs 77.0%, 244 BRAM tiles (78.2%). On
  the board, `timedemo demo1` (the assembly build, its console's rate): **969 frames, 21.4 seconds, 45.3 fps**,
  the hardwired unit's 45.4 within a frame's rounding: the first board run of the microcoded x87.
  *M8c step 7 (2026-12-19): F2XM1 as a flow.* 23 micro-ops, x87_exponential.sv's method (2^x - 1 = 2H - 1 + G V),
  no branch: five steps (EXP_CLASS, the special's value; EXP_FIX, x's fixed point; LEAD, x's significand with
  its sign at its exponent; EXP_T; EXP_SUM, 2H - 1 + G V, or G V alone at k = 0) and a fifth table
  (FLOW_EXPONENTIAL: H = 2^(k/512) / 2, its note FLOW_K_ZERO). *Decided: G = H 2u, the unit's own product, from
  2t = ADDX(t, t)*, not 2H u at scale 1: two micro-ops more, both off the critical path, for G's floor at
  2^-82 rather than 2^-81 (the k = +-1 results, near 2^-10.5, keep their error under 0.03 ulp with room).
  *Decided: LEAD signed*, so k = 0's G carries x's sign in its fixed point (no sign note, FLOATX plain); the
  logarithms take y's lead from the same step. EXP_CLASS raises PE at x = +-1 too, as the host does (its
  values exact: 1, -1/2). core_x87_flow: a million F2XM1 flows, 0 differ (50102 an ulp from the host's).
  core_latency: 32 clocks against 66 (the unit's 26).
  *Fixed (2026-12-19), found by core_x87 with F2XM1 a flow: a kept instruction's temporaries and flags.* (1) A
  class step's flags reached the ROB only for the steps flow_classes named: EXP_CLASS added (a denormal's DE).
  (2) An unmasked IE or DE at a class step keeps the instruction, and commit wrote none of its values, the
  flow's temporaries included: a FLOATX renamed after its class step retired read the temporary's stale
  committed value (another flow's), and rounded it. The timing had hidden it until F2XM1's flow left a
  different value there. A kept instruction now commits its temporaries (is_x87_temporary: X87_TEMPORARY and
  the flows', no architectural state). (3) That FLOATX then raised PE and C1 after the class step's DE: the host
  raises no result flags once IE, DE or ZE comes before the result, and the unit's one micro-op had cleared its
  own; the ROB now drops OE, UE, PE and the round-up from every later micro-op of a kept instruction. core_x87
  passes on its 8 buses.
  *M8c step 8 (2026-12-19): FYL2X and FYL2XP1 as flows.* 29 micro-ops each, x87_logarithm.sv's method, no
  branch (docs/notes/m8_flows.md): four steps (LOG_CLASS, the unit's specials; LOG_ARGUMENT, x or 1 + x;
  LOG_HALVE, m' and whether k and E are 0; LOG_SUM, E + T_k + the series at the scale of E's bits), two tables
  (R_k, 1 + T_k: the unit's), LEAD for y and FYL2XP1's small x. *Decided: log2 e factored out of the series*,
  log2(1 + z) = log2 e lead (1 - z/2 + z^2 (1/3 - z/4) + z^4 (1/5 - z/6 + z^2/7)): the unit's c1 to c7 would
  need seven constants where four were left; this needs three (1/4, 1/7, log2 e), the flow_constant_t's four
  bits now 15 used. *Decided: LOG_HALVE gives m' twice*, at E' (for T_k's word, which carries E' to LOG_SUM)
  and at scale 0 (with FLOW_STEP_AT_ZERO, step bit 7: a step's bits 4:0 are its number), so z = m' R_k - 1
  comes out at scale 0: one micro-op more, rather than a table word at scale -E. Two things the bench found:
  the lead normalized to [1, 2) times log2 e passes MULX's +-2 factors (the unit's lead is in [0.5, 1)), so
  that product is MULX's HALVED form (exact: the lead's low bits are 0) and LOG_SUM adds the series at its
  scale; and an exact result (the argument a power of two: y E) still raises PE on the host, so
  FLOW_NOTED_EXACT drops only the bit below the value. core_x87_flow: a million of each, 0 differ (48461 and
  48635 an ulp from the host's). core_latency: 38 clocks each against 103 and 98 (the unit's 35). core_x87
  passes on its 8 buses. Left for M8c: FBLD and FBSTP's BCD; then M8d removes the transcendental unit, whose
  instructions are all flows now.
  *Decided (2026-12-19): FBLD and FBSTP stay in their BCD unit*, not flows: the unit is 1.5K LUTs (the
  transcendental unit was 15K), FBLD's bound is 13 clocks with its FSTP (11 now) and a flow's per-digit
  micro-ops would come close to it; the plan's "then FBLD and FBSTP's BCD" gains nothing worth its risk.
  *M8d built (2026-12-19): the transcendental unit removed.* x87_transcendental.sv, its four method modules and
  x87_fixed_multiply.sv (the unit's alone), its bench (core_x87_transcendental, its million now the flows'
  core_x87_flow's) and LOG_SERIES (the unit's series; the flows factor log2 e out); X87_TRANSCENDENTAL and its
  operations are gone from hpro_pkg, the decoder (x87_decode gives the eight their stack effects and faults
  alone) and the port (the iterative slot the divider and the BCD unit; the divider has the port's normalize to
  itself). x87_tables moved to core_x87_flow's prerequisites. core_x87 passes on 8 buses, core_latency's clocks
  are the flows' as before (FSIN 33, FPATAN 44, F2XM1 31.95, FYL2X 38).
  *Measured (M8d's bitstream, 2026-12-19, 25c8b7c):* LUTs 166,304 (72.2%; 177,471 before: the unit's 11.2K
  gone), 213 BRAM tiles (244), but worst slack -0.819 ns at 150 MHz, 7,976 endpoints: a bypassed operand
  through a flow step's normalization into the port's write (25 levels). M8c's steps 7 and 8 added one-clock
  steps that normalize and shift (EXP_FIX, LEAD, LOG_ARGUMENT, LOG_SUM), and the placement moved. *Measured: each
  one-clock flow micro-op alone* (x87_flow out of context at 5 ns, input to output, routed; each operation held
  by case analysis, build/vivado/flow_200_steps): slack TRIG_LEAD -2.48 (38 levels), EXP_FIX -2.32,
  LOG_ARGUMENT -2.21, TAN_NORM -2.20, ATAN_NORM -2.10, NORMX -1.66, TRIG_CLASS -1.37, ATAN_P -1.30, LOG_SUM -0.67,
  LOG_CLASS -0.48, LEAD -0.48, ATAN_DONE -0.17, SHIFTX -0.15, ATAN_Q -0.13, ATAN_CLASS -0.04; the rest have room
  (ADDX +2.77, SELECTX +1.85, ATAN_K +1.11, EXP_T +1.02, EXP_SUM +2.42, LOG_HALVE +2.88). In the port a micro-op
  also takes the bypass and the write's choice (about 1.5 ns), so at 200 MHz a one-clock micro-op wants about
  +1.5 ns here. The deep ones normalize (an 86-bit negation, the leading one, the shift) beside other
  arithmetic in the one clock. *Decided: M8d is checked on the board at 133 MHz* (the MMCM's 1200 / 9; clocks
  a frame do not depend on it), while the flow unit is made shallow for 150 and 200 MHz.
  *Checked on the board (2026-12-19): M8d at 133 MHz* (build/vivado/quake_board_m8d_133, slack +0.050 ns):
  `timedemo demo1` 969 frames, 23.9 seconds, **40.6 fps**, in 3,336,876,354 clocks (45.3 fps's run 3,360,933,270:
  0.7% fewer, the flows' order and the unit's absence moving nothing that matters): about 45.7 fps at 150 MHz.
  *Decided and built (2026-12-19): the flow unit's long steps* (docs/notes/m8_flows.md). A one-clock flow
  micro-op does one carry chain or one shift; a step that reads an x87 value's class or normal form,
  normalizes, or shifts beside an add takes three clocks, as MULX does (hpro_pkg's flow_long_step, flow_long):
  ATAN_CLASS, ATAN_P, ATAN_NORM, TRIG_CLASS, TRIG_X, TRIG_LEAD, TAN_NORM, EXP_CLASS, EXP_FIX, LEAD, LOG_CLASS,
  LOG_ARGUMENT, LOG_SUM, and NORMX. Its first clock analyses the operands (x87_flow_analysis_t: the classes and
  normal forms, |x| and its top, FPATAN's order, the sine's and exponential's k), shared with the one-clock
  micro-ops; the second runs the step from them, held; the third chooses the long result. The steps moved to
  x87_flow_step.sv, instanced twice (LONG 0 on the bypassed operands, LONG 1 on the held: each gives its own
  alone). TRIG_CLASS's branch (`special`) still comes as it executes, from the analysis, so the sequencer waits
  no longer; its word and flags come two clocks after (the class steps raise nothing in one clock now: the port's
  one-clock flags from the flows are gone). *FPATAN keeps its bound:* its den's NORMX (on its chain) became
  ATAN_DEN, one clock (den = q + c p is in [1, 4) at scale 0: halved from 2 on, as NORMX did), and its order was
  scheduled again for the long steps (flow_schedule.py's model: the class and num's normalization later, den's
  seed in a sixth temporary so that den lives until num is normalized): 43 clocks against 44 (44 before, then
  45 with the long steps in the old order). core_latency: FSIN 0 11 (22), FCOS 0 14 (25), FSINCOS 0 13 (29),
  FPTAN 0 12 (13), the general ones as before or a clock more (FPTAN 62 of 82, FYL2X 41 of 103). core_x87_flow:
  every micro-op and every flow 0 of 100,000 differ, pipelined too.
  *Measured and fixed (2026-12-19): the steps' instances built every arm.* The long steps' 150 MHz bitstream
  (build/vivado/quake_board_long) missed by 1.41 ns: its worst path ran from the bypass through |x| and its top
  into a long step's normalization, in the one-clock instance, because each instance chose its arms by a signal
  (the step is its own or not) that synthesis could not fold. Each arm is now guarded by a constant (`ours`, of
  the instance's LONG), so an instance holds only its own steps: the unit alone at 5 ns met with +0.177 ns
  (207 MHz, from 162) in 16.2K LUTs (from 23.0K), its worst path a long result's.
  *The user's request (2026-12-19): the viewer shared, one player at a time* (tools/quake_stream.py). Everyone
  signs in (names and PBKDF2-SHA256 hashes in a users file outside the repo, `--add-user`; a refused sign-in
  waits a second); everyone signed in sees the frames; the first to take control is the one whose keys and
  mouse the server sends (it refuses the others', so the page cannot be bypassed), and the others see the
  holder's name. Control ends on release, on the page's closing, or after 15 seconds without a request from it;
  the keys and buttons the holder left down are then released on the board, so that Quake is not left running.
  `--bind 0.0.0.0` lets others in; the standard library alone still (Windows's Python), so plain HTTP: past a
  trusted network, a tunnel gives HTTPS. Checked with two signed-in clients and the board's port listened to:
  refusals before sign-in and to the non-holder, the hand-over, the releases at release and at the timeout,
  and a frame through.
  *Checked on the board (2026-12-19): the long steps at 150 MHz* (build/vivado/quake_board_guarded, slack
  +0.037 ns, its worst path the gshare's read into the return stack's: the x87 port's no longer among them):
  `timedemo demo1` 969 frames, 21.4 seconds, **45.3 fps**, in 3,365,335,953 clocks (M8d's 3,336,876,354: the
  long steps 0.85% more clocks; the unit's run before M8 3,360,933,270). M8 is whole on the board at 150 MHz.
  *Decided: the 200 MHz campaign starts from a bitstream at 200 MHz* (QUAKE_BOARD_DIVIDE=6): its failing paths,
  counted by block, say which to cut first, as the flow unit's did at 150.
  *Measured (2026-12-19): the board's bitstream at 200 MHz* (build/vivado/quake_board_200; the failing paths
  listed by build/vivado/paths_200/paths.tcl): worst slack -1.507 ns, 41,157 of 183,974 endpoints failing, the
  failure spread evenly from -1.5 to 0 over every block (by endpoints: the front end 11.8K, the ROB 5.2K, the
  memory queue 3.6K, the data memory 3.5K, the board 3.2K, the integer queue 3.1K, the store queue 2.3K, the x87
  port 1.6K) and thousands of them 0 to 3 levels deep (the VRAM's read into the fill buffer, the BIU's into the
  PS's port: wires across the chip). A routed design that misses balances its failures, so it hides which paths
  are deep. *Decided:* rank the core's paths by depth on its synthesized netlist alone, at 5 ns (no placement
  to spread them), cut the deep ones first (each cut kept within D21: core_latency), then route again.
  *Measured (2026-12-19): the core synthesized alone at 5 ns* (build/vivado/paths_200: synth_paths.tcl lists
  each failing endpoint's worst path; detail.tcl traces one cell by cell). 4,611 endpoints failing, worst
  -2.457 ns, 34 levels, from three sources alone: the load queue (3,649), the front end (944: REP's batch, from
  the front end's known ECX into the sequencer's phase), the x87 port (18: the bypass into the divider's
  unpacking). The load queue's were one chain: the retry choice's "a head access" bit into the interrupts' hold,
  then retirement's three slots, the event, the delivery and its EIP's adds. *Cut, each within D21 (no
  instruction's clocks change):* (1) the retry takes a ready head access first (the oldest load: at most one),
  so whether it is one is |(ready & at_head), from flops; (2) the instruction breakpoints are compared as an
  instruction is allocated, the ROB keeping its four matches (a DR write refetches what follows, so they are
  current), not at the head; (3) the ROB gives each event's next EIP, added per slot beside retirement's
  choice, not after it (a trap's pushed EIP; only the ROB's events are traps). Worst then -1.733 ns, 29
  levels, 4,209 failing. What is left of the chain: the interrupts' hold from the head's state (about 8 levels)
  before slot 0's retirement, the three slots (about 10), then the delivery or the ROB's read of next clock's
  head entries (its address from this clock's retire count).
  *Measured (2026-12-19): the three cuts routed at 200 MHz* (build/vivado/quake_board_200b): worst -1.999 ns,
  55,541 endpoints failing (from -1.507 and 41,157), and the failure is even over every block again, paths of
  9 to 12 levels among the worst (the code cache into fetch, commit_action into the architectural registers):
  wires, not logic. A design routed at a target it cannot reach spreads and replicates until every route is
  long, so its slack measures congestion, not the cuts (which gained 1 ns synthesized). *Decided:* route at a
  reachable target, 1200/7 = 171.4 MHz, for a real step (45.3 fps would be about 51.8) and an honest worst
  path; the synthesized netlist's ranking stays the guide to depth.
