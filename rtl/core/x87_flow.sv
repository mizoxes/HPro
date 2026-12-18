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
//   TABLEX   the table the immediate names (flow_table_t), indexed by a's bits, its entry at scale 0, a's notes
//            kept: FLOW_RECIPROCAL, the seed of 1/a for a normalized a (its 13 bits below 2^0; RECIPROCAL_TABLE,
//            x87_tables.svh); FLOW_ARCTANGENT, A_k = atan(k/4096) for c = k/4096 (k in a's bits 82:70, to
//            4096; ARCTANGENT_TABLE). A block RAM read as the micro-op executes, its word out in the write stage
//            (read there: flow_table_word)
//   MULX     a's fixed point times b's, each factor its low 84 bits (to +-2), truncated to the lsb 2^-82; the
//            scales added. Its forms by the immediate: b as 2 - b (FLOW_COMPLEMENT: Goldschmidt's F), b a
//            constant (FLOW_CONSTANT_B), both factors halved (FLOW_HALVED: the product's scale 2 more, its value
//            kept), a constant added to the product (FLOW_CONSTANT_ADDEND); a constant from FLOW_CONSTANTS,
//            negated by its bit. Three clocks, the adder's: the forms, the product (two flops, a DSP cascade's
//            own), the sum.
//   FLOATX   a rounded to an x87 value at 64 bits by RC (x87_normalize.sv, x87_round.sv: PE, UE, OE, C1), or
//            b's value where b's note FLOW_SPECIAL is set (CLASS's word: a special operand's result); zero +0.
//            With FLOW_INEXACT, a is a truncation (a bit set below it: the transcendental unit's rounding), PE
//            raised always and UE with a denormal result, as the host's. Three clocks: normalize, round, the
//            choice.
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
// The one-clock micro-ops' result is `quick` as they execute; MULX's and FLOATX's `long_result` two clocks after
// (the port's third execute stage). PIPELINED 0: every stage combinational (x87_flow.cpp's check).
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
  output x87_raised_t   quick_raised,       // ... and the flags a step raises (ATAN_CLASS's)
  output x87_word_t     table_word,         // TABLEX: the clock after (PIPELINED: a block RAM's word)
  output x87_word_t     long_result,        // MULX, FLOATX: two clocks after (PIPELINED)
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
          r.fixed = x.fixed < 0 ? -fixed_t'(a_normalized) : fixed_t'(a_normalized);
          r.scale = immediate[FLOW_AT_ZERO] ? '0 : x.scale + 18'(signed'({1'b0, a_top})) - 18'sd82;
        end
      FLOW_SELECTX: if (x.notes[immediate[1:0]]) r = y;
      FLOW_STEP: r = step;
      default: ;
    endcase
    quick = x87_word_t'(r);
  end

  // ---- the flows' steps ----
  x87_value_t  atan_y, atan_x;
  x87_class_t  y_class, x_class;
  x87_normal_t y_normal, x_normal;
  assign atan_y = a.value;
  assign atan_x = b.value;
  assign y_class = x87_class_of(atan_y);
  assign x_class = x87_class_of(atan_x);
  assign y_normal = x87_normal_of(atan_y);
  assign x_normal = x87_normal_of(atan_x);
  always_comb begin
    logic               above, z_zero, swapped, x_negative, y_negative;
    x87_normal_t        smaller, larger;
    logic signed [17:0] d;
    logic [30:0]        estimate;
    logic [12:0]        k;
    logic [6:0]         den_top;
    fixed_t             base, lead;
    x87_value_t         special_result;
    step = '0;
    quick_raised = '0;
    {estimate, k, den_top, base, lead} = '0;
    special_result = X87_INDEFINITE;
    // the order (ATAN_P, ATAN_Q): |y| above |x| (an infinity above a finite value, a finite value above 0; two
    // infinities equal: z 1); z 0 (a zero, one infinity)
    above = y_class.infinity ? !x_class.infinity
          : x_class.infinity || y_class.zero ? 1'b0
          : x_class.zero || y_normal.exponent > x_normal.exponent
            || y_normal.exponent == x_normal.exponent && y_normal.significand > x_normal.significand;
    z_zero = y_class.zero || x_class.zero || y_class.infinity != x_class.infinity;
    smaller = above ? x_normal : y_normal;
    larger = above ? y_normal : x_normal;
    d = smaller.exponent - larger.exponent;
    // the octant (ATAN_BASE's: A_k's notes, ATAN_P's)
    {swapped, x_negative, y_negative} = {x.notes[FLOW_SWAPPED], x.notes[FLOW_X_NEGATIVE], x.notes[FLOW_Y_NEGATIVE]};
    if (operation == FLOW_STEP) case (x87_step_t'(immediate[3:0]))
      STEP_ATAN_CLASS: begin                 // (y 0 over x +0 or above, or y finite over +infinity: 0, y's sign)
        step.notes[FLOW_SPECIAL] = 1'b1;
        if (x_class.unsupported || y_class.unsupported) quick_raised.exceptions[X87_IE] = 1'b1;
        else if (x_class.nan || y_class.nan) begin
          quick_raised.exceptions[X87_IE] = x_class.signaling || y_class.signaling;
          special_result = x87_nan_result(atan_y, atan_x);
        end else if (y_class.zero && !atan_x.sign || x_class.infinity && !atan_x.sign && !y_class.infinity) begin
          special_result = '{atan_y.sign, 15'd0, 64'd0};
          quick_raised.exceptions[X87_DE] = x_class.denormal || y_class.denormal;
        end else begin
          step.notes[FLOW_SPECIAL] = 1'b0;
          quick_raised.exceptions[X87_DE] = x_class.denormal || y_class.denormal;
        end
        if (step.notes[FLOW_SPECIAL]) step.fixed = fixed_t'(special_result);   // (the word's value: its low 80)
      end
      STEP_ATAN_P: begin
        step.notes[FLOW_SWAPPED] = above;
        step.notes[FLOW_X_NEGATIVE] = atan_x.sign;
        step.notes[FLOW_Y_NEGATIVE] = atan_y.sign;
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
      default: ;
    endcase
  end

  // TABLEX: the block RAMs' reads (the arctangent's 4096 rows, A_4096 = atan 1 beside them)
  typedef struct packed {
    flow_table_t which;
    logic [13:0] reciprocal;
    logic [83:0] arctangent;
    logic        at_one;
    logic [3:0]  notes;
  } table_read_t;
  table_read_t table_read;
  if (PIPELINED) begin : g_table
    always_ff @(posedge clk)
      table_read <= '{flow_table_t'(immediate[1:0]), RECIPROCAL_TABLE[x.fixed[81:69]],
                      ARCTANGENT_TABLE[{1'b0, x.fixed[81:70]}], x.fixed[82], x.notes};
  end else begin : g_table_now
    assign table_read = '{flow_table_t'(immediate[1:0]), RECIPROCAL_TABLE[x.fixed[81:69]],
                          ARCTANGENT_TABLE[{1'b0, x.fixed[81:70]}], x.fixed[82], x.notes};
  end
  assign table_word = x87_word_t'(x87_scaled_t'{
    notes: table_read.notes, scale: '0,
    fixed: table_read.which == FLOW_ARCTANGENT
           ? fixed_t'({2'b00, table_read.at_one ? ARCTANGENT_TABLE[4096] : table_read.arctangent})
           : fixed_t'(table_read.reciprocal) <<< 68});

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
      default:               c = '0;
    endcase
    constant_of = negated ? -fixed_t'({2'b00, c}) : fixed_t'({2'b00, c});
  endfunction
  typedef struct packed {
    factor_t            f, g;              // the factors
    logic signed [17:0] scale;
    logic [3:0]         notes;
    fixed_t             addend;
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
  end
  logic signed [167:0] product, product_q;
  formed_t             formed_qq;
  if (PIPELINED) begin : g_multiply
    always_ff @(posedge clk) begin
      formed_q <= formed;
      product_q <= formed_q.f * formed_q.g;   // (the DSP cascade: its operands' flops, this one)
      formed_qq <= formed_q;
    end
  end else begin : g_multiply_now
    assign formed_q = formed;
    assign formed_qq = formed;
    assign product_q = formed.f * formed.g;
  end
  assign product = product_q;
  x87_scaled_t multiplied;
  assign multiplied = '{notes: formed_qq.notes, scale: formed_qq.scale,
                        fixed: fixed_t'(product >>> 82) + formed_qq.addend};

  // ---- FLOATX ----
  // normalize: |a| as a 128-bit significand (its bit 85 at 127: exponent 3 + scale, biased); round at 64 bits
  typedef struct packed {
    logic               special, zero, sign, inexact;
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
    floated.sign = x.fixed < 0;
    floated.inexact = immediate[FLOW_INEXACT];
    floated.normalized = normalized | 128'(immediate[FLOW_INEXACT]);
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

  // ---- the long micro-ops' results, the third clock: MULX's or FLOATX's ----
  logic floats, floats_q, floats_qq;
  assign floats = operation == FLOW_FLOATX;
  if (PIPELINED) begin : g_which
    always_ff @(posedge clk) {floats_q, floats_qq} <= {floats, floats_q};
  end else begin : g_which_now
    assign {floats_q, floats_qq} = {floats, floats};
  end
  always_comb begin
    long_result = x87_word_t'(multiplied);
    long_raised = '0;
    if (floats_qq) begin
      long_raised = floated_qq.special || floated_qq.zero ? '0 : rounded_raised_q;
      if (floated_qq.inexact && !floated_qq.special && !floated_qq.zero) begin
        long_raised.exceptions[X87_PE] = 1'b1;
        long_raised.exceptions[X87_UE] = rounded_raised_q.exceptions[X87_UE] || rounded_q.exponent == '0;
      end
      long_result = x87_word(floated_qq.special ? floated_qq.special_value
                             : floated_qq.zero ? '0 : rounded_q);
    end
  end
endmodule
