# M8: the x87's flows

The design of the microcoded x87 (step4_plan.md, "The x87 microcoded"): the
words a flow's micro-ops pass, the micro-ops, and each flow as the
transcendental unit's method turned into micro-ops. Each flow is checked as
the unit is, against the host and the truth (core_x87_transcendental's 1M,
D78), not bit for bit against the unit: its arithmetic is the unit's method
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
| NORMX | a's magnitude normalized (its top at 2^0), its scale moved to keep its value; or at scale 0 | 1 |
| TABLEX | the entry of the table the immediate names, indexed by a's bits (at the table's scale: the exponential's H at 1, so 2H); a block RAM read as it executes, its word read in the write stage | 1 |
| SELECTX | b where a's notes say (the exponential's k = 0), else a | 1 |
| FLOATX | a rounded to an x87 value at 64 bits by RC, or b's value where b is a special's (CLASS's word); its flags | 3 |
| function codes | each function's own steps, below (CLASS, ORDER, the reduction, ...) | 1 |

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

- The one-clock codes (ADDX, SHIFTX, NORMX, TABLEX, SELECTX, the functions'
  own) in the execute stage, as X87_MOVE is.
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

## FPATAN (x87_arctangent.sv's method)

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
| NORMX(den, at 0) | den normalized |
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
raises PE, UE, OE and C1. Two steps are deep for one clock and are
measured on the bitstream (the port's one-clock path): ATAN_P (a
denormal's normalization, the order, the shift by d) and ATAN_DONE (a
shift and a sum); either becomes a step of two clocks if it misses.

## FSIN, FCOS (x87_trigonometric.sv's method)

x is ST(0). The flow starts with CLASS(x), and the sequencer waits for its
class (step4_plan.md: the class branch): a special's flow is CLASS's value
alone (zero, a denormal, a tiny x, |x| from 2^63 on, a NaN, an infinity).
The general flow, by the unit's steps:

| unit | micro-op | gives |
|---|---|---|
| TRUNCATED | TRIG_Q(x) | q, x times 1/P truncated (the 64 by 72 product, shifted by x's exponent) |
| REDUCED | TRIG_R(x, q) | r = \|x\| - q P, one step down to \|r\| <= P/2 (the 64 by 66 product): \|r\| or \|x\| at scale 0 as a; the quadrant and r's sign in its notes |
| POINTED | TRIG_T(a) | t = a - k/512 |
| POINTED | TRIG_LEAD(a, x) | the lead: t, or at k = 0 a's significand at a's exponent (x's own where x was not reduced) |
| POINTED | TABLEX(a, sine or cosine by the quadrant) | S' and C': S and C for the sine, C and -S for the cosine (the cosine as the sine's formula) |
| E1 | MULX(t, t), MULX(C', lead) | u; X |
| E2 | MULX(X, u), MULX(u, 1/120, + -1/6), MULX(u, 1/24, + -1/2), MULX(S', u) | X u; q_s; q_c; S' u |
| E3 | MULX(X u, q_s), MULX(S' u, q_c) | |
| SUMMED | ADDX(S', X), ADDX(the two), ADDX(the sums) | sin a (or cos a) |
| | FLOATX(sum, a) | negated by the quadrant and r's sign (a's notes); rounded |

About 20 micro-ops, 22 clocks on the critical path after the class branch's
6. FCOS is FSIN's flow with the cosine's quadrants; FSINCOS both, sharing
the reduction (u, t, the lead); FPTAN the sine and cosine as N and D, then
FPATAN's division (Goldschmidt's three steps).

## F2XM1 (x87_exponential.sv's method)

P6 bound 66 for every operand: no branch, the specials CLASS's value through
FLOATX. x = k/512 + t; 2^x - 1 = 2H - 1 + G V, G = 2H u, u = t ln 2, V =
1 + u (1/2 + u/6) + u^3 (1/24 + u/120 + u^2/720).

| micro-op | gives |
|---|---|
| CLASS(x) | the special's value |
| EXP_FIX(x) | x in fixed point, scale 0 (truncated) |
| EXP_LEAD(x) | x's significand at x's exponent (k = 0's G, exactly) |
| EXP_T(x fixed) | t; k = 0 in its notes |
| TABLEX(x fixed, exponential) | H at scale 1 (2H); k = 0 in its notes |
| MULX(t, ln 2), MULX(lead, ln 2) | u; the lead's |
| MULX(u, u), MULX(u, 1/6, + 1/2), MULX(u, 1/120, + 1/24), MULX(2H, u) | u^2; ...; G |
| MULX(u^2, u), MULX(u^2, 1/720), ADDX | u^3; the polynomial |
| MULX(u, the 1/2 term, + 1), MULX(u^3, the polynomial), ADDX | V |
| SELECTX(G, the lead's) | G (k = 0: the lead's) |
| MULX(G, V) | |
| EXP_SUM(2H, G V) | 2H - 1 + G V at scale 0, or G V alone (k = 0); exact at x = +-1 in its notes |
| FLOATX(sum, CLASS) | the result |

About 20 micro-ops, a critical path of about 22 clocks against 66.

## FYL2X, FYL2XP1 (x87_logarithm.sv's method)

P6 bounds 103 and 98 for every operand: no branch. The argument a (x, or 1 +
x) = 2^E m', c = 1 + k/512 near m', z = m' R_k - 1 exact, log2 a = E + T_k +
the series in z (z to z^7, Estrin's pairs as the unit's), times y.

| micro-op | gives |
|---|---|
| CLASS(y, x) | the special's value |
| LOG_ARGUMENT(x) | m' normalized (1 + x formed for FYL2XP1); E in its scale |
| TABLEX(m', log reciprocal) | R_k |
| MULX(m', R_k, + -1) | z |
| the series' MULXs and ADDXs (z^2, z^3, z^4, z^5, z^7; c1 - c2 z, ...) | the series |
| LOG_SUM(m', the series) | E (m''s scale) + T_k (its table by m''s k) + the series, normalized (its 100 bits inside), the lead at k = 0 |
| MULX(y's significand, the log) | at y's exponent and the log's |
| FLOATX(product, CLASS) | the result |

About 22 micro-ops, a critical path of about 28 clocks against 98.
