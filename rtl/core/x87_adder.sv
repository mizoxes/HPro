// x87_adder: the x87's add and subtract (step4_plan.md M5b), a + b or a - b
// in the register format, as the host's x87 does (its flags, and with OE or
// UE unmasked the wrapped result: x87_adder.cpp checks it against the host).
// Three stages, a clock each in the x87 port (PIPELINED; else combinational,
// for that check):
//   align     the classes: an unsupported encoding (an unnormal, a pseudo-
//             NaN, a pseudo-infinity) or an SNaN raises IE; a NaN is the
//             result (the larger significand of two, the positive of equal
//             ones: a QNaN before an SNaN), quieted; infinity less infinity
//             is the indefinite (IE); a denormal or pseudo-denormal operand
//             raises DE and counts at exponent 1. The smaller operand is
//             shifted right by the exponents' difference (three bits kept
//             below the significand, the rest ORed into the lowest: sticky);
//   sum       its magnitude added to or taken from the larger's, and the
//             sum's leading zeros counted;
//   round     a carry shifted back in, else the leading zeros shifted out
//             as far as exponent 1 allows (a smaller result stays a
//             denormal); rounded at the precision control's last bit (bit
//             63, 52 or 23 of the significand) by RC, a carry out of the
//             significand moving the exponent up (C1: the round-up); an
//             overflow (the exponent past 7FFEh) is infinity or the largest
//             at the precision, by RC (OE, PE); a result tiny after
//             rounding with its exponent unbounded (below 2^-16382) and
//             inexact raises UE, its value denormal (exponent 0); an exact
//             zero is +0, or -0 under RC down (two zeros of one sign: that
//             sign). OE unmasked: an overflow's rounded value, its exponent
//             wrapped down by 24576; UE unmasked: the leading zeros all
//             shifted out, a tiny result raising UE, its rounded value's
//             exponent wrapped up by 24576 (step4_plan.md M5d1).
module x87_adder
  import hpro_pkg::*;
#(
  parameter bit PIPELINED = 1'b1
) (
  input  logic        clk,                 // (PIPELINED: the stages' flops)
  input  x87_value_t  a,
  input  x87_value_t  b,
  input  logic        denormal_operand,    // a memory operand was a denormal in its format (DE, as a denormal's)
  input  logic        subtract,            // a - b (FSUBR: the decoder swaps the operands)
  input  logic [1:0]  precision,           // the control word's PC: 0 24 bits, 2 53, 3 64 (1 reserved: 64)
  input  logic [1:0]  rounding,            // ... and RC
  input  logic        overflow_masked,     // ... and OM, UM (unmasked: the wrapped result)
  input  logic        underflow_masked,
  output x87_value_t  result,              // (PIPELINED: two clocks after its operands)
  output x87_raised_t raised
);
  localparam x87_value_t INDEFINITE = '{1'b1, 15'h7FFF, 64'hC000_0000_0000_0000};
  localparam x87_value_t INFINITY = '{1'b0, 15'h7FFF, 64'h8000_0000_0000_0000};
  localparam int WIDE = 67;                // the significand and three bits below it (guard, round, sticky)

  // ---- align ----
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
  // what the next stages take: a special operand's result, decided here; else X (the operand of the larger
  // magnitude) and Y (the other, aligned to it)
  typedef struct packed {
    logic            special;
    x87_value_t      special_result;
    x87_raised_t     special_raised;
    logic            denormal;             // an operand is a denormal (DE)
    logic            x_sign, opposite;     // X's sign; X and Y's differ (the magnitudes are subtracted)
    logic [14:0]     x_exponent;
    logic [WIDE-1:0] x_wide, y_wide;
    logic [1:0]      precision, rounding;
    logic            overflow_masked, underflow_masked;
  } aligned_t;
  aligned_t aligned, aligned_q;
  always_comb begin
    class_t      a_class, b_class;
    logic        b_sign, a_larger, y_sign;
    logic [14:0] a_exponent, b_exponent, difference;   // (a denormal's: 1)
    logic [63:0] y_significand;
    logic [2*WIDE-1:0] shifted;            // Y and the bits shifted out below it
    a_class = class_of(a);
    b_class = class_of(b);
    b_sign = b.sign ^ subtract;
    a_exponent = a.exponent == '0 ? 15'd1 : a.exponent;
    b_exponent = b.exponent == '0 ? 15'd1 : b.exponent;
    a_larger = {a_exponent, a.significand} >= {b_exponent, b.significand};
    aligned.x_sign = a_larger ? a.sign : b_sign;
    y_sign = a_larger ? b_sign : a.sign;
    aligned.opposite = aligned.x_sign != y_sign;
    aligned.x_exponent = a_larger ? a_exponent : b_exponent;
    difference = a_larger ? a_exponent - b_exponent : b_exponent - a_exponent;
    aligned.x_wide = {a_larger ? a.significand : b.significand, 3'd0};
    y_significand = a_larger ? b.significand : a.significand;
    shifted = {y_significand, 3'd0, WIDE'(0)} >> (difference > 15'(WIDE) ? WIDE + 1 : int'(difference));
    aligned.y_wide = shifted[2*WIDE-1:WIDE] | WIDE'(shifted[WIDE-1:0] != '0);
    aligned.denormal = a_class.denormal || b_class.denormal || denormal_operand;
    aligned.precision = precision;
    aligned.rounding = rounding;
    aligned.overflow_masked = overflow_masked;
    aligned.underflow_masked = underflow_masked;
    // the special operands: no rounding, no flags but IE and DE
    aligned.special = 1'b1;
    aligned.special_raised = '0;
    if (a_class.unsupported || b_class.unsupported) begin
      aligned.special_result = INDEFINITE;
      aligned.special_raised.exceptions[X87_IE] = 1'b1;
    end else if (a_class.nan || b_class.nan) begin
      aligned.special_result = !b_class.nan || a_class.nan && {a.significand[62:0], !a.sign} >= {b.significand[62:0], !b.sign}
                             ? a : b;
      aligned.special_result.significand[62] = 1'b1;
      aligned.special_raised.exceptions[X87_IE] = a_class.signaling || b_class.signaling;
    end else if (a_class.infinity && b_class.infinity && a.sign != b_sign) begin
      aligned.special_result = INDEFINITE;
      aligned.special_raised.exceptions[X87_IE] = 1'b1;
    end else if (a_class.infinity || b_class.infinity) begin
      aligned.special_result = INFINITY;
      aligned.special_result.sign = a_class.infinity ? a.sign : b_sign;
      aligned.special_raised.exceptions[X87_DE] = aligned.denormal;
    end else begin
      aligned.special = 1'b0;
      aligned.special_result = INDEFINITE;
    end
  end

  // ---- sum: the magnitudes (a subtract's never below zero: X is the larger) and the sum's leading zeros ----
  typedef struct packed {
    aligned_t      aligned;
    logic [WIDE:0] sum;
    logic [6:0]    zeros;
  } summed_t;
  summed_t summed, summed_q;
  always_comb begin
    summed.aligned = aligned_q;
    summed.sum = aligned_q.opposite ? {1'b0, aligned_q.x_wide} - {1'b0, aligned_q.y_wide}
                                    : {1'b0, aligned_q.x_wide} + {1'b0, aligned_q.y_wide};
    summed.zeros = 7'(WIDE);
    for (int i = 0; i < WIDE; i++) if (summed.sum[i]) summed.zeros = 7'(WIDE - 1 - i);
  end

  // ---- round ----
  aligned_t        s;                      // (the align stage's, as the round stage has it)
  logic [WIDE:0]   sum;
  logic [WIDE-1:0] normalized;             // the integer bit at WIDE-1
  logic [16:0]     exponent;               // the normalized exponent (signed: rounding may carry it up)
  logic [6:0]      shift;
  assign s = summed_q.aligned;
  assign sum = summed_q.sum;
  always_comb begin
    shift = 17'(summed_q.zeros) < 17'(s.x_exponent) - 17'd1 || !s.underflow_masked ? summed_q.zeros
                                                                                    : 7'(s.x_exponent - 15'd1);
    if (sum[WIDE]) begin
      normalized = sum[WIDE:1] | WIDE'(sum[0]);
      exponent = 17'(s.x_exponent) + 17'd1;
    end else begin
      normalized = sum[WIDE-1:0] << shift;
      exponent = 17'(s.x_exponent) - 17'(shift);
    end
  end
  // at the precision's last bit (64 bits' is bit 3, 53's bit 14, 24's bit 43)
  logic [WIDE-1:0] last_bit, below;
  logic            guard, rest, inexact, up;
  always_comb begin
    case (s.precision)
      2'd0:    last_bit = WIDE'(1) << 43;
      2'd2:    last_bit = WIDE'(1) << 14;
      default: last_bit = WIDE'(1) << 3;
    endcase
    below = last_bit - WIDE'(1);
    guard = |(normalized & (last_bit >> 1));
    rest = |(normalized & (below >> 1));
    inexact = guard || rest;
    up = x87_round_up(s.rounding, s.x_sign, |(normalized & last_bit), guard, rest);
  end
  logic [WIDE:0]  rounded;                 // with the carry out of the integer bit
  logic [16:0]    rounded_exponent;
  logic [63:0]    significand;
  assign rounded = {1'b0, normalized & ~below} + (up ? {1'b0, last_bit} : '0);
  assign rounded_exponent = rounded[WIDE] ? exponent + 17'd1 : exponent;
  assign significand = rounded[WIDE] ? 64'h8000_0000_0000_0000 : rounded[WIDE-1:3];
  // the result: a special operand's, else overflow, else the rounded value (a denormal's exponent field 0)
  logic        exact_zero, overflow, tiny;
  logic [63:0] largest;                    // the largest significand at the precision
  assign exact_zero = sum == '0;
  assign overflow = !exact_zero && $signed(rounded_exponent) > 17'sh7FFE;
  // tiny after rounding, the exponent unbounded (x87_round.sv's rule): UE masked, below the smallest normal
  // before rounding, unless one place below it and rounding there carries out of the significand (the
  // normalized value is the bounded one's bits one place up); UE unmasked (normalized whatever its exponent),
  // the rounded exponent says
  logic carries;
  always_comb begin
    logic [WIDE-1:0] up_one;
    up_one = normalized << 1;
    carries = (up_one | below) == '1
           && x87_round_up(s.rounding, s.x_sign, 1'b1, |(up_one & (last_bit >> 1)), |(up_one & (below >> 1)));
  end
  assign tiny = !exact_zero && (s.underflow_masked ? !normalized[WIDE-1] && !carries : $signed(rounded_exponent) < 17'sd1);
  assign largest = ~(below[WIDE-1:3]);
  always_comb begin
    result = '{s.x_sign, rounded_exponent[14:0], significand};
    if (!significand[63]) result.exponent = '0;
    raised = '0;
    raised.exceptions[X87_DE] = s.denormal;
    raised.exceptions[X87_PE] = inexact;
    raised.exceptions[X87_UE] = tiny && (inexact || !s.underflow_masked);
    raised.round_up = up;
    if (tiny && !s.underflow_masked) result.exponent = 15'(rounded_exponent + 17'd24576);
    if (exact_zero) result = '{s.opposite ? s.rounding == 2'd1 : s.x_sign, 15'd0, 64'd0};
    if (overflow && !s.overflow_masked) begin
      raised.exceptions[X87_OE] = 1'b1;
      result.exponent = 15'(rounded_exponent - 17'd24576);
    end else if (overflow) begin
      raised.exceptions[X87_OE] = 1'b1;
      raised.exceptions[X87_PE] = 1'b1;
      raised.round_up = x87_round_up(s.rounding, s.x_sign, 1'b0, 1'b1, 1'b1);   // (toward infinity: C1)
      result = raised.round_up ? '{s.x_sign, 15'h7FFF, 64'h8000_0000_0000_0000} : '{s.x_sign, 15'h7FFE, largest};
    end
    if (s.special) begin
      result = s.special_result;
      raised = s.special_raised;
    end
  end

  // the stages' flops
  generate
    if (PIPELINED) begin : g_pipelined
      always_ff @(posedge clk) begin
        aligned_q <= aligned;
        summed_q <= summed;
      end
    end else begin : g_combinational
      assign aligned_q = aligned;
      assign summed_q = summed;
    end
  endgenerate
endmodule
