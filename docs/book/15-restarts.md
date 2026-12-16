# 15. Restarts

Speculation is undone by four kinds of restart, from the cheapest to the
widest. Each starts fetch again at a target, with the front end's state put
back exactly (chapter 7).

## 15.1 Decode redirect

**When**: the decoder finds that fetch turned wrongly (a stale BTB entry, or
an instruction crossing a turn), or did not turn at a branch the decoder
predicts taken (chapter 8).

**What happens**, the clock after decode:
- fetch, the ring and the aligned instructions are emptied;
- the decoder's second instruction is dropped if it came after the turning one;
- fetch's history and the return stack's top are set to the program order's
  after the instructions given;
- a stale BTB entry is cleared;
- the code lines are cut back to just after the turning instruction
  (chapter 16).

Nothing past decode is touched.

**Cost**: a few clocks: fetch starts again the clock after decode, and the new target's bytes take fetch's and align's clocks to reach decode.

## 15.2 Resteer

**When**: a branch executes and went where it was not predicted to.

**What happens**, the clock after its write stage: fetch starts again at the
branch's real target, from the front end's state the branch carried with its
own outcome applied (`front_after`). Everything in the front end is dropped,
and the code lines are cut back to the branch's tail. The micro-ops already
renamed after the branch are still in the back end. Rename waits until the
branch retires; its flush then drops them, but leaves the front end, which is
already on the right path (a **steered** flush: `flush` without
`flush_fetch`).

**Cost**: the branch's execution time plus the front end's depth, as on the
Pentium Pro, instead of the time to retirement. M4c2 will restore rename at
the branch as well, so the right path need not wait for the branch to retire
(chapter 21).

## 15.3 Flush

**When**: a micro-op that **redirects** retires. That is a branch the
integer unit found wrong, a POPF changing DF or ID (the decoders must start
again from the committed values), or a REP string's batch check finding the
prediction wrong (chapter 9).

**What happens**: retirement stops after it, and the clock after (from
commit's registers):
- every younger micro-op is dropped: the ROB, both queues, the load queue,
  the uncommitted stores, the ports;
- the map returns every register to the architectural file;
- fetch restarts at the target from commit's state: the committed return
  stack copy, history, DF and ID;
- the code lines are emptied.

If the redirecting branch already resteered the front end, only the back end
is flushed.

## 15.4 Refetch

**When**: a store's lines matched a code line in flight (chapter 16).

**What happens**: the store's instruction is marked. When its last micro-op
retires, retirement stops after it and everything younger is flushed. Fetch
starts again at the **next instruction** (the instruction's eip plus its
length, which every micro-op carries for this). That next instruction is
read afresh, after the store's bytes are in the cache and the old line is
gone from the code cache.

## 15.5 Events

**When**: a micro-op done raising an event is the oldest (M6c1). That is a
KIND_EVENT micro-op (the decoder's #UD for an instruction outside the set,
INTO's #OF when OF is set) or the divider's #DE. The micro-op's value is the
event: its vector, an error code, and whether it is a trap.

**What happens**: as in a flush, but retirement stops *before* the micro-op,
so nothing of its instruction commits (an instruction's micro-ops do every
check before their first write). The clock after, the front end puts a
**pseudo instruction** straight into the first decoder, at the event
instruction's address: INT n's bytes, with the vector, error code and pushed
EIP (a trap's: the next instruction's) beside them. It needs no fetch, so a
fault in fetch itself can use it too. Its routine is the delivery, which INT
n and INT 3 decode into directly:
- the gate's selector and type, read as one dword at the gate's byte 2;
- the handler's code descriptor, as any far transfer loads it;
- the gate's offset as two words, and the handler's linear address;
- the frame checked whole on the stack, then EFLAGS (a fault's with RF
  set), CS and EIP pushed, and the error code;
- the flags (an interrupt gate clears IF), CS's selector, ESP;
- a jump that always redirects as it retires, so fetch and the decoded
  flags start again from commit's.

The model delivers an event as part of the instruction that raised it, and
the testbench compares the pseudo instruction's retirement against that
step. An event the delivery itself raises is delivered in its place, or
#DF by the i486's rules, and one raised delivering #DF shuts the core down
(the core remembers the vector being delivered until an instruction
retires whole). A handler at an inner level is the assist's: the front end
puts the pseudo instruction in again in its ring-change form (chapter 21). If the handler's code descriptor has its accessed bit clear, the
delivery takes the assist, and the front end puts the pseudo instruction in
again in its long form. IRET is the same routine run backwards: CS, its
descriptor, EIP and EFLAGS popped, then the same always-redirecting jump.
INT n with IRET takes 22 clocks an instruction, against the i486's 32.

## 15.6 External events

INTR and NMI (M6d, rtl/core/interrupts.sv) take the same path as a fault:
a flush, then the pseudo instruction, with the address of the next
instruction to run as both its place and its pushed EIP. The decoders mark
each micro-op with the **boundary after it** (`after_t`), and the ROB knows
when its head is a **boundary**: the first micro-op of an instruction, or
the next after a REP string's batch (at most 4,096 elements, chapter 9).
An event is taken there, before the head instruction, so nothing of it has
retired:
- **NMI** first. It is an edge, kept pending, and blocked from its delivery
  until an IRET retires.
- **INTR** needs IF: the architectural decoded flag, so not at a boundary
  where a retiring micro-op writes the decoded flags.
- **The shadow**: the boundary after STI (from IF clear), MOV SS and POP SS
  is passed over, as on the i486.
- **Never during a delivery**: from an event's flush until its jump retires.
- **Never in a head access**: an IN, OUT, uncached or locked read under way
  at the head is finished first (the bus cycle can't be taken back, 15.8).
  While an event waits, `heads_held` lets no new one start.

INTR's two INTA cycles (a locked pair; the vector in the second's low byte)
run first, with retirement held at the boundary, and then the flush. The
pushed frame is a fault's but for RF, which stays as it stands.

**HLT** retires; rename takes nothing after it, and once the core is empty
it rests at the next instruction's address and runs the halt special cycle.
A shutdown (15.5) rests the same way with its own special cycle, and only NMI
or reset ends it. An event at rest is taken once the special cycle is done.

The testbench raises events at random times by HSoC's schedule (one at a
time; INTR held until its INTA pair, NMI a two-clock pulse), or when a
program asks through port FFE4h, which may ask for NMI and INTR together. The model is given the event at the pseudo
instruction's retirement; in a REP string it first runs to the element where
the core's ECX stands. Any event the model could take must be taken within
16 instructions.

## 15.7 Debug

The debug registers (M6f, HSoC's D66) are DR0-DR3, DR6, DR7 and TR3-TR7,
renamed as the control registers are, so MOV to and from them is a move
(DR4 and DR5 name DR6 and DR7; a write to DR6 or DR7 keeps the model's bits).
The hardware reads the committed DR0-DR3 and DR7, so a write to one of them
refetches what follows. MOV DRn while DR7's GD is set is one micro-op raising
#DB at decode, after CPL's #GP.

TF is a decoded flag, as IF is. While TF is set or DR7 enables a
breakpoint, **retirement takes one micro-op a clock** and a REP string one
element a batch. Every instruction, and every element (the model's step),
then starts at the head at a boundary and ends alone in its clock, so one
set of comparators and one accumulator decide what the model decides:
- **An instruction breakpoint** is an event at the head's boundary, after
  NMI and INTR (the model's order), unless RF is set or the boundary is MOV
  SS's or POP SS's shadow. It is a fault: RF is set in its frame, and B0-B3
  are every execute breakpoint at the head's first byte, enabled or not.
- **Data breakpoints** are matched where an access's linear address is (the
  load port's write stage, the store address's done stage), through a
  segment only: no system table's, port's or touch's access, as the model's.
  The matches travel beside the operand's offset in the ROB and gather to
  the instruction's end.
- **The debug trap.** An instruction (or batch) that started with TF (but
  MOV SS, POP SS and HLT), or whose accesses matched an enabled data
  breakpoint, leaves a trap pending as it ends. It is taken at the next
  boundary before anything else, pushing the next instruction's EIP with RF
  as it stands, so a branch's, a far transfer's and a REP's next EIP come for
  free. Its delivery leaves the shadows as they were: the model delivers the
  trap within the instruction's step.

The core writes DR6's status (B0-B3, BD, BS) as a #DB's delivery starts, and
clears GD for GD's handler. A delivery is no instruction: it is neither
stepped nor watched. RF also clears as a REP batch ends, as it does after
each of the model's element steps. The bench pairs the model's step, which
delivers a trap with its instruction, with the core's two retirements.

## 15.8 What never needs undoing

Stores, uncached and I/O accesses and locked sequences happen only after
retirement or at the ROB's head (chapter 13). Training happens at commit. So
a restart only discards: it never repairs memory, the bus, or the predictors.
