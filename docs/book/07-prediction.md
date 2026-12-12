# 7. Branch prediction

Without prediction every taken branch would cost a redirect at retirement:
twelve clocks for a JMP against the Pentium Pro's two. Prediction is both
D21's and Quake's. HPro predicts the way the performance model does
(`perf/predict.c`), adjusted to what fetch can read in a clock:
- a branch target buffer (`btb.sv`);
- gshare for the conditional branches' directions (`gshare.sv`);
- an 8-entry return stack;
- the decoder's static prediction behind them.

## 7.1 The BTB

512 entries: 64 sets of 8 ways, in block RAM. Its arrangement follows fetch:
- **An entry is kept in the block of its branch's first byte**, and the set
  is that block's bits 9:4. All of a block's branches share one set, and
  fetch reads them all with the block. Eight ways, not four, because eight
  two-byte `call r` fit in one block, and four ways thrashed.
- A way holds the branch's kind (empty is BRANCH_NONE), whether it crosses
  into the next block, its last byte's offset, the tag (bits 31:10) and the
  target.
- One write a clock: training at commit, or a clear from decode (below). The
  way replaced is round robin per set.

## 7.2 Fetch turns at a predicted branch

The set for the block asked for in one clock is read out in the next, as the
block arrives. Of the ways that hit at or after the stream's start in the
block, fetch turns at the first one predicted taken:
- any kind but a conditional is always predicted taken;
- a conditional is predicted taken by its gshare counter;
- one crossing into the next block counts last.

Each way's place is compared with every other's at once, so the first taken
way is an AND, not a chain through eight ways. The target (a return's is the
return stack's top) is asked for the clock after. The block asked for in
that clock is dropped. A taken branch therefore costs one bubble, the Pentium
Pro's two clocks for a JMP.

**A branch crossing into the next block** carries its turn there (`carry`):
that block is still asked for, because it holds the branch's end, and the
target right after it.

## 7.3 gshare

2^16 two-bit counters, in 4K rows of 16. A row is read with each block fetch
asks for, indexed by the block's bits 15:4 xor the history. It arrives with
the block. A branch's counter is at its last byte's offset xor the history's
low four bits, so a row's columns are its offsets permuted.

**The history** has a bit for each conditional branch fetch knows of (one with
a BTB entry), taken or not. Fetch moves it at each block's arrival: a zero
for each conditional before the turn, and a one for a conditional turn.
Counters are trained at commit, one a clock. A counter is stored xor 01, so
the RAM's zeros start each one at "weakly not taken", the model's start.

## 7.4 The return stack

Eight entries, circular. A call fetch turns at pushes its return address, and
a return pops it. The decoders push and pop for the calls and returns fetch
did not turn at. Commit keeps a copy of the stack as committed calls and
returns leave it, which a flush restores.

## 7.5 The decoder's check: decode redirects

The decoder sees the actual instruction, so it checks fetch:
- **A branch the decoder predicts taken where fetch went on**: a direct jump
  or call, or a conditional going backward, as the model predicts without an
  entry.
- **A stale turn**: fetch turned at a byte where the decoder finds no branch,
  or a different one.
- **An instruction crossing a turn**: its bytes run past the point where fetch
  turned, so what follows in the ring is the target's, not its own.

Each of these turns fetch the clock after it is decoded: a **decode
redirect**, registered. Only the stages before decode are emptied, and the
decoder's second instruction is dropped. A stale entry is cleared in the BTB.

## 7.6 The front end's state in program order

A restart must put the predictor's speculative state back exactly as it was
at the restart point. HPro does it with **the front end's state in program
order** (`front_state_t`). It holds the history, the return stack's top, DF,
and the code lines' tail (chapter 16), each as the instructions decoded so
far leave them, their branches as predicted. Every micro-op is given this
state as it was before its instruction.

When a branch executes and finds it went the other way, it already holds
everything fetch needs to start again after it (`front_after`):
- the history, with its own outcome shifted in;
- the top, moved by its own push or pop;
- DF;
- the code lines' tail.

That is a **resteer** (chapter 15): fetch starts again at the right target in
the clock after the branch's write, without waiting for retirement. A
resteer keeps the return stack's entries, but the wrong path may have popped
and pushed over the one at the top. When commit's copy stands at the same
top, its entry there is the right one: pushed by a committed call, most
often the return address of the function the branch is in.

## 7.7 Training

The BTB and gshare are trained at commit, in program order, as the model
trains them:
- an entry is made the first time a branch is taken;
- a conditional's counter moves on each outcome;
- the oldest committing branch that changes its entry writes it.

Training at commit keeps wrong-path branches out of the predictor.

## 7.8 What it costs and gains

On Quake (perf), 512 entries of eight ways with gshare as fetch reads it:
- each entry's own counter would give 3.82 M clocks a frame, gshare 3.65 M;
- each clock of mispredict penalty costs 0.8%;
- recovery when the branch executes (the resteer, M4c1) saved 0.12 M clocks
  a frame over recovery at retirement.

Restoring rename at the branch too, in place of waiting for it to retire
(M4c2), would save about 1.6% more. It is planned after the x87 and the
system (chapter 19). Every branch kind meets the Pentium Pro's clocks when
trained: JMP, a taken Jcc, CALL with RET, CALL r with RET, and LOOP at 2
clocks or under; JMP r at 1; a Jcc or JECXZ not taken at 0.5.
