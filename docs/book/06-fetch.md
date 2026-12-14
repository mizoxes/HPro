# 6. Fetch

Fetch turns a stream of addresses into instruction bytes whose lengths are
already known, so that the aligner can find two instructions a clock without
decoding them. Three blocks do it:
- the code cache (`code_cache.sv`);
- the fetch queue and its ring (`fetch_queue.sv`);
- predecode with the length logic (`predecode.sv`, `instruction_length.sv`,
  `instruction_shape.sv`, `opcode_form.sv`), brought over from HSoC.

**Its addresses are linear** (M6b3), and so are the BTB's, the return
stack's and every micro-op's. They are all in the frame of one base,
`fetch_base`: CS's base as of the last flush. An instruction's EIP is its
address less that base, worked out only where software can see it: the
return address a CALL pushes, a register's jump target, FIP, an event's
pushed EIP. The self-modifying-code checks (chapter 16) compare linear
addresses, so they need nothing for a code segment with a base. A far
transfer to a different base redirects as it retires, and that flush takes
the new base.

## 6.1 The code cache

8 KB, 4 ways of 128 sets, with 16-byte lines (the i486's and HSoC's line).
Fetch asks for one aligned 16-byte block a clock, and the block is there the
next clock.

The arrangement keeps fetch's arrival path short:
- **The tags are in distributed RAM**, read in the asking clock, so the way
  that hits is known before the line is read.
- **The lines are in block RAM, read from the hitting way alone.** Way w's
  line of set s sits at address {w, s}, and only that line is read. The bytes
  then come straight from the RAM's output register, with no choice among
  ways behind it.

A line KEN# did not make cacheable is served from the bus interface's last
code line instead.

**A miss** (M4d1). When the block does not hit, fetch treats it as if it had
not arrived:
1. It rewinds to that block, dropping whatever it asked for meanwhile, and
   asks again every clock until the block hits.
2. Meanwhile the data side writes the line back from the data cache if it
   holds it dirty, and drops it there. This is the data cache's flush
   operation (chapter 13).
3. The line is then read with the bus interface's code read: one 16-byte line
   read, started with the write buffer empty.

So fetch always sees every byte that was stored, even in a line still dirty
in the write-back data cache. A missed line goes into its set's first invalid
way, else the ways in turn. The cost is the flush's three clocks before each
read. Quake misses about 0.001 times an instruction, about 0.3% of a frame.

**Turned away.** A block is neither a hit nor a miss, and fetch simply asks
again:
- in an install's clock, as the read may be of the way being written;
- while a store waiting in the store queue writes the block's line (chapter 16).

## 6.2 The fetch ring

The fetch queue keeps the bytes in a **ring of four blocks** (64 bytes),
between `head`, the next instruction's first byte, and `tail`, just past the
newest byte. Both carry a wrap bit, so the bytes held are `tail - head` and
nothing moves as the head advances. Fetch runs up to three blocks ahead of
the head's. Four blocks, not two, let the decoders keep going through long
instructions: a block asked for as the head leaves its quarter reaches the
aligner two clocks later.

A block is asked for when it will fit together with the one already in
flight. None is asked for in the clock a block misses, because it would be
dropped. A redirect empties the ring and starts again at the target, from its
offset in its block. The bytes before that offset are no instruction's.

## 6.3 Predecode: each byte's length, once

The x86 length problem is solved as each block arrives, not when the
instructions are aligned. For every byte of the ring, the fetch queue keeps
what an instruction *starting there* would be:
- its **length**;
- **where it ends**: the next instruction's start, and whether that wraps the
  ring;
- its **shape**: its form and its micro-op count (chapter 5), from
  `opcode_form`.

These come from HSoC's predecode and length logic (D20), which work on the
bytes alone. Each is kept twice: once as the byte stands, and once with a 66h
prefix passed on from a prefix alone before it, since 66h changes an
immediate's size and some shapes. Only three forms depend on 66h (a 16-bit
MOVZX from memory, POP SP, and POP SP's r/m form, which merge their
value), so one decode of each byte gives both forms.

A length needs up to four bytes after its start. So the last five bytes of
the newest block get their lengths when the next block arrives, and until
then their length is 0, unknown.

A prefix directly before the opcode is counted with its instruction. A prefix
before another prefix is an instruction of its own, of length 1, and the
decoders pass its meaning on. That costs a clock for each prefix past the
first, as on the Pentium Pro.

## 6.4 What fetch keeps for prediction

With each quarter of the ring, fetch also keeps what it predicted there (the
BTB's ways for the block, the gshare row, the history the row was read with,
and the turn it took: chapter 7). It also keeps the block's **place in the
list of code lines in flight** (chapter 16). Everything a later stage needs
about where its bytes came from is kept beside the bytes, in program order.
