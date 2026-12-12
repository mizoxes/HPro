// x87_multiplier: the x87's multiply (step4_plan.md M5b4), a × b in the
// register format, as the host's x87 does with its exceptions masked
// (x87_multiplier.cpp checks it against the host). Five stages, a clock each
// in the x87 port (PIPELINED; else combinational, for that check):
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
//              (the bits shifted out ORed into the lowest: sticky);
//   round      at the precision control's last bit by RC, a carry out of
//              the significand moving the exponent up (C1: the round-up);
//              an overflow (the exponent past 7FFEh) is infinity or the
//              largest at the precision, by RC (OE, PE); a result tiny
//              after rounding with its exponent unbounded (below 2^-16382)
//              and inexact raises UE.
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

  // ---- normalize: the top bit to 127, the exponent no lower than 1 ----
  typedef struct packed {
    unpacked_t          unpacked;
    logic [127:0]       normalized;        // (below exponent 1: its integer bit 0, the lowest bit sticky)
    logic signed [17:0] exponent;          // at least 1
    logic signed [17:0] unbounded;         // the exponent normalized with no lower bound (tininess)
  } normalized_t;
  normalized_t normalized, normalized_q;
  always_comb begin
    unpacked_t    u;
    logic [127:0] p;
    logic signed [17:0] zeros;             // the product's leading zeros
    logic signed [17:0] room;              // how far the top bit may move up to stay at exponent 1 or above
    logic [255:0] shifted;                 // the product shifted right, and the bits shifted out below it
    u = product_q.unpacked;
    p = product_q.product;
    zeros = 18'sd127;
    for (int i = 0; i < 128; i++) if (p[i]) zeros = 18'(127 - i);
    room = u.top_exponent - 18'sd1;
    shifted = {p, 128'd0} >> (-room > 18'sd128 ? 9'd128 : 9'(-room));   // (128: every bit below, sticky)
    normalized.unpacked = u;
    normalized.unbounded = u.top_exponent - zeros;
    if (room >= zeros) begin
      normalized.normalized = p << zeros[6:0];
      normalized.exponent = normalized.unbounded;
    end else if (room >= 0) begin
      normalized.normalized = p << room[6:0];
      normalized.exponent = 18'sd1;
    end else begin
      normalized.normalized = shifted[255:128] | 128'(shifted[127:0] != '0);
      normalized.exponent = 18'sd1;
    end
  end

  // ---- round: at the precision's last bit (64 bits' is bit 64, 53's bit 75, 24's bit 104) ----
  unpacked_t          u;
  logic [127:0]       n;
  logic signed [17:0] exponent;
  assign u = normalized_q.unpacked;
  assign n = normalized_q.normalized;
  assign exponent = normalized_q.exponent;
  logic [127:0] last_bit, below;
  logic         guard, rest, inexact, up;
  always_comb begin
    case (u.precision)
      2'd0:    last_bit = 128'd1 << 104;
      2'd2:    last_bit = 128'd1 << 75;
      default: last_bit = 128'd1 << 64;
    endcase
    below = last_bit - 128'd1;
    guard = |(n & (last_bit >> 1));
    rest = |(n & (below >> 1));
    inexact = guard || rest;
    up = x87_round_up(u.rounding, u.sign, |(n & last_bit), guard, rest);
  end
  logic [128:0]       rounded;             // with the carry out of the integer bit
  logic signed [17:0] rounded_exponent;
  logic [63:0]        significand;
  assign rounded = {1'b0, n & ~below} + (up ? {1'b0, last_bit} : '0);
  assign rounded_exponent = rounded[128] ? exponent + 18'sd1 : exponent;
  assign significand = rounded[128] ? 64'h8000_0000_0000_0000 : rounded[127:64];
  // tiny after rounding, the exponent unbounded: below exponent 0 always; at exponent 0 (the normalized
  // value is n's bits one place up) unless rounding there carries out of the significand
  logic carries, tiny;
  always_comb begin
    logic [127:0] up_one;                  // n one place up: the value normalized at exponent 0 (its sticky bit kept)
    up_one = n << 1;
    carries = (up_one | below) == '1
           && x87_round_up(u.rounding, u.sign, 1'b1, |(up_one & (last_bit >> 1)), |(up_one & (below >> 1)));
    tiny = normalized_q.unbounded < 18'sd0 || normalized_q.unbounded == 18'sd0 && !carries;
  end
  logic        overflow;
  logic [63:0] largest;                    // the largest significand at the precision
  assign overflow = rounded_exponent > 18'sh7FFE;
  assign largest = ~(below[127:64]);
  always_comb begin
    result = '{u.sign, rounded_exponent[14:0], significand};
    if (!significand[63]) result.exponent = '0;
    raised = '0;
    raised.exceptions[X87_DE] = u.denormal;
    raised.exceptions[X87_PE] = inexact;
    raised.exceptions[X87_UE] = tiny && inexact;
    raised.round_up = up;
    if (overflow) begin
      raised.exceptions[X87_OE] = 1'b1;
      raised.exceptions[X87_PE] = 1'b1;
      raised.round_up = x87_round_up(u.rounding, u.sign, 1'b0, 1'b1, 1'b1);   // (toward infinity: C1)
      result = raised.round_up ? '{u.sign, 15'h7FFF, 64'h8000_0000_0000_0000} : '{u.sign, 15'h7FFE, largest};
    end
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
