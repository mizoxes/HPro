// x87_flow: the microcoded x87's fixed-point micro-ops (step4_plan.md M8b; docs/notes/m8_flows.md), in the
// x87 port beside the adder, the exponent unit and the multiplier, on x87 words as fixed points times a power of
// two (x87_scaled_t: notes, scale, fixed; the fixed point's lsb 2^-82). Each source and result is a word; a
// result keeps a's notes but where its operation says.
//   ADDX     a + b (immediate FLOW_SUBTRACTS: a - b), at their scale (the flow's: both alike); a zero a takes
//            b's scale (the sine's lead at k = 0)
//   SHIFTX   a at the scale the immediate's low 18 bits name, its value kept: shifted, truncated (0 past the
//            fixed point's bottom)
//   NORMX    a's magnitude with its top bit at 2^0, its sign kept, its scale moved to keep its value; with
//            FLOW_AT_ZERO its scale 0 instead (the value then a's normalized significand); 0 stays 0
//   SELECTX  b where a's note the immediate names is set, else a
//   STEP     a flow's own step, the immediate naming it (x87_step_t), below
//   TABLEX   the table the immediate names (flow_table_t), indexed by a's bits, its entry at scale 0 (FLOW_LOG's
//            at a's), a's notes
//            kept: FLOW_RECIPROCAL, the seed of 1/a for a normalized a (its 13 bits below 2^0; RECIPROCAL_TABLE,
//            x87_tables.svh); FLOW_ARCTANGENT, A_k = atan(k/4096) for c = k/4096 (k in a's bits 82:70, to
//            4096; ARCTANGENT_TABLE); FLOW_TRIG_FIRST and FLOW_TRIG_SECOND, S' and C' for a in [0, pi/4] at k =
//            a rounded to 2^-9: sin(k/512) and cos(k/512) (SINE_TABLE, COSINE_TABLE), swapped where a's note
//            FLOW_USES_COSINE is set; FLOW_EXPONENTIAL, H = 2^(k/512) / 2 (EXPONENTIAL_TABLE) for k = a rounded
//            to 2^-9 (-512 to 512), its note FLOW_K_ZERO where k is 0; FLOW_LOG_RECIPROCAL and FLOW_LOG, R_k (14
//            bits: LOG_RECIPROCAL_TABLE) and 1 + T_k = 1 - log2 R_k (LOG_TABLE) for k = a - 1 rounded to 2^-9
//            (-128 to 256). A block RAM read as the micro-op executes, then its output register, so that its word
//            feeds nothing in the clock it is read: three clocks, MULX's
//   MULX     a's fixed point times b's, each factor its low 84 bits (to +-2), truncated to the lsb 2^-82; the
//            scales added. Its forms by the immediate: b as 2 - b (FLOW_COMPLEMENT: Goldschmidt's F), b a
//            constant (FLOW_CONSTANT_B), both factors halved (FLOW_HALVED: the product's scale 2 more, its value
//            kept), a constant added to the product (FLOW_CONSTANT_ADDEND); a constant from FLOW_CONSTANTS,
//            negated by its bit. Three clocks, the adder's: the forms, the product (two flops, a DSP cascade's
//            own), the sum.
//   FLOATX   a rounded to an x87 value at 64 bits by RC (x87_normalize.sv, x87_round.sv: PE, UE, OE, C1), or
//            b's value where b's note FLOW_SPECIAL is set (ATAN_CLASS's word: a special operand's result); zero +0.
//            With FLOW_INEXACT, a is a truncation (a bit set below it: the transcendental unit's rounding), PE
//            raised always and UE with a denormal result, as the host's; with FLOW_NOTED_SIGN, a negated where its
//            note FLOW_NEGATE is set; with FLOW_QUIET_C1, its round-up not raised (FSINCOS's sine); with
//            FLOW_NOTED_EXACT, no bit below a where its note FLOW_EXACT is set (the logarithms' power of 2: PE still
//            raised, the host's). Three clocks:
//            normalize, round, the choice.
//   REDUCEX  the sine's and cosine's reduction (x87_trigonometric.sv's), a an x87 value x (normal, below 2^63:
//            TRIG_CLASS's general operand) and b q, x/P's floor or one less (an integer at scale 82: MULX by 2/P,
//            SHIFTX), P pi/2 to 66 bits: r = |x| - q P (exact, its lsb 2^-65; q P in MULX's multiplier), one
//            step down to |r| <= P/2; a = |r| at scale 0, or |x| truncated there where x is below 2^-1 (q 0:
//            not reduced). Its notes, by the immediate's function (FLOW_COSINE): FLOW_USES_COSINE (the function
//            of a is the cosine: the sine's quadrant odd, the cosine's even), FLOW_NEGATE (the result's sign: x's,
//            the quadrant's, r's), FLOW_REDUCED. Three clocks, MULX's.
// FPATAN's steps (docs/notes/m8_flows.md: x87_arctangent.sv's method; a and b its y and x, as x87 values, or
// the words named):
//   ATAN_CLASS  the special's value (FLOW_SPECIAL) or nothing; raises the instruction's IE and DE (`quick_raised`)
//   ATAN_P      p 2^d, the smaller significand (|y| and |x| ordered), at scale 0 where d >= -18 (exact), else at
//               scale d; 0 where z is 0; its notes the octant (FLOW_SWAPPED, FLOW_X_NEGATIVE, FLOW_Y_NEGATIVE)
//   ATAN_Q      q, the larger significand, at scale 0
//   ATAN_K      (p, q's seed) c = k/4096: p's top 17 bits times the seed, to 4096; 0 where p's scale is not 0
//   ATAN_NUM    (p, c q) p - c q at scale 0; p itself where c q is 0
//   ATAN_NORM   (num, den) num's magnitude normalized, at scale num's less den's top (w = N3 2^scale); its note
//               FLOW_W_NEGATIVE
//   ATAN_BASE   (A_k) the octant's base with y's sign; its notes FLOW_TAKEN (the lead taken from it) and
//               FLOW_ALONE (k 0 in the first octant: no base)
//   ATAN_DONE   (base, lead) the base plus or less the lead moved to scale 0; alone, plus or less the lead itself
// The sine's and cosine's steps (a the operand x, as an x87 value, or the words named):
//   TRIG_CLASS  x's class for the sequencer's branch (`special`: a zero, a denormal, x below 2^-68, a NaN, an
//               infinity, an unsupported encoding, x from 2^63 on), and the instruction's result if it is special,
//               as an x87 value, else x itself (x from 2^63 on: x itself, `unchanged` with C2); raises the special's
//               IE, DE, UE, PE (`quick_raised`), as the unit's specials (UM: a denormal's sine wrapped)
//   TRIG_X      |x| as a word: its significand at scale x's exponent
//   TRIG_T      (a) t = a - k/512 at scale 0, k = a rounded to 2^-9
//   TRIG_LEAD   (a, |x|) the lead: t; at k = 0 a normalized where reduced, else |x| (each exact); negated where
//               a's note FLOW_USES_COSINE is set (the cosine's -S lead)
// FPTAN's step (its division N / D, the sine's sum over the cosine's, D normalized at scale 0 by NORMX):
//   TAN_NORM    (N, D) N's magnitude normalized, at scale N's less D's and N's top less D's (N / D = N3 2^scale);
//               its note FLOW_NEGATE the two's FLOW_NEGATE together (tan x's sign)
// F2XM1's steps (x87_exponential.sv's method: x = k/512 + t, 2^x - 1 = 2H - 1 + G V; a the operand x, as an x87
// value, or the words named):
//   EXP_CLASS   the special's value (FLOW_SPECIAL) or nothing: an unsupported encoding the indefinite (IE), a NaN
//               quiet (an SNaN's IE), a zero or +infinity itself, -infinity -1, |x| 1 or past x itself but -1's
//               -1/2 (PE, the host's); raises a denormal's DE
//   EXP_FIX     x at scale 0, its fixed point (floor)
//   LEAD        x's significand with x's sign, at scale x's exponent (k 0's G is it times ln 2)
//   EXP_T       (x fixed) t = x - k/512 at scale 0, k = x rounded to 2^-9
//   EXP_SUM     (H, G V) 2H - 1 + G V at scale 0 (G V at scale 0); where H's note FLOW_K_ZERO is set, G V itself
// The logarithms' steps (x87_logarithm.sv's method: the argument 2^E m', m' in [0.75, 1.5), z = m' R_k - 1
// exact, log2 = E + T_k + log2 e z (1 - z/2 + ...); a and b FYL2X's y and x, as x87 values, or the words named;
// the immediate's FLOW_PLUS_ONE FYL2XP1's 1 + x):
//   LOG_CLASS     the special's value (FLOW_SPECIAL) or nothing, as the unit's: an unsupported encoding or 0
//                 times infinity the indefinite (IE), a NaN the arithmetic's, the log of a negative number IE,
//                 FYL2X's log2 0 infinite (ZE), FYL2XP1's x from -1 down x itself (PE), a log or y 0 or
//                 infinite their product; raises a denormal's DE
//   LOG_ARGUMENT  (x) the argument: FYL2X's |x|'s significand at x's exponent, FYL2XP1's 1 + x (x from 2^64 on: x;
//                 below 1 at scale 0, x truncated); its note FLOW_SMALL FYL2XP1's x below 2^-10 (its lead z's)
//   LOG_HALVE     (m, normalized) m' (m from 1.5 on halved, its scale E one more), or with FLOW_STEP_AT_ZERO at scale
//                 0; its note FLOW_KEPT where k and E are 0 (z's lead normalized: the log near 0)
//   LOG_SUM       (1 + T_k at E, the series) E + T_k + the series (at its scale), at the scale of E's bits (the
//                 log below 2 to it), its note FLOW_EXACT where the series is 0; the series itself where FLOW_KEPT
// The one-clock micro-ops' result is `quick` as they execute; TABLEX's, MULX's, FLOATX's and REDUCEX's
// `long_result` two clocks after (the port's third execute stage). PIPELINED 0: every stage combinational
// (x87_flow.cpp's check).
module x87_flow
  import hpro_pkg::*;
#(
  parameter bit PIPELINED = 1'b1
) (
  input  logic          clk,
  input  x87_flow_t     operation,
  input  logic [31:0]   immediate,
  input  x87_word_t     a,
  input  x87_word_t     b,
  input  logic [1:0]    rounding,           // the control word's RC, OM and UM (FLOATX's)
  input  logic          overflow_masked,
  input  logic          underflow_masked,
  output x87_word_t     quick,              // ADDX, SHIFTX, NORMX, SELECTX, STEP: as they execute ...
  output x87_raised_t   quick_raised,       // ... and the flags a step raises (ATAN_CLASS's, TRIG_CLASS's)
  output logic          special,            // ... TRIG_CLASS's operand special (the sequencer's branch)
  output x87_word_t     long_result,        // TABLEX, MULX, FLOATX, REDUCEX: two clocks after (PIPELINED)
  output x87_raised_t   long_raised
);
  `include "x87_tables.svh"

  typedef logic signed [85:0] fixed_t;
  typedef logic signed [83:0] factor_t;
  x87_scaled_t x, y;
  assign x = x87_scaled_t'(a);
  assign y = x87_scaled_t'(b);

  // ---- the one-clock micro-ops ----
  function automatic fixed_t shifted(input fixed_t value, input logic signed [18:0] left);   // value * 2^left
    if (left >= 19'sd86 || left <= -19'sd86) shifted = '0;
    else if (left >= 0) shifted = value <<< left;
    else shifted = value >>> -left;
  endfunction
  // a magnitude's top bit (0 for 0), and the magnitude moved so its top is at 2^0
  function automatic logic [6:0] top_of(input logic [85:0] magnitude);
    top_of = '0;
    for (int i = 0; i < 86; i++) if (magnitude[i]) top_of = 7'(i);
  endfunction
  function automatic logic [85:0] at_one(input logic [85:0] magnitude, input logic [6:0] top);
    at_one = top >= 7'd82 ? magnitude >> (top - 7'd82) : magnitude << (7'd82 - top);
  endfunction
  logic [85:0] a_magnitude, a_normalized;
  logic [6:0]  a_top;
  assign a_magnitude = x.fixed < 0 ? 86'(-x.fixed) : 86'(x.fixed);
  assign a_top = top_of(a_magnitude);
  assign a_normalized = at_one(a_magnitude, a_top);
  // NORMX's x moved as |x| to its one, its sign kept, without negating the moved magnitude: x shifted left
  // exactly; right (|x| at 2 or above: one to three places) rounded toward 0 as |x| is, x's floor and one on
  // where a negative x's bits shifted out are not all 0 (each right shift beside the normalization)
  fixed_t x_at_one;
  always_comb begin
    x_at_one = x.fixed <<< (7'd82 - a_top);
    for (int s = 1; s <= 3; s++)
      if (a_top == 7'(82 + s))
        x_at_one = (x.fixed >>> s) + fixed_t'(x.fixed < 0 && (x.fixed & ((fixed_t'(1) <<< s) - 1)) != '0);
  end
  logic [8:0] point;                         // the sine's k: a rounded to 2^-9 (TRIG_T, TRIG_LEAD, TABLEX)
  assign point = 9'((x.fixed + (fixed_t'(1) <<< 72)) >>> 73);
  logic signed [10:0] power;                 // the exponential's k: a rounded to 2^-9, signed (EXP_T, TABLEX)
  assign power = 11'((x.fixed + (fixed_t'(1) <<< 72)) >>> 73);
  // the logarithms' tables' row: k + 128, k = m' - 1 rounded to 2^-9 (LOG_HALVE, TABLEX)
  function automatic logic [8:0] log_row(input fixed_t m);
    log_row = 9'(((m - (fixed_t'(1) <<< 82) + (fixed_t'(1) <<< 72)) >>> 73) + 128);
  endfunction
  x87_scaled_t step;
  always_comb begin
    x87_scaled_t r;
    r = x;
    case (operation)
      FLOW_ADDX: begin
        r.fixed = immediate[FLOW_SUBTRACTS] ? x.fixed - y.fixed : x.fixed + y.fixed;
        if (x.fixed == '0) r.scale = y.scale;
      end
      FLOW_SHIFTX: begin
        r.scale = immediate[17:0];
        r.fixed = shifted(x.fixed, 19'(x.scale) - 19'(signed'(immediate[17:0])));
      end
      FLOW_NORMX:
        if (a_magnitude != '0) begin
          r.fixed = x_at_one;
          r.scale = immediate[FLOW_AT_ZERO] ? '0 : x.scale + 18'(signed'({1'b0, a_top})) - 18'sd82;
        end
      FLOW_SELECTX: if (x.notes[immediate[1:0]]) r = y;
      FLOW_STEP: r = step;
      default: ;
    endcase
    quick = x87_word_t'(r);
  end

  // ---- the flows' steps (a's value: FPATAN's y, the sine's x; b's: FPATAN's x) ----
  x87_value_t  a_value, b_value;
  x87_class_t  a_class, b_class;
  x87_normal_t a_normal, b_normal;
  assign a_value = a.value;
  assign b_value = b.value;
  assign a_class = x87_class_of(a_value);
  assign b_class = x87_class_of(b_value);
  assign a_normal = x87_normal_of(a_value);
  assign b_normal = x87_normal_of(b_value);
  // a value's order key: a supported value's magnitude orders as its exponent (0 read as 1), then its
  // significand (an unsupported one's order matters not: its class is a special's)
  function automatic logic [78:0] order_key(input x87_value_t v);
    order_key = {v.exponent == '0 ? 15'd1 : v.exponent, v.significand};
  endfunction
  always_comb begin
    logic               above, z_zero, swapped, x_negative, y_negative;
    x87_normal_t        smaller, larger;
    logic signed [17:0] d;
    logic [30:0]        estimate;
    logic [12:0]        k;
    logic [6:0]         den_top;
    fixed_t             base, lead;
    x87_value_t         special_result;
    logic               out_of_range, tiny_argument;
    logic               plus_one, log_negative, log_infinite, log_zero;
    logic signed [99:0] log_sum;              // (E + T_k + the series: E to +-16446)
    logic [17:0]        e_magnitude;
    logic [4:0]         e_bits;
    step = '0;
    quick_raised = '0;
    special = 1'b0;
    {estimate, k, den_top, base, lead, log_sum, e_magnitude, e_bits} = '0;
    special_result = X87_INDEFINITE;
    // the sine's and cosine's x out of range (C2), or tiny (below 2^-68, the host's: its sine x, its cosine 1)
    out_of_range = !a_class.nan && !a_class.infinity && !a_class.denormal && !a_class.zero
                && a_normal.exponent >= 18'sd63;
    tiny_argument = a_value.exponent != '0 && a_normal.exponent < -18'sd68;
    // the order (ATAN_P, ATAN_Q): |y| above |x| (an infinity above a finite value, a finite value above 0; two
    // infinities equal: z 1); z 0 (a zero, one infinity)
    above = a_class.infinity ? !b_class.infinity
          : b_class.infinity || a_class.zero ? 1'b0
          : b_class.zero || order_key(a_value) > order_key(b_value);
    z_zero = a_class.zero || b_class.zero || a_class.infinity != b_class.infinity;
    smaller = above ? b_normal : a_normal;
    larger = above ? a_normal : b_normal;
    d = above ? b_normal.exponent - a_normal.exponent : a_normal.exponent - b_normal.exponent;   // (smaller's less
                                                                                                    // larger's)
    // the octant (ATAN_BASE's: A_k's notes, ATAN_P's)
    {swapped, x_negative, y_negative} = {x.notes[FLOW_SWAPPED], x.notes[FLOW_X_NEGATIVE], x.notes[FLOW_Y_NEGATIVE]};
    // the logarithm's x (b): its log below 0, infinite, 0
    plus_one = immediate[FLOW_PLUS_ONE];
    log_negative = plus_one ? b_value.sign : b_value.exponent < 15'h3FFF;
    log_infinite = b_class.infinity || !plus_one && b_class.zero;
    log_zero = plus_one ? b_class.zero : b_value == X87_ONE;
    if (operation == FLOW_STEP) case (x87_step_t'(immediate[4:0]))
      STEP_ATAN_CLASS: begin                 // (y 0 over x +0 or above, or y finite over +infinity: 0, y's sign)
        step.notes[FLOW_SPECIAL] = 1'b1;
        if (b_class.unsupported || a_class.unsupported) quick_raised.exceptions[X87_IE] = 1'b1;
        else if (b_class.nan || a_class.nan) begin
          quick_raised.exceptions[X87_IE] = b_class.signaling || a_class.signaling;
          special_result = x87_nan_result(a_value, b_value);
        end else if (a_class.zero && !b_value.sign || b_class.infinity && !b_value.sign && !a_class.infinity) begin
          special_result = '{a_value.sign, 15'd0, 64'd0};
          quick_raised.exceptions[X87_DE] = b_class.denormal || a_class.denormal;
        end else begin
          step.notes[FLOW_SPECIAL] = 1'b0;
          quick_raised.exceptions[X87_DE] = b_class.denormal || a_class.denormal;
        end
        if (step.notes[FLOW_SPECIAL]) step.fixed = fixed_t'(special_result);   // (the word's value: its low 80)
      end
      STEP_ATAN_P: begin
        step.notes[FLOW_SWAPPED] = above;
        step.notes[FLOW_X_NEGATIVE] = b_value.sign;
        step.notes[FLOW_Y_NEGATIVE] = a_value.sign;
        step.fixed = fixed_t'(86'(smaller.significand) << 19);
        if (z_zero) step.fixed = '0;
        else if (d >= -18'sd18) step.fixed = step.fixed >>> -d;
        else step.scale = d;
      end
      STEP_ATAN_Q: step.fixed = fixed_t'(86'(larger.significand) << 19);
      STEP_ATAN_K: begin
        estimate = 31'(x.fixed[82:66]) * 31'(y.fixed[81:68]);
        k = x.scale != '0 ? '0 : estimate[30:18] > 13'd4096 ? 13'd4096 : estimate[30:18];
        step.notes = x.notes;
        step.fixed = fixed_t'(k) <<< 70;
      end
      STEP_ATAN_NUM: begin
        step = x;
        if (y.fixed != '0) {step.scale, step.fixed} = {18'sd0, x.fixed - y.fixed};
      end
      STEP_ATAN_NORM: begin
        den_top = top_of(86'(y.fixed));
        step.notes[FLOW_W_NEGATIVE] = x.fixed < 0;
        step.fixed = fixed_t'(a_normalized);
        step.scale = x.scale + 18'(signed'({1'b0, a_top})) - 18'(signed'({1'b0, den_top}));
      end
      STEP_ATAN_BASE: begin
        base = !swapped && !x_negative ? x.fixed : swapped && !x_negative ? fixed_t'(HALF_PI_FIXED) - x.fixed
             : !swapped ? fixed_t'(HALF_PI_FIXED) + fixed_t'(HALF_PI_FIXED) - x.fixed : fixed_t'(HALF_PI_FIXED) + x.fixed;
        step.fixed = y_negative ? -base : base;
        step.notes[FLOW_TAKEN] = y_negative ^ (swapped != x_negative);
        step.notes[FLOW_ALONE] = x.fixed == '0 && !swapped && !x_negative;
      end
      STEP_ATAN_DONE: begin                  // (w's scale above 0: none, as the unit's)
        lead = x.notes[FLOW_ALONE] ? y.fixed : y.scale > 0 ? '0 : shifted(y.fixed, 19'(y.scale));
        base = x.notes[FLOW_ALONE] ? '0 : x.fixed;
        step.fixed = x.notes[FLOW_TAKEN] ^ y.notes[FLOW_W_NEGATIVE] ? base - lead : base + lead;
        step.scale = x.notes[FLOW_ALONE] ? y.scale : '0;
      end
      STEP_TRIG_CLASS: begin
        special = 1'b1;
        special_result = a_value;
        if (a_class.unsupported || a_class.infinity) begin
          quick_raised.exceptions[X87_IE] = 1'b1;
          special_result = X87_INDEFINITE;
        end else if (a_class.nan) begin
          quick_raised.exceptions[X87_IE] = a_class.signaling;
          special_result.significand[62] = 1'b1;
        end else if (a_class.zero) begin
          if (immediate[FLOW_COSINE]) special_result = X87_ONE;
        end else if (a_class.denormal || tiny_argument) begin
          quick_raised.exceptions[X87_DE] = a_class.denormal;
          quick_raised.exceptions[X87_PE] = 1'b1;
          if (immediate[FLOW_COSINE]) special_result = X87_ONE;
          else if (a_class.denormal && a_value.significand[63]) special_result.exponent = 15'd1;
          else if (a_class.denormal) begin                // (UE unmasked: normalized, its exponent moved by 24576)
            quick_raised.exceptions[X87_UE] = 1'b1;
            if (!underflow_masked)
              special_result = '{a_value.sign, 15'(a_normal.exponent + 18'sd16383 + 18'sd24576), a_normal.significand};
          end
        end else if (out_of_range) begin
          quick_raised.unchanged = 1'b1;
          quick_raised.condition[2] = 1'b1;               // C2 ({C3, C2, C1, C0})
        end else special = 1'b0;
        step = x87_scaled_t'(x87_word(special_result));
      end
      STEP_TRIG_X: {step.scale, step.fixed} = {a_normal.exponent, fixed_t'(86'(a_normal.significand) << 19)};
      STEP_TAN_NORM: begin
        den_top = top_of(86'(y.fixed));
        step.notes[FLOW_NEGATE] = x.notes[FLOW_NEGATE] ^ y.notes[FLOW_NEGATE];
        step.fixed = fixed_t'(a_normalized);
        step.scale = x.scale - y.scale + 18'(signed'({1'b0, a_top})) - 18'(signed'({1'b0, den_top}));
      end
      STEP_TRIG_T: begin
        step = x;
        {step.scale, step.fixed} = {18'sd0, x.fixed - (fixed_t'(point) <<< 73)};
      end
      STEP_TRIG_LEAD: begin
        step = x;
        if (point != '0) {step.scale, step.fixed} = {18'sd0, x.fixed - (fixed_t'(point) <<< 73)};
        else if (x.notes[FLOW_REDUCED])
          {step.scale, step.fixed} = {18'(signed'({1'b0, a_top})) - 18'sd82, fixed_t'(a_normalized)};
        else {step.scale, step.fixed} = {y.scale, y.fixed};
        if (x.notes[FLOW_USES_COSINE]) step.fixed = -step.fixed;
      end
      STEP_EXP_CLASS: begin
        step.notes[FLOW_SPECIAL] = 1'b1;
        special_result = a_value;
        if (a_class.unsupported) begin
          quick_raised.exceptions[X87_IE] = 1'b1;
          special_result = X87_INDEFINITE;
        end else if (a_class.nan) begin
          quick_raised.exceptions[X87_IE] = a_class.signaling;
          special_result.significand[62] = 1'b1;
        end else if (a_class.infinity) begin
          if (a_value.sign) special_result = '{1'b1, 15'h3FFF, 64'h8000_0000_0000_0000};   // (-1)
        end else if (a_value.exponent >= 15'h3FFF) begin               // (|x| 1 or past: PE, the host's)
          quick_raised.exceptions[X87_PE] = 1'b1;
          if (a_value.sign && a_value.exponent == 15'h3FFF && a_value.significand == 64'h8000_0000_0000_0000)
            special_result = '{1'b1, 15'h3FFE, 64'h8000_0000_0000_0000};   // (-1's: 2^-1 - 1)
        end else if (!a_class.zero) begin
          step.notes[FLOW_SPECIAL] = 1'b0;
          quick_raised.exceptions[X87_DE] = a_class.denormal;
        end
        if (step.notes[FLOW_SPECIAL]) step.fixed = fixed_t'(special_result);   // (the word's value: its low 80)
      end
      STEP_EXP_FIX: begin
        lead = fixed_t'(86'(a_normal.significand) << 19);
        step.fixed = shifted(a_value.sign ? -lead : lead, 19'(a_normal.exponent));
      end
      STEP_LEAD: begin
        lead = fixed_t'(86'(a_normal.significand) << 19);
        {step.scale, step.fixed} = {a_normal.exponent, a_value.sign ? -lead : lead};
      end
      STEP_EXP_T: step.fixed = x.fixed - (fixed_t'(power) <<< 73);
      STEP_LOG_CLASS: begin                  // (a y, b x)
        step.notes[FLOW_SPECIAL] = 1'b1;
        if (b_class.unsupported || a_class.unsupported) quick_raised.exceptions[X87_IE] = 1'b1;
        else if (b_class.nan || a_class.nan) begin
          quick_raised.exceptions[X87_IE] = b_class.signaling || a_class.signaling;
          special_result = x87_nan_result(a_value, b_value);
        end else if (b_value.sign && (plus_one ? b_class.infinity : !b_class.zero)   // the log of a negative number
                     || log_infinite && a_class.zero || log_zero && a_class.infinity)   // 0 times infinity
          quick_raised.exceptions[X87_IE] = 1'b1;
        else if (plus_one && b_value.sign && b_value.exponent >= 15'h3FFF) begin   // FYL2XP1's x from -1 down
          if (a_class.zero || a_class.infinity) special_result = '{!a_value.sign, a_value.exponent, a_value.significand};
          else begin
            special_result = b_value;
            quick_raised.exceptions[X87_PE] = 1'b1;
            quick_raised.exceptions[X87_DE] = a_class.denormal;
          end
        end else if (log_infinite || log_zero || a_class.zero || a_class.infinity) begin
          special_result = '{a_value.sign ^ log_negative, log_infinite || a_class.infinity ? 15'h7FFF : 15'd0,
                             log_infinite || a_class.infinity ? 64'h8000_0000_0000_0000 : 64'd0};
          quick_raised.exceptions[X87_ZE] = !plus_one && b_class.zero && !a_class.infinity;   // (log2 0)
          quick_raised.exceptions[X87_DE] = !quick_raised.exceptions[X87_ZE] && (b_class.denormal || a_class.denormal);
        end else begin
          step.notes[FLOW_SPECIAL] = 1'b0;
          quick_raised.exceptions[X87_DE] = b_class.denormal || a_class.denormal;
        end
        if (step.notes[FLOW_SPECIAL]) step.fixed = fixed_t'(special_result);   // (the word's value: its low 80)
      end
      STEP_LOG_ARGUMENT: begin               // (a x)
        lead = fixed_t'(86'(a_normal.significand) << 19);   // (in [1, 2))
        step.notes[FLOW_SMALL] = plus_one && a_normal.exponent < -18'sd10;
        if (!plus_one || a_normal.exponent >= 18'sd0) begin
          step.scale = a_normal.exponent;
          step.fixed = lead;
          if (plus_one && a_normal.exponent < 18'sd64) step.fixed = lead + shifted(fixed_t'(1) <<< 82,
                                                                                    -19'(a_normal.exponent));
        end else step.fixed = a_value.sign ? (fixed_t'(1) <<< 82) - shifted(lead, 19'(a_normal.exponent))
                                           : (fixed_t'(1) <<< 82) + shifted(lead, 19'(a_normal.exponent));
      end
      STEP_LOG_HALVE: begin
        step = x;
        if (x.fixed[81]) {step.scale, step.fixed} = {x.scale + 18'sd1, x.fixed >>> 1};   // (m from 1.5 on)
        step.notes[FLOW_KEPT] = log_row(step.fixed) == 9'd128 && step.scale == '0;
        if (immediate[FLOW_STEP_AT_ZERO]) step.scale = '0;
      end
      STEP_LOG_SUM:
        if (x.notes[FLOW_KEPT]) {step.scale, step.fixed} = {y.scale, y.fixed};
        else begin
          e_magnitude = x.scale < 0 ? -x.scale : x.scale;
          for (int i = 0; i < 17; i++) if (e_magnitude[i]) e_bits = 5'(i + 1);   // (|E| < 2^e_bits)
          log_sum = (100'(x.scale) <<< 82) + 100'(x.fixed) - (100'(1) <<< 82) + 100'(shifted(y.fixed, 19'(y.scale)));
          step.scale = 18'(e_bits);
          step.fixed = fixed_t'(log_sum >>> e_bits);
          step.notes[FLOW_EXACT] = y.fixed == '0;
        end
      STEP_EXP_SUM:
        if (x.notes[FLOW_K_ZERO]) step = y;
        else step.fixed = (x.fixed <<< 1) - (fixed_t'(1) <<< 82) + y.fixed;
      default: ;
    endcase
  end

  // TABLEX: the block RAMs' reads (the arctangent's 4096 rows, A_4096 = atan 1 beside them; the sine's and
  // cosine's 403), then their output registers
  // (each table's word read alone into its own register, as a block RAM reads, and marked so: packed with the
  // others, or in the whole design unmarked, the arctangent's, the sine's and the cosine's were made of LUTs)
  (* rom_style = "block" *) logic [13:0] reciprocal, log_reciprocal;
  (* rom_style = "block" *) logic [83:0] arctangent, sine, cosine, half_power, log_entry;
  typedef struct packed {
    flow_table_t        which;
    logic               at_one;
    logic [3:0]         notes;
    logic signed [17:0] scale;
  } table_read_t;
  logic [13:0] reciprocal_q, log_reciprocal_q;
  logic [83:0] arctangent_q, sine_q, cosine_q, half_power_q, log_entry_q;
  logic [10:0] power_row;                    // (the exponential's row: k + 512)
  assign power_row = 11'(power) + 11'd512;
  table_read_t table_read, table_reading, table_read_q;
  assign table_reading = '{flow_table_t'(immediate[2:0]), x.fixed[82],
                           flow_table_t'(immediate[2:0]) == FLOW_EXPONENTIAL ? 4'(power == '0) << FLOW_K_ZERO : x.notes,
                           flow_table_t'(immediate[2:0]) == FLOW_LOG ? x.scale : '0};
  if (PIPELINED) begin : g_table
    always_ff @(posedge clk) reciprocal <= RECIPROCAL_TABLE[x.fixed[81:69]];
    always_ff @(posedge clk) arctangent <= ARCTANGENT_TABLE[{1'b0, x.fixed[81:70]}];
    always_ff @(posedge clk) sine <= SINE_TABLE[point];
    always_ff @(posedge clk) cosine <= COSINE_TABLE[point];
    always_ff @(posedge clk) half_power <= EXPONENTIAL_TABLE[power_row];
    always_ff @(posedge clk) log_reciprocal <= LOG_RECIPROCAL_TABLE[log_row(x.fixed)];
    always_ff @(posedge clk) log_entry <= LOG_TABLE[log_row(x.fixed)];
    always_ff @(posedge clk) table_read <= table_reading;
    always_ff @(posedge clk)
      {reciprocal_q, arctangent_q, sine_q, cosine_q, half_power_q, log_reciprocal_q, log_entry_q, table_read_q}
        <= {reciprocal, arctangent, sine, cosine, half_power, log_reciprocal, log_entry, table_read};
  end else begin : g_table_now
    assign reciprocal = RECIPROCAL_TABLE[x.fixed[81:69]];
    assign arctangent = ARCTANGENT_TABLE[{1'b0, x.fixed[81:70]}];
    assign sine = SINE_TABLE[point];
    assign cosine = COSINE_TABLE[point];
    assign half_power = EXPONENTIAL_TABLE[power_row];
    assign log_reciprocal = LOG_RECIPROCAL_TABLE[log_row(x.fixed)];
    assign log_entry = LOG_TABLE[log_row(x.fixed)];
    assign table_read = table_reading;
    assign {reciprocal_q, arctangent_q, sine_q, cosine_q, half_power_q, log_reciprocal_q, log_entry_q, table_read_q}
      = {reciprocal, arctangent, sine, cosine, half_power, log_reciprocal, log_entry, table_read};
  end
  logic [83:0] table_entry;
  always_comb
    case (table_read_q.which)
      FLOW_RECIPROCAL:     table_entry = 84'(reciprocal_q) << 68;
      FLOW_ARCTANGENT:     table_entry = table_read_q.at_one ? ARCTANGENT_TABLE[4096] : arctangent_q;
      FLOW_TRIG_FIRST:     table_entry = table_read_q.notes[FLOW_USES_COSINE] ? cosine_q : sine_q;
      FLOW_TRIG_SECOND:    table_entry = table_read_q.notes[FLOW_USES_COSINE] ? sine_q : cosine_q;
      FLOW_EXPONENTIAL:    table_entry = half_power_q;
      FLOW_LOG_RECIPROCAL: table_entry = 84'(log_reciprocal_q) << 69;
      default:             table_entry = log_entry_q;     // (FLOW_LOG)
    endcase
  x87_word_t table_word;
  assign table_word = x87_word_t'(x87_scaled_t'{notes: table_read_q.notes, scale: table_read_q.scale,
                                                fixed: fixed_t'({2'b00, table_entry})});

  // ---- MULX ----
  function automatic fixed_t constant_of(input logic [3:0] which, input logic negated);
    logic [83:0] c;
    case (which)
      4'(FLOW_ONE):          c = 84'h40000_0000000000000000;
      4'(FLOW_ONE_HALF):     c = ONE_HALF;
      4'(FLOW_ONE_THIRD):    c = ONE_THIRD;
      4'(FLOW_ONE_FIFTH):    c = ONE_FIFTH;
      4'(FLOW_ONE_SIXTH):    c = ONE_SIXTH;
      4'(FLOW_ONE_24TH):     c = ONE_24TH;
      4'(FLOW_ONE_120TH):    c = ONE_120TH;
      4'(FLOW_ONE_720TH):    c = ONE_720TH;
      4'(FLOW_LN2):          c = LN2;
      4'(FLOW_HALF_PI):      c = HALF_PI_FIXED;
      4'(FLOW_TWO_OVER_PI):  c = 84'(HALF_PI_RECIPROCAL) << 10;   // (truncated: q from it, x/P's floor or one less)
      4'(FLOW_ONE_FOURTH):   c = ONE_FOURTH;
      4'(FLOW_ONE_SEVENTH):  c = ONE_SEVENTH;
      4'(FLOW_LOG2_E):       c = LOG2_E;
      default:               c = '0;
    endcase
    constant_of = negated ? -fixed_t'({2'b00, c}) : fixed_t'({2'b00, c});
  endfunction
  typedef struct packed {
    x87_shift_t         x;                 // |x| at the lsb 2^-65 (x from 2^-1 on: exact)
    fixed_t             unreduced;             // |x| at the lsb 2^-82, truncated (x below 2^-1: not reduced)
    logic               reduced, sign, cosine;
  } reduction_t;
  typedef struct packed {
    factor_t            f, g;              // the factors (REDUCEX's: q, P)
    logic signed [17:0] scale;
    logic [3:0]         notes;
    fixed_t             addend;
    reduction_t         reduction;         // (REDUCEX's)
  } formed_t;
  formed_t formed, formed_q;
  always_comb begin
    fixed_t second;
    second = immediate[FLOW_CONSTANT_B] ? constant_of(immediate[FLOW_B_WHICH +: 4], immediate[FLOW_B_NEGATED])
           : immediate[FLOW_COMPLEMENT] ? (fixed_t'(1) <<< 83) - fixed_t'(factor_t'(y.fixed[83:0])) : y.fixed;
    formed.f = factor_t'(x.fixed[83:0]);
    formed.g = factor_t'(second[83:0]);
    formed.scale = x.scale + (immediate[FLOW_CONSTANT_B] ? 18'sd0 : y.scale);
    if (immediate[FLOW_HALVED]) begin
      formed.f = formed.f >>> 1;
      formed.g = formed.g >>> 1;
      formed.scale = formed.scale + 18'sd2;
    end
    formed.notes = x.notes;
    formed.addend = immediate[FLOW_CONSTANT_ADDEND]
                  ? constant_of(immediate[FLOW_ADDEND_WHICH +: 4], immediate[FLOW_ADDEND_NEGATED]) : '0;
    formed.reduction.x = x87_shift_t'(a_normal.significand) <<< (a_normal.exponent + 18'sd2);
    formed.reduction.unreduced = a_normal.exponent + 18'sd19 >= 0
                           ? fixed_t'(a_normal.significand) <<< (a_normal.exponent + 18'sd19)
                           : fixed_t'(a_normal.significand) >>> -(a_normal.exponent + 18'sd19);
    formed.reduction.reduced = a_normal.exponent >= -18'sd1;
    formed.reduction.sign = a_value.sign;
    formed.reduction.cosine = immediate[FLOW_COSINE];
    if (operation == FLOW_REDUCEX) begin
      formed.f = factor_t'(y.fixed[83:0]);
      formed.g = factor_t'(HALF_PI);
      formed.addend = '0;
    end
  end
  // REDUCEX's two bounds, formed the clock the product is: x - P (the step down's r) and x - floor(P/2) - 1 (2r
  // > P where, less the product, it is not negative), so that the third clock's subtractions run side by side
  localparam x87_shift_t P = x87_shift_t'(HALF_PI);
  x87_shift_t x_down, x_half, x_down_qq, x_half_qq;
  assign x_down = formed_q.reduction.x - P;
  assign x_half = formed_q.reduction.x - (P >>> 1) - x87_shift_t'(1);
  logic signed [167:0] product, product_q;
  formed_t             formed_qq;
  if (PIPELINED) begin : g_multiply
    always_ff @(posedge clk) begin
      formed_q <= formed;
      product_q <= formed_q.f * formed_q.g;   // (the DSP cascade: its operands' flops, this one)
      formed_qq <= formed_q;
      {x_down_qq, x_half_qq} <= {x_down, x_half};
    end
  end else begin : g_multiply_now
    assign formed_q = formed;
    assign formed_qq = formed;
    assign product_q = formed.f * formed.g;
    assign {x_down_qq, x_half_qq} = {x_down, x_half};
  end
  assign product = product_q;
  x87_scaled_t multiplied;
  assign multiplied = '{notes: formed_qq.notes, scale: formed_qq.scale,
                        fixed: fixed_t'(product >>> 82) + formed_qq.addend};
  // REDUCEX: r = |x| - q P, one step down (2r > P: r - P, the quadrant one on), its magnitude and the notes (the
  // sine's quadrants 0 to 3 are sin r, cos r, -sin r, -cos r, the cosine's cos r, -sin r, -cos r, sin r; sin(-x)
  // = -sin x); each of r, r - P, their negations and 2r > P a subtraction with the product, side by side
  x87_scaled_t reduced;
  always_comb begin
    reduction_t         n;
    x87_shift_t         q_p, remainder, remainder_down, r, r_magnitude;
    logic               down;
    logic [1:0]         quadrant;
    logic               uses_cosine;
    n = formed_qq.reduction;
    q_p = x87_shift_t'(product);
    remainder = n.x - q_p;
    remainder_down = x_down_qq - q_p;
    down = !(x_half_qq - q_p < 0);
    r = down ? remainder_down : remainder;
    r_magnitude = down ? (remainder_down < 0 ? q_p - x_down_qq : remainder_down)
                       : (remainder < 0 ? q_p - n.x : remainder);
    quadrant = formed_qq.f[1:0] + 2'(down);
    if (!n.reduced) {r, quadrant} = '0;
    uses_cosine = n.cosine ? !quadrant[0] : quadrant[0];
    reduced = '0;
    reduced.notes[FLOW_USES_COSINE] = uses_cosine;
    reduced.notes[FLOW_NEGATE] = n.cosine ? quadrant[1] ^ quadrant[0] ^ (quadrant[0] && r < 0)
                                          : n.sign ^ quadrant[1] ^ (!quadrant[0] && r < 0);
    reduced.notes[FLOW_REDUCED] = n.reduced;
    reduced.fixed = !n.reduced ? n.unreduced : fixed_t'(r_magnitude) <<< 17;
  end

  // ---- FLOATX ----
  // normalize: |a| as a 128-bit significand (its bit 85 at 127: exponent 3 + scale, biased); round at 64 bits
  typedef struct packed {
    logic               special, zero, sign, inexact, quiet;
    x87_value_t         special_value;
    logic [127:0]       normalized;
    logic signed [17:0] exponent, unbounded;
    logic [1:0]         rounding;
    logic               overflow_masked, underflow_masked;
  } floated_t;
  floated_t floated, floated_q;
  logic [127:0] normalized;                // (inexact: a bit below it, past the 64 bits kept however it moved)
  always_comb begin
    floated.special = y.notes[FLOW_SPECIAL];
    floated.special_value = b.value;
    floated.zero = a_magnitude == '0;
    floated.sign = (x.fixed < 0) ^ (immediate[FLOW_NOTED_SIGN] && x.notes[FLOW_NEGATE]);
    floated.inexact = immediate[FLOW_INEXACT];
    floated.quiet = immediate[FLOW_QUIET_C1];
    floated.normalized = normalized | 128'(immediate[FLOW_INEXACT] && !(immediate[FLOW_NOTED_EXACT] && x.notes[FLOW_EXACT]));
    floated.rounding = rounding;
    floated.overflow_masked = overflow_masked;
    floated.underflow_masked = underflow_masked;
  end
  x87_normalize u_normalize (.value({a_magnitude, 42'd0}),
                             .top_exponent(18'sd16386 + x.scale), .bounded(underflow_masked),
                             .normalized(normalized), .exponent(floated.exponent),
                             .unbounded(floated.unbounded));
  if (PIPELINED) begin : g_float
    always_ff @(posedge clk) floated_q <= floated;
  end else begin : g_float_now
    assign floated_q = floated;
  end
  x87_value_t  rounded, rounded_q;
  x87_raised_t rounded_raised, rounded_raised_q;
  x87_round u_round (.sign(floated_q.sign), .normalized(floated_q.normalized), .exponent(floated_q.exponent),
                     .unbounded(floated_q.unbounded), .precision(2'd3), .rounding(floated_q.rounding),
                     .overflow_masked(floated_q.overflow_masked), .underflow_masked(floated_q.underflow_masked),
                     .result(rounded), .raised(rounded_raised));
  floated_t floated_qq;
  if (PIPELINED) begin : g_round
    always_ff @(posedge clk) begin
      rounded_q <= rounded;
      rounded_raised_q <= rounded_raised;
      floated_qq <= floated_q;
    end
  end else begin : g_round_now
    assign rounded_q = rounded;
    assign rounded_raised_q = rounded_raised;
    assign floated_qq = floated_q;
  end

  // ---- the long micro-ops' results, the third clock: TABLEX's, MULX's, FLOATX's or REDUCEX's ----
  logic floats, floats_q, floats_qq, reduces, reduces_q, reduces_qq, tables, tables_q, tables_qq;
  assign floats = operation == FLOW_FLOATX;
  assign reduces = operation == FLOW_REDUCEX;
  assign tables = operation == FLOW_TABLEX;
  if (PIPELINED) begin : g_which
    always_ff @(posedge clk)
      {floats_q, floats_qq, reduces_q, reduces_qq, tables_q, tables_qq} <= {floats, floats_q, reduces, reduces_q, tables, tables_q};
  end else begin : g_which_now
    assign {floats_q, floats_qq, reduces_q, reduces_qq, tables_q, tables_qq} = {floats, floats, reduces, reduces, tables, tables};
  end
  always_comb begin
    long_result = tables_qq ? table_word : x87_word_t'(reduces_qq ? reduced : multiplied);
    long_raised = '0;
    if (floats_qq) begin
      long_raised = floated_qq.special || floated_qq.zero ? '0 : rounded_raised_q;
      if (floated_qq.inexact && !floated_qq.special && !floated_qq.zero) begin
        long_raised.exceptions[X87_PE] = 1'b1;
        long_raised.exceptions[X87_UE] = rounded_raised_q.exceptions[X87_UE] || rounded_q.exponent == '0;
      end
      if (floated_qq.quiet) long_raised.round_up = 1'b0;
      long_result = x87_word(floated_qq.special ? floated_qq.special_value
                             : floated_qq.zero ? '0 : rounded_q);
    end
  end
endmodule
