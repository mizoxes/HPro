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
// count, before the shift).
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
    logic signed [17:0] room;              // how far the top bit may move up to stay at exponent 1 or above
    logic [127:0]       floor_bit;         // (bounded) a 1 at exponent 1's bit, when that is in the value
    logic [6:0]         zeros, limited;    // the value's leading zeros; ... with the floor's bit
    logic [255:0]       shifted;           // the value shifted right, and the bits shifted out below it
    room = top_exponent - 18'sd1;
    floor_bit = bounded && room >= 0 && room < 18'sd128 ? 128'd1 << (7'd127 - room[6:0]) : '0;
    zeros = 7'd127;
    for (int i = 0; i < 128; i++) if (value[i]) zeros = 7'(127 - i);
    limited = 7'd127;
    for (int i = 0; i < 128; i++) if (value[i] || floor_bit[i]) limited = 7'(127 - i);
    shifted = {value, 128'd0} >> (-room > 18'sd128 ? 9'd128 : 9'(-room));   // (128: every bit below, sticky)
    unbounded = top_exponent - 18'(zeros);
    if (bounded && room < 0) begin
      normalized = shifted[255:128] | 128'(shifted[127:0] != '0);
      exponent = 18'sd1;
    end else begin
      normalized = value << limited;
      exponent = top_exponent - 18'(limited);
    end
  end
endmodule
