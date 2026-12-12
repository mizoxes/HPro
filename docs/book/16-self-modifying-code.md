# 16. Self-modifying code

HSoC's rule (D67), which is the i486's: after a store writes code, the new
bytes run once a jump follows the store. HSoC's model simply runs memory as
it is, and the test programs keep to the rule. Quake's assembly patches its
own code (its surface and alias-model drawers write table addresses into
their instructions: `R_Surf8Patch`, `D_Aff8Patch`), so this must work.

## 16.1 Why out of order makes it hard

On the i486 a store is written before the instructions after it are fetched
again past the jump. On HPro:
- **the instructions after the store and the jump may be fetched long before
  the store executes**: fetch runs up to 32 micro-ops and a ring ahead;
- **they may even retire before the store is written**, because stores are
  written after they retire;
- **the store's bytes may sit dirty in the write-back data cache**, never on
  the bus, while the code cache holds the old line.

## 16.2 The code side sees the data cache (M4d1)

The code cache's misses read their line over the bus only after the data
cache has written it back if dirty and dropped it (the flush operation,
chapter 13), with the write buffer empty. So a line fetched from memory has
every byte stored into it.

## 16.3 Three checks, together exact (M4d2)

Every instruction fetched between the store's address being computed and its
write is caught by one of three checks, whatever the timing.

**(a) The store's write invalidates.** When the data cache writes a store
(S1), its lines are invalidated in the code cache, and the bus interface
drops a code read under way for them, and its last code line (`store_go`). A
code miss for such a line that has already flushed it starts again from the
flush, since the store made the line dirty again. Any fetch *after* the write
misses and reads the new bytes.

**(b) The store queue turns fetch away.** While a store whose address is known
waits in the store queue, a block of one of its lines is **turned away**:
neither a hit nor a miss, so fetch asks again until the store is written.
The compare covers a store that crosses into the next line. Any fetch
*between the address and the write* waits for the write.

**(c) The store is compared with the code in flight.** When the store's
address is known (a clock later, from flops), its lines (its first byte's
and its last's) are compared with **the code lines in flight**
(`code_lines.sv`). On a match, its instruction **refetches** the next one
after it retires (chapter 15). Any fetch *before the address* is in that
list.

The list is compared, in the same clock, with the block arriving that clock
too. That block was asked for in the clock the store's address came, before
the store queue knew it, and (b) only turns away the asks after.

## 16.4 The code lines in flight

`code_lines.sv`, 32 entries, in the front end. It lists the line of every
block fetch writes into its ring, in order. A line is listed again only when
fetch comes back to it from another, or after a restart. Dropped and missed
blocks never enter the ring, so they are never listed.

**Places.** Each block written learns its line's **place** in the list.
The ring keeps each quarter's place, as it keeps each quarter's gshare
history. Each instruction carries the place just after its last block's
(`code_tail`, in the front end's state, chapter 7).

**The head** is set by retirement: to the youngest instruction retiring's last
block. That line stays listed, because the next instruction may be in it.
This is exact: no line is matched, and no count of pops limits it. (The first
design popped entries by matching the retiring instruction's line. In a loop
over two lines, A B A B, retiring A, B and A in one clock moved the head
past one entry while retirement passed two, and the lag only grew until the
list deadlocked.)

**Cuts.** A resteer cuts the list back to its branch's tail, and a decode
redirect to its instruction's: what follows was the wrong path. A flush
empties it. So the list holds the lines of the instructions in flight and of
the ring's blocks. Without the cuts, wrong-path lines filled all 32 entries
in random programs where mispredicts meet cache misses; with them the list
peaked at 26.

**Fetch waits** while the list has room for no more than one entry: the block
in flight is listed as it arrives. An entry is listed when it lies between
the head and the tail, so no valid bits are needed.

Too many lines is safe. A store matching a line whose instructions have
gone costs only a needless refetch, and a line may be listed twice.

## 16.5 Tests

- HSoC's `smc.asm`: routines patched and called, patches just ahead of a
  jump, a loop patching its own immediate.
- HPro's `tb/core/smc.asm` (`make core_smc`, 8 buses), which adds what out
  of order brings:
  - a store whose address a divide computes late, patching the instruction
    right after it, one past a taken jump, and an immediate crossing a line;
  - a store crossing from a line jumped over into the patched one;
  - patches behind stores that miss, with the patched code fetched while the
    store waits;
  - code written into data lines and called, then rewritten in place;
  - code written by REP STOSB, REP STOSD and REP MOVSB;
  - a decode redirect in every iteration of a loop.

Mutants of every mechanism (chapter 18) fail these tests, except the cuts,
whose cost is clocks, not correctness (above).
