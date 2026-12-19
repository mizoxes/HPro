# 10. Rename and the reorder buffer

Rename turns register names into the names of values in flight. The reorder
buffer (ROB) keeps every micro-op in program order from rename until it
retires, with its result once it has one. `rename.sv`, `rob.sv`, and
retirement and commit in `core.sv`.

## 10.1 Tags

A value in flight is named by a **tag**: its ROB entry's number and the ROB's
wrap bit when the entry was allocated. A tag names its entry only while the
entry is valid with that wrap bit. A stale tag (its micro-op retired, and the
entry reused) is then recognisably stale: a source whose producer has
retired reads the architectural file.

## 10.2 The map

The map has one entry for each renamed register:
- the eight GPRs;
- the two temporaries;
- the x87 control word (an integer register: FLDCW's load writes it);
- the x87's eight value names, its temporary, and the sixteen temporaries
  of the microcoded x87's flows (108-bit words, kept in an x87 result RAM
  beside the ROB's: chapter 18.3);
- the status flags, as one register.

Each entry says where the register's newest value is: the architectural
file, or a tag. Up to three micro-ops are renamed a clock, in program order.
Each looks its sources up in the map as it stood at the clock's start, unless
an older micro-op of the same clock writes the register, which is then the
producer. (The first of a pair renamed together, like MUL's two halves, is
not its second's producer: both read the same old values.) Then their
destinations take their tags, the youngest last.

Each map entry also says whether its producer has **woken** its consumers
yet, and how old a speculative wakeup is (chapter 11). So a micro-op renamed
after its producer woke is ready as it enters its queue.

**At commit**, a register returns to the architectural file when the map
still names the committing entry. A micro-op renamed in that clock already
reads it there. **A flush** returns every register to the architectural file
at once: everything in flight is younger than the flush, and dropped.

Rename also allocates, for each micro-op:
- a ROB entry;
- a slot in the integer or memory queue;
- for a load, a load queue entry;
- for a store, a store queue entry.

It stops when any of them is full. Each "room" is a flop, made a clock
ahead from compares of the free count, never by an adder after the grants.

## 10.3 The ROB

32 entries, three allocated and three retired a clock. What it keeps:
- **The results**: value and flags, written by the two integer ports and the
  load port. They are read by tag by operand reads and by retirement.
- **The fields given at allocation**: the destination, the flags written, the
  eip and length, the branch kind and BTB note, whether the micro-op is a
  load or store or its instruction's last, and its code lines tail (chapter 16).
- **The targets** of the integer ports' branches.

All three are RAMs (`multiport_ram`: a copy for each write and read port,
with a live value table recording which port wrote each word last; Quartus
builds them of block RAM, Vivado of distributed RAM at 32 words).
They are read a clock ahead:
- an operand's read with the tag its grant gives the clock before;
- retirement's with the entries the next head names.

A word written at that edge is taken from the writes, kept a clock
(`passed`). Only the bits retirement's choice needs (valid, done, redirect)
are flops.

## 10.4 Retirement

Up to three of the oldest micro-ops retire a clock, once done. Retirement
stops after:
- **a redirect**: a branch that went where fetch did not, a POPF that changes
  DF or ID, a REP batch predicted wrong;
- **a refetch**: a store that wrote code in flight (chapter 16).

And it stops *before* **an assist**: an x87 instruction whose eight-byte
access is not 4-aligned (the cache gives eight bytes only from a 4-aligned
address). The port that makes the address marks the micro-op, always its
instruction's first, so none of the instruction has retired. Fetch starts
again at that instruction, and the aligner gives it alone, shaped as a
routine: its decoder gives its long form, made of dwords. FLD m64's low dword
goes into the temporary and its high dword is merged with it, so the
conversion still sees eight bytes; FST m64's two store data each convert the
value and take a half. A misaligned double costs a flush; an aligned one
keeps its single micro-op and its forwarding.

Each causes a flush the clock after (chapter 15). An instruction's micro-ops
may retire over two clocks. The testbench compares with the model after each
clock that ends with a whole instruction retired.

Retirement tells the rest of the core what retired:
- the loads, whose load queue entries are freed;
- the store data, whose stores are committed;
- the micro-ops that write DF and ID;
- each instruction's end;
- each branch's kind and note, for training.

## 10.5 Commit

Commit is a clock after retirement, from registers:
- the results go into the architectural file;
- DF and ID take their new values;
- committed calls and returns move commit's copy of the return stack;
- the BTB and gshare are trained (chapter 7);
- the store queue is told which stores are committed;
- the code lines' head moves (chapter 16).

A flush, too, comes from commit's registers, never from the retiring clock's
logic.
