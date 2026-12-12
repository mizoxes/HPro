# 19. Still to come

The order is decided (2026-12-12): the x87 and the system, which Quake needs
to run at all, come before the speed-up of recovering rename at the branch.

## 19.1 M5: the x87

Quake's renderer, math and sound mixing are floating point. The plan is
step4_plan.md's "M5 in steps". Built so far:
- M5a1: the register forms that move values;
- M5a2: the loads and stores of m32 and m64, with FLDCW, FNSTCW and
  FNSTSW m16;
- M5a3: FLD m80 and FSTP m80, and the assist that gives an m64 or m80 not
  4-aligned its long form;
- M5b1 and M5b2: the adder, with FADD, FSUB and FSUBR in every form, 3
  clocks as the Pentium Pro's.
- M5b3a: the compares (FCOM, FUCOM and their popping forms, FTST) and
  FXAM, one clock, their condition codes computed in the port and set at
  retirement.
- M5b3b: the integers: FILD and FIST(P) of words, dwords and qwords
  (converted in the load port and the store data port), and FIADD, FISUB,
  FISUBR, FICOM and FICOMP of words and dwords.
- M5b4: the multiplier, five clocks as the Pentium Pro's, with FMUL in
  every form and FIMUL; the x87 queue reserves the port's write stage for
  each latency, and each micro-op wakes its consumers three clocks before
  it writes.
- M5b5: random programs with x87 instructions of the fast path (the
  generator follows the stack, so none faults), in core_random.
- M5c: the divider and square root, one radix-4 unit (x87_divider.sv),
  with FDIV, FDIVR, FIDIV, FIDIVR in every form and FSQRT: 36, 31 or 16
  clocks by the precision control (the Pentium Pro's 38, 32, 18), 8 for a
  divisor of 1.0 (its 9), FSQRT 36 (its 69). It takes one micro-op at a
  time and claims the port's write stage seven clocks ahead, as its
  latency is known only once it has read the control word.
- M5d1: the exceptions' responses. The units give an unmasked overflow's
  or underflow's wrapped result (the exponent moved by 24576). A stack
  fault, known at decode, takes the assist: its instruction comes again
  in a fault form that writes the indefinite with IE and SF. Retirement
  keeps the control word's masks, and an unmasked IE, DE or ZE (a
  store's OE or UE) keeps the instruction's destination: no value, no
  change of the stack, no store, only the flags and condition codes.
- M5d2a: FPREM and FPREM1 in the divider, which makes a remainder's
  quotient two bits a clock (a partial reduction's 33 to 64 bits when
  the exponents differ by 64 or more, as HSoC's), then rounds FPREM1's
  quotient to nearest. A remainder below the divisor's exponent writes 7
  clocks after its grant: it claims the port's write at its start.
- M5d2b: FRNDINT, FSCALE and FXTRACT in the exponent unit
  (x87_exponent.sv), three clocks in the adder's stages. FXTRACT is two
  micro-ops: the significand into the pushed register, then the exponent
  into ST(0)'s.
- M5d2c: FBLD and FBSTP in the BCD unit (x87_bcd.sv), beside the divider
  in the port's iterative slot: FBLD three digits a clock, FBSTP two bits
  a clock by the double dabble.
- M5d3a: FSIN, FCOS and FSINCOS in the transcendental unit
  (x87_transcendental.sv), the iterative slot's third. It reduces x by
  pi/2 without a division (the quotient from x times 1/P, one correction
  step), then evaluates sine and cosine at once in fixed point: a table
  point every 2^-9 and short series in the rest, six multipliers wide.
  The result is rounded once by RC, within an ulp of the host's (D78), 23
  clocks from the start for any |x| below 2^63 (the Pentium Pro's 82 and
  more). FSINCOS is two micro-ops, the cosine pushed and then the sine.
  An operand at or past 2^63 sets C2 and changes nothing, retired as an
  unmasked exception's instruction is.
- M5d3b: FPTAN, the tangent divided in the unit by Goldschmidt's steps
  from a table's seed (41 clocks; the Pentium Pro's 82 and more), its
  pushed 1.0 a one-clock constant read from ST(0), so a special pushes
  what the host pushes. Retirement now drops a result's flags (OE, UE,
  PE, C1) when an unmasked IE, DE or ZE comes before it, as the x87 does.
- M5d3c: FPATAN, in a module of the unit's own (x87_arctangent.sv). It
  takes z, the smaller of |y| and |x| over the
  larger, finds the nearest point k/4096 from a reciprocal table, divides
  w = (p - c q) / (q + c p) by Goldschmidt's steps, and adds a table's
  atan(k/4096) to w's short series; the octant comes from a base (pi/2 or
  pi plus or minus it), so the zeros and infinities take the same path
  and give pi/2, pi, pi/4 or 3pi/4 rounded by RC. 35 clocks for every
  operand (the Pentium Pro's 44 and more). Every result of the unit now
  rounds through the multiplier's normalize and round, so a tiny
  arctangent is a denormal with UE, or wrapped with UE unmasked, and
  below 2^-68 the sine and tangent are x itself, as the host's.
- M5d3d1: the unit as a frame. Each function is a module of one method
  (x87_trigonometric.sv, x87_arctangent.sv) that sees the unit's clock
  count and the products of one shared bank of six multipliers, and gives
  the bank its factors; the unit holds the specials' choice, the timing,
  the bank and the one rounding.
- M5d3d2: F2XM1 (x87_exponential.sv). x = k/512 + t; 2^x - 1 is 2^(k/512)
  - 1 from a table, plus 2^(k/512) times e^u - 1 (u = t ln 2) by a short
  series; near zero (k = 0) x's significand leads, so a tiny result keeps
  every bit. 24 clocks; the Pentium Pro's 66. A function may now say its
  value is exact (F2XM1 of +-1), so the rounding leaves it alone, as the
  host does.
- M5d3d3: FYL2X and FYL2XP1 (x87_logarithm.sv). The argument (x, or
  1 + x) is 2^E m; m near 1 times a short reciprocal from a table gives
  an exact z near 0, and log2 is E + a table's log + a series in z,
  then times y in the bank. Near log 0, z's significand leads; FYL2XP1's
  small x is z itself, 1 + x never formed. 32 clocks; the Pentium Pro's
  103 and 98. The unit now rounds with OM too, since y log2 x can
  overflow. All eight transcendentals are built.
- M5d4: the images, FNSTENV, FLDENV, FNSAVE and FRSTOR, 32- and 16-bit
  (x87_image.sv), sequenced by the first decoder. A stored state word
  (the status word, the tags, the pointers) is made as its micro-op
  commits, two at a time, then stored. A loaded one is applied to the
  state as its load commits. The x87 instructions after FLDENV or
  FRSTOR wait at decode until its tag word commits, then take commit's
  stack, while integer instructions go on. FRSTOR loads its registers
  into fixed names as eight-byte windows, and splices each register from
  the two windows it lies in; its status word gives slot TOP + i name i.
  An image not 4-aligned takes the assist, into a long form of dwords.
  FNSAVE 41 clocks, FRSTOR 19 (the Pentium Pro's 47 and 24). FCS and FDS
  are kept, 0 until M6's selectors.

The plan:
- **The stack resolved at decode.** The decoders keep TOP, the value name
  each slot holds, and which slots are empty, in program order. Eight value
  names are renamed with the control word; the status word's flags are
  folded in at retirement, and FNSTSW takes the architectural word as it
  commits. FXCH swaps two slots' names: a micro-op done at allocation, as
  the Pentium Pro's goes to no port.
- **Conversions in the memory ports**, as the Pentium Pro has them: a load
  of m32 or m64 is converted to the register format in the load port's
  write stage, its consumer granted on the load's early wakeup (3 clocks,
  as an integer load's); FST's rounding is in the store data port, and an
  eight-byte store is forwarded to FLD m64, so a value through memory takes
  the Pentium Pro's 2 clocks an instruction.
- **An x87 queue** of 6 entries and one issue port.
- **Units**: a pipelined adder (3 clocks) and a pipelined multiplier on DSP
  blocks (5 clocks), at the Pentium Pro's latencies (D21); an iterative
  divider and square root (a radix-4 digit a clock), sharing the
  multiplier's normalize and round.
- **The long operations**: the images sequenced by the decoder (M5d4); the
  transcendentals in a unit of their own (a micro-op flow through the
  adder and multiplier can't meet D21). HSoC's rule is that the
  transcendentals are within an ulp of the host's result (D78), and every
  other result is bit-exact.
- **Verification**: HSoC's model runs every x87 instruction on the host's own
  x87, so every result, rounding and condition code is checked exactly. The
  x87 random programs and HSoC's x87 directed tests come over.

## 19.2 M6: the system

- **Events at retirement**: faults, interrupts, #DB, page misses. Precise by
  construction: an event is taken when its micro-op is the oldest.
- **Protection**: segment registers with their descriptors, limits and
  checks; privilege levels; far transfers; HSoC's GDT-only rules. The x87's
  FCS and FDS take the selectors, and a fault inside an image leaves none
  of its loaded words applied (M5d4).
- **Paging** with HSoC's TLBs (a 32-entry 4-way TLB and a 4-entry code TLB)
  and walker. The code cache's tags become physical.
- **CR and DR registers**, debug breakpoints, and the test registers.
- **The write-back cache's system side**: a snoop of a dirty line (HITM#),
  WBINVD and PWT. The data cache's flush operation (chapter 13) serves the
  snoop and WBINVD.
- **Verification**: HSoC's random system programs (stages A to E), interrupt
  injection, h86's system programs.

## 19.3 M4c2: recovery at the branch

Today a resteer starts fetch at once, but rename waits until the branch
retires (chapter 15). M4c2 restores rename at the branch. The map is
restored from a checkpoint taken at the branch, the ROB's and queues' tails
move back, and younger micro-ops are dropped from the queues and ports by
their age. The model gives about 1.6% of a frame for it.

## 19.4 M7: Quake on the KV260

- **The flow moves to Vivado**: the free edition, with the Zynq UltraScale+
  and Kria devices. The block RAM wrappers gain Xilinx's style hints, and
  the core is synthesized for its first LUT and Fmax figures.
- **The board**: the ARM processing system takes the roles of HSoC's
  board-side helpers: booting, the disk image, the keyboard. Memory is the
  processing system's DDR4 behind its AXI ports. A miss costs more there than
  in the performance model, and an L2 in UltraRAM is the answer to measure.
- **Quake in simulation** against its trace first, clocks a frame against the
  model. Then on the board, `timedemo demo1`.
