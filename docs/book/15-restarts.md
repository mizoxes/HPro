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
(chapter 19).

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

## 15.5 What never needs undoing

Stores, uncached and I/O accesses and locked sequences happen only after
retirement or at the ROB's head (chapter 13). Training happens at commit. So
a restart only discards: it never repairs memory, the bus, or the predictors.
