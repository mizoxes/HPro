# 13. The data side

Behind the load port and the store queue is the data side,
`data_memory.sv`:
- the data cache (`data_cache.sv`);
- the fill buffer for its misses (`fill_buffer.sv`);
- the write buffer (`write_buffer.sv`, HSoC's);
- the bus interface (`biu.sv`, HSoC's, chapter 14).

It also serves the code cache's misses (chapter 6).

## 13.1 The data cache

16 KB, 4 ways of 256 sets, 16-byte lines, **write-back** (D22). Write-through
was the first plan. But an i486 write cycle takes two clocks and the bus has
no write bursts, so stores ran one per two clocks, and PUSHAD took 16 clocks
against the P6's 8. Write-back lets stores retire and be written one a clock.

**Two banks**, the even and the odd lines (address bit 4). An access reads its
line and the next at once, so a load or store crossing a line's end is one
access, not two. In each bank, each way's 128 lines are four block RAMs of
dwords, and its tags are one more. A tag is the physical address's bits
31:12, a valid bit, and **a dirty bit for each dword**: a line leaving
writes back only the dwords stored to.

**A way is a page.** The set is address bits 11:5, inside the page, so it is
the same in the linear and the physical address: the set is read while the
TLB translates, and a line has one place under paging (the Pentium Pro's
data cache, 8 KB in 2 ways, is built the same way). 32 KB in 4 ways would
make a way 8 KB, and one physical line could then sit in two sets, which
every store, fill and flush would have to handle. The price, from perf: 5.5%
more clocks a frame at DDR4's latency (0.5% with a fast memory), which the
L2 is to take back (M6e).

**The load's lookup**, a clock each:
- **address**: the sets of the load's dword's line and the next dword's line
  go into the arrays;
- **memory**: each bank's ways are compared and the line chosen, giving the
  two dwords and whether each one's line is here.

## 13.2 The write pipeline

One operation a clock, in order. The operations are a committed store, a
filled line to install, or a flush.
- **S0** reads the tags. An install goes first; a store reads from a copy of
  the tags of its own.
- **S1** does the work:
  - **A store** writes its bytes into each way holding one of its lines and
    marks those dwords dirty.
  - **A store whose line is not here** parks: no other store enters, and the
    one behind it parks too, because the store queue releases in order. Its
    line is asked for (write-allocate), and when the install has ended they
    run again in order.
  - **A store in an uncacheable page** goes to the write buffer instead, as
    a write cycle. Those are the last four pages that gave a line KEN# did
    not make cacheable.
  - **A locked instruction's store** goes to the write buffer whole, as the
    unlocking write, besides into the lines here.
  - **An install** puts the line into its set's first invalid way, else the
    ways in turn. When that way holds dirty dwords, the install waits: the
    way's line is read through the load's port, its dirty dwords go to the
    write buffer, and the install runs again.
  - **A flush** runs as an install whose way is the one holding its line: a
    dirty line leaves as a victim does, and the tag is written invalid. The
    code cache's misses use it (so the bus has every stored byte before a
    code read). So do WBINVD and INVD: their sweep (`data_memory.sv`) flushes
    each way of each line in turn, a flush that names its way, and takes the
    flush only while nothing waits for the bus. While the sweep holds the
    flush, no data read starts: the flushed line has left the cache before
    its dirty bytes are written, and a locked read that reached the bus
    then would read the old bytes (found by back-to-back LTRs after a
    WBINVD). M6's snoops will use the flush too.
- **S2** releases the store: the store queue frees it now, not at S1,
  because a load that read the arrays at the store's write edge got the old
  bytes and must still find the store in the queue. An install ends here,
  and loads waiting for a line try again.

No operation enters S0 in the clock after an install or a flush, since that
read would miss the tags written at its S1 edge.

## 13.3 The fill buffer

One missed line at a time. A load that misses asks for it, as does a store
parked for its line. The buffer:
1. asks the bus interface for the load's dword (KEN# makes the read a line, in
   the burst order from that dword);
2. collects the line's dwords;
3. asks the cache to install it;
4. waits until it has.

The install is cancelled when the line is not cacheable, or when a store to
it went to the write buffer since it was asked for: the bus may bring the
line without that store's bytes.

**A miss brings 32 bytes** (M7c). Once a cacheable line's install has ended,
and the loads waiting for it have retried, the buffer brings the line's
partner the same way: the other half of its 32 bytes, address bit 4
flipped, so the cache's other bank at the same set. That is a second i486
burst, as the bus's line is 16 bytes. The cache drops the install when its set
already has the partner. In the performance model, 32 bytes a miss saves 8.7%
of Quake's clocks; on the board, with the L2 (chapter 20.4), frames 2 to 5
take 6.5 M to 6.7 M clocks instead of 8.7 M.

## 13.4 Head accesses: what waits to be the oldest

Some accesses may not run speculatively (chapter 3): an uncached read, IN and
OUT, and a locked read. Their load waits until it is the ROB's oldest
micro-op, with every older store written. Its retry is then a **head access**
(`at_head`). The fill buffer reads its dwords without a line (or does the I/O
cycle, or the read with LOCK#) and **holds** the bytes until the load's retry
takes them in place of the cache's. A head access always meets its load: the
oldest load is never flushed.

**Locked instructions** (XCHG m, the LOCK prefix) read at the head with LOCK#,
which the bus interface holds until their store, the unlocking write, goes
out.

## 13.5 The write buffer

HSoC's, 8 dword entries, first in first out. A store enters as the one or
two dwords its lanes touch. It holds:
- a dirty line's dwords leaving;
- stores to uncacheable pages;
- the unlocking writes.

The head goes out as a write cycle. **Reads never pass writes**: a data or
code read starts only with the buffer empty.
