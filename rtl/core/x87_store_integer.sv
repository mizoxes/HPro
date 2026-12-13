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

  // the integer part and the fraction below it: the significand shifted right by 63 less the exponent
  // (unbiased); an exponent of 64 or more is beyond every format, one below -1 leaves every bit a fraction's
  // (a denormal's among them, its exponent taken as it is)
  logic signed [16:0] exponent;
  logic [63:0] whole, fraction;          // the fraction's bits from the top
  logic        beyond;
  assign exponent = 17'(value.exponent) - 17'sd16383;
  assign beyond = exponent > 17'sd63;
  always_comb begin
    if (beyond) {whole, fraction} = '0;
    else if (exponent < -17'sd1) {whole, fraction} = {64'd0, 1'b0, value.significand[63:1] | 63'(value.significand[0])};
    else {whole, fraction} = {value.significand, 64'd0} >> (17'sd63 - exponent);
  end

  // rounded, then checked against the format's range: up to 2^(bits-1) - 1, or 2^(bits-1) below zero. Every
  // value it may take is made beside the round-up, and chosen by it: the integer part or one more, negated
  // (-(w + 1) is ~w), and the range's check each way
  logic        half, more, up;
  logic [63:0] limit;
  logic        overflow;
  assign half = fraction[63];
  assign more = fraction[62:0] != '0;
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
