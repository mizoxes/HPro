# 4. The machine at a glance

HPro is a Pentium Pro-shaped machine:
- it decodes two x86 instructions a clock into micro-ops;
- it renames three a clock and holds them in a 32-entry reorder buffer;
- it issues them out of order to six ports;
- it retires three a clock in order.

`rtl/core/core.sv` wires it together, and its header is this chapter in brief.

## 4.1 The pipeline

```
 in order                                   out of order                          in order
 ─────────────────────────────────────────  ────────────────────────────────────  ─────────────────
 fetch → ring → align → decode → µop queue → rename ─┬→ integer queue ─→ port 0 (ALU, shifter, LEA, ×)
 (16 B)   (4 blocks)  (2 insns)  (4 µops)    (3 µops) │                  port 1 (ALU, divider, ×)
                                                       ├→ memory queue ──→ load port
   ▲  BTB, gshare,                                     │                   store-address port
   │  return stack                                     │                   store-data port
                                                       └→ x87 queue ─────→ x87 port (chapter 18)
   │                                                       ROB (32) ← results ─┘
   └─── restarts: flush (retirement), resteer (a branch executing), decode redirect
                                                          ↓ retire 3, commit
                                       store queue → data cache → write buffer → i486 bus
```

A clock each:

| stage | what happens | chapter |
|---|---|---|
| fetch | ask the code cache for a 16-byte block; the BTB and gshare are read with it | 6, 7 |
| arrive | the block enters the fetch ring, predecoded (each byte's length and shape) | 6 |
| align | up to two instructions found at the ring's head and lined up | 8 |
| decode | each into up to four micro-ops (more over several clocks: the sequencer) | 8, 9 |
| queue | into the 12-entry micro-op queue, in order | 8 |
| rename | three micro-ops: sources looked up, a ROB entry, a queue slot, a load or store queue entry | 10 |
| select | each queue grants each of its ports the oldest ready micro-op | 11 |
| read | operands from a bypass, the ROB or the architectural file | 11 |
| execute | one clock for the ALU (a multiply 4, a divide 10 to 34); a load's address, then memory | 11, 12 |
| write | the result into the ROB; consumers bypass it | 11 |
| retire | up to three of the oldest, once done | 10 |
| commit | results into the architectural registers; stores released to the cache | 10, 13 |

## 4.2 A micro-op's life

Take `add [ebx+8], eax`, a read-modify-write.
1. **Fetch** brings its block. **Predecode** has already worked out, for
   every byte of the block, the length and the shape of an instruction
   starting there (chapter 6).
2. **Align** finds it at the ring's head and lines it up. **Decode** looks
   up its form, FORM_READ_MODIFY_WRITE, and gives four micro-ops (chapter 5):
   - a load of `[ebx+8]` into the temporary register;
   - the add of `eax` into the temporary, setting the flags;
   - a store address of `[ebx+8]`;
   - store data from the temporary.
3. **Rename** gives each micro-op a ROB entry, whose tag names its result,
   and looks its sources up in the map. The load's source `ebx` may be in
   the architectural file, or the tag of an older micro-op still in flight.
   The load also gets a load queue entry, the store address and data share a
   store queue entry, and each micro-op gets a slot in its scheduler: the
   memory queue for the load, store address and store data, the integer
   queue for the add.
4. **The load** waits until its address's base is ready and every older
   store's address is known (chapter 12). It is granted, computes its
   address, and wakes the add *speculatively*, two clocks before it has its
   value. The add is granted the clock after, reads as the load writes, and
   takes the load's value as it executes, from the load's result register
   (the load is a producer in the bypass, as an integer port is). That is load-to-use in three clocks, the
   Pentium Pro's. If the load misses, the add is cancelled and waits again
   (chapter 11).
5. **The store address** and **store data** go through their own ports into
   the store queue entry. A younger load that reads `[ebx+8]` finds the store
   there and takes its bytes (forwarding).
6. **Retirement** retires the four micro-ops in order, up to three a clock;
   an instruction's micro-ops may retire over two clocks. The store is then
   committed. The store queue sends it to the data cache's write pipeline in
   order, one store a clock, and frees it once its bytes are in the cache
   (chapter 13).

## 4.3 What is speculative, and how it is undone

Everything between fetch and retirement is speculative. Three kinds of
restart throw younger work away (chapter 15):
- **A decode redirect**: the decoder finds that fetch turned wrongly, or
  missed a branch it should have taken. Only the stages before decode are
  emptied.
- **A resteer**: a branch executes and went where fetch did not. Fetch starts
  again at once at the right place, from the front end's state the branch
  carried. Rename waits until the branch retires.
- **A flush**: a redirect retires (or a store wrote code in flight, chapter
  16). Everything younger is dropped, and the map returns every register to
  the architectural file.

Nothing outside the core sees speculative work: stores, I/O, uncached and
locked accesses all wait for retirement (chapter 3).

## 4.4 The sizes

| structure | size |
|---|---|
| code cache | 8 KB, 4 ways, 16-byte lines |
| fetch ring | 4 blocks of 16 bytes |
| BTB | 64 sets of 8 ways (512 entries) |
| gshare | 2^16 two-bit counters, 16 bits of history |
| return stack | 8 entries |
| decoders | 2 a clock, up to 4 micro-ops together; the sequencer 4 a clock |
| micro-op queue | 12 |
| rename, retire | 3 a clock |
| ROB | 32 |
| integer queue | 12 entries, 2 ports |
| memory queue | 16 entries, 3 ports (load, store address, store data) |
| x87 queue | 6 entries, 1 port |
| load queue, store queue | 16 each |
| data cache | 16 KB, 4 ways of 4 KB, 16-byte lines, write-back, two banks |
| write buffer | 8 dwords |
