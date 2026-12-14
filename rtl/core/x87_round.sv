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
// divider's. Combinational. For depth, each precision's last bits are found
// beside the others and chosen by PC, and what hangs on the rounded exponent
// (the overflow, tininess, the wrapped exponents) is made for both the
// exponent and the exponent + 1, the significand's carry choosing.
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
  logic         last, guard, rest, inexact, up;
  assign n = normalized;
  always_comb begin
    case (precision)
      2'd0: begin
        last_bit = 128'd1 << 104;
        {last, guard, rest} = {n[104], n[103], |n[102:0]};
      end
      2'd2: begin
        last_bit = 128'd1 << 75;
        {last, guard, rest} = {n[75], n[74], |n[73:0]};
      end
      default: begin
        last_bit = 128'd1 << 64;
        {last, guard, rest} = {n[64], n[63], |n[62:0]};
      end
    endcase
    below = last_bit - 128'd1;
    inexact = guard || rest;
    up = x87_round_up(rounding, sign, last, guard, rest);
  end
  logic               carry;               // out of the integer bit
  logic [63:0]        truncated;
  logic signed [17:0] exponent_up, rounded_exponent;
  logic [63:0]        significand;
  assign {carry, truncated} = {1'b0, n[127:64] & ~below[127:64]} + (up ? {1'b0, last_bit[127:64]} : '0);
  assign exponent_up = exponent + 18'sd1;
  assign rounded_exponent = carry ? exponent_up : exponent;
  assign significand = carry ? 64'h8000_0000_0000_0000 : truncated;
  // tiny after rounding, the exponent unbounded: below exponent 0 always; at exponent 0 (the normalized
  // value is n's bits one place up) unless rounding there carries out of the significand. (UE unmasked: n is
  // normalized whatever its exponent, so the rounded exponent says.)
  logic carries, tiny;
  always_comb begin
    logic [127:0] up_one;                  // n one place up: the value normalized at exponent 0 (its sticky bit kept)
    up_one = n << 1;
    carries = (up_one | below) == '1
           && x87_round_up(rounding, sign, 1'b1, |(up_one & (last_bit >> 1)), |(up_one & (below >> 1)));
    tiny = underflow_masked ? unbounded < 18'sd0 || unbounded == 18'sd0 && !carries
                            : carry ? exponent_up < 18'sd1 : exponent < 18'sd1;
  end
  logic        overflow;
  logic [14:0] wrapped_up, wrapped_down;   // the rounded exponent moved by 24576 (UE, OE unmasked)
  logic [63:0] largest;                    // the largest significand at the precision
  assign overflow = carry ? exponent_up > 18'sh7FFE : exponent > 18'sh7FFE;
  assign wrapped_up = carry ? 15'(exponent_up + 18'sd24576) : 15'(exponent + 18'sd24576);
  assign wrapped_down = carry ? 15'(exponent_up - 18'sd24576) : 15'(exponent - 18'sd24576);
  assign largest = ~(below[127:64]);
  always_comb begin
    result = '{sign, rounded_exponent[14:0], significand};
    if (!significand[63]) result.exponent = '0;
    raised = '0;
    raised.exceptions[X87_PE] = inexact;
    raised.exceptions[X87_UE] = tiny && (inexact || !underflow_masked);
    raised.round_up = up;
    if (tiny && !underflow_masked) result.exponent = wrapped_up;
    if (overflow && !overflow_masked) begin
      raised.exceptions[X87_OE] = 1'b1;
      result.exponent = wrapped_down;
    end else if (overflow) begin
      raised.exceptions[X87_OE] = 1'b1;
      raised.exceptions[X87_PE] = 1'b1;
      raised.round_up = x87_round_up(rounding, sign, 1'b0, 1'b1, 1'b1);   // (toward infinity: C1)
      result = raised.round_up ? '{sign, 15'h7FFF, 64'h8000_0000_0000_0000} : '{sign, 15'h7FFE, largest};
    end
  end
endmodule
