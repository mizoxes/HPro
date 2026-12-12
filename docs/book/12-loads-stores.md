# 12. Loads and stores

The memory micro-ops (loads, store addresses, store data) wait in the memory
queue and go to three ports of their own. A load must see every older store.
A store must reach memory only after it retires. These blocks keep both
promises:
- `memory_queue.sv`;
- `load_port.sv`, `store_address_port.sv`, `store_data_port.sv`;
- `address_unit.sv`;
- `load_queue.sv`, `store_queue.sv`.

## 12.1 The memory queue

16 entries. Each clock it grants three ports their oldest ready micro-op:
port 0 a load, port 1 a store address, port 2 store data. Its wakeup is the
integer queue's, speculative wakeups included.

**A load also waits until every older store's address is known.** No load
passes a store whose address is unknown (spec §4). The performance model
found that predicting such dependences gained 0.5% at real risk. A load
carries its **store position**: the position of the first store younger than
itself. So the stores older than it are those before that position. The
store queue tells the memory queue, for each position, whether every store
before it has its address.

## 12.2 Addresses

The address unit adds the segment's base, the base register, the index
shifted by the scale, and the displacement, modulo 2^32. The base is the
segment's hidden part as committed: an access whose segment has an older
write in flight waits at rename until that write commits.

**The segment's check** (M6c2a) is the i486's, on the same hidden part: a
null segment, a write to code or to read-only data, a read of execute-only
code, an access past the limit, or outside an expand-down segment's range.
The offset (the address without the segment's base) has an adder of its
own beside the linear address's, so the check costs that stage nothing; the
compare is in the next stage. An access that fails is done at once, marked
`faults`, and never waits for a line. The ROB makes its event, #GP(0) or,
through SS, #SS(0), as it becomes the oldest (chapter 15).

So that a fault leaves nothing behind, every instruction's micro-ops do
their checks before their first write. A store's address comes right after
the loads: before the operation, the moves and ESP's adjustment. Its data
comes last. (A store's data takes the queue entry of the latest store
address before it, so nothing but another store address may come between
them.) LEAVE loads [EBP] into the temporary before it moves ESP. POP m forms
its address before the pop and adds the step, which gives the i486's address
with ESP after the pop.

## 12.3 The load port

After its grant, a clock each:
- **read**: the base, the index, and a narrow load's destination (its merge
  base), as an integer port reads.
- **address**: the linear address, and beside it, from adders of their own,
  the dwords before and after it (the store queue's search compares all
  three). The data cache is asked for the dword and the next. **The load
  wakes its consumers here**, speculatively (chapter 11).
- **memory**: the store queue is searched. The load takes a store's bytes
  when an older store covers it, else the cache's. Otherwise it is
  **blocked**: by a store, or by a miss.
- **write**: the value, sized, zero-extended or merged into the destination's
  old value, into its ROB entry and to its consumers. A blocked load is
  written into its load queue entry to wait instead, and a miss asks for its
  line.

**IN, OUT and locked reads** never hit and never take a store's bytes. They
are blocked at once, to wait to be the oldest (chapter 13).

## 12.4 The store queue

16 entries, in program order. Each store:
1. is allocated at rename;
2. takes its address and size from its store-address micro-op and its data
   from its store-data micro-op, in either order;
3. is committed when its store data retires;
4. goes to the data cache's write pipeline in order, one store a clock;
5. is freed from the head when the cache releases it, its bytes in the
   cache's arrays or on their way to memory.

An access is kept as its dword and the byte lanes it covers in that dword
and the next, so a store crossing a dword or a line is one entry. A fast
string's eight-byte store (size 3) gets its data from its copy load.

**The search.** A load searches the stores older than it for the youngest that
overlaps it:
- if that store covers the load and has its data, the load takes its bytes:
  **forwarding**;
- if it overlaps without covering, the load waits until the store is written;
- if it covers but has no data yet, the load waits until the data comes.

For speed, the entries' ages are compared ahead from flops, the youngest is
picked one-hot, and the bytes are read a clock later.

## 12.5 The load queue

16 entries, allocated at rename and freed at retirement. A blocked load waits
in its entry with its address, then **retries** through the load port, which
takes the port in place of a grant. A retry needs only its merge base read;
its address is already made. It retries when:
- **blocked by a store**: the store's data is coming (its data micro-op was
  granted: the retry then meets the data in the search), or the store is
  written;
- **a miss**: a fill ends (its line's or another's; if it misses again, it
  asks for its own);
- **waiting to be the oldest** (an uncached line, IN, OUT, a locked read):
  it reaches the ROB's head with every older store written.

A retry is chosen a clock ahead, so the memory queue grants no load in that
clock. A flush drops every load.

## 12.6 Store address and store data

Each is a two-clock port: read its operands, then write the address (with
the size, and whether it is a locked instruction's unlocking store) or the
data into the store's entry. The micro-op is then done. A store address's
done carries one more fact, a clock later: whether the store writes a code
line in flight (chapter 16).
