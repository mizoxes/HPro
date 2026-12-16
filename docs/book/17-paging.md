# 17. Paging

HSoC pages as the i486 does: a two-level walk from CR3, 4 KB pages, U/S and
R/W in both levels, A and D set by the walk, CR0.WP, INVLPG, and #PF with CR2
and an error code. HPro keeps HSoC's TLBs and walker unchanged (`tlb.sv`,
`walker.sv`, `code_tlb.sv`), so their contents follow HSoC's model entry for
entry. The work is in fitting them to an out-of-order core: who looks up,
when a walk may run, and how an instruction that faults partway leaves
nothing behind.

## 17.1 Two TLBs

**The main TLB** has the i486's 32 entries, 4 ways, and pseudo-LRU. The data
side looks up every access in it, beside the data cache's tags. The cache's
set is address bits 11:5, inside the page, so the lookup and the cache read
run together, and the tags are physical (chapter 13).

**The code TLB** has four entries in flops and true LRU, as HSoC's model
does, and only fetch uses it. Fetch never walks. When the code TLB misses,
the block is turned away for a clock and the entry is filled from the main
TLB's plain lookup. When both miss, fetch answers with a *faulted block*:
sixteen NOPs marked as faulted.

**An instruction that uses a faulted byte** decodes as one NOP micro-op
marked `fetch_misses`. Its `fetched` count says which byte was the first
faulted one. When it reaches the ROB's head, it asks for a walk at that byte
(CR2, as the model's: the first byte fetch couldn't map). A wrong path that
ran into an unmapped page costs nothing: its NOP is flushed before it
retires.

The code cache's tags are physical too (`fetch_frame`). Its self-modifying
code compares (chapter 16) compare physical lines, so a store through
another mapping of the same frame is still seen.

## 17.2 The walk, at the head

A load or store whose page isn't mapped for it does no access. It is done
at once, with `page_misses` and its first byte's linear address in that page.
At the ROB's head the instruction stops there. The core flushes everything
behind it, waits for the store queue to empty, and the walker runs. Its table
reads and its locked A/D updates go through the data cache's paths, so a
table line cached dirty is seen. Then either the TLB is filled and the
instruction runs again from its start, or the walk faults and #PF is raised
with the walker's code.

A walk only ever runs for the oldest instruction, with nothing else in
flight. That keeps the walker HSoC's, and walks are rare: Quake's working set
fits in the TLB.

Two cases need more care:
- **A locked read** checks its page as its store will (W, D), in two walks
  as the model does: a read walk while the page isn't readable, then a write
  walk. So the lock it takes never waits on a walk.
- **A walk inside an event's delivery** (the frame pushed onto a stack page
  not in the TLB) restarts the delivery, which has no instruction to run
  again.

INVLPG drops its page from both TLBs and refetches what follows. A CR3 write
empties both, and refetches what follows under paging; a CR0 write refetches
when it changes PG, CD, NW or WP. Other CR writes run at a micro-op's pace
(CLTS 4 clocks, the i486's 7).

## 17.3 An instruction that faults partway

x86's rule is that an instruction that faults can be restarted. Its
registers are as before it, and the stores it made before the fault may stay
in memory: the restart writes them again. HSoC's model is stricter, since its
write log drops those stores (but D84's: PUSHA, SGDT/SIDT and the x87
multiple-store forms keep them, as the i486 does). HPro follows x86, which is
simpler: a far CALL's frame, an event's or ENTER's is pushed store by store,
each push checking its own segment and page, so the faults come in the
model's order, and the pushes before a faulting one stay written below ESP.
The bench gives those stores to the model before it steps the fault (19.2).
What HPro must guard is the registers. HPro retires an instruction's
micro-ops over several clocks, so a fault in its third micro-op comes after
the first two have written. Each kind of instruction gets one of two fixes.

**Registers last.** An instruction that pushes a frame moves ESP (and ENTER
its EBP) only after its last push, so a push that faults leaves them as they
were. ENTER makes its new frame pointer in a temporary register ahead. It
costs no micro-op.

**Touch first.** A *touch* is a load micro-op that reads nothing and only
checks pages. POPA's pops and FLDENV's and FRSTOR's image are read unit by
unit; each pop writes a register (or the x87's state) as it retires. Before
them, PROTECTION_IMAGE checks the first unit's segment and gives the
*reach*: the bytes of the units before the first that fails the segment's
check. A touch then checks the pages within the reach (a miss at the first
unmapped byte, the model's CR2) and, when the reach falls short, raises the
later unit's segment fault itself. So page and segment faults come in the
model's order: unit by unit, segment before page. POPA is the check, the
touch, its seven pops and ESP's move: 10 micro-ops, the P6's count.

**Pages in batches.** A REP string under paging ends each batch before its
first element beyond its first element's pages (chapter 9), and ECX moves
with the pointers, after the elements (without paging the setup moves it, a
micro-op fewer). A page miss then comes only at a batch's first element,
with nothing of the batch done, and the instruction restarts exactly.

An earlier design held a frame's stores in the store queue until the
instruction's last micro-op, to match the model's log. It needed a frame
marker on the retirement path, a wider commit count, and, for ENTER past
level 12 (more stores than the queue can hold), touches of each later access
in the model's order. Following x86 removed all of it.

## 17.4 Around the data cache

- **A copy load never searches its own store.** Under paging the 4 KB
  alias check would hold a fast string's copy load on its own store's
  address.
- **The data cache's page rights are per dword**, so a touch whose two
  bytes share a cache bank sees both pages.
- **The WBINVD sweep yields** to a store waiting to be written, a head
  access, a page walk, and a load waiting for a line or its retry. A dirty
  line's flush takes the load port's lookup, so without that a retry missed
  again and read its line again, round after round.
- **A descriptor read of a null selector, or one outside the GDT (TI set,
  or past its limit), reads nothing**: the model reads nothing there, so it
  must not walk the GDT's page.

## 17.5 Tested

HSoC's `paging.asm` and `paging_data.asm` run on 8 buses, and its random
system programs in stage E (paging on, page faults everywhere) run with the
other stages. `tb/core/frame_pages.asm` checks each case of 17.3: a far
CALL's frame, ENTER at levels 1, 2, 3, 20 and 31, a fault on a copy's read,
a read's fault before a push's, a read-only page, a push across into a page
not present, POPAD and FLDENV past a segment's limit with a page not present
beyond it, and the reverse.

Quake runs paged as HSoC runs it on its board (`make quake_core_paged`:
its own page tables, the malloc area on shuffled frames), every screen the
model's. Paging costs it 3.1% a frame (frame 3: 6.358M clocks against
6.165M unpaged): about 5,450 page walks a frame at some 35 clocks each, as
a walk reads each table entry as a head access after flushing its line from
the data cache, and the main TLB keeps the i486's 32 entries (the P6's data
TLB has 64, and its walks read through the cache). Both are chapter 21's.

Still to come (chapter 21): the PCD and PWT pins on the data side (D88) and
CR0.CD. HSoC's `paging_code.asm`, which needs the debug registers, runs since
M6f (15.7).
