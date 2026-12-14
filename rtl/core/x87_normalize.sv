// x87_normalize: a significand of 128 bits (its value's top bit at bit 127
// has exponent top_exponent, biased) normalized for rounding (step4_plan.md
// M5b4, M5c, M5d1): bounded (underflow masked), its leading zeros shifted
// out as far as exponent 1 allows, or, below exponent 1, shifted right to it
// (the bits shifted out ORed into the lowest: sticky); else all of them, its
// exponent then below 1 as it may be (the wrapped result's: x87_round.sv).
// The exponent normalized with no lower bound beside, for tininess. The
// multiplier's product, the divider's quotient and root. Combinational. The
// shift as far as exponent 1 allows is counted, not compared: the leading
// zeros of the value with a 1 put at exponent 1's bit (no compare after the
// count, before the shift). For depth, the floor's bit and the right shift
// come from the exponent with no subtract ahead of their compares, and the
// sticky bit is the value's bits below the shift, masked, not shifted out.
module x87_normalize
  import hpro_pkg::*;
(
  input  logic [127:0]       value,
  input  logic signed [17:0] top_exponent,
  input  logic               bounded,      // the exponent kept at 1 at least (UE masked)
  output logic [127:0]       normalized,   // (below exponent 1: its integer bit 0, the lowest bit sticky)
  output logic signed [17:0] exponent,     // at least 1 if bounded
  output logic signed [17:0] unbounded     // the exponent normalized with no lower bound
);
  always_comb begin
    logic         below;               // the top bit below exponent 1 (bounded: shifted right)
    logic [127:0] floor_bit;           // (bounded) a 1 at exponent 1's bit (128 - top_exponent), when in the value
    logic [7:0]   right;               // ... how far right (1 - top_exponent; 128: every bit below)
    logic [127:0] lost;                // the bits shifted out below
    logic [6:0]   zeros, limited;      // the value's leading zeros; ... with the floor's bit
    below = bounded && top_exponent < 18'sd1;
    floor_bit = bounded && top_exponent >= 18'sd1 && top_exponent <= 18'sd128
              ? 128'd1 << 7'(18'sd128 - top_exponent) : '0;
    right = top_exponent < -18'sd126 ? 8'd128 : 8'(18'sd1 - top_exponent);
    for (int i = 0; i < 128; i++) lost[i] = 8'(i) < right;
    zeros = 7'd127;
    for (int i = 0; i < 128; i++) if (value[i]) zeros = 7'(127 - i);
    limited = 7'd127;
    for (int i = 0; i < 128; i++) if (value[i] || floor_bit[i]) limited = 7'(127 - i);
    unbounded = top_exponent - 18'(zeros);
    if (below) begin
      normalized = (right[7] ? '0 : value >> right[6:0]) | 128'((value & lost) != '0);
      exponent = 18'sd1;
    end else begin
      normalized = value << limited;
      exponent = top_exponent - 18'(limited);
    end
  end
endmodule
