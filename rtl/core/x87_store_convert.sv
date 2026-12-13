// x87_store_convert: FST m32 and FST m64's conversion (step4_plan.md M5a2b):
// an x87 value in the register format to a single or a double, rounded by
// RC, with the flags it raises, as the host's x87 does (checked against it,
// build/m5/host/round.c): an infinity kept; a NaN's fraction truncated, an
// SNaN quieted (IE); an unsupported value (an unnormal, a pseudo-infinity or
// pseudo-NaN) the indefinite (IE); a number rounded to the format's bits:
// inexact (PE), C1 when rounded up; beyond the format's largest, OE and PE,
// infinity or the largest by RC (C1 when infinity); below its smallest
// normal, a denormal or zero, UE when inexact and tiny after rounding (to the
// format's bits, its exponent unbounded). OE or UE unmasked: that flag alone
// (step4_plan.md M5d1: the store is not made). No DE: FST takes a denormal
// register as any number (all of whose bits are below a double's). Combinational.
module x87_store_convert
  import hpro_pkg::*;
(
  input  x87_value_t   value,
  input  logic         m64,           // m64 (else m32)
  input  logic [1:0]   rounding,         // RC
  input  logic         overflow_masked,  // OM, UM
  input  logic         underflow_masked,
  output logic [63:0]  stored,           // (a single in its low half)
  output x87_raised_t  raised
);
  // the format, by the register's exponents (biased, a register denormal's 1): its smallest normal's, its
  // largest's, and what turns one into the format's field (the field's width: a normal's alone fits)
  logic [14:0] smallest, largest, rebias;
  assign smallest = m64 ? 15'd15361 : 15'd16257;
  assign largest = m64 ? 15'd17406 : 15'd16510;
  assign rebias = m64 ? 15'd15360 : 15'd16256;

  logic sign, quiet, nan, infinity, unsupported, zero;
  assign sign = value.sign;
  assign unsupported = value.exponent == 15'h7FFF ? !value.significand[63]
                     : value.exponent != '0 && !value.significand[63];
  assign infinity = value.exponent == 15'h7FFF && value.significand == 64'h8000000000000000;
  assign nan = value.exponent == 15'h7FFF && value.significand[63] && !infinity;
  assign quiet = value.significand[62];
  assign zero = value.significand == '0;

  logic [14:0] exponent;                 // biased, a register denormal's the smallest (its bits all below a double's)
  logic        tiny;                     // below the format's smallest normal
  assign exponent = value.exponent == '0 ? 15'd1 : value.exponent;
  assign tiny = exponent < smallest;

  // tiny: shifted right to the smallest normal's exponent, its lost bits kept as a sticky bit
  logic [6:0]  shift;                    // (64 or more: every bit lost)
  logic [63:0] aligned;
  logic        sticky;
  always_comb begin
    logic [14:0] below;
    below = smallest - exponent;
    shift = below > 15'd64 ? 7'd64 : 7'(below);
    aligned = shift >= 7'd64 ? 64'd0 : value.significand >> shift;
    sticky = shift >= 7'd64 ? !zero : (value.significand & ~(64'hFFFFFFFFFFFFFFFF << shift)) != '0;
  end

  // the format's bits before rounding, packed as stored, the exponent's field above the fraction's (a tiny
  // one's 0, its integer bit the field's lowest), so rounding up carries from one into the other: past a
  // normal's largest fraction to the next exponent, past a tiny one's to the smallest normal; then the half
  // below its last bit and the rest
  logic [62:0] packed_bits, rounded;
  logic        half, more, inexact, up;
  always_comb begin
    logic [10:0] field;
    field = 11'(exponent - rebias);
    if (m64) begin
      packed_bits = tiny ? {10'd0, aligned[63:11]} : {field[10:0], value.significand[62:11]};
      half = tiny ? aligned[10] : value.significand[10];
      more = tiny ? aligned[9:0] != '0 || sticky : value.significand[9:0] != '0;
    end else begin
      packed_bits = tiny ? {39'd0, aligned[63:40]} : {32'd0, field[7:0], value.significand[62:40]};
      half = tiny ? aligned[39] : value.significand[39];
      more = tiny ? aligned[38:0] != '0 || sticky : value.significand[38:0] != '0;
    end
    inexact = half || more;
    up = x87_round_up(rounding, sign, packed_bits[0], half, more);
    rounded = packed_bits + 63'(up);
  end

  // the significand's format bits all ones, and rounding up there, its exponent unbounded: carries to the
  // next exponent (an overflow at the largest; tiny after rounding unless it carries up to the smallest normal)
  logic carries;
  always_comb begin
    if (m64) carries = &value.significand[63:11]
                          && x87_round_up(rounding, sign, 1'b1, value.significand[10], value.significand[9:0] != '0);
    else        carries = &value.significand[63:40]
                          && x87_round_up(rounding, sign, 1'b1, value.significand[39], value.significand[38:0] != '0);
  end

  // the result: beyond the largest normal, an overflow
  logic        overflow, to_infinity;
  logic [63:0] sign_bit, ones;
  assign overflow = !tiny && (exponent > largest || exponent == largest && carries);
  assign to_infinity = rounding == 2'd0 || rounding == 2'd1 && sign || rounding == 2'd2 && !sign;
  assign sign_bit = 64'(sign) << (m64 ? 63 : 31);
  assign ones = m64 ? 64'h7FF0000000000000 : 64'h7F800000;
  always_comb begin
    raised = '0;
    if (unsupported) begin
      stored = m64 ? 64'hFFF8000000000000 : 64'hFFC00000;
      raised.exceptions[X87_IE] = 1'b1;
    end else if (infinity) stored = sign_bit | ones;
    else if (nan) begin
      stored = sign_bit | ones | (m64 ? {12'd0, 1'b1, value.significand[61:11]} : {41'd0, 1'b1, value.significand[61:40]});
      raised.exceptions[X87_IE] = !quiet;
    end else if (zero) stored = sign_bit;
    else begin
      raised.exceptions[X87_PE] = inexact;
      raised.round_up = up;
      if (tiny) begin
        stored = sign_bit | 64'(rounded);
        raised.exceptions[X87_UE] = inexact && !(exponent == smallest - 15'd1 && carries);
        if (!underflow_masked && !(exponent == smallest - 15'd1 && carries)) begin
          raised = '0;
          raised.exceptions[X87_UE] = 1'b1;
        end
      end else if (overflow) begin
        stored = sign_bit | (to_infinity ? ones : ones - 64'd1);
        raised.exceptions[X87_OE] = 1'b1;
        raised.exceptions[X87_PE] = 1'b1;
        raised.round_up = to_infinity;
        if (!overflow_masked) begin
          raised = '0;
          raised.exceptions[X87_OE] = 1'b1;
        end
      end else stored = sign_bit | 64'(rounded);
    end
  end
endmodule
