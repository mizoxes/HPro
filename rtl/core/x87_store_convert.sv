// x87_store_convert: FST m32 and FST m64's conversion (step4_plan.md M5a2b):
// an x87 value in the register format to a single or a double, rounded by
// RC, with the flags it raises, as the host's x87 does (checked against it,
// build/m5/host/round.c): an infinity kept; a NaN's fraction truncated, an
// SNaN quieted (IE); an unsupported value (an unnormal, a pseudo-infinity or
// pseudo-NaN) the indefinite (IE); a number rounded to the format's bits:
// inexact (PE), C1 when rounded up; beyond the format's largest, OE and PE,
// infinity or the largest by RC (C1 when infinity); below its smallest
// normal, a denormal or zero, UE when inexact and tiny after rounding (to the
// format's bits, its exponent unbounded). No DE: FST takes a denormal
// register as any number (all of whose bits are below a double's). Combinational.
module x87_store_convert
  import hpro_pkg::*;
(
  input  x87_value_t   value,
  input  logic         m64,           // m64 (else m32)
  input  logic [1:0]   rounding,         // RC
  output logic [63:0]  stored,           // (a single in its low half)
  output x87_raised_t  raised
);
  // the format: its significand's bits (the integer bit's too), its normals' exponents (the largest: the bias)
  logic [5:0]         bits;
  logic signed [16:0] largest, smallest;   // the normals' exponents, unbiased
  assign bits = m64 ? 6'd53 : 6'd24;
  assign largest = m64 ? 17'sd1023 : 17'sd127;
  assign smallest = 17'sd1 - largest;

  logic sign, quiet, nan, infinity, unsupported, zero;
  assign sign = value.sign;
  assign unsupported = value.exponent == 15'h7FFF ? !value.significand[63]
                     : value.exponent != '0 && !value.significand[63];
  assign infinity = value.exponent == 15'h7FFF && value.significand == 64'h8000000000000000;
  assign nan = value.exponent == 15'h7FFF && value.significand[63] && !infinity;
  assign quiet = value.significand[62];
  assign zero = value.significand == '0;

  // a number: its exponent, unbiased (a register denormal's is the smallest, its bits all below a double's);
  // shifted right below the format's smallest normal, its lost bits kept as a sticky bit
  logic signed [16:0] exponent;          // unbiased
  logic        tiny;
  logic [6:0]  shift;                    // (64 or more: every bit lost)
  logic [63:0] aligned;
  logic        sticky;
  assign exponent = 17'(value.exponent == '0 ? 15'd1 : value.exponent) - 17'sd16383;
  assign tiny = exponent < smallest;
  always_comb begin
    logic signed [16:0] below;
    below = smallest - exponent;
    shift = !tiny ? 7'd0 : below > 17'sd64 ? 7'd64 : 7'(below);
    aligned = shift >= 7'd64 ? 64'd0 : value.significand >> shift;
    sticky = shift >= 7'd64 ? !zero : (value.significand & ~(64'hFFFFFFFFFFFFFFFF << shift)) != '0;
  end

  // rounded at the format's last bit: its bits truncated there, the half below and the rest
  function automatic logic rounds_up(input logic [1:0] rc, input logic s, input logic last, input logic half,
                                     input logic more);
    case (rc)
      2'd0:    rounds_up = half && (more || last);   // to nearest, ties to even
      2'd1:    rounds_up = (half || more) && s;      // down
      2'd2:    rounds_up = (half || more) && !s;     // up
      default: rounds_up = 1'b0;                     // toward zero
    endcase
  endfunction
  logic [53:0] truncated, rounded;            // (bits wide, and the carry)
  logic        half, more, inexact, up;
  always_comb begin
    if (m64) begin
      truncated = {1'b0, aligned[63:11]};
      half = aligned[10];
      more = aligned[9:0] != '0 || sticky;
    end else begin
      truncated = {30'd0, aligned[63:40]};
      half = aligned[39];
      more = aligned[38:0] != '0 || sticky;
    end
    inexact = half || more;
    up = rounds_up(rounding, sign, truncated[0], half, more);
    rounded = truncated + 54'(up);
  end

  // tiny after rounding: unless just below the smallest normal and rounding to the format's bits there, its
  // exponent unbounded, carries up to it
  logic carries;
  always_comb begin
    if (m64) carries = &value.significand[63:11]
                          && rounds_up(rounding, sign, 1'b1, value.significand[10], value.significand[9:0] != '0);
    else        carries = &value.significand[63:40]
                          && rounds_up(rounding, sign, 1'b1, value.significand[39], value.significand[38:0] != '0);
  end

  // the result: a normal's exponent (one more when rounding carries out), beyond the largest an overflow
  logic signed [16:0] final_exponent;
  logic        overflow, to_infinity;
  logic [63:0] sign_bit, ones, fraction_mask;
  assign final_exponent = exponent + 17'(rounded[bits]);
  assign overflow = !tiny && final_exponent > largest;
  assign to_infinity = rounding == 2'd0 || rounding == 2'd1 && sign || rounding == 2'd2 && !sign;
  assign sign_bit = 64'(sign) << (m64 ? 63 : 31);
  assign ones = m64 ? 64'h7FF0000000000000 : 64'h7F800000;
  assign fraction_mask = m64 ? 64'h000FFFFFFFFFFFFF : 64'h007FFFFF;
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
      if (tiny) begin                    // (a carry into the exponent field makes the smallest normal)
        stored = sign_bit | 64'(rounded);
        raised.exceptions[X87_UE] = inexact && !(exponent == smallest - 17'sd1 && carries);
      end else if (overflow) begin
        stored = sign_bit | (to_infinity ? ones : ones - 64'd1);
        raised.exceptions[X87_OE] = 1'b1;
        raised.exceptions[X87_PE] = 1'b1;
        raised.round_up = to_infinity;
      end else
        stored = sign_bit | 64'(final_exponent + largest) << (bits - 6'd1) | 64'(rounded) & fraction_mask;
    end
  end
endmodule
