# 21. Still to come

The order is decided (2026-12-12): the x87 (now built) and the system, which
Quake needs to run at all, come before the speed-up of recovering rename at
the branch.

## 21.1 M5: the x87

The x87 is built (chapter 18). What remains of it waits for the system:
#MF, #NM and the reserved forms' #UD (21.2). (A fault inside an image is
done: chapter 17.3.)

## 21.2 M6: the system

M6 follows HSoC's random system stages, A to E (step4_plan.md's "M6 in
steps"). Built so far, M6a, stage A's:
- **The decoded flags.** DF, IF, IOPL and ID are kept by the decoders in
  program order, as DF was: CLI and STI change IF at decode, and a POPF
  that changes any of them redirects to the next instruction.
- **The system registers are renamed**, as the x87's control word is: CR0,
  CR2, CR3, GDTR and IDTR. MOV to and from a control register is one
  micro-op, SGDT two stores, LGDT two loads, and none serializes (the i486
  book's 4 clocks for MOV CR, r rule a refetch out).
- **WBINVD and INVD** start a sweep of the data cache as they commit, which
  writes back and drops every line behind the instructions after them,
  taking the cache's flush only while nothing waits for the bus. INVD
  writes back too: the model keeps every store.

And M6b's segment loads:
- **The selectors are renamed registers** (18 to 23), so MOV r, Sreg and
  PUSH Sreg read their writer's value at once. The hidden parts (base,
  limit, attributes) are kept at commit as the descriptor's two dwords,
  and the address unit adds the committed base.
- **A segment load is one load of its whole descriptor**: eight bytes at
  GDTR's base plus the selector's offset, which the load port masks out.
  It is staged as it commits, and moved into the hidden part as the
  selector's move commits. MOV Sreg, r is 2 micro-ops, POP Sreg 4 and LES
  5, against the P6's 8, 9 and 11. A memory micro-op whose segment has an
  older load in flight waits at rename until it commits: the P6's own
  rule. A first design with two dword loads and separate offset and check
  micro-ops ran MOV Sreg, m and LES at 4 clocks, where the P6 takes 2.7
  and 3.7, because the chain filled the ROB. The single load runs them at
  2 and 3.
- **The accessed bit**: a descriptor whose bit is clear, or a GDT that is
  not 4-aligned, makes the descriptor's load take the assist. The long
  form sets the bit with a locked read-modify-write and reads the
  descriptor as two dwords. Every later load of that descriptor writes
  nothing.
- **Far JMP, CALL and RETF** (M6b3) are predicted as near branches are,
  in the current base, and so cost no refetch in a flat system. The
  descriptor's load leaves the new base in a temporary, and the far jump's
  target is that base plus the offset. A far transfer that changes the
  base redirects as it retires, never earlier, so fetch never runs ahead in
  a frame it doesn't know (chapter 6). JMP far takes 2 clocks and CALL far
  with RETF 3.3 an instruction, against the P6's 7.3 and 9.8.
- **FCS and FDS** take the selectors as each x87 instruction commits.
- **LAR, LSL, VERR and VERW** (M6b4) are 5 to 8 micro-ops: the selector's
  offset in the GDT (0 for a null selector, an LDT one or one past the
  limit, so no read leaves the table), the descriptor's high dword, the
  level it must allow, then a micro-op of the new KIND_PROTECTION that sets
  ZF (and gives LAR's value or LSL's limit), and a select that writes the
  register only when ZF is set. 2 to 3 clocks, against the i486's 10.
  ARPL is one micro-op.
- **TR's selector is a renamed register** (25), so STR is one micro-op;
  its descriptor is kept at commit as the segments' are. LTR sets the busy
  bit with a locked read-modify-write, which is its whole cost: 12.5
  clocks back to back, about 31 with the descriptor's line written back
  between (the P6's locked cycle is over a hundred).

- **Events** (M6c1) are taken as their micro-op becomes the oldest, through
  a pseudo instruction the front end puts into the first decoder (chapter
  15): #DE, #UD, INT n, INT 3, INTO and IRET; every access's segment
  check (#GP(0), #SS(0), chapter 12); and every descriptor's check
  (M6c2b). The load port checks a descriptor as its bytes arrive, by what
  it is loaded for: a data segment, SS, CS by a far transfer, a return or
  a handler, or TR. The selector and that purpose travel with the load,
  and the GDT's limit is its third source. A delivery checks its gate in
  one more micro-op. A fault in a delivery is delivered in turn (or makes
  #DF: below).
  A long form, and LTR, check with a plain read of the descriptor's high
  dword before their locked one: a locked read that faulted would leave
  the bus locked. And CS's limit (M6c2c), at retirement: each micro-op
  carries how many of its instruction's bytes the model has fetched by it,
  since the model fetches as it executes (an immediate after a memory
  read, a #UD before the ModRM), and the ROB compares their last one with
  the committed limit, pausing a clock after a load of CS. A fault inside
  a REP string (M6c3a) comes only at a batch's first element: the setup
  ends each batch before the first element whose segment check would fail,
  so the registers have moved for the batches before it, as the model's
  element-by-element string leaves them. An instruction that stores
  several times (M6c3b) writes the model's dwords in the model's order, so a
  fault keeps exactly the stores before it (HSoC's D84): an eight-byte
  access is checked as two dwords, a store whose second alone fails taking
  the assist; FNSAVE's registers go out as dwords cut across register
  pairs; an instruction's raised flags and data pointer apply as it ends;
  and a store its own unmasked exception suppresses is never checked. An
  x87 image loaded (M6c3c) is checked whole before any of it applies, as
  the model reads it all first: its first and last units, and 4 G's wrap.
- **Privilege levels** (M6c4). Every change of CPL ends in a jump that
  redirects at retirement, after its CS selector's move commits, so the
  decoders always know CPL. A ring change
  is rare, so it is the assist's: a far return's or a delivery's CS
  descriptor load finds the levels differ and takes the assist, and its
  value tells the front end the transfer's form (which descriptors need
  their long form). The front end decodes the instruction again in a
  ring-change routine: IRET and RETF to an outer level read the outer ESP
  and SS and check the new stack, then move SS, ESP and CS and null the
  data segments the new level may not use; a delivery to an inner level
  reads the TSS's stack for the handler's level, checks it (#TS, #SS) and
  the frame's room, and stores the frame on the new stack before anything
  moves. The decoders refuse CPL 0's instructions above ring 0, and IN,
  OUT, CLI, STI, INS and OUTS above IOPL, with one #GP(0) micro-op (REP INS
  and OUTS in their setup, which knows whether ECX is 0). POPF and IRET
  keep IOPL and IF by the model's rules. Above ring 0 a delivery is
  predicted inward and decoded in the ring-change form at once; a handler
  that keeps the level sends it back to the short form and turns the
  prediction off until the next ring change. INT n from ring 3 with IRET
  back takes 44.2 clocks an instruction, against the i486's 53.5.
- **The double fault** (M6c4). While an exception's delivery is in flight,
  an event it raises meets its vector by the i486's rules: two contributory
  faults, or a page fault and then any but a benign one, make #DF; a fault
  delivering #DF shuts the core down (rename holds, nothing is delivered).
  RF is a decoded flag: POPF and IRET load it, every other instruction
  clears it as it ends, and a frame pushes it.
- **Frames** (M6c4, then M6e). A delivery, a far CALL and ENTER push
  store by store, each push checking its segment and page, and move ESP
  (ENTER's EBP) after the last: a push that faults leaves the registers as
  they were and the pushes before it in memory, as x86 allows; chapter 17.3.
- **External events** (M6d, chapter 15.6). INTR and NMI are taken at a
  ROB boundary through the faults' path, HLT rests the core with the halt
  special cycle, and a shutdown ends at NMI. HSoC's directed interrupt
  programs and its stage D random programs (HLT, random events) run.

- **Paging** (M6e, chapter 17). HSoC's TLBs and walker, page misses taken
  at the ROB's head, the code TLB filled from the main one, physical code
  tags, INVLPG, and an instruction that faults partway changing nothing.
  HSoC's paging programs and its stage E random programs run.

Still to come:
- **The write-back cache's system side**: a snoop of a dirty line (HITM#),
  PCD and PWT (D88) and CR0.CD. The data cache's flush operation (chapter 13)
  serves the snoop.
- **Cheaper page walks**: Quake paged (done, chapter 17) spends 3.1% of a
  frame on about 5,450 walks of some 35 clocks. Walks that read their table
  entries through the data cache, as the P6's do, and the P6's 64 data TLB
  entries (the i486's 32 now).
- **Verification**: h86's system programs.

## 21.3 M4c2: recovery at the branch

Today a resteer starts fetch at once, but rename waits until the branch
retires (chapter 15). M4c2 restores rename at the branch. The map is
restored from a checkpoint taken at the branch, the ROB's and queues' tails
move back, and younger micro-ops are dropped from the queues and ports by
their age. The model gives about 1.6% of a frame for it.

## 21.4 M7: Quake on the ZCU104

- **The flow is Vivado's** (chapter 20), the core placed and routed on the
  board's XCZU7EV; first light runs the test programs on the board
  (chapter 19).
- **Quake in simulation** (M7a, built: `make quake_core`, tb/quake). Demo1's
  80 frames run on the core beside the model, every screen the model's to the
  pixel: 4.14M clocks a frame over frames 5-80 with memory at its best (no
  waits), 13% more than the performance model's figure, which is to be
  explained.
- **The Quake board** (M7b, rtl/bringup/quake_board.sv). No software runs on
  the ARM side: over the board's JTAG, xsdb programs the FPGA, starts the
  processing system's DDR4, loads Quake, its pak and its argument line into
  DDR4, and starts the core (tools/quake_board.tcl). The board serves the
  core's i486 bus: a line read is one 16-byte beat on the processing system's
  HP0 port, and a write is one beat with its dword's strobes. The core goes on
  as soon as a write is handed over, with up to 8 in flight. AXI keeps no
  read behind a write, so a read waits only while one of them is to its own
  line. The VRAM and Quake's ports are in the FPGA, and so are HSoC's
  interrupt controller (HIC, I/O 20h) and interval timer (HIT, I/O 40h,
  ticking at 1 MHz), unchanged, the HIC driving the core's INTR and answering
  its INTA cycles (`make board_timer` checks them: tests/board/timer.S). A
  host side reads the VRAM, holding the core at a chosen frame for the
  screenshot. Quake keeps its fixed 1/72 s a frame (D12's binary), so the
  board's rate is its clocks a frame; `make quake_real_time` builds it timed
  by the HIT instead, its timedemo line then the real fps. In simulation
  (`make quake_board_sim`, a C++ DDR4 answering 30 clocks after each address)
  the screens are tb/quake's to the byte, and frames 2-5 take 7.8M clocks
  each against 5.9M with no waits: DDR4's latency costs about a third, which
  an L2 in UltraRAM is to win back.
- **The L2** (M7c, rtl/bringup/l2_cache.sv, checked alone by `make
  l2_cache` and on the board's simulation, and on the board). On the board's side of the bus, as a 486
  motherboard's external cache: 1 MB in 4 ways of 32-byte lines, the data in
  UltraRAM and the tags in block RAM. A hit is there three clocks after the
  board asks. A miss asks DDR4 for the line as one burst, the asked-for half
  first. Writes go through to DDR4 and update a line that holds them, so
  DDR4 is always current and nothing is written back. With it, and a data
  miss in the core bringing 32 bytes (chapter 13.3), frames 2-5 take 6.5 M to
  6.7 M clocks on the board's DDR4, 7% over memory that answers at once.
- **On the board** (2026-12-17, 150 MHz). First light's 76 programs all end
  as the model's, after the board's first hang was found in a signed index
  (rule 8 in chapter 3; docs/notes/board_hang.md tells how). Quake renders
  demo1's screens, and its timedemo, timed by the HIT, runs demo1's 969
  frames at **34.0 fps** with the C renderer (`make quake_real_time`) and
  **45.4 fps** with id's assembly renderer (`make quake_asm_real_time`):
  about 4.41 M and 3.31 M clocks a frame. With M8c's first flows (FPATAN,
  the sine and cosine, FSINCOS, FPTAN microcoded) the assembly build runs
  it at 45.3 fps (2026-12-19): the x87's flows cost Quake nothing.
- **The network** (2026-12-17/18; docs/arm_bridge.md tells it whole). The
  ZCU104's Ethernet port, its PHY and its controller (GEM3) belong to the
  processing system, so the core gets a network card of its own in the
  fabric (rtl/chipset/nic.sv): registers at I/O 160h, 64 KB of packet memory
  at F0000000h shared as the WD8003's was, two rings of 16 slots, HIC line 6.
  A bare-metal program on an A53 (tools/relay/relay.c, no OS, no linker) is
  the cable: it carries the core's frames to the GEM and the GEM's frames
  into the core's receive ring. On the board the link runs at 1000 Mb/s.
- **The keyboard and the mouse** (2026-12-18). HSoC's own PS/2 controller
  (kbc.sv, unchanged) twice: the keyboard's at I/O E0h (HIC line 5), the
  mouse's at 180h (line 7). On each one's wires a PS/2 device in the fabric
  (rtl/chipset/ps2_device.sv) clocks bytes out as a keyboard or mouse does,
  answering the controller's commands. The relay feeds the devices with what
  the laptop's browser sends (set 2 scan codes, 3-byte mouse packets), so the
  core sees a real keyboard and mouse on real controllers. Quake's driver
  (tests/quake/in_board.c) takes the bytes by interrupt; `make board_ps2`
  checks the whole path in simulation.
- **The display on the laptop** (2026-12-18). The display is HSoC's display
  controller (rtl/chipset/dc.sv, unchanged: its registers at I/O 120h, a
  512 KB VRAM at E0000000h, its pixel-clock scan-out, its interrupt the HIC's
  line 4), the first of M7d's devices. The host window reads its VRAM
  through the controller's bus port, in the clocks the core leaves it free,
  and the palette from a copy the board keeps by the controller's own index
  rules. The relay streams them 60 times a second, as a monitor refreshes,
  in UDP broadcasts that tools/quake_stream.py shows in a browser: what the
  core drew, with no network code in Quake. Quake streaming its frames itself
  brought the path up first, the core paying about a million clocks a frame
  to send them; the relay's stream replaced it.

## 21.5 M8: the microcoded x87

Until M8 a transcendental unit of its own met D21, but it was the x87's
largest part. The Pentium Pro has no such unit: its microcode runs each
function as micro-ops on its ordinary units. M8 does the same, the user's
bound (2026-12-17) being D21 itself, each function at or under the Pentium
Pro's clocks. The flows keep the unit's methods and widths, not its bits,
and are checked as the unit is, against the host and the truth.

- **The words** (M8a, built). An x87 register, in the ROB, the bypass and
  the file, holds 108 bits: an x87 value, or a flow's intermediate, an 86-bit
  fixed point (its lsb 2^-82) times 2^scale (18 bits), with four bits of
  notes (an octant, a quadrant, a special's mark). Registers 48 to 63 are the
  flows' temporaries, renamed and committed as the x87 temporary is.
- **The fixed-point micro-ops** (M8b, built: `x87_flow.sv`, in the x87 port):
  ADDX, SHIFTX, NORMX and SELECTX in one clock (NORMX three since the long
  steps, below); TABLEX, a block RAM read and
  its output register, MULX, an 84 by 84 product with its forms (2 - b for
  Goldschmidt's steps, a constant factor or addend), and FLOATX, the rounding
  to an x87 value, in the adder's three.
  Checked alone against a C model and the host's x87.
- **The flows** (M8c), from the sequencer (`x87_flows.sv`, four a clock, as
  the images are given). Each flow's own steps are FLOW_STEP micro-ops, the
  immediate naming the step. **FPATAN** is built: 29 micro-ops, its eight
  steps (the specials' class, which raises IE and DE; p and q ordered; k;
  num; its normalization; the octant's base; the end) and the general ones,
  the octant passed along in the words' notes, at most five temporaries
  live. A million operand pairs give the truth rounded, with the host's
  flags, and it takes 44 clocks with its FLD, the Pentium Pro's 44 (39
  before its table read took three clocks, for the board's timing), its
  specials too: they ride the general flow. **FSIN and FCOS** are built
  too: 21 micro-ops, the reduction (REDUCEX: the exact remainder by pi/2, q P
  in MULX's multiplier) and the series by the unit's tables, branching on
  their operand's class. The front end waits for the x87 port's answer to the
  first TRIG_CLASS, and a special ends with a second, so a zero took 9 clocks
  (11 with the long steps, below) against the Pentium Pro's 22, a general operand 33 against 82. **FSINCOS**
  shares one reduction between its two functions: 34 micro-ops, 45 clocks with
  its FSTP against 82 (a zero 11, 13 with the long steps, against 29), the sine's rounding quiet so that
  C1 is the cosine's. **FPTAN** is FSINCOS's up to its two sums, then
  FPATAN's division: 44 micro-ops, 61 clocks with its FSTP against 82 (a zero
  11 against 13; 62 and 12 with the long steps). **F2XM1** is built: 23 micro-ops and no branch (the
  specials' value is FLOATX's choice), its own table of 2^(k/512) / 2, 32
  clocks against 66. **FYL2X and FYL2XP1** are built: 29 micro-ops each,
  the series with log2 e factored out (three new constants, not seven), 38
  clocks against 103 and 98. Every transcendental is now a flow. FBLD and
  FBSTP keep their small BCD unit (1.5K LUTs): as flows they would save
  little and sit close to FBLD's 13 clocks.
- **The unit removed** (M8d, built): its five modules and its bench are
  gone, the decoder gives the transcendentals no operation of their own,
  and the iterative slot holds the divider and the BCD unit: 11.2K LUTs
  fewer. On the board, at 133 MHz while the flows' timing is fixed,
  `timedemo demo1` ran in 0.7% fewer clocks than with the unit.
- **The long steps** (built): a step that normalizes, reads an x87 value's
  class, or shifts beside an add was too deep for one clock (the bitstream
  missed 150 MHz by 0.8 ns), so it takes three, as MULX does: the operands
  analysed, the step, the result chosen (`x87_flow_step.sv`). FPATAN's
  micro-ops were ordered again around them, and its den normalized by a
  one-clock step of its own: 43 clocks against the Pentium Pro's 44. A
  special operand of FSIN now ends in 11 clocks (22).
  An instruction kept by its class step's unmasked IE or DE (its state as it
  was) still commits its flow's temporaries, which the rest of the flow reads,
  and raises none of its FLOATX's result flags.
