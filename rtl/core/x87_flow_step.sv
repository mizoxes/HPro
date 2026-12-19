// x87_flow_step: the microcoded x87's own steps (FLOW_STEP, the immediate's low five bits naming one:
// x87_step_t) and NORMX, for x87_flow.sv (step4_plan.md M8c; docs/notes/m8_flows.md). Combinational.
// x87_flow instances it twice: LONG 0, the one-clock steps, on the bypassed operands (`quick`); LONG 1, the
// long ones (hpro_pkg's flow_long_step: each reads an x87 value's class or normal form, normalizes, or shifts
// beside an add) and NORMX, on the operands held a clock, their word two clocks after they execute. Each
// instance gives its own alone (the others' words 0). The operands: a and b, as x87 values or as words (x and
// y), and n, their analysis (x87_flow's first clock: the classes, normal forms, |x| and its top).
//   NORMX   x's magnitude with its top bit at 2^0, its sign kept, its scale moved to keep its value; with
//           FLOW_AT_ZERO its scale 0 instead (the value then x's normalized significand); 0 stays 0
// FPATAN's steps (docs/notes/m8_flows.md's method; a and b its y and x, as x87 values, or
// the words named):
//   ATAN_CLASS  the special's value (FLOW_SPECIAL) or nothing; raises the instruction's IE and DE
//   ATAN_P      p 2^d, the smaller significand (|y| and |x| ordered), at scale 0 where d >= -18 (exact), else at
//               scale d; 0 where z is 0; its notes the octant (FLOW_SWAPPED, FLOW_X_NEGATIVE, FLOW_Y_NEGATIVE)
//   ATAN_Q      q, the larger significand, at scale 0
//   ATAN_K      (p, q's seed) c = k/4096: p's top 17 bits times the seed, to 4096; 0 where p's scale is not 0
//   ATAN_NUM    (p, c q) p - c q at scale 0; p itself where c q is 0
//   ATAN_DEN    (den = q + c p, in [1, 4) at scale 0) den normalized: halved from 2 on (NORMX's, in one clock)
//   ATAN_NORM   (num, den) num's magnitude normalized, at scale num's less den's top (w = N3 2^scale); its note
//               FLOW_W_NEGATIVE
//   ATAN_BASE   (A_k) the octant's base with y's sign; its notes FLOW_TAKEN (the lead taken from it) and
//               FLOW_ALONE (k 0 in the first octant: no base)
//   ATAN_DONE   (base, lead) the base plus or less the lead moved to scale 0; alone, plus or less the lead itself
// The sine's and cosine's steps (a the operand x, as an x87 value, or the words named):
//   TRIG_CLASS  the instruction's result if x is special (a zero, a denormal, x below 2^-68, a NaN, an infinity,
//               an unsupported encoding, x from 2^63 on: x87_flow's `special`, the sequencer's branch), as an x87
//               value, else x itself (x from 2^63 on: x itself, `unchanged` with C2); raises the special's IE, DE,
//               UE, PE, as the host's specials (UM: a denormal's sine wrapped)
//   TRIG_X      |x| as a word: its significand at scale x's exponent
//   TRIG_T      (a) t = a - k/512 at scale 0, k = a rounded to 2^-9
//   TRIG_LEAD   (a, |x|) the lead: t; at k = 0 a normalized where reduced, else |x| (each exact); negated where
//               a's note FLOW_USES_COSINE is set (the cosine's -S lead)
// FPTAN's step (its division N / D, the sine's sum over the cosine's, D normalized at scale 0 by NORMX):
//   TAN_NORM    (N, D) N's magnitude normalized, at scale N's less D's and N's top less D's (N / D = N3 2^scale);
//               its note FLOW_NEGATE the two's FLOW_NEGATE together (tan x's sign)
// F2XM1's steps (docs/notes/m8_flows.md's method: x = k/512 + t, 2^x - 1 = 2H - 1 + G V; a the operand x, as an x87
// value, or the words named):
//   EXP_CLASS   the special's value (FLOW_SPECIAL) or nothing: an unsupported encoding the indefinite (IE), a NaN
//               quiet (an SNaN's IE), a zero or +infinity itself, -infinity -1, |x| 1 or past x itself but -1's
//               -1/2 (PE, the host's); raises a denormal's DE
//   EXP_FIX     x at scale 0, its fixed point (floor)
//   LEAD        x's significand with x's sign, at scale x's exponent (k 0's G is it times ln 2)
//   EXP_T       (x fixed) t = x - k/512 at scale 0, k = x rounded to 2^-9
//   EXP_SUM     (H, G V) 2H - 1 + G V at scale 0 (G V at scale 0); where H's note FLOW_K_ZERO is set, G V itself
// The logarithms' steps (docs/notes/m8_flows.md's method: the argument 2^E m', m' in [0.75, 1.5), z = m' R_k - 1
// exact, log2 = E + T_k + log2 e z (1 - z/2 + ...); a and b FYL2X's y and x, as x87 values, or the words named;
// the immediate's FLOW_PLUS_ONE FYL2XP1's 1 + x):
//   LOG_CLASS     the special's value (FLOW_SPECIAL) or nothing, as the host's: an unsupported encoding or 0
//                 times infinity the indefinite (IE), a NaN the arithmetic's, the log of a negative number IE,
//                 FYL2X's log2 0 infinite (ZE), FYL2XP1's x from -1 down x itself (PE), a log or y 0 or
//                 infinite their product; raises a denormal's DE
//   LOG_ARGUMENT  (x) the argument: FYL2X's |x|'s significand at x's exponent, FYL2XP1's 1 + x (x from 2^64 on: x;
//                 below 1 at scale 0, x truncated); its note FLOW_SMALL FYL2XP1's x below 2^-10 (its lead z's)
//   LOG_HALVE     (m, normalized) m' (m from 1.5 on halved, its scale E one more), or with FLOW_STEP_AT_ZERO at scale
//                 0; its note FLOW_KEPT where k and E are 0 (z's lead normalized: the log near 0)
//   LOG_SUM       (1 + T_k at E, the series) E + T_k + the series (at its scale), at the scale of E's bits (the
//                 log below 2 to it), its note FLOW_EXACT where the series is 0; the series itself where FLOW_KEPT
module x87_flow_step
  import hpro_pkg::*;
#(
  parameter bit LONG = 1'b0
) (
  input  x87_flow_t          operation,
  input  logic [31:0]        immediate,
  input  x87_word_t          a,
  input  x87_word_t          b,
  input  x87_flow_analysis_t n,
  input  logic               underflow_masked,  // (TRIG_CLASS's: UM unmasked, a denormal's sine wrapped)
  output x87_scaled_t        step,
  output x87_raised_t        raised             // the class steps' flags
);
  `include "x87_tables.svh"

  typedef x87_fixed_t fixed_t;
  x87_scaled_t x, y;
  assign x = x87_scaled_t'(a);
  assign y = x87_scaled_t'(b);
  x87_value_t  a_value, b_value;
  x87_class_t  a_class, b_class;
  x87_normal_t a_normal, b_normal;
  assign {a_value, b_value} = {a.value, b.value};
  assign {a_class, b_class, a_normal, b_normal} = {n.a_class, n.b_class, n.a_normal, n.b_normal};
  // a step this instance gives (a constant: each arm below guarded by it, so the other instance's arms are not
  // built here)
  function automatic logic ours(input x87_step_t s);
    ours = flow_long_step(s) == LONG;
  endfunction
  // |x| with its top at 2^0 (ATAN_NORM, TAN_NORM, TRIG_LEAD)
  logic [85:0] a_normalized;
  assign a_normalized = n.top >= 7'd82 ? n.magnitude >> (n.top - 7'd82) : n.magnitude << (7'd82 - n.top);
  // NORMX's x moved as |x| to its one, its sign kept, without negating the moved magnitude: x shifted left
  // exactly; right (|x| at 2 or above: one to three places) rounded toward 0 as |x| is, x's floor and one on
  // where a negative x's bits shifted out are not all 0 (each right shift beside the normalization)
  fixed_t x_at_one;
  always_comb begin
    x_at_one = x.fixed <<< (7'd82 - n.top);
    for (int s = 1; s <= 3; s++)
      if (n.top == 7'(82 + s))
        x_at_one = (x.fixed >>> s) + fixed_t'(x.fixed < 0 && (x.fixed & ((fixed_t'(1) <<< s) - 1)) != '0);
  end
  always_comb begin
    logic               swapped, x_negative, y_negative;
    x87_normal_t        smaller, larger;
    logic signed [17:0] d;
    logic [30:0]        estimate;
    logic [12:0]        k;
    fixed_t             base, lead;
    x87_value_t         special_result;
    logic               plus_one, log_negative, log_infinite, log_zero;
    logic signed [99:0] log_sum;              // (E + T_k + the series: E to +-16446)
    logic [17:0]        e_magnitude;
    logic [4:0]         e_bits;
    step = '0;
    raised = '0;
    {estimate, k, base, lead, log_sum, e_magnitude, e_bits} = '0;
    special_result = X87_INDEFINITE;
    // FPATAN's order (the analysis's: |y| above |x|)
    smaller = n.above ? b_normal : a_normal;
    larger = n.above ? a_normal : b_normal;
    d = n.above ? b_normal.exponent - a_normal.exponent : a_normal.exponent - b_normal.exponent;   // (smaller's less
                                                                                                    // larger's)
    // the octant (ATAN_BASE's: A_k's notes, ATAN_P's)
    {swapped, x_negative, y_negative} = {x.notes[FLOW_SWAPPED], x.notes[FLOW_X_NEGATIVE], x.notes[FLOW_Y_NEGATIVE]};
    // the logarithm's x (b): its log below 0, infinite, 0
    plus_one = immediate[FLOW_PLUS_ONE];
    log_negative = plus_one ? b_value.sign : b_value.exponent < 15'h3FFF;
    log_infinite = b_class.infinity || !plus_one && b_class.zero;
    log_zero = plus_one ? b_class.zero : b_value == X87_ONE;
    if (LONG && operation == FLOW_NORMX) begin
      step = x;
      if (n.magnitude != '0) begin
        step.fixed = x_at_one;
        step.scale = immediate[FLOW_AT_ZERO] ? '0 : x.scale + 18'(signed'({1'b0, n.top})) - 18'sd82;
      end
    end else if (operation == FLOW_STEP) case (x87_step_t'(immediate[4:0]))
      STEP_ATAN_CLASS: if (ours(STEP_ATAN_CLASS)) begin   // (y 0 over x +0 or above, or y finite over +infinity: 0,
                                                          // y's sign)
        step.notes[FLOW_SPECIAL] = 1'b1;
        if (b_class.unsupported || a_class.unsupported) raised.exceptions[X87_IE] = 1'b1;
        else if (b_class.nan || a_class.nan) begin
          raised.exceptions[X87_IE] = b_class.signaling || a_class.signaling;
          special_result = x87_nan_result(a_value, b_value);
        end else if (a_class.zero && !b_value.sign || b_class.infinity && !b_value.sign && !a_class.infinity) begin
          special_result = '{a_value.sign, 15'd0, 64'd0};
          raised.exceptions[X87_DE] = b_class.denormal || a_class.denormal;
        end else begin
          step.notes[FLOW_SPECIAL] = 1'b0;
          raised.exceptions[X87_DE] = b_class.denormal || a_class.denormal;
        end
        if (step.notes[FLOW_SPECIAL]) step.fixed = fixed_t'(special_result);   // (the word's value: its low 80)
      end
      STEP_ATAN_P: if (ours(STEP_ATAN_P)) begin
        step.notes[FLOW_SWAPPED] = n.above;
        step.notes[FLOW_X_NEGATIVE] = b_value.sign;
        step.notes[FLOW_Y_NEGATIVE] = a_value.sign;
        step.fixed = fixed_t'(86'(smaller.significand) << 19);
        if (n.z_zero) step.fixed = '0;
        else if (d >= -18'sd18) step.fixed = step.fixed >>> -d;
        else step.scale = d;
      end
      STEP_ATAN_Q: if (ours(STEP_ATAN_Q)) step.fixed = fixed_t'(86'(larger.significand) << 19);
      STEP_ATAN_K: if (ours(STEP_ATAN_K)) begin
        estimate = 31'(x.fixed[82:66]) * 31'(y.fixed[81:68]);
        k = x.scale != '0 ? '0 : estimate[30:18] > 13'd4096 ? 13'd4096 : estimate[30:18];
        step.notes = x.notes;
        step.fixed = fixed_t'(k) <<< 70;
      end
      STEP_ATAN_NUM: if (ours(STEP_ATAN_NUM)) begin
        step = x;
        if (y.fixed != '0) {step.scale, step.fixed} = {18'sd0, x.fixed - y.fixed};
      end
      STEP_ATAN_NORM: if (ours(STEP_ATAN_NORM)) begin
        step.notes[FLOW_W_NEGATIVE] = x.fixed < 0;
        step.fixed = fixed_t'(a_normalized);
        step.scale = x.scale + 18'(signed'({1'b0, n.top})) - 18'(signed'({1'b0, n.y_top}));
      end
      STEP_ATAN_DEN: if (ours(STEP_ATAN_DEN)) begin                   // (den = q + c p: q in [1, 2), c p in [0, 2))
        step = x;
        if (x.fixed[83]) step.fixed = x.fixed >>> 1;
      end
      STEP_ATAN_BASE: if (ours(STEP_ATAN_BASE)) begin
        base = !swapped && !x_negative ? x.fixed : swapped && !x_negative ? fixed_t'(HALF_PI_FIXED) - x.fixed
             : !swapped ? fixed_t'(HALF_PI_FIXED) + fixed_t'(HALF_PI_FIXED) - x.fixed : fixed_t'(HALF_PI_FIXED) + x.fixed;
        step.fixed = y_negative ? -base : base;
        step.notes[FLOW_TAKEN] = y_negative ^ (swapped != x_negative);
        step.notes[FLOW_ALONE] = x.fixed == '0 && !swapped && !x_negative;
      end
      STEP_ATAN_DONE: if (ours(STEP_ATAN_DONE)) begin                  // (w's scale above 0: none)
        lead = x.notes[FLOW_ALONE] ? y.fixed : y.scale > 0 ? '0 : flow_shifted(y.fixed, 19'(y.scale));
        base = x.notes[FLOW_ALONE] ? '0 : x.fixed;
        step.fixed = x.notes[FLOW_TAKEN] ^ y.notes[FLOW_W_NEGATIVE] ? base - lead : base + lead;
        step.scale = x.notes[FLOW_ALONE] ? y.scale : '0;
      end
      STEP_TRIG_CLASS: if (ours(STEP_TRIG_CLASS)) begin
        special_result = a_value;
        if (a_class.unsupported || a_class.infinity) begin
          raised.exceptions[X87_IE] = 1'b1;
          special_result = X87_INDEFINITE;
        end else if (a_class.nan) begin
          raised.exceptions[X87_IE] = a_class.signaling;
          special_result.significand[62] = 1'b1;
        end else if (a_class.zero) begin
          if (immediate[FLOW_COSINE]) special_result = X87_ONE;
        end else if (a_class.denormal || n.tiny) begin
          raised.exceptions[X87_DE] = a_class.denormal;
          raised.exceptions[X87_PE] = 1'b1;
          if (immediate[FLOW_COSINE]) special_result = X87_ONE;
          else if (a_class.denormal && a_value.significand[63]) special_result.exponent = 15'd1;
          else if (a_class.denormal) begin                // (UE unmasked: normalized, its exponent moved by 24576)
            raised.exceptions[X87_UE] = 1'b1;
            if (!underflow_masked)
              special_result = '{a_value.sign, 15'(a_normal.exponent + 18'sd16383 + 18'sd24576), a_normal.significand};
          end
        end else if (n.out_of_range) begin
          raised.unchanged = 1'b1;
          raised.condition[2] = 1'b1;               // C2 ({C3, C2, C1, C0})
        end
        step = x87_scaled_t'(x87_word(special_result));
      end
      STEP_TRIG_X: if (ours(STEP_TRIG_X))
        {step.scale, step.fixed} = {a_normal.exponent, fixed_t'(86'(a_normal.significand) << 19)};
      STEP_TAN_NORM: if (ours(STEP_TAN_NORM)) begin
        step.notes[FLOW_NEGATE] = x.notes[FLOW_NEGATE] ^ y.notes[FLOW_NEGATE];
        step.fixed = fixed_t'(a_normalized);
        step.scale = x.scale - y.scale + 18'(signed'({1'b0, n.top})) - 18'(signed'({1'b0, n.y_top}));
      end
      STEP_TRIG_T: if (ours(STEP_TRIG_T)) begin
        step = x;
        {step.scale, step.fixed} = {18'sd0, x.fixed - (fixed_t'(n.point) <<< 73)};
      end
      STEP_TRIG_LEAD: if (ours(STEP_TRIG_LEAD)) begin
        step = x;
        if (n.point != '0) {step.scale, step.fixed} = {18'sd0, x.fixed - (fixed_t'(n.point) <<< 73)};
        else if (x.notes[FLOW_REDUCED])
          {step.scale, step.fixed} = {18'(signed'({1'b0, n.top})) - 18'sd82, fixed_t'(a_normalized)};
        else {step.scale, step.fixed} = {y.scale, y.fixed};
        if (x.notes[FLOW_USES_COSINE]) step.fixed = -step.fixed;
      end
      STEP_EXP_CLASS: if (ours(STEP_EXP_CLASS)) begin
        step.notes[FLOW_SPECIAL] = 1'b1;
        special_result = a_value;
        if (a_class.unsupported) begin
          raised.exceptions[X87_IE] = 1'b1;
          special_result = X87_INDEFINITE;
        end else if (a_class.nan) begin
          raised.exceptions[X87_IE] = a_class.signaling;
          special_result.significand[62] = 1'b1;
        end else if (a_class.infinity) begin
          if (a_value.sign) special_result = '{1'b1, 15'h3FFF, 64'h8000_0000_0000_0000};   // (-1)
        end else if (a_value.exponent >= 15'h3FFF) begin               // (|x| 1 or past: PE, the host's)
          raised.exceptions[X87_PE] = 1'b1;
          if (a_value.sign && a_value.exponent == 15'h3FFF && a_value.significand == 64'h8000_0000_0000_0000)
            special_result = '{1'b1, 15'h3FFE, 64'h8000_0000_0000_0000};   // (-1's: 2^-1 - 1)
        end else if (!a_class.zero) begin
          step.notes[FLOW_SPECIAL] = 1'b0;
          raised.exceptions[X87_DE] = a_class.denormal;
        end
        if (step.notes[FLOW_SPECIAL]) step.fixed = fixed_t'(special_result);   // (the word's value: its low 80)
      end
      STEP_EXP_FIX: if (ours(STEP_EXP_FIX)) begin
        lead = fixed_t'(86'(a_normal.significand) << 19);
        step.fixed = flow_shifted(a_value.sign ? -lead : lead, 19'(a_normal.exponent));
      end
      STEP_LEAD: if (ours(STEP_LEAD)) begin
        lead = fixed_t'(86'(a_normal.significand) << 19);
        {step.scale, step.fixed} = {a_normal.exponent, a_value.sign ? -lead : lead};
      end
      STEP_EXP_T: if (ours(STEP_EXP_T)) step.fixed = x.fixed - (fixed_t'(n.power) <<< 73);
      STEP_LOG_CLASS: if (ours(STEP_LOG_CLASS)) begin                  // (a y, b x)
        step.notes[FLOW_SPECIAL] = 1'b1;
        if (b_class.unsupported || a_class.unsupported) raised.exceptions[X87_IE] = 1'b1;
        else if (b_class.nan || a_class.nan) begin
          raised.exceptions[X87_IE] = b_class.signaling || a_class.signaling;
          special_result = x87_nan_result(a_value, b_value);
        end else if (b_value.sign && (plus_one ? b_class.infinity : !b_class.zero)   // the log of a negative number
                     || log_infinite && a_class.zero || log_zero && a_class.infinity)   // 0 times infinity
          raised.exceptions[X87_IE] = 1'b1;
        else if (plus_one && b_value.sign && b_value.exponent >= 15'h3FFF) begin   // FYL2XP1's x from -1 down
          if (a_class.zero || a_class.infinity) special_result = '{!a_value.sign, a_value.exponent, a_value.significand};
          else begin
            special_result = b_value;
            raised.exceptions[X87_PE] = 1'b1;
            raised.exceptions[X87_DE] = a_class.denormal;
          end
        end else if (log_infinite || log_zero || a_class.zero || a_class.infinity) begin
          special_result = '{a_value.sign ^ log_negative, log_infinite || a_class.infinity ? 15'h7FFF : 15'd0,
                             log_infinite || a_class.infinity ? 64'h8000_0000_0000_0000 : 64'd0};
          raised.exceptions[X87_ZE] = !plus_one && b_class.zero && !a_class.infinity;   // (log2 0)
          raised.exceptions[X87_DE] = !raised.exceptions[X87_ZE] && (b_class.denormal || a_class.denormal);
        end else begin
          step.notes[FLOW_SPECIAL] = 1'b0;
          raised.exceptions[X87_DE] = b_class.denormal || a_class.denormal;
        end
        if (step.notes[FLOW_SPECIAL]) step.fixed = fixed_t'(special_result);   // (the word's value: its low 80)
      end
      STEP_LOG_ARGUMENT: if (ours(STEP_LOG_ARGUMENT)) begin               // (a x)
        lead = fixed_t'(86'(a_normal.significand) << 19);   // (in [1, 2))
        step.notes[FLOW_SMALL] = plus_one && a_normal.exponent < -18'sd10;
        if (!plus_one || a_normal.exponent >= 18'sd0) begin
          step.scale = a_normal.exponent;
          step.fixed = lead;
          if (plus_one && a_normal.exponent < 18'sd64) step.fixed = lead + flow_shifted(fixed_t'(1) <<< 82,
                                                                                    -19'(a_normal.exponent));
        end else step.fixed = a_value.sign ? (fixed_t'(1) <<< 82) - flow_shifted(lead, 19'(a_normal.exponent))
                                           : (fixed_t'(1) <<< 82) + flow_shifted(lead, 19'(a_normal.exponent));
      end
      STEP_LOG_HALVE: if (ours(STEP_LOG_HALVE)) begin
        step = x;
        if (x.fixed[81]) {step.scale, step.fixed} = {x.scale + 18'sd1, x.fixed >>> 1};   // (m from 1.5 on)
        step.notes[FLOW_KEPT] = flow_log_row(step.fixed) == 9'd128 && step.scale == '0;
        if (immediate[FLOW_STEP_AT_ZERO]) step.scale = '0;
      end
      STEP_LOG_SUM: if (ours(STEP_LOG_SUM))
        if (x.notes[FLOW_KEPT]) {step.scale, step.fixed} = {y.scale, y.fixed};
        else begin
          e_magnitude = x.scale < 0 ? -x.scale : x.scale;
          for (int i = 0; i < 17; i++) if (e_magnitude[i]) e_bits = 5'(i + 1);   // (|E| < 2^e_bits)
          log_sum = (100'(x.scale) <<< 82) + 100'(x.fixed) - (100'(1) <<< 82)
                  + 100'(flow_shifted(y.fixed, 19'(y.scale)));
          step.scale = 18'(e_bits);
          step.fixed = fixed_t'(log_sum >>> e_bits);
          step.notes[FLOW_EXACT] = y.fixed == '0;
        end
      STEP_EXP_SUM: if (ours(STEP_EXP_SUM))
        if (x.notes[FLOW_K_ZERO]) step = y;
        else step.fixed = (x.fixed <<< 1) - (fixed_t'(1) <<< 82) + y.fixed;
      default: ;
    endcase
  end
endmodule
