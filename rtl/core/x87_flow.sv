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
//   TABLEX   the table the immediate names, indexed by a's bits, its entry at scale 0: FLOW_RECIPROCAL, the seed
//            of 1/a for a normalized a (its 13 bits below 2^0; RECIPROCAL_TABLE, x87_tables.svh); a block RAM
//            read as the micro-op executes, its word out in the write stage (read there: flow_table_word)
//   MULX     a's fixed point times b's, each factor its low 84 bits (to +-2), truncated to the lsb 2^-82; the
//            scales added. Its forms by the immediate: b as 2 - b (FLOW_COMPLEMENT: Goldschmidt's F), b a
//            constant (FLOW_CONSTANT_B), both factors halved (FLOW_HALVED: the product's scale 2 more, its value
//            kept), a constant added to the product (FLOW_CONSTANT_ADDEND); a constant from FLOW_CONSTANTS,
//            negated by its bit. Three clocks, the adder's: the forms, the product (two flops, a DSP cascade's
//            own), the sum.
//   FLOATX   a rounded to an x87 value at 64 bits by RC (x87_normalize.sv, x87_round.sv: PE, UE, OE, C1), or
//            b's value where b's note FLOW_SPECIAL is set (CLASS's word: a special operand's result); zero +0.
//            Three clocks: normalize, round, the choice.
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
  output x87_word_t     quick,              // ADDX, SHIFTX, NORMX, SELECTX: as they execute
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
  always_comb begin
    x87_scaled_t r;
    logic [85:0] magnitude;                   // (NORMX's: a's magnitude, its top bit)
    logic [6:0]  top;
    r = x;
    magnitude = x.fixed < 0 ? 86'(-x.fixed) : 86'(x.fixed);
    top = '0;
    for (int i = 0; i < 86; i++) if (magnitude[i]) top = 7'(i);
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
        if (magnitude != '0) begin
          magnitude = top >= 7'd82 ? magnitude >> (top - 7'd82) : magnitude << (7'd82 - top);
          r.fixed = x.fixed < 0 ? -fixed_t'(magnitude) : fixed_t'(magnitude);
          r.scale = immediate[FLOW_AT_ZERO] ? '0 : x.scale + 18'(signed'({1'b0, top})) - 18'sd82;
        end
      FLOW_SELECTX: if (x.notes[immediate[1:0]]) r = y;
      default: ;
    endcase
    quick = x87_word_t'(r);
  end

  // TABLEX: the block RAM's read
  logic [12:0] table_index;
  logic [13:0] table_entry;
  logic [3:0]  table_notes;
  assign table_index = x.fixed[81:69];
  if (PIPELINED) begin : g_table
    always_ff @(posedge clk) begin
      table_entry <= RECIPROCAL_TABLE[table_index];
      table_notes <= x.notes;
    end
  end else begin : g_table_now
    assign table_entry = RECIPROCAL_TABLE[table_index];
    assign table_notes = x.notes;
  end
  assign table_word = x87_word_t'(x87_scaled_t'{notes: table_notes, scale: '0, fixed: fixed_t'(table_entry) <<< 68});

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
    logic               special, zero, sign;
    x87_value_t         special_value;
    logic [127:0]       normalized;
    logic signed [17:0] exponent, unbounded;
    logic [1:0]         rounding;
    logic               overflow_masked, underflow_masked;
  } floated_t;
  floated_t floated, floated_q;
  always_comb begin
    logic [85:0] magnitude;
    magnitude = x.fixed < 0 ? 86'(-x.fixed) : 86'(x.fixed);
    floated.special = y.notes[FLOW_SPECIAL];
    floated.special_value = b.value;
    floated.zero = magnitude == '0;
    floated.sign = x.fixed < 0;
    floated.rounding = rounding;
    floated.overflow_masked = overflow_masked;
    floated.underflow_masked = underflow_masked;
  end
  x87_normalize u_normalize (.value({x.fixed < 0 ? 86'(-x.fixed) : 86'(x.fixed), 42'd0}),
                             .top_exponent(18'sd16386 + x.scale), .bounded(underflow_masked),
                             .normalized(floated.normalized), .exponent(floated.exponent),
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
      long_result = x87_word(floated_qq.special ? floated_qq.special_value
                             : floated_qq.zero ? '0 : rounded_q);
    end
  end
endmodule
