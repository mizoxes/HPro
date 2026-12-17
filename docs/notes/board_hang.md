# The first-light hang: a signed index the FPGA dropped

What made the core hang on the ZCU104 though it ran every program in simulation, how it was found, and the rule
that keeps it from coming back (step4_plan.md, "The board's first day"; first_light.md for the board itself).

## The symptom

The first-light bitstream (2026-12-15, 150 MHz) ran the register programs as the model does. Every memory and
I/O program hung: the core stopped retiring, the same instruction every run, a freshly programmed FPGA too.
memory_2 stopped after 29 instructions, at a `pop eax` right after a `push eax`:

    76:  ror  ecx, cl
    78:  push eax        ; [ESP-4] = EAX, ESP = ESP - 4
    79:  pop  eax        ; EAX = [ESP], ESP = ESP + 4

A capture with the ILA (the free license allows five probes) showed every bus cycle answered, then the bus idle:
the core deadlocked inside. Against a trace of the same signals in simulation the board agreed clock for clock
up to sample 130. At 131 the board read `1FF4`, where simulation forwarded the pushed value from `1FF0`. The
pop had used ESP as it was before the push.

## The cause

`push eax` is three micro-ops: the store address (`[ESP-4]`), the store data (`EAX`), and the ESP update
(`ESP = ESP - 4`). The front end takes up to two decoded instructions a clock and places their micro-ops side
by side in four slots of the micro-op queue (`front_end.sv`, `placed`). Here the first instruction was `ror`
(one micro-op) and the second the push (three):

    slot 0: ror
    slot 1: push, micro-op 0   (store address)
    slot 2: push, micro-op 1   (store data)
    slot 3: push, micro-op 2   (ESP = ESP - 4)

The second instruction's micro-op was chosen by

```systemverilog
placed[i] = decoded[1][2'(i - int'(decoded_count[0]))];
```

A size cast keeps its operand's signedness (IEEE 1800, 6.24.1). `i - int'(...)` is an `int`, so `2'(...)` is a
signed 2-bit value: 2 and 3 are -2 and -1. As an index into `[3:0]` those are out of range, so by the language
no slot ever selects micro-ops 2 and 3. Vivado follows the language: it removed the registers
`decoded[1][2]` and `decoded[1][3]` as unused, warning only in a message past its limit of 100 a kind
(Synth 8-6014). Verilator reads the index's bits unsigned, so in simulation slot 3 took micro-op 2 as meant.

On the board slot 3 got micro-op 0 again. The push became store address, store data, store address. It
never updated ESP, the pop read through the old ESP, and the core deadlocked behind it.

## How it was found

1. **Not timing, not the board's logic.** The timing was clean. A second bitstream with the ILA, placed quite
   differently, hung at the same instruction. Simulation with random initial values and X assignment didn't
   hang.
2. **Vivado's simulator on the RTL.** It refused 50 uses of a net before its declaration. Verilator accepts
   these, and synthesis only warns. They were fixed (each net now declared first), but the bitstream with only
   that fix still hung. Vivado's elaborator then crashed on the core, and its free license simulates at most
   50,000 instances (the netlist has 266,765), so the netlist couldn't be simulated whole.
3. **One module at a time as gates.** Each suspect module was synthesized alone (out of context) and its gate
   netlist put in place of its RTL in the Verilator simulation, the rest staying RTL (`build/netsim`:
   `verilate_gates.sh`, `gates.py`). `gates.py` joins the netlist's split struct ports back to the RTL's
   header and adds exact models of the primitives (LUTs, flops, carry chains, distributed and block RAM),
   since Xilinx's own models need `glbl` as a second top. Rename, the queues, the ROB, the load port and the
   decoders as gates all ran as their RTL. The front end as gates hung exactly as the board did, at the same
   clock and the same read of `1FF4`.
4. **The micro-ops diffed.** Dumping the micro-ops the front end gives, every clock, from the RTL and from the
   gates showed the first difference at sample 116: slot 0 held the push's store address again where the RTL
   had its ESP update. In the netlist `decoded_reg[1][2]` and `[1][3]` didn't exist.
5. **A ten-line module.** The placement alone reproduces it (`build/netsim/repro`):

```systemverilog
always_comb
  for (int i = 0; i < 4; i++)
    if (i < int'(c[0])) placed[i] = d[0][i];
    else                placed[i] = d[1][2'(i - int'(c[0]))];
```

   Vivado keeps `d[1][0]` and `d[1][1]` only. `2'(j)` for an `int j` loses them too, and so does
   `2'(int'(c[1]))`, whose value is never negative: it is the signedness, not the value. Without the cast, or
   with unsigned operands (`2'(3'(i) - c[0])`), all four stay.

## The fix

The index is unsigned arithmetic, named:

```systemverilog
logic [SLOTS-1:0][2:0] second_at;   // slot i's micro-op of the second instruction
always_comb
  for (int i = 0; i < SLOTS; i++) begin
    second_at[i] = 3'(i) - decoded_count[0];
    if (3'(i) < decoded_count[0]) begin
      placed_valid[i] = decoded_valid[0];
      placed[i] = decoded[0][i];
    end else begin
      placed_valid[i] = decoded_valid[1] && second_at[i] < decoded_count[1];
      placed[i] = decoded[1][second_at[i][1:0]];
    end
  end
```

The same mistake was in `x87_logarithm.sv`: `LOG_TABLE[9'(k + 10'sd128)]`, with `k` signed. Entries 256 to
384 (k from 128 up) read as negative and were lost to the FPGA. The index is now `entry`, a `logic [8:0]`
assigned from that sum.

## Confirmed

The first-light bitstream rebuilt with the fixes (150 MHz, slack +0.032 ns) runs all 76 programs as the model's
(reg, memory, io, full, fastx87). memory_2 retires 1,133 instructions to its end. Two programs differed at
first for the bench's own fault: `tools/first_light/expect.c` ended a run at the first instruction that leaves
EIP where it was, meaning the closing `jmp $`, and a REP string's step leaves it too. The end is now the
`jmp $` itself (`EB FE`).

## The rule

**No narrowing size cast of a signed value where its sign counts**: as an index, in a compare or arithmetic
whose other operands are signed, or extended to a wider width. A cast `N'(x)` is signed whenever `x` is: an
`int`, a loop variable, `int'(...)`, or a `logic signed`. Use unsigned arithmetic (`3'(i) - count`), or assign
the value to an unsigned variable first and use that. A cast whose operand mixes in an unsigned value is
unsigned, and so is one inside a concatenation, so `ring[start + 6'(b)]` and `e_valid[{set, 2'(k)}]` are safe.

Simulation can't catch this: Verilator reads such an index unsigned. Synthesis says so only in its warnings.
Run it with the limits lifted (`set_msg_config -id {Synth 8-6014} -limit 1000000`, the same for 8-324,
8-3332, 8-3333) and read what it removed: a register removed that the design means to use is this bug.

## The debugging, step by step

A detailed account, in order, of what was tried, what each step showed, and what it ruled out, dead ends
included. Times are 2026-12-16 and 17. The board's tools and their quirks are in first_light.md.

### 1. The first runs on the board

The board was attached to WSL with usbipd-win, and `hw_server` ran on the Linux side. The first-light
bitstream (built 2026-12-15 from commit 3cd436b, 150 MHz) programmed in 12 s, and the burst read-back check
passed. Then `tools/first_light.tcl` ran the prepared programs:

| programs | result |
|---|---|
| reg (20) | all 20 as the model's |
| memory (20) | all 20 hang: "no end", status 0 |
| io (4 run) | all 4 hang |

A hung run showed 29 to 105 instructions retired and a clock counter at about 1.7e9: the core was clocked but
retired nothing more. Two bugs in the host scripts turned up first and were fixed. A 33-bit pattern word broke
the burst check, and xsdb blocked writes to the PL until its address range was named with `memmap`.

**First question: permanent hang or slow?** Permanent. The instruction count never moved, and the bus showed
no activity after the stop.

### 2. Where each program stopped

A scratch build of the model with a trace (`build/first_light/expect_trace`) printed each program's
instructions up to the count the board had retired. Every hang sat at the same shape, a store followed at once
by a load or read-modify-write of nearby stack or memory:

| program | stopped at |
|---|---|
| memory_2 | `push eax` at 78h, `pop eax` next (29 instructions) |
| memory_3 | `push esi`, then `pop ecx` (32) |
| memory_1 | `push imm`, then `adc [mem]` (94) |
| memory_4 | `mov [ebp+3Ah], imm`, then `ror [mem]` (105) |
| memory_5 | `push esi`, then `pop edx` (46) |

Every store before the hang had reached memory. That pointed at store-to-load forwarding, or the load queue's
check against older stores, and it framed the next questions.

### 3. Ruling out the easy causes

- **Stale state from an earlier run.** memory_2 on a freshly programmed FPGA, run first, still hung at 29;
  memory_3 at 32. Run after reg_1 it hung at 36: the count moved with history but the hang stayed. Not stale
  state.
- **The simulation of the same RTL.** `Vtest_system`, the bring-up system in Verilator, ran memory_1, 2 and 3
  to the model's end, built from both 3cd436b and the current tree. So the RTL, as Verilator reads it, is
  right.
- **Timing.** The report was clean: no failing endpoints, no unconstrained paths, no combinational loops, and
  the JTAG-to-AXI master on the core's clock (no crossing). No block RAM collision warnings.
- **Synthesis warnings.** Vivado warned of identifiers used before their declaration (Synth 8-6901) and of
  nets implicitly declared and then declared (8-8895), among them `store_write_dword`, `store_write_bytes`,
  `store_write_lanes` and the ROB's `allocating`. An implicit net is one bit wide, so a 30-bit address
  shrunk to one bit would explain a lot. The routed checkpoint showed `store_write_dword` with 30 bits,
  `store_write_bytes` with 64 and `store_write_lanes` with 8, all bound correctly. Not the cause, though kept
  in mind.
- **Damage or the PS.** The PS error LED (DS35) had lit red during a Quake run. The PMU's error status read
  zero afterwards; the LED came from the JTAG `rst -system`. Harmless, and the user was told nothing done here
  can damage the board.

The Quake board's bitstream (2026-12-16) told the same story more loudly. Quake started and printed its banner
with corrupt data ("Quakee on hcpu", an argument count of 681596271), hit `Sys_Error` and halted at 2,858
instructions. Something computed wrong values on the board that simulation computed right.

### 4. Looking inside the board: the ILA

The free Vivado license (BASIC) has two limits that shaped this step:

- `create_debug_core` (inserting an ILA into the netlist) is refused. The ILA had to be an IP instance written
  into the RTL: `ila_0` in `test_system.sv`, in a worktree at HEAD (`build/wt_ila`).
- The ILA IP takes at most five probes. The signals were packed into five: the bus controls (ADS#, M/IO#,
  D/C#, W/R#, BLAST#, LOCK#, RDY#, BRDY#, KEN#, BOFF#, core reset, stores written, retired), the address and
  byte enables, data out, data in, and the first retiring EIP.

The trigger was the core leaving reset (`core_reset` falling), depth 8,192 samples. The script
(`build/first_light/ila_run.tcl`) found the probe by its own name: the probe file splits packed probes by net
name, so a lookup of probe 0 as a whole failed. `build/first_light/ila_decode.py` turned the CSV into lines of
bus cycles and retirements.

The capture (HEAD's core, so the bug was still present) showed:

- every bus cycle answered: the board's memory and bus logic were not the problem;
- the last retirement at sample 160, EIP 78h, the push;
- the push's stores reaching memory (17D4h, 17D8h, 1FF0h at 164), then the read of 1108h and a few code
  fetches up to sample 199;
- then the bus idle to the end of the capture. `pop eax`'s load never issued: the core deadlocked inside.

### 5. The same trace from simulation

To compare clock for clock, `tb_trace.cpp` (a copy of `tb/bringup/tb.cpp`) printed the same events as the ILA,
counting samples from the same trigger, from the same RTL in Verilator. The two traces were **identical
through sample 130**. Then:

```
board                            simulation
131 ADS MDR 00001FF4             131 ADS MCR 00000090   (a code fetch)
134 ADS MCR 00000090             137 ADS MDR 000012C8   (AND [ESI-64h])
143 ADS MDR 00001364             152 ADS MDR 00001364   (ADC [ESI+38h])
```

The board's extra read of 1FF4h was the key clue. After `pop ecx` at 4Dh ESP is 1FF4h. The push at 78h
makes it 1FF0h, and the pop at 79h must read 1FF0h; simulation forwarded that from the push's store and never
read 1FF4h. The board's pop read through ESP as it was **before the push**. The board was not slow or
confused about memory: one instruction had computed an address with a stale register.

Two more checks that simulation really can't reach the board's state:

- Verilator with `--x-assign unique --x-initial unique` and seeds 1 to 6 (random initial values for every
  flop and memory, random values for every X): all ran to the model's end, the clocks varying from 10,272 to
  10,512. Not an uninitialized flop.
- `verilator --lint-only -Wall` on the bitstream's RTL: only unused-signal warnings.

So the synthesized logic did something the RTL, as Verilator read it, does not mean.

### 6. Reading the RTL for the stale ESP

The decoder forms a stack address as the renamed ESP plus an offset (`address(ADDRESS_STACK, offset)`: source
a is ESP, the immediate the offset). There is no separate stack engine, so a stale ESP had to come from
rename, the wakeup, a bypass, or the ROB's read. Two explanations fitted the value 1FF4h exactly:

- **Rename gave the load the committed ESP.** `pop ecx` had retired at 121, so the architectural ESP was 1FF4h.
  If the map said "ESP is in the file", the load would read exactly that.
- **The load read its ROB entry too early.** The push's ESP update probably took a ROB entry last used about
  32 micro-ops earlier by `pop ecx`'s ESP update, whose value was 1FF4h. A wakeup ahead of the result would
  read exactly that.

Reading `rename.sv` (the same-clock dependency check, the commit-time "stays" logic, the tag compare) found
nothing that synthesis would read differently. Other classic mismatches were checked and ruled out:

- inferred latches (none in the log);
- `unique`/`priority` (none in the RTL);
- the read-during-write behaviour of `multiport_ram` (read-first, the same in both tools);
- the synthesis log for port-width mismatches (none). The unloaded-port warnings were all the tag's wrap
  bit, as expected.

### 7. Simulating Vivado's netlist: the dead ends

The decisive tool would be a simulation of the logic actually on the board. Three attempts failed first:

1. **The whole netlist in xsim.** `write_verilog -mode funcsim` of the out-of-context synthesis gave 88 MB of
   gates. The free xsim license runs at most 50,000 instances, and the netlist has 266,765.
2. **The RTL in xsim** (as a baseline, then with one module as gates). `xvlog` refused the RTL: 50 uses of a
   net before its declaration, legal to Verilator and only a warning to synthesis. These were real bugs by the
   language, so they were fixed in both trees, each net declared above its first use, and a bitstream was
   built with only this fix. **It still hung at 29 instructions**, its capture identical. So declaration order
   was not the cause (the fixes stay).
3. **xsim's elaborator crashed** on the fixed RTL (`free(): invalid pointer` in its Verific front end), with
   or without the library-path workaround and single-threaded. A simulator bug, not worth chasing.

### 8. Verilator with one module as gates

The way through was Verilator, which has no instance limit and already ran the RTL, with **one module at a
time replaced by Vivado's netlist of it**:

- `verilate_gates.sh MODULE GENERICS` synthesizes the module alone (out of context, its parameters as core.sv
  gives them) and writes its funcsim netlist. It builds the bring-up simulation with that netlist in place of
  the module's RTL and runs memory_2, printing the bus cycles around sample 131. The board shows a read of 1FF4h
  there, the RTL a code fetch of 90h.
- `gates.py` makes the netlist fit. Vivado splits struct ports into one escaped port per field
  (`\uop[2][source_a][number]`), so it writes a wrapper with the RTL's own header that joins them back
  (`uop[2].source_a.number`). It renames every netlist module (`_gates`), since submodules' names collide with
  the RTL's. And it adds exact models of the primitives, read from Xilinx's library sources, because those
  models need `glbl` as a second top, which Verilator can't have: LUT1 to LUT6, FDRE, FDSE, MUXF7/8, CARRY8,
  SRL16E, RAM32X1S, RAM32X1D, RAM32M, RAM32M16, RAM64M8, and RAMB18E2 in the one configuration used (gshare's
  4-bit columns, written on port A in READ_FIRST mode and read on port B, so a same-clock read gets the old
  word, as the RTL means). Each model was added as a module needed it.

The order followed the symptom, nearest the load's address first:

| module as gates | result at sample 131 |
|---|---|
| rename | as the RTL |
| memory_queue | as the RTL |
| load_port | as the RTL |
| integer_queue | as the RTL |
| rob | as the RTL |
| store_queue | as the RTL |
| load_queue | as the RTL |
| **front_end** | **reads 1FF4h at 131 and 1364h at 143: the board, exactly, and it hangs** |

The board's behaviour was reproduced in simulation: the bug was in the front end's synthesized logic.

### 9. Narrowing it inside the front end

The front end's submodules as gates, the same way:

| module as gates | result |
|---|---|
| uop_queue | as the RTL |
| align, decode_prediction, fetch_queue, string_sequencer, code_lines, btb, gshare | as the RTL |
| decoder (all three) | as the RTL |

The three decoders differ in a parameter (`SEQUENCER`, decoder 0's), so `gates.py` learned to take a netlist for
each value and write a wrapper that picks by it. Every submodule was correct alone, which left the front end's
own logic between them. The front end's netlist also showed that Vivado had flattened decoders 1 and 2 into
it and kept only decoder 0 as a module, which suggested an optimization across boundaries.

### 10. Diffing the micro-ops

Every submodule passed, so the next step compared what the front end *gives*. `tb_trace.cpp` gained a dump,
each clock, of core.sv's `uop_valid`, `dispatched` and `renamed`: the three head micro-ops, 774 bits. The dump
ran from the RTL build and from the front-end-as-gates build. A script decoded the bits into uop_t's fields,
taking the layout (65 fields, 258 bits, most significant first) from the rename netlist's split ports, which
list each field with its width in declaration order. It compared valid slots only.

The first difference was at **sample 116, slot 0**:

```
RTL:   kind 6 (LEA)  destination ESP  immediate FFFFFFFC  eip 78  last      ESP = ESP - 4
gates: kind 16 (store address)  ESP + FFFFFFFC  segment SS  eip 78  fetched  the push's first micro-op, again
```

At 115 the push's micro-ops 0 and 1 had left in slots 1 and 2. At 116 the RTL gave its micro-op 2, the ESP
update; the gates gave micro-op 0 a second time. This explained everything after it. The push never updated
ESP, the pop's load read ESP from the file (1FF4h, the first explanation in step 6), and the duplicated store
address with no data behind it left the store queue waiting: the deadlock.

### 11. The write side, and the missing registers

A dump of the front end's placement inputs in the RTL (built in only with `-DWRITES_DUMP`, as the names exist
only there) showed the clock the push was written. At 114, four micro-ops were written (`valid F`), decoder 0
giving one (`ror`) and decoder 1 three (the push). So slot 3 must take `decoded[1][2'(3 - 1)]`,
`decoded[1][2]`. The netlist's registers, counted:

```
decoded[1][0] kind flops: 5
decoded[1][1] kind flops: 5
decoded[1][2] kind flops: 0
decoded[1][3] kind flops: 0
```

Vivado had removed `decoded[1][2]` and `decoded[1][3]` entirely, and slot 3's mux fell back to
`decoded[1][0]`. The log said so in Synth 8-6014 ("Unused sequential element decoded_reg[1][3]... was
removed"), but only for the first 100 such messages: the rest were suppressed.

### 12. Fix, confirm, understand

The placement was rewritten with the index as unsigned 3-bit arithmetic in a named signal. The front end
resynthesized with all four registers kept, and memory_2 with the front end as gates ran to the model's end:
1,133 instructions.

The ten-line module of step 5 in "How it was found" then pinned the cause. It was first taken for a Vivado
bug, and the variants showed otherwise:

| index | `d[1][0..3]` kept |
|---|---|
| `2'(i - int'(c[0]))` | 8/8/0/0 |
| `2'(j)`, `int j = i - int'(c[0])` | 8/8/0/0 |
| `2'(int'(c[0]) + i - 1)` | 8/8/0/0 |
| `2'(int'(c[1]))` (never negative) | 8/8/0/0 |
| `2'($signed(3'(i) - c[0]))` | 8/8/0/0 |
| `2'(i - c[0])` (unsigned: `c` is) | 8/8/8/8 |
| `2'(3'(i) - c[0])` | 8/8/8/8 |
| `i - int'(c[0])` (no cast) | 8/8/8/8 |

Every signed operand loses the registers and every unsigned one keeps them, whatever the values. That is the
language's rule: a size cast keeps its operand's signedness, so a signed 2-bit index of 2 or 3 is -2 or -1,
out of range, and Vivado was right to drop what no in-range index selects. Verilator reads such an index's
bits unsigned, which is why no simulation, however long, could have shown it. The comment first written for
the fix blamed Vivado; it was corrected.

A search of the RTL for size casts inside indexes found 30. Most were safe, because an unsigned operand
makes the whole expression unsigned, or the cast sits in a concatenation, or its operand is unsigned already.
One was the same bug: `x87_logarithm.sv`'s `LOG_TABLE[9'(k + 10'sd128)]` with `k` signed, losing the
tables' entries 256 to 384 on the FPGA.

### 13. On the board

The first-light bitstream rebuilt with all the fixes met 150 MHz (slack +0.032 ns). memory_2 retired 1,133
instructions to its end, and 74 of the 76 programs matched the model. The last two, full_14 and full_17,
differed in ECX and EDI after a `rep stosw`, and the RTL simulation differed in exactly the same way, so these
were not the board. The model's end rule in `tools/first_light/expect.c` took the first instruction that
leaves EIP unchanged for the closing `jmp $`. A REP string's step also leaves EIP unchanged, so the model
"ended" one element into the `rep stosw`. That happened to be its end address, while the board ran on to a
later boundary. With the end required to be the `jmp $` bytes (`EB FE`), both reran on the board and
matched: **76 of 76**.

### What made the difference

- **A cycle-exact comparison point.** The ILA trace against a simulation trace of the same signals turned "it
  hangs" into "clock 131, a read of 1FF4h", a wrong value with a name.
- **Simulating the gates the board runs**, a module at a time where the whole would not fit. That moved the
  bug from hardware, with five probes and a 40-minute rebuild per look, into simulation, where every signal
  is visible and a test takes minutes.
- **Bisecting by module, then diffing interfaces.** Each module as gates either reproduced the board or
  didn't, and a field-by-field diff of the front end's output named the exact micro-op, clock and slot.
- **Minimizing to a ten-line module, then varying it**, which turned "Vivado got it wrong" into the language
  rule that had been broken.
