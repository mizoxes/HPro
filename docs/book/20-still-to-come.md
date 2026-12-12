# 20. Still to come

The order is decided (2026-12-12): the x87 (now built) and the system, which
Quake needs to run at all, come before the speed-up of recovering rename at
the branch.

## 20.1 M5: the x87

The x87 is built (chapter 17). What remains of it waits for the system:
#MF, #NM, the reserved forms' #UD, FCS's and FDS's selectors, and a fault
inside an image (20.2).

## 20.2 M6: the system

M6 follows HSoC's random system stages, A to E (step4_plan.md's "M6 in
steps"). Built so far, M6a, stage A's:
- **The decoded flags.** DF, IF, IOPL and ID are kept by the decoders in
  program order, as DF was: CLI and STI change IF at decode, and a POPF
  that changes any of them redirects to the next instruction.
- **The system registers are renamed**, as the x87's control word is: CR0,
  CR2, CR3, GDTR and IDTR. MOV to and from a control register is one
  micro-op, SGDT two stores, LGDT two loads, and none serializes (the i486
  book's 4 clocks for MOV CR, r rule a refetch out).
- **WBINVD and INVD** start a walk of the data cache as they commit, which
  writes back and drops every line behind the instructions after them,
  taking the cache's flush only while nothing waits for the bus. INVD
  writes back too: the model keeps every store.

Still to come:
- **Events at retirement**: faults, interrupts, #DB, page misses. Precise by
  construction: an event is taken when its micro-op is the oldest.
- **Protection**: segment registers with their descriptors, limits and
  checks; privilege levels; far transfers; HSoC's GDT-only rules. The x87's
  FCS and FDS take the selectors, and a fault inside an image leaves none
  of its loaded words applied (M5d4).
- **Paging** with HSoC's TLBs (a 32-entry 4-way TLB and a 4-entry code TLB)
  and walker. The code cache's tags become physical.
- **The DR registers**, debug breakpoints, and the test registers.
- **The write-back cache's system side**: a snoop of a dirty line (HITM#)
  and PWT. The data cache's flush operation (chapter 13) serves the snoop.
- **Verification**: HSoC's random system programs (stages A to E), interrupt
  injection, h86's system programs.

## 20.3 M4c2: recovery at the branch

Today a resteer starts fetch at once, but rename waits until the branch
retires (chapter 15). M4c2 restores rename at the branch. The map is
restored from a checkpoint taken at the branch, the ROB's and queues' tails
move back, and younger micro-ops are dropped from the queues and ports by
their age. The model gives about 1.6% of a frame for it.

## 20.4 M7: Quake on the KV260

- **The flow moves to Vivado**: the free edition, with the Zynq UltraScale+
  and Kria devices. The block RAM wrappers gain Xilinx's style hints, and
  the core is synthesized for its first LUT and Fmax figures.
- **The board**: the ARM processing system takes the roles of HSoC's
  board-side helpers: booting, the disk image, the keyboard. Memory is the
  processing system's DDR4 behind its AXI ports. A miss costs more there than
  in the performance model, and an L2 in UltraRAM is the answer to measure.
- **Quake in simulation** against its trace first, clocks a frame against the
  model. Then on the board, `timedemo demo1`.
