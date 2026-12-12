// x87_adder: the x87's add and subtract (step4_plan.md M5b1), a + b or a - b
// in the register format, as the host's x87 does with its exceptions masked
// (x87_adder.cpp checks it against the host):
//   classes   an unsupported encoding (an unnormal, a pseudo-NaN, a pseudo-
//             infinity) or an SNaN raises IE; a NaN is the result (the
//             larger significand of two, the positive of equal ones: a QNaN
//             before an SNaN), quieted; infinity less infinity is
//             the indefinite (IE); a denormal or pseudo-denormal operand
//             raises DE and counts at exponent 1;
//   align     the smaller operand shifted right by the exponents' difference
//             (three bits kept below the significand, the rest ORed into the
//             lowest: sticky);
//   add       its magnitude added to or taken from the larger's;
//   normalize a carry shifted back in; else the leading zeros shifted out, as
//             far as exponent 1 allows (a smaller result stays a denormal);
//   round     at the precision control's last bit (bit 63, 52 or 23 of the
//             significand), by RC (x87_round_up); a carry out of the
//             significand moves the exponent up. C1 is the round-up.
//   results   an overflow (the exponent past 7FFEh) is infinity or the
//             largest at the precision, by RC (OE, PE); a tiny result
//             (below exponent 1 after rounding) that is inexact raises UE;
//             an exact zero is +0, or -0 under RC down (two zeros of one
//             sign: that sign).
// Combinational: the x87 port puts its stages' flops in.
module x87_adder
  import hpro_pkg::*;
(
  input  x87_value_t  a,
  input  x87_value_t  b,
  input  logic        subtract,            // a - b (FSUBR: the decoder swaps the operands)
  input  logic [1:0]  precision,           // the control word's PC: 0 24 bits, 2 53, 3 64 (1 reserved: 64)
  input  logic [1:0]  rounding,            // ... and RC
  output x87_value_t  result,
  output x87_raised_t raised
);
  localparam x87_value_t INDEFINITE = '{1'b1, 15'h7FFF, 64'hC000_0000_0000_0000};

  // each operand's class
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
  class_t a_class, b_class;
  logic   b_sign;                                                // b's sign, negated by a subtract
  assign a_class = class_of(a);
  assign b_class = class_of(b);
  assign b_sign = b.sign ^ subtract;

  // align: X the operand of the larger magnitude, Y the other, shifted right by the exponents' difference
  localparam int WIDE = 67;                // the significand and three bits below it (guard, round, sticky)
  logic [14:0]     a_exponent, b_exponent;  // (a denormal's: 1)
  logic            a_larger, x_sign, y_sign, opposite;
  logic [14:0]     x_exponent, difference;
  logic [63:0]     x_significand, y_significand;
  logic [WIDE-1:0] x_wide, y_wide;
  logic            sticky;
  assign a_exponent = a.exponent == '0 ? 15'd1 : a.exponent;
  assign b_exponent = b.exponent == '0 ? 15'd1 : b.exponent;
  assign a_larger = {a_exponent, a.significand} >= {b_exponent, b.significand};
  assign x_sign = a_larger ? a.sign : b_sign;
  assign y_sign = a_larger ? b_sign : a.sign;
  assign opposite = x_sign != y_sign;
  assign x_exponent = a_larger ? a_exponent : b_exponent;
  assign difference = a_larger ? a_exponent - b_exponent : b_exponent - a_exponent;
  assign x_significand = a_larger ? a.significand : b.significand;
  assign y_significand = a_larger ? b.significand : a.significand;
  assign x_wide = {x_significand, 3'd0};
  always_comb begin
    logic [2*WIDE-1:0] shifted;            // Y and the bits shifted out below it
    shifted = {y_significand, 3'd0, WIDE'(0)} >> (difference > 15'(WIDE) ? WIDE + 1 : int'(difference));
    sticky = shifted[WIDE-1:0] != '0;
    y_wide = shifted[2*WIDE-1:WIDE] | WIDE'(sticky);
  end

  // add: the magnitudes (a subtract's never below zero: X is the larger)
  logic [WIDE:0] sum;
  assign sum = opposite ? {1'b0, x_wide} - {1'b0, y_wide} : {1'b0, x_wide} + {1'b0, y_wide};

  // normalize: the integer bit at WIDE-1, as far as exponent 1 allows
  logic [WIDE-1:0] normalized;
  logic [16:0]     exponent;               // the normalized exponent (signed: rounding may carry it up)
  logic [6:0]      zeros, shift;
  always_comb begin
    zeros = 7'(WIDE);
    for (int i = 0; i < WIDE; i++) if (sum[i]) zeros = 7'(WIDE - 1 - i);
    shift = 17'(zeros) < 17'(x_exponent) - 17'd1 ? zeros : 7'(x_exponent - 15'd1);
    if (sum[WIDE]) begin
      normalized = sum[WIDE:1] | WIDE'(sum[0]);
      exponent = 17'(x_exponent) + 17'd1;
    end else begin
      normalized = sum[WIDE-1:0] << shift;
      exponent = 17'(x_exponent) - 17'(shift);
    end
  end

  // round at the precision's last bit (WIDE-1 is the integer bit: 64 bits' last is bit 3, 53's bit 14, 24's bit 43)
  logic [WIDE-1:0] last_bit, below;
  logic            guard, rest, inexact, up;
  always_comb begin
    case (precision)
      2'd0:    last_bit = WIDE'(1) << 43;
      2'd2:    last_bit = WIDE'(1) << 14;
      default: last_bit = WIDE'(1) << 3;
    endcase
    below = last_bit - WIDE'(1);
    guard = |(normalized & (last_bit >> 1));
    rest = |(normalized & (below >> 1));
    inexact = guard || rest;
    up = x87_round_up(rounding, x_sign, |(normalized & last_bit), guard, rest);
  end
  logic [WIDE:0]  rounded;                 // with the carry out of the integer bit
  logic [16:0]    rounded_exponent;
  logic [63:0]    significand;
  assign rounded = {1'b0, normalized & ~below} + (up ? {1'b0, last_bit} : '0);
  assign rounded_exponent = rounded[WIDE] ? exponent + 17'd1 : exponent;
  assign significand = rounded[WIDE] ? 64'h8000_0000_0000_0000 : rounded[WIDE-1:3];

  // the result: the special cases, then overflow, then the rounded value (a denormal's exponent field 0)
  logic        exact_zero, overflow, tiny;
  logic [63:0] largest;                    // the largest significand at the precision
  assign exact_zero = sum == '0;
  assign overflow = !exact_zero && $signed(rounded_exponent) > 17'sh7FFE;
  assign tiny = !significand[63];
  assign largest = ~(below[WIDE-1:3]);
  always_comb begin
    result = '{x_sign, rounded_exponent[14:0], significand};
    if (tiny) result.exponent = '0;
    raised = '0;
    raised.exceptions[X87_DE] = a_class.denormal || b_class.denormal;
    raised.exceptions[X87_PE] = inexact;
    raised.exceptions[X87_UE] = tiny && inexact;
    raised.round_up = up;
    if (exact_zero) result = '{opposite ? rounding == 2'd1 : x_sign, 15'd0, 64'd0};
    if (overflow) begin
      raised.exceptions[X87_OE] = 1'b1;
      raised.exceptions[X87_PE] = 1'b1;
      raised.round_up = x87_round_up(rounding, x_sign, 1'b0, 1'b1, 1'b1);   // (toward infinity: C1)
      result = raised.round_up ? '{x_sign, 15'h7FFF, 64'h8000_0000_0000_0000} : '{x_sign, 15'h7FFE, largest};
    end
    // the special operands: no rounding, no flags but IE and DE
    if (a_class.infinity || b_class.infinity) begin
      raised = '0;
      raised.exceptions[X87_DE] = a_class.denormal || b_class.denormal;
      result = a_class.infinity ? '{a.sign, 15'h7FFF, 64'h8000_0000_0000_0000}
                                : '{b_sign, 15'h7FFF, 64'h8000_0000_0000_0000};
      if (a_class.infinity && b_class.infinity && a.sign != b_sign) begin
        raised.exceptions[X87_IE] = 1'b1;
        result = INDEFINITE;
      end
    end
    if (a_class.nan || b_class.nan) begin
      raised = '0;
      raised.exceptions[X87_IE] = a_class.signaling || b_class.signaling;
      result = !b_class.nan || a_class.nan && {a.significand[62:0], !a.sign} >= {b.significand[62:0], !b.sign} ? a : b;
      result.significand[62] = 1'b1;
    end
    if (a_class.unsupported || b_class.unsupported) begin
      raised = '0;
      raised.exceptions[X87_IE] = 1'b1;
      result = INDEFINITE;
    end
  end
endmodule
