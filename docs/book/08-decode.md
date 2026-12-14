# 8. Align and decode

The front end's middle takes bytes whose lengths are known (chapter 6) and
gives up to four micro-ops a clock to the micro-op queue:
- the aligner, `align.sv`;
- two decoders, `decoder.sv`, one of them able to continue over several
  clocks;
- `routine.sv`;
- the micro-op queue, `uop_queue.sv`.

`front_end.sv` holds the stages together.

## 8.1 Moving together

Align, decode and the queue's write move together, a clock each, whenever
the micro-op queue has room for four more micro-ops. Every stage's progress
is decided from flops (chapter 3). A restart empties them all.

## 8.2 The aligner: two instructions, no adder

The ring knows, for each byte, where an instruction starting there ends. So:
- the first instruction is at the head;
- the second is where the first ends;
- the new head is where the second ends, or where the first does.

These are two small choices, with no adder in the head's loop. An
instruction is **whole** when its length is known and all its bytes are in
the ring. Each one found is lined up at byte 0 for its decoder.

The second instruction goes with the first only when:
- the two make **at most four micro-ops** (the queue takes four a clock; each
  byte's shape includes its micro-op count);
- the first is not **a prefix alone**: each prefix past one costs a clock, as
  on the P6;
- the first is not **a jump fetch turned at**: the second would be the
  target's, which waits for its block.

A string instruction counts four, so it goes alone, except that the
instruction after it may join its last clock (chapter 9).

**At a turn.** A quarter where fetch turned (chapter 7) jumps: an instruction
ending at its branch goes on at the next quarter's start. An instruction
*crossing* from a quarter that jumps is not given (`crossing`): its last
bytes were replaced by the target's. The decode redirect that follows clears
the stale entry and fetches it again.

## 8.3 The decoders

Each decoder starts from the instruction's shape, worked out at predecode and
kept with the byte: its form and count. From the form's roles (chapter 5) it
builds each micro-op:
- the registers from ModRM, SIB and the opcode;
- the immediate and displacement;
- the segment;
- the size, with 66h;
- the flags read and written;
- the branch's kind and prediction.

Each micro-op slot takes its role's micro-op through an AND-OR. Every slot is
built at once; nothing is decoded micro-op by micro-op.

Both decoders are complete for the integer set. The first is also **the
sequencer**. Past four micro-ops it keeps the instruction for as many clocks
as it takes (`step`, counting from 0; `more` while another follows), four a
clock:
- the roles past four come in the second clock;
- a **routine**'s (PUSHA, POPA, ENTER, BT* m, r) micro-ops come from
  `routine.sv` over its clocks;
- a **string** instruction's come from the string sequencer (chapter 9).

**Prefixes** alone (FORM_PREFIX) give no micro-op. The decoders pass what they
set to the next instruction (`prefixes_t`): the operand size, the segment
override, LOCK, REP or REPNE, and the first prefix's address, which is the
instruction's.

**DF and ID** pass from decoder to decoder the same way (chapter 5).

**LOCK** is accepted only on the i486's lockable forms. A locked instruction's
load is a locked read and its store address the unlocking write (chapter 13).
XCHG with memory is locked without the prefix.

An instruction outside the decoders' set (today: the system instructions,
M6's, and the x87's reserved forms) is one `unknown` micro-op. Rename stops
at it, and the testbench reports it. The x87's own decode is chapter 17's.

## 8.4 The decoder's prediction

The decoder predicts each branch as the performance model's decoder does:
- a direct jump or call is taken;
- a Jcc, LOOP or JECXZ is taken when it goes back;
- a return goes to the return stack's top;
- any other indirect jump has no prediction (its fall-through), unless fetch
  turned at it, or found a BTB entry for it, which the decoder then trusts.

A branch micro-op carries the way it was predicted, and its immediate holds
the *other* way. A conditional predicted taken holds its fall-through, one
predicted not taken its target, and an indirect jump the target predicted.
The integer unit then redirects only when the branch goes the other way, to
the immediate or the jump's target. No adder is needed and no target field,
just one bit, `predicted_taken`.

Where the decoder's prediction differs from fetch's, it **turns** fetch: a
decode redirect (chapter 7). It also moves the return stack, once an
instruction by its branch kind, for the calls and returns fetch did not turn
at. A decoded call's push is written the clock after, from flops: nothing on
the right path reads that entry in between.

## 8.5 The micro-op queue

Twelve entries, a ring in program order, between decode and rename. It takes
up to four micro-ops a clock and gives up to three. `room` means four more
fit, whatever leaves this clock.

Rename must start on the head's three entries at once, so those are also
kept in flops: **the window**. Next clock's window is chosen late, by this
clock's read count, among:
- the window's own entries;
- the ring's next three entries;
- this clock's writes.

The ring is flops in four banks: entry e is in bank e mod 4. A clock's four
writes go to consecutive entries, so each lands in a different bank, and
each entry takes its micro-op from one bank's write. Until 2026-12-14 the
ring was a multiport RAM, read a clock ahead. It had 4 writes and 6 reads,
so 24 copies of a 254-bit micro-op. Synthesized alone for the XCK26's
fabric, the RAM version took 12.0K LUTs and the flops take 7.0K.
