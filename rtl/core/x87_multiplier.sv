// x87_multiplier: the x87's multiply (step4_plan.md M5b4), a × b in the
// register format, as the host's x87 does (its flags, and with OE or UE
// unmasked the wrapped result: x87_multiplier.cpp checks it against the
// host). Five stages, a clock each in the x87 port (PIPELINED; else
// combinational, for that check):
//   unpack     the classes: an unsupported encoding or an SNaN raises IE; a
//              NaN is the result (as the adder's: the larger significand,
//              quieted); zero times infinity is the indefinite (IE); else
//              infinity or zero, of the signs' difference, is (DE if the
//              other is a denormal); a denormal or pseudo-denormal operand
//              raises DE and counts at exponent 1;
//   multiply   the significands' 128-bit product, over two clocks (the
//              second a flop a DSP cascade takes in);
//   normalize  the product's leading zeros shifted out as far as exponent 1
//              allows, or a product below it shifted right to exponent 1
//              (x87_normalize.sv);
//   round      at the precision control's last bit by RC (x87_round.sv:
//              C1 the round-up, overflow, tininess after rounding).
module x87_multiplier
  import hpro_pkg::*;
#(
  parameter bit PIPELINED = 1'b1
) (
  input  logic        clk,                 // (PIPELINED: the stages' flops)
  input  x87_value_t  a,
  input  x87_value_t  b,
  input  logic        denormal_operand,    // a memory operand was a denormal in its format (DE, as a denormal's)
  input  logic [1:0]  precision,           // the control word's PC: 0 24 bits, 2 53, 3 64 (1 reserved: 64)
  input  logic [1:0]  rounding,            // ... and RC
  input  logic        overflow_masked,     // ... and OM, UM (unmasked: the wrapped result, x87_round.sv)
  input  logic        underflow_masked,
  output x87_value_t  result,              // (PIPELINED: four clocks after its operands)
  output x87_raised_t raised
);
  localparam x87_value_t INDEFINITE = '{1'b1, 15'h7FFF, 64'hC000_0000_0000_0000};

  // ---- unpack ----
  typedef struct packed {
    logic zero, denormal, infinity, nan, signaling, unsupported;
  } class_t;
  function automatic class_t class_of(input x87_value_t v);
    logic integer_bit, top, ones;
    integer_bit = v.significand[63];
    top = v.exponent == 15'h7FFF;
    ones = v.significand[62:0] != '0;
    class_of.zero = v.exponent == '0 && v.significand == '0;
    class_of.denormal = v.exponent == '0 && v.significand != '0;   // (a pseudo-denormal too: its integer bit 1)
    class_of.infinity = top && integer_bit && !ones;
    class_of.nan = top && integer_bit && ones;
    class_of.signaling = class_of.nan && !v.significand[62];
    class_of.unsupported = !integer_bit && v.exponent != '0;       // an unnormal, a pseudo-NaN or -infinity
  endfunction
  // what the next stages take: a special operand's result, decided here; else the significands and the
  // exponent of the product's top bit (bit 127: the significands' integer bits are at 63, so their product's
  // is at 126), unbiased-and-biased: the exponent field it would have, which may be below 1 or past 7FFEh
  typedef struct packed {
    logic               special;
    x87_value_t         special_result;
    x87_raised_t        special_raised;
    logic               denormal;          // an operand is a denormal (DE)
    logic               sign;
    logic signed [17:0] top_exponent;
    logic [63:0]        x, y;
    logic [1:0]         precision, rounding;
    logic               overflow_masked, underflow_masked;
  } unpacked_t;
  unpacked_t unpacked, unpacked_q;
  always_comb begin
    class_t a_class, b_class;
    a_class = class_of(a);
    b_class = class_of(b);
    unpacked.sign = a.sign ^ b.sign;
    unpacked.top_exponent = 18'(a.exponent == '0 ? 15'd1 : a.exponent) + 18'(b.exponent == '0 ? 15'd1 : b.exponent)
                          - 18'sd16382;
    unpacked.x = a.significand;
    unpacked.y = b.significand;
    unpacked.denormal = a_class.denormal || b_class.denormal || denormal_operand;
    unpacked.precision = precision;
    unpacked.rounding = rounding;
    unpacked.overflow_masked = overflow_masked;
    unpacked.underflow_masked = underflow_masked;
    unpacked.special = 1'b1;
    unpacked.special_raised = '0;
    if (a_class.unsupported || b_class.unsupported) begin
      unpacked.special_result = INDEFINITE;
      unpacked.special_raised.exceptions[X87_IE] = 1'b1;
    end else if (a_class.nan || b_class.nan) begin
      unpacked.special_result = !b_class.nan || a_class.nan && {a.significand[62:0], !a.sign} >= {b.significand[62:0], !b.sign}
                              ? a : b;
      unpacked.special_result.significand[62] = 1'b1;
      unpacked.special_raised.exceptions[X87_IE] = a_class.signaling || b_class.signaling;
    end else if (a_class.infinity && b_class.zero || a_class.zero && b_class.infinity) begin
      unpacked.special_result = INDEFINITE;
      unpacked.special_raised.exceptions[X87_IE] = 1'b1;
    end else if (a_class.infinity || b_class.infinity) begin
      unpacked.special_result = '{unpacked.sign, 15'h7FFF, 64'h8000_0000_0000_0000};
      unpacked.special_raised.exceptions[X87_DE] = unpacked.denormal;
    end else if (a_class.zero || b_class.zero) begin
      unpacked.special_result = '{unpacked.sign, 15'd0, 64'd0};
      unpacked.special_raised.exceptions[X87_DE] = unpacked.denormal;
    end else begin
      unpacked.special = 1'b0;
      unpacked.special_result = INDEFINITE;
    end
  end

  // ---- multiply: two clocks ----
  typedef struct packed {
    unpacked_t    unpacked;
    logic [127:0] product;
  } multiplied_t;
  multiplied_t multiplied, multiplied_q, product_q;
  assign multiplied.unpacked = unpacked_q;
  assign multiplied.product = 128'(unpacked_q.x) * 128'(unpacked_q.y);

  // ---- normalize: the top bit to 127, the exponent no lower than 1 (x87_normalize.sv) ----
  typedef struct packed {
    unpacked_t          unpacked;
    logic [127:0]       normalized;
    logic signed [17:0] exponent, unbounded;
  } normalized_t;
  normalized_t normalized, normalized_q;
  assign normalized.unpacked = product_q.unpacked;
  x87_normalize u_normalize (.value(product_q.product), .top_exponent(product_q.unpacked.top_exponent),
                             .bounded(product_q.unpacked.underflow_masked),
                             .normalized(normalized.normalized), .exponent(normalized.exponent),
                             .unbounded(normalized.unbounded));

  // ---- round (x87_round.sv): DE beside, a special operand's result instead ----
  unpacked_t   u;
  x87_value_t  rounded;
  x87_raised_t rounded_raised;
  assign u = normalized_q.unpacked;
  x87_round u_round (.sign(u.sign), .normalized(normalized_q.normalized), .exponent(normalized_q.exponent),
                     .unbounded(normalized_q.unbounded), .precision(u.precision), .rounding(u.rounding),
                     .overflow_masked(u.overflow_masked), .underflow_masked(u.underflow_masked),
                     .result(rounded), .raised(rounded_raised));
  always_comb begin
    result = rounded;
    raised = rounded_raised;
    raised.exceptions[X87_DE] = u.denormal;
    if (u.special) begin
      result = u.special_result;
      raised = u.special_raised;
    end
  end

  // the stages' flops
  generate
    if (PIPELINED) begin : g_pipelined
      always_ff @(posedge clk) begin
        unpacked_q <= unpacked;
        multiplied_q <= multiplied;
        product_q <= multiplied_q;
        normalized_q <= normalized;
      end
    end else begin : g_combinational
      assign unpacked_q = unpacked;
      assign multiplied_q = multiplied;
      assign product_q = multiplied_q;
      assign normalized_q = normalized;
    end
  endgenerate
endmodule
