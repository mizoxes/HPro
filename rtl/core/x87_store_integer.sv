// x87_store_integer: FIST and FISTP's conversion (step4_plan.md M5b3b): an
// x87 value in the register format to a word, dword or qword integer, rounded
// by RC, with the flags it raises, as the host's x87 does with its exceptions
// masked (checked against it: tb/core/x87_store_integer.cpp): a number rounded
// to an integer, inexact (PE), C1 when rounded up; one beyond the format's
// range, a NaN, an infinity or an unsupported value the integer indefinite
// (the format's most negative integer) and IE alone. Combinational.
module x87_store_integer
  import hpro_pkg::*;
(
  input  x87_value_t  value,
  input  logic [1:0]  size,              // 1 a word, 2 a dword, 3 a qword
  input  logic [1:0]  rounding,          // RC
  output logic [63:0] stored,            // (a word or dword in the low bits)
  output x87_raised_t raised
);
  logic unsupported, special;            // special: a NaN or an infinity
  assign unsupported = value.exponent != '0 && !value.significand[63];
  assign special = value.exponent == 15'h7FFF;

  // the integer part: the significand shifted right by 63 less the exponent (unbiased), 0 to 64 for an exponent
  // from -1 to 63 (the biased exponent's low bits make it: 63 - (e - 16383) is 62 - e modulo 128); 64 or more
  // is beyond every format, one below -1 leaves every bit a fraction's (a denormal's among them, its exponent
  // taken as it is). The half below its last bit and the rest, by a mask of the shift (beside it, not after)
  logic        beyond, below;
  logic [6:0]  shift;
  logic [63:0] whole, lost;              // lost: the bits the shift loses
  logic        half, more;
  assign beyond = value.exponent > 15'd16446;
  assign below = value.exponent < 15'd16382;
  assign shift = 7'd62 - value.exponent[6:0];
  assign whole = beyond || below || shift[6] ? 64'd0 : value.significand >> shift[5:0];
  assign lost = shift[6] ? '1 : ~(64'hFFFFFFFFFFFFFFFF << shift[5:0]);
  assign half = !beyond && !below && (value.significand & lost & ~(lost >> 1)) != '0;
  assign more = !beyond && (below ? value.significand != '0 : (value.significand & (lost >> 1)) != '0);

  // rounded, then checked against the format's range: up to 2^(bits-1) - 1, or 2^(bits-1) below zero. Every
  // value it may take is made beside the round-up, and chosen by it: the integer part or one more, negated
  // (-(w + 1) is ~w), and the range's check each way
  logic        up;
  logic [63:0] limit;
  logic        overflow;
  assign up = x87_round_up(rounding, value.sign, whole[0], half, more);
  assign limit = (size == 2'd1 ? 64'h8000 : size == 2'd2 ? 64'h80000000 : 64'h8000000000000000) - 64'(!value.sign);
  assign overflow = beyond || (up ? whole >= limit : whole > limit);

  logic [63:0] indefinite, signed_value;
  assign indefinite = size == 2'd1 ? 64'h8000 : size == 2'd2 ? 64'h80000000 : 64'h8000000000000000;
  assign signed_value = value.sign ? (up ? ~whole : -whole) : (up ? whole + 64'd1 : whole);
  always_comb begin
    raised = '0;
    if (unsupported || special || overflow) begin
      stored = indefinite;
      raised.exceptions[X87_IE] = 1'b1;
    end else begin
      stored = size == 2'd1 ? 64'(signed_value[15:0]) : size == 2'd2 ? 64'(signed_value[31:0]) : signed_value;
      raised.exceptions[X87_PE] = half || more;
      raised.round_up = up;
    end
  end
endmodule
