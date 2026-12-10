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
| **M4: prediction** | the BTB, gshare and return stack; decode redirects; recovery at the mispredicted branch (not at retirement) | the same programs; branch-heavy random programs; clocks against the model |
| **M5: the x87** | the renamed stack (FXCH free), the x87 queue (6), the adder, multiplier and divider, microcode for the long operations, the status and control words | the x87 random programs, HSoC's x87 directed tests |
| **M6: the system** | events at retirement (faults, interrupts, #DB, page misses), protection, paging with HSoC's TLB and walker, CR/DR registers, far transfers | random system programs (stages A–E), interrupt injection, h86's programs |
| **M7: Quake** | the board; Quake in simulation against the trace; the whole design in Quartus (fit, Fmax); then the DE10-Nano | Quake's frames and checksums; clocks a frame against the model |

## M2 in steps

M2 is the largest milestone, so it goes in three steps, each green before the next:

1. **M2a: memory micro-ops against an ideal memory.** The decoders take memory operands (ModRM, SIB, displacement, 66h) and split an instruction the P6's way into up to four micro-ops: a load, the operation, a store address, store data. A value passing between them goes through a temporary register (a ninth map entry, never architectural to software). PUSH and POP of 32-bit registers and immediates. Each byte of the fetch ring keeps the micro-op count of an instruction starting there, with its length, so the aligner takes the second instruction only when the two have at most four micro-ops between them; the micro-op queue takes four a clock.
   - The memory queue (8 entries): load, store-address and store-data ports, each granting its oldest ready micro-op.
   - The address unit: base + index × scale + displacement + the segment's base (the segment registers come with M6; until then every base is 0).
   - The store queue (8): allocated at rename, written by the store-address and store-data micro-ops, committed when the store data retires, written to memory in order, one a clock. A load waits in the memory queue until every older store's address is known, then takes the youngest older store that overlaps it: that store's bytes when it covers the load and has its data, else the load is blocked.
   - The load queue (12): allocated at rename and freed at retirement. A blocked load waits there for its store's data or its write, then retries through the load port.
   - A load wakes its consumers from its write stage, a clock after the store queue's search (load-to-use 5 clocks, for timing; a speculative wakeup for 3 comes later, with its replay).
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
2. **M2b: the data cache and the bus.** The 32 KB data cache in M10K blocks, misses waiting in the load queue for the line, line-crossing accesses in two parts, HSoC's write buffer and bus interface behind it; the bench on HSoC's bus slave with random delays and BOFF#.
3. **M2c: uncached accesses and I/O** from the oldest instruction (KEN#, PCD, IN/OUT).
