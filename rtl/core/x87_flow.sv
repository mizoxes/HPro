// x87_flow: the microcoded x87's fixed-point micro-ops (step4_plan.md M8b; docs/notes/m8_flows.md), in the
// x87 port beside the adder, the exponent unit and the multiplier, on x87 words as fixed points times a power of
// two (x87_scaled_t: notes, scale, fixed; the fixed point's lsb 2^-82). Each source and result is a word; a
// result keeps a's notes but where its operation says.
//   ADDX     a + b (immediate FLOW_SUBTRACTS: a - b), at their scale (the flow's: both alike); a zero a takes
//            b's scale (the sine's lead at k = 0)
//   SHIFTX   a at the scale the immediate's low 18 bits name, its value kept: shifted, truncated (0 past the
//            fixed point's bottom)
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
//            With FLOW_INEXACT, a is a truncation (a bit set below it: never exact), PE
//            raised always and UE with a denormal result, as the host's; with FLOW_NOTED_SIGN, a negated where its
//            note FLOW_NEGATE is set; with FLOW_QUIET_C1, its round-up not raised (FSINCOS's sine); with
//            FLOW_NOTED_EXACT, no bit below a where its note FLOW_EXACT is set (the logarithms' power of 2: PE still
//            raised, the host's). Three clocks:
//            normalize, round, the choice.
//   REDUCEX  the sine's and cosine's reduction, a an x87 value x (normal, below 2^63:
//            TRIG_CLASS's general operand) and b q, x/P's floor or one less (an integer at scale 82: MULX by 2/P,
//            SHIFTX), P pi/2 to 66 bits: r = |x| - q P (exact, its lsb 2^-65; q P in MULX's multiplier), one
//            step down to |r| <= P/2; a = |r| at scale 0, or |x| truncated there where x is below 2^-1 (q 0:
//            not reduced). Its notes, by the immediate's function (FLOW_COSINE): FLOW_USES_COSINE (the function
//            of a is the cosine: the sine's quadrant odd, the cosine's even), FLOW_NEGATE (the result's sign: x's,
//            the quadrant's, r's), FLOW_REDUCED. Three clocks, MULX's.
//   NORMX    (x87_flow_step.sv's) a normalized
// and the flows' own steps (STEP: x87_flow_step.sv). A micro-op runs in three clocks. The first analyses the
// operands (`analysis`: their classes and normal forms as x87 values, |a| and its top bit, FPATAN's order, the sine's
// and the exponential's k), as the one-clock micro-ops' results come (`quick`: ADDX, SHIFTX, SELECTX, the
// one-clock steps; TRIG_CLASS's `special`, the sequencer's branch); a long one (hpro_pkg's flow_long: NORMX,
// the long steps, TABLEX, MULX, FLOATX, REDUCEX) goes on, its operands held, and gives `long_result` two clocks
// after (the port's third execute stage). PIPELINED 0: every stage combinational (x87_flow.cpp's check).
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
  output x87_word_t     quick,              // the one-clock micro-ops' result, as they execute
  output logic          special,            // TRIG_CLASS's operand special, as it executes (the sequencer's branch)
  output x87_word_t     long_result,        // a long micro-op's, two clocks after (PIPELINED)
  output x87_raised_t   long_raised
);
  `include "x87_tables.svh"

  typedef x87_fixed_t fixed_t;
  typedef logic signed [83:0] factor_t;
  x87_scaled_t x, y;
  assign x = x87_scaled_t'(a);
  assign y = x87_scaled_t'(b);

  // ---- the first clock: the operands analysed ----
  // a value's order key: a supported value's magnitude orders as its exponent (0 read as 1), then its
  // significand (an unsupported one's order matters not: its class is a special's)
  function automatic logic [78:0] order_key(input x87_value_t v);
    order_key = {v.exponent == '0 ? 15'd1 : v.exponent, v.significand};
  endfunction
  x87_flow_analysis_t analysis;
  x87_value_t a_value;
  x87_class_t a_class;
  x87_normal_t a_normal;
  logic [85:0] a_magnitude;
  always_comb begin
    analysis.a_class = x87_class_of(a.value);
    analysis.b_class = x87_class_of(b.value);
    analysis.a_normal = x87_normal_of(a.value);
    analysis.b_normal = x87_normal_of(b.value);
    analysis.magnitude = x.fixed < 0 ? 86'(-x.fixed) : 86'(x.fixed);
    analysis.top = flow_top(analysis.magnitude);
    analysis.y_top = flow_top(86'(y.fixed));
    // |y| above |x| (an infinity above a finite value, a finite value above 0; two infinities equal: z 1); z 0
    // (a zero, one infinity)
    analysis.above = analysis.a_class.infinity ? !analysis.b_class.infinity
                   : analysis.b_class.infinity || analysis.a_class.zero ? 1'b0
                   : analysis.b_class.zero || order_key(a.value) > order_key(b.value);
    analysis.z_zero = analysis.a_class.zero || analysis.b_class.zero
                   || analysis.a_class.infinity != analysis.b_class.infinity;
    analysis.out_of_range = !analysis.a_class.nan && !analysis.a_class.infinity && !analysis.a_class.denormal
                         && !analysis.a_class.zero && analysis.a_normal.exponent >= 18'sd63;
    analysis.tiny = a.value.exponent != '0 && analysis.a_normal.exponent < -18'sd68;
    analysis.point = 9'((x.fixed + (fixed_t'(1) <<< 72)) >>> 73);
    analysis.power = 11'((x.fixed + (fixed_t'(1) <<< 72)) >>> 73);
  end
  assign {a_value, a_class, a_normal, a_magnitude} = {a.value, analysis.a_class, analysis.a_normal, analysis.magnitude};
  assign special = operation == FLOW_STEP && x87_step_t'(immediate[4:0]) == STEP_TRIG_CLASS
                && (a_class.unsupported || a_class.infinity || a_class.nan || a_class.zero || a_class.denormal
                    || analysis.tiny || analysis.out_of_range);

  // ---- the one-clock micro-ops ----
  x87_scaled_t quick_step;
  x87_raised_t quick_step_raised;          // (none: the class steps are long)
  x87_flow_step #(.LONG(1'b0)) u_quick_step (.operation, .immediate, .a, .b, .n(analysis), .underflow_masked,
                                             .step(quick_step), .raised(quick_step_raised));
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
        r.fixed = flow_shifted(x.fixed, 19'(x.scale) - 19'(signed'(immediate[17:0])));
      end
      FLOW_SELECTX: if (x.notes[immediate[1:0]]) r = y;
      FLOW_STEP: r = quick_step;
      default: ;
    endcase
    quick = x87_word_t'(r);
  end

  // ---- the long steps and NORMX: the operands held, their word computed the second clock ----
  typedef struct packed {
    x87_flow_t          operation;
    logic [31:0]        immediate;
    x87_word_t          a, b;
    x87_flow_analysis_t analysis;
    logic               underflow_masked;
  } held_t;
  held_t held, held_q;
  assign held = '{operation, immediate, a, b, analysis, underflow_masked};
  x87_scaled_t long_step, long_step_q;
  x87_raised_t long_step_raised, long_step_raised_q;
  if (PIPELINED) begin : g_held
    always_ff @(posedge clk) held_q <= held;
  end else begin : g_held_now
    assign held_q = held;
  end
  x87_flow_step #(.LONG(1'b1)) u_long_step (.operation(held_q.operation), .immediate(held_q.immediate),
                                            .a(held_q.a), .b(held_q.b), .n(held_q.analysis),
                                            .underflow_masked(held_q.underflow_masked), .step(long_step),
                                            .raised(long_step_raised));
  if (PIPELINED) begin : g_stepped
    always_ff @(posedge clk) {long_step_q, long_step_raised_q} <= {long_step, long_step_raised};
  end else begin : g_stepped_now
    assign {long_step_q, long_step_raised_q} = {long_step, long_step_raised};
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
  assign power_row = 11'(analysis.power) + 11'd512;
  table_read_t table_read, table_reading, table_read_q;
  assign table_reading = '{flow_table_t'(immediate[2:0]), x.fixed[82],
                           flow_table_t'(immediate[2:0]) == FLOW_EXPONENTIAL ? 4'(analysis.power == '0) << FLOW_K_ZERO : x.notes,
                           flow_table_t'(immediate[2:0]) == FLOW_LOG ? x.scale : '0};
  if (PIPELINED) begin : g_table
    always_ff @(posedge clk) reciprocal <= RECIPROCAL_TABLE[x.fixed[81:69]];
    always_ff @(posedge clk) arctangent <= ARCTANGENT_TABLE[{1'b0, x.fixed[81:70]}];
    always_ff @(posedge clk) sine <= SINE_TABLE[analysis.point];
    always_ff @(posedge clk) cosine <= COSINE_TABLE[analysis.point];
    always_ff @(posedge clk) half_power <= EXPONENTIAL_TABLE[power_row];
    always_ff @(posedge clk) log_reciprocal <= LOG_RECIPROCAL_TABLE[flow_log_row(x.fixed)];
    always_ff @(posedge clk) log_entry <= LOG_TABLE[flow_log_row(x.fixed)];
    always_ff @(posedge clk) table_read <= table_reading;
    always_ff @(posedge clk)
      {reciprocal_q, arctangent_q, sine_q, cosine_q, half_power_q, log_reciprocal_q, log_entry_q, table_read_q}
        <= {reciprocal, arctangent, sine, cosine, half_power, log_reciprocal, log_entry, table_read};
  end else begin : g_table_now
    assign reciprocal = RECIPROCAL_TABLE[x.fixed[81:69]];
    assign arctangent = ARCTANGENT_TABLE[{1'b0, x.fixed[81:70]}];
    assign sine = SINE_TABLE[analysis.point];
    assign cosine = COSINE_TABLE[analysis.point];
    assign half_power = EXPONENTIAL_TABLE[power_row];
    assign log_reciprocal = LOG_RECIPROCAL_TABLE[flow_log_row(x.fixed)];
    assign log_entry = LOG_TABLE[flow_log_row(x.fixed)];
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

  // ---- the long micro-ops' results, the third clock: a long step's or NORMX's, TABLEX's, MULX's, FLOATX's or
  // REDUCEX's ----
  logic floats, floats_q, floats_qq, reduces, reduces_q, reduces_qq, tables, tables_q, tables_qq;
  logic steps, steps_q, steps_qq;
  assign floats = operation == FLOW_FLOATX;
  assign reduces = operation == FLOW_REDUCEX;
  assign tables = operation == FLOW_TABLEX;
  assign steps = operation == FLOW_STEP || operation == FLOW_NORMX;
  if (PIPELINED) begin : g_which
    always_ff @(posedge clk)
      {floats_q, floats_qq, reduces_q, reduces_qq, tables_q, tables_qq, steps_q, steps_qq}
        <= {floats, floats_q, reduces, reduces_q, tables, tables_q, steps, steps_q};
  end else begin : g_which_now
    assign {floats_q, floats_qq, reduces_q, reduces_qq, tables_q, tables_qq, steps_q, steps_qq}
      = {floats, floats, reduces, reduces, tables, tables, steps, steps};
  end
  always_comb begin
    long_result = steps_qq ? x87_word_t'(long_step_q) : tables_qq ? table_word
                : x87_word_t'(reduces_qq ? reduced : multiplied);
    long_raised = steps_qq ? long_step_raised_q : '0;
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
