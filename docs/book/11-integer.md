# 11. Scheduling and the integer ports

Micro-ops wait in two schedulers until their sources are on their way, then
go to their ports:
- **the integer queue** (12 entries, `integer_queue.sv`), for the two integer
  ports;
- **the memory queue** (16 entries, `memory_queue.sv`), for the load, store
  address and store data ports (chapter 12).

The schedulers are split by port class (D16): a unified 16-entry scheduler
reached 77 MHz, split ones 110 to 117, and the split cost about 1% in clocks.

## 11.1 Wakeup and select in one clock

A source is **ready** once its producer wakes it. Each clock, each queue
grants each of its ports its oldest ready micro-op. A one-clock integer
micro-op wakes its consumers *as it is granted*. So a consumer is granted the
clock after its producer, and executes the clock after it. Dependent
one-clock operations run back to back, which the Pentium Pro does, and D21
requires. Giving this loop two clocks would cost 20%.

Age is a matrix: `older[i][j]` when entry i was written before entry j. The
oldest ready micro-op is found without a priority chain.

**The two integer ports' picks are side by side:**
- port 0 takes its oldest ready micro-op;
- port 1 takes its oldest ready one that only it may take, else its youngest
  (unless that one is port 0's).

Shifts and LEA go to port 0, which has the shifter. Divides go to port 1,
which has the divider. Everything else goes where it is picked. (Assigning a
port at rename left one port idle while the other had two ready: 8 SCAS took
12 clocks against the P6's 9.)

## 11.2 Long operations

A multiply takes 4 clocks, a divide 10 to 34. A long micro-op wakes its
consumers from its port, three clocks before its write stage, the same
distance as a one-clock micro-op's grant is from its write. A port's write
stage takes one result a clock, so:
- a long wakeup on a port blocks that port's one-clock grants in that clock
  (they would write together);
- the divider's write, known six clocks ahead, blocks port 1's multiplies;
- a divide waits while the divider is busy.

## 11.3 The speculative wakeup of a load's consumers

A load's value is known only after the cache and the store queue have
answered. To give load-to-use in three clocks (D21), a load wakes its
consumers early, from its **address stage**, two clocks before it knows
whether it has its value. A consumer granted then reads the value from the
load's write stage, through the bypass every port's read stage has.

When the load is **blocked** (a miss, or an older store it can't take bytes
from), the wakeup must be undone. Each ready bit a load set, or a micro-op
granted on such a bit set, carries its **age**, 1 or 2 clocks. One load wakes
a clock, so the bits of age 2 are all that load's. The load's write stage then:
- clears the bits of age 2 in rename's map and in both queues;
- cancels, in its read stage, a micro-op granted on a bit of age 1;
- stops the queues from granting anything on a bit it clears.

A micro-op granted on a bit of age 1 stays in its slot one more clock
(**held**). It is freed when the load has its value, and waits again when the
load fails. A bit takes a wakeup only while clear: ROB tags are reused, and a
stale tag's wakeup followed by a failure must not clear a confirmed bit.

## 11.4 An integer port

After its grant, a clock each (`integer_port.sv`):
- **read**: the operands. Each comes from an integer port's or the load's
  write stage if its producer is there, else from the ROB by tag, else from
  the architectural file. A high byte (AH) is moved down, the immediate goes
  into b, and the third source is read (chapter 5). A micro-op granted on a
  speculative bit is cancelled here by its load's failure.
- **execute**: the integer unit (`integer_unit.sv`), with HSoC's ALU, shifter
  and bit unit. A source whose producer was in an integer port's finishing
  stage at read takes it from that write stage now. This is the second
  bypass level, and gives back to back. A multiply goes to the port's
  multiplier, a divide to port 1's divider.
- **multiply**: three more clocks (the DSP multiplier's two, then the half
  merged and the flags).
- **write**: the result into its ROB entry, bypassed meanwhile to its
  consumers.

**A branch** executes in the integer unit too. It compares its outcome with
its prediction (chapter 8). When it went the other way, its write stage gives
where it went and the front end's state after it, for a resteer (chapter 15).
It also marks its ROB entry to redirect at retirement.

**The setup** of a REP string (chapter 9), CPUID and RDTSC are SYSTEM
micro-ops here. CPUID's values are HSoC's. RDTSC's two halves read the
counter so that the pair is consistent across a wrap of the low half.
