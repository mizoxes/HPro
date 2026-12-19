# M8: the x87's flows

The design of the microcoded x87 (step4_plan.md, "The x87 microcoded"): the
words a flow's micro-ops pass, the micro-ops, and each flow as the
transcendental unit's method turned into micro-ops (the unit M5d3 built,
M8d removed: its sources are in git before then). Each flow is checked as
the unit was, against the host and the truth (core_x87_flow's 1M, D78), not
bit for bit against the unit: its arithmetic is the unit's method
at the unit's widths, its truncations where a micro-op ends.

## The words

An x87 register's word (hpro_pkg's x87_word_t, in the ROB, the bypass and
the file) is an x87 value in its low 80 bits, or a flow's intermediate
(x87_scaled_t): a fixed point times 2^scale.

- **fixed**: 86 bits signed, its lsb 2^-82 (to +-8: the unit's wide_t, its
  sums: den, the arctangent's bases, the exponential's 2H). A multiply takes
  each factor's low 84 (x87_fixed_t, to +-2: the unit's products).
- **scale**: 18 bits signed, the power of two the fixed point is times (the
  unit's d, w's exponent, the sine's scale).
- **notes**: 4 bits a step passes on beside its value, the unit's private
  flags: the arctangent's octant, the reduction's quadrant and r's sign, a
  CLASS word's "a special's value" (its value then in the low 80 bits).

So a word is 108 bits. Values wider than this stay inside one micro-op: the
trigonometric reduction (131 bits) and the logarithm's sum (100 bits).

## The micro-ops

KIND_X87_FLOW, its own kind, its function codes below and its immediate
naming the variant, table or constant. Two sources, a and b, x87 words.

| code | what | clocks |
|---|---|---|
| MULX | a's fixed times b's (84-bit factors), the scales added, a's notes kept. Immediate: b as 2 - b (Goldschmidt's F); both factors halved; b a constant (the constants' table); a constant addend | 3 |
| ADDX | a + b or a - b, at their scale (a zero takes the other's: the sine's lead at k = 0) | 1 |
| SHIFTX | a moved to the scale the immediate names (truncated; 0 past the fixed point's bottom) | 1 |
| NORMX | a's magnitude normalized (its top at 2^0), its scale moved to keep its value; or at scale 0 | 3 |
| TABLEX | the entry of the table the immediate names, indexed by a's bits (at scale 0); a block RAM read as it executes, then its output register | 3 |
| SELECTX | b where a's notes say (the exponential's k = 0), else a | 1 |
| FLOATX | a rounded to an x87 value at 64 bits by RC, or b's value where b is a special's (CLASS's word); its flags | 3 |
| function codes | each function's own steps, below (CLASS, ORDER, the reduction, ...) | 1, or 3 for a long step (hpro_pkg's flow_long_step) |

## In the x87 port (M8b)

The unit, build/m8/x87_flow.sv until the suite frees rtl/core, is checked
alone (build/m8/x87_flow.cpp, a million micro-ops, combinational and
pipelined): ADDX, SHIFTX, NORMX, SELECTX, TABLEX and MULX bit for bit against
a C model of these definitions (its tables and constants read from
x87_tables.svh), FLOATX against the host's x87 (its value, PE, UE, OE, C1).
The immediates (hpro_pkg's FLOW_ bits): ADDX bit 0 subtracts; NORMX bit 0 at
scale 0; SHIFTX bits 17:0 the scale; SELECTX bits 1:0 the note; MULX bit 0
b as 2 - b, 1 halved (the factors, the scale 2 more), 2 b a constant (7:4
which, 8 negated), 3 a constant addend (12:9, 13). TABLEX has the reciprocal
seed alone so far: each flow brings its tables (FPATAN's A_k is ATAN_BASE's).

A unit of its own, x87_flow.sv, beside the adder, the exponent unit and the
multiplier, its timing theirs (x87_port.sv): a one-clock micro-op wakes its
consumers as it is granted, a long one three clocks before it writes, so a
dependent micro-op executes as its producer writes.

- The one-clock codes (ADDX, SHIFTX, SELECTX, the short steps) in the
  execute stage, as X87_MOVE is.
- NORMX and the long steps in three (2026-12-19, for 150 and 200 MHz): the
  first clock analyses the operands (their classes and normal forms as x87
  values, |a| and its top bit), the second runs the step from them, held
  (x87_flow_step.sv, instanced twice: the short steps on the bypassed
  operands, the long ones on the held), the third chooses the long result.
  A step is long where it reads an x87 value's class or normal form,
  normalizes, or shifts beside an add: ATAN_CLASS, ATAN_P, ATAN_NORM,
  TRIG_CLASS (its branch still as it executes: the analysis's), TRIG_X,
  TRIG_LEAD, TAN_NORM, EXP_CLASS, EXP_FIX, LEAD, LOG_CLASS, LOG_ARGUMENT,
  LOG_SUM.
- TABLEX in three, the adder's timing: the block RAM's read, its output
  register, the long result's choice (its word fed straight on, read and
  used in one clock, was the board's worst path: 8.6 ns).
- MULX in three stages, the adder's timing (its wake at the first): an 84 by
  84 product, pipelined, one a clock. Its factors' forms (2 - b, halved, a
  constant) before the first stage, its addend after the last.
- FLOATX in three stages too: normalize, round (x87_normalize.sv and
  x87_round.sv, its own copies: the divider and the unit keep theirs until
  M8d), the special's choice. At 3 the FPATAN flow schedules in 39 (38 at 2).
- The words: the operands' whole words to the unit (x87_operand's, now the
  value alone, widens), its result the write stage's word.

The tables (x87_tables.svh) and the constants are read by the unit, the
transcendental unit keeping its own until M8d removes it.

## FPATAN (the unit's arctangent method)

y is ST(1), x ST(0). The flow's own steps are FLOW_STEP micro-ops, the
immediate naming the step (x87_step_t: the function codes stay the general
micro-ops'). By the unit's steps, in the order the sequencer gives them (the
best of build/m8/atan29_schedule.py's search):

| micro-op | gives |
|---|---|
| ATAN_P(y, x) | p 2^d: the smaller significand (|y| and |x| ordered as the unit's `above`) at scale 0 where d >= -18 (exact: its 64 bits fit), else at scale d (k is 0 then); 0 where z is 0. Its notes the octant: swapped, x negative, y's sign |
| ATAN_Q(y, x) | q, the larger significand, at scale 0 |
| TABLEX(q, reciprocal) | q's seed |
| ATAN_K(p, seed) | c = k/4096 (k in its bits 82:70, to 4096): p's top 17 bits times the seed, 0 where p's scale is not 0; p's notes |
| MULX(c, p), MULX(c, q) | c p (0 at p's scale where k is 0), c q |
| ADDX(q, c p) | den (a zero c p at q's scale) |
| ATAN_NUM(p, c q) | num = p - c q at scale 0; p itself (its scale) where c q is 0 |
| ATAN_DEN(den) | den normalized: in [1, 4) at scale 0, halved from 2 on (NORMX's, in one clock: den is on the chain) |
| ATAN_NORM(num, den) | num normalized, signed, at scale num's less den's top: w = N3 2^scale |
| TABLEX(den, reciprocal) | den's seed |
| MULX(den, seed), MULX(num, seed) | D0, N0 |
| MULX(D, 2 - D), MULX(N, 2 - D) | D1, N1; D2, N2 |
| MULX(N2, N2, halved), MULX(N2, 2 - D2) | w^2's, N3 |
| SHIFTX(N2 N2, to 0) | v |
| MULX(v, 1/5, + -1/3), MULX(N3, v), MULX(N3 v, P) | P, N3 v, N3 v P |
| ATAN_CLASS(y, x) | the special's value (FLOW_SPECIAL) or none; raises IE and DE as the unit |
| TABLEX(c, arctangent) | A_k (ARCTANGENT_TABLE, k to 4096), c's notes |
| ATAN_BASE(A_k) | the octant's base (A_k, pi/2 - A_k, pi - A_k or pi/2 + A_k) with y's sign; its notes: whether the lead is taken from it (y's sign, the octant's), and `alone` (k 0 in the first octant: the base 0) |
| ADDX(N3, N3 v P) | the lead, w (1 + v P), at w's scale |
| ATAN_DONE(base, lead) | the base plus or less the lead moved to scale 0; or, alone, plus or less the lead itself (its scale kept: a tiny result's accuracy): atan(y / x) |
| FLOATX(sum, CLASS) | rounded, or the special's value |

29 micro-ops: scheduled in 40 clocks (critical path 33), within D21's 44
for `fpatan + fld` (the zero's too: no branch, the specials ride the
general flow). The steps' notes carry the octant from ATAN_P to the base.
ATAN_CLASS raises the instruction's IE and DE (a micro-op that raises, so
an unmasked one keeps the instruction's results: rob.sv's `keeps`); FLOATX
raises PE, UE, OE and C1. ATAN_P, ATAN_NORM and ATAN_CLASS are long steps
(three clocks), off the chain; ATAN_Q and ATAN_DONE, on it, stay one.

## FSIN, FCOS (the unit's sine and cosine method)

x is ST(0). The class branch (built 2026-12-18; x87_flows.sv, front_end.sv):

- **The first clock** gives the branching TRIG_CLASS (FLOW_BRANCHES set) into a temporary, so ST(0) stays x,
  and the general flow's first three (\|x\|, x/P, q): they write temporaries alone and raise nothing, so they
  are harmless for a special x and save the general flow a clock.
- **The answer:** the x87 port tells the front end a branching TRIG_CLASS's class as it writes (`classed`,
  `classed_special`), dropped by a flush. The front end holds the flow's next clock in D1 (`advance` low, D2
  given nothing, so the TRIG_CLASS goes on to the port) until the answer, kept until the instruction moves on
  or a refetch. No tag is needed: one flow is decoded at a time, and after a refetch only new micro-ops answer.
- **A special x** ends with TRIG_CLASS again, not branching, into ST(0): the special's result, its flags again
  (the same: ORed, nothing changes) and C2 with `unchanged` on the instruction's last micro-op, where commit
  takes the condition codes from (accumulating them over the instruction instead would change FBSTP's, which
  takes its codes from its last). Measured: FSIN of zero 9 clocks (the Pentium Pro's 22), FCOS of zero with
  its FSUB 12 (25).
- **A general x** goes on: its 17 other micro-ops, FLOATX's result into ST(0). 33 clocks (82).

The general flow (decided 2026-12-18, from the unit's sine and cosine steps). Its notes (REDUCEX's, passed on):
FLOW_USES_COSINE (the function's quadrant odd for the sine, even for the cosine: the cosine's formula),
FLOW_NEGATE (the result's sign: x's, the quadrant's, r's), FLOW_REDUCED (a is \|r\|, else \|x\|).

| micro-op | gives |
|---|---|
| STEP TRIG_X(x) | \|x\| as a word: its significand at scale x's exponent, exact |
| MULX(\|x\|, 2/P) (a constant, truncated: the unit's 1/P) | x/P truncated |
| SHIFTX(that, to scale 82) | q, an integer (lsb 2^0): x/P's floor or one less, as the unit's; 0 below 2^-1 |
| REDUCEX(x, q), a micro-op of three clocks (MULX's: q P in its multiplier) | r = \|x\| - q P at lsb 2^-65 (131 bits: exact, P 66 bits), one step down to \|r\| <= P/2; a = \|r\| at scale 0 (\|x\| truncated where x is below 2^-1: q 0); the notes, by the immediate's function (FLOW_COSINE) |
| STEP TRIG_T(a) | t = a - k/512, k = a rounded to 2^-9 |
| STEP TRIG_LEAD(a, \|x\|) | the lead: t; at k = 0 a normalized where reduced (exact), else \|x\| (exact); negated where FLOW_USES_COSINE |
| TABLEX(a, TRIG_FIRST), TABLEX(a, TRIG_SECOND) | S', C': S[k] and C[k], or C[k] and S[k] where FLOW_USES_COSINE (k: a's top bits rounded) |
| MULX(t, t), MULX(C', lead) | u; X |
| MULX(X, u), MULX(u, 1/120, + -1/6), MULX(u, 1/24, + -1/2), MULX(S', u) | X u; q_s; q_c; S' u |
| MULX(X u, q_s), MULX(S' u, q_c) | |
| ADDX(S', X), ADDX(S' u q_c, X u q_s), ADDX(the two) | sin a or cos a; at k = 0 the terms at the lead's scale are the nonzero ones, the others 0 (ADDX: a zero a takes b's scale) |
| FLOATX(sum, ST(0)), FLOW_INEXACT, FLOW_NOTED_SIGN (negated by FLOW_NEGATE) | the result |

20 micro-ops after TRIG_CLASS; the critical path after the branch about 23 clocks (TRIG_X 1, MULX 3, SHIFTX 1,
REDUCEX 3, TRIG_T 1, u 3, q_s 3, X u q_s 3, two sums, FLOATX 3); FSIN's bound is 82, its zero's 22. FCOS is
the same flow, REDUCEX's immediate naming the function; FSINCOS both, sharing the reduction; FPTAN the sine and
cosine as N and D, then FPATAN's division. REDUCEX's last clock is deep (the 131-bit difference, the step down,
the magnitude), as the unit's REDUCED clock: the bitstream measures it.

## FSINCOS, FPTAN (decided 2026-12-18)

Both push: FSINCOS the cosine over the sine (ST(0) becomes sin x, the cosine pushed), FPTAN 1.0 over tan x.
x87_flows.sv names the pushed register as x87_decode's effect does (the name below the top), the effect
itself (the push, C2's mask) staying x87_decode's on the last micro-op.

- **The branch** is FSIN's: the branching TRIG_CLASS first. A special FSINCOS ends with TRIG_CLASS of the
  cosine into the pushed register, then of the sine into ST(0) (its C2 last); a special FPTAN with 1.0 into
  the pushed register (KIND_X87's constant, as FLD1's), then TRIG_CLASS of the sine (the tangent's specials
  are the sine's, as the unit's were) into ST(0). Out of range both raise `unchanged`, so the push is kept
  from happening, as now. FPTAN of zero must stay within 13 clocks with its FSTP: FSIN of zero's 9 and one
  micro-op more.
- **FSINCOS's general flow** shares |x|, q, t, u, q_s and q_c, and runs the rest twice, the sine's and the
  cosine's (REDUCEX by each function: their notes differ; the lead, the tables, the products, the sums,
  FLOATX): 34 micro-ops; the two results' paths overlap, so about FSIN's 33 clocks and the second's few
  more, against 82. Duplicating is simpler than a shared X and Y (the unit's) with the swap moved into the
  sums, and costs only issue slots.
- **FPTAN's general flow** makes N and D as FSINCOS's sums (before FLOATX): the sine's sum is sin a, or cos a
  where the quadrant is odd, and the cosine's the other, so N / D is tan r or cot r as the unit's; the sign is
  the two notes' FLOW_NEGATE combined (x's sign, the quadrant's low bit, r's: tan's). Then FPATAN's division
  (N and D normalized, D's seed, Goldschmidt's three steps), FLOATX of the quotient, and 1.0 pushed: about
  45 micro-ops and 50 clocks, against 82.

## F2XM1 (the unit's exponential method)

P6 bound 66 for every operand: no branch, the specials CLASS's value through
FLOATX. x = k/512 + t; 2^x - 1 = 2H - 1 + G V, G = 2H u, u = t ln 2, V =
1 + u (1/2 + u/6) + u^3 (1/24 + u/120 + u^2/720). Built (M8c step 7): 23
micro-ops (x87_flows.sv's `exponential`), 0 of a million differ from the host
and the truth.

| micro-op | gives |
|---|---|
| EXP_CLASS(x) | the special's value (|x| 1 or past: x, -1's -1/2, PE as the host's) |
| EXP_FIX(x) | x in fixed point, scale 0 (truncated) |
| LEAD(x) | x's significand with its sign, at x's exponent (k = 0's G, exactly) |
| EXP_T(x fixed) | t |
| TABLEX(x fixed, exponential) | H at scale 0; k = 0 in its notes |
| MULX(t, ln 2), ADDX(t, t), MULX(lead, ln 2), MULX(2t, ln 2) | u; 2t; the lead's; 2u |
| MULX(u, 1/6, + 1/2), MULX(u, u), MULX(u, 1/120, + 1/24), MULX(H, 2u) | w1; u^2; w2; G (the unit's own product: H 2u at scale 0, a bit more precise than 2H u at scale 1) |
| MULX(u, w1, + 1), MULX(u^2, u), MULX(u^2, 1/720) | 1 + A; u^3; u^2/720 |
| SELECTX(G, the lead's) | G (k = 0: the lead's) |
| ADDX, MULX(u^3, the polynomial), ADDX | the polynomial; B; V |
| MULX(G, V) | |
| EXP_SUM(H, G V) | 2H - 1 + G V at scale 0, or G V alone (k = 0) |
| FLOATX(sum, CLASS) | the result |

## FYL2X, FYL2XP1 (the unit's logarithm method)

P6 bounds 103 and 98 for every operand: no branch. The argument a (x, or 1 +
x) = 2^E m', c = 1 + k/512 near m', z = m' R_k - 1 exact, log2 a = E + T_k +
log2(1 + z). Built (M8c step 8): 29 micro-ops (x87_flows.sv's `logarithm`),
0 of a million differ from the host and the truth, 38 clocks each. The
series is the unit's with log2 e factored out, so three constants are new
(1/4, 1/7, log2 e) where c1 to c7 would have taken seven of the four left:
log2(1 + z) = log2 e lead Q, Q = 1 - z/2 + z^2 (1/3 - z/4) + z^4 (1/5 - z/6 +
z^2/7), every term carrying the lead once, so the series is at the lead's
scale.

| micro-op | gives |
|---|---|
| LOG_CLASS(y, x) | the special's value, the unit's rules; DE |
| LOG_ARGUMENT(x) | a: x's significand at E, or 1 + x (FYL2XP1's x below 2^-10 noted SMALL) |
| LEAD(x), LEAD(y) | the small x's lead; y with its sign at its exponent |
| NORMX(a) | m in [1, 2) at E |
| LOG_HALVE(m), LOG_HALVE(m, at zero) | m' in [0.75, 1.5) at E', and at scale 0 (z's factor); KEPT where k and E' are 0 |
| TABLEX(m', log reciprocal), TABLEX(m' at E', log) | R_k; 1 + T_k at E' |
| MULX(m', R_k, - 1), NORMX(z) | z (exact); z normalized |
| MULX(z, z), MULX(z, -1/2, + 1), MULX(z, -1/4, + 1/3), MULX(z, -1/6, + 1/5) | z^2 and the pairs |
| SELECTX, SELECTX | the lead: z, or (KEPT) z normalized, or (SMALL) x's lead |
| MULX(lead, log2 e, halved) | at the lead's scale and 2 more (the lead to 2 by log2 e passes MULX's factors) |
| MULX(z^2, 1/7), MULX(z^2, z^2), MULX(z^2, ...), ADDX, MULX(z^4, ...), ADDX, ADDX | Q |
| MULX(log2 e lead, Q) | the series |
| LOG_SUM(1 + T_k, the series) | E + T_k + the series at the scale of E's bits, or the series itself (KEPT); EXACT where the series is 0 |
| MULX(the log, y) | |
| FLOATX(product, CLASS), FLOW_NOTED_EXACT | the result (no bit below an exact one; PE still, the host's) |

