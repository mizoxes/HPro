// x87_round: a normalized significand (x87_normalize.sv) rounded at the
// precision control's last bit (bit 63, 52 or 23 of the significand) by RC
// (step4_plan.md M5b4, M5c, M5d1), as the host's x87 does: a carry out of the
// significand moves the exponent up (C1: the round-up); an overflow (the
// exponent past 7FFEh) is infinity or the largest at the precision, by RC
// (OE, PE), or with OE unmasked the rounded value, its exponent wrapped down
// by 24576 (OE); a result tiny after rounding with its exponent unbounded
// (below 2^-16382) and inexact raises UE, its value denormal (exponent
// field 0), or with UE unmasked (normalized unbounded) tiny raises UE, the
// rounded value's exponent wrapped up by 24576. The multiplier's, the
// divider's. Combinational.
module x87_round
  import hpro_pkg::*;
(
  input  logic               sign,
  input  logic [127:0]       normalized,
  input  logic signed [17:0] exponent,
  input  logic signed [17:0] unbounded,
  input  logic [1:0]         precision,    // PC: 0 24 bits, 2 53, 3 64 (1 reserved: 64)
  input  logic [1:0]         rounding,     // RC
  input  logic               overflow_masked, underflow_masked,   // OM, UM
  output x87_value_t         result,
  output x87_raised_t        raised        // PE, UE, OE and the round-up
);
  // at the precision's last bit (64 bits' is bit 64, 53's bit 75, 24's bit 104)
  logic [127:0] n, last_bit, below;
  logic         guard, rest, inexact, up;
  assign n = normalized;
  always_comb begin
    case (precision)
      2'd0:    last_bit = 128'd1 << 104;
      2'd2:    last_bit = 128'd1 << 75;
      default: last_bit = 128'd1 << 64;
    endcase
    below = last_bit - 128'd1;
    guard = |(n & (last_bit >> 1));
    rest = |(n & (below >> 1));
    inexact = guard || rest;
    up = x87_round_up(rounding, sign, |(n & last_bit), guard, rest);
  end
  logic [128:0]       rounded;             // with the carry out of the integer bit
  logic signed [17:0] rounded_exponent;
  logic [63:0]        significand;
  assign rounded = {1'b0, n & ~below} + (up ? {1'b0, last_bit} : '0);
  assign rounded_exponent = rounded[128] ? exponent + 18'sd1 : exponent;
  assign significand = rounded[128] ? 64'h8000_0000_0000_0000 : rounded[127:64];
  // tiny after rounding, the exponent unbounded: below exponent 0 always; at exponent 0 (the normalized
  // value is n's bits one place up) unless rounding there carries out of the significand. (UE unmasked: n is
  // normalized whatever its exponent, so the rounded exponent says.)
  logic carries, tiny;
  always_comb begin
    logic [127:0] up_one;                  // n one place up: the value normalized at exponent 0 (its sticky bit kept)
    up_one = n << 1;
    carries = (up_one | below) == '1
           && x87_round_up(rounding, sign, 1'b1, |(up_one & (last_bit >> 1)), |(up_one & (below >> 1)));
    tiny = underflow_masked ? unbounded < 18'sd0 || unbounded == 18'sd0 && !carries : rounded_exponent < 18'sd1;
  end
  logic        overflow;
  logic [63:0] largest;                    // the largest significand at the precision
  assign overflow = rounded_exponent > 18'sh7FFE;
  assign largest = ~(below[127:64]);
  always_comb begin
    result = '{sign, rounded_exponent[14:0], significand};
    if (!significand[63]) result.exponent = '0;
    raised = '0;
    raised.exceptions[X87_PE] = inexact;
    raised.exceptions[X87_UE] = tiny && (inexact || !underflow_masked);
    raised.round_up = up;
    if (tiny && !underflow_masked) result.exponent = 15'(rounded_exponent + 18'sd24576);
    if (overflow && !overflow_masked) begin
      raised.exceptions[X87_OE] = 1'b1;
      result.exponent = 15'(rounded_exponent - 18'sd24576);
    end else if (overflow) begin
      raised.exceptions[X87_OE] = 1'b1;
      raised.exceptions[X87_PE] = 1'b1;
      raised.round_up = x87_round_up(rounding, sign, 1'b0, 1'b1, 1'b1);   // (toward infinity: C1)
      result = raised.round_up ? '{sign, 15'h7FFF, 64'h8000_0000_0000_0000} : '{sign, 15'h7FFE, largest};
    end
  end
endmodule
