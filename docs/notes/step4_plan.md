# Step 4: the RTL, milestone by milestone

The machine of spec §4–5 (D17), built in small steps (D7: hcore's lessons on scope, verification and progress). Each milestone ends green before the next one starts:
- the CPU matches HSoC's model at every retirement (`tb/cpu`, HSoC's lockstep testbench brought over);
- its new blocks pass their own testbenches;
- Verilator, Yosys and Quartus Lite all accept them (D18);
- each new block's ALMs and Fmax are measured (`tools/quartus.sh`) and compared with the performance model's assumptions.

**Brought over from HSoC as they are** (proposed D20; verified there against the model): the ALU, the shifter, the multiplier/divider, the instruction length logic and predecode, the bus interface and write buffer, the TLB, walker and protection checks, the segment registers, the board, and the microcode tools. They are adapted only where the out-of-order core needs a different interface, each change noted in the file.

| milestone | what it adds | checked by |
|---|---|---|
| **M1: the out-of-order skeleton** | fetch from a preloaded code cache; a decoder for register and immediate integer instructions (MOV, the ALU group, INC/DEC, shifts, LEA without memory, Jcc/JMP); rename with the map table; ROB 32; the integer queue (8, one-clock wakeup/select); 2 ALUs and the branch unit; retirement to the architectural registers. A mispredict flushes at retirement (no predictor yet). | random register-only programs against the model. **Status (2026-12-10):** rtl/core, two instructions a clock through align and decode, three micro-ops renamed, allocated and retired a clock; `make core_random` passes 1,000 programs. Quartus, the core alone: 15,410 ALMs, 64.5 MHz. The worst paths, all 14-15 ns: the aligner's loop (the length at the head, then the length where the first instruction ends, into the head), execute's ALU into the ROB write, the stand-in decoder into the micro-op queue, the ROB's head into the architectural file, and rename into the queue's ready bits; a pipelining pass over them comes before M2. Quartus Standard needs `genvar` declared apart and explicit `generate`/`endgenerate`; the fetch queue and the micro-op queue are rings (a shifting queue of bytes and predecode bits was 5,900 ALMs and the slowest loop) |
| **M2: memory** | the address units with segments; the load queue (12) and store queue (8) with forwarding; the memory queue (8); the 32 KB data cache; HSoC's bus interface and write buffer behind it; uncached accesses and I/O from the oldest instruction | random memory programs (HSoC's `mem` mode), random buses with BOFF# |
| **M3: the whole integer set** | the complex decoder and the microcode sequencer (HSoC's integer routines where they fit): strings, multiply/divide, BT*, SHLD/SHRD, CMPXCHG/XADD, PUSHA/POPA, ENTER/LEAVE, partial registers, flags | HSoC's directed programs, random programs in every integer mode |
| **M4: prediction** | the BTB, gshare and return stack; decode redirects; recovery at the mispredicted branch (not at retirement) | the same programs; branch-heavy random programs; clocks against the model |
| **M5: the x87** | the renamed stack (FXCH free), the x87 queue (6), the adder, multiplier and divider, microcode for the long operations, the status and control words | the x87 random programs, HSoC's x87 directed tests |
| **M6: the system** | events at retirement (faults, interrupts, #DB, page misses), protection, paging with HSoC's TLB and walker, CR/DR registers, far transfers | random system programs (stages A–E), interrupt injection, h86's programs |
| **M7: Quake** | the board; Quake in simulation against the trace; the whole design in Quartus (fit, Fmax); then the DE10-Nano | Quake's frames and checksums; clocks a frame against the model |
