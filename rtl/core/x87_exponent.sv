// x87_exponent: the x87's operations on a value's exponent (step4_plan.md
// M5d2b), in the register format, as the host's x87 does (its flags and C1,
// and with OE or UE unmasked the wrapped result: x87_exponent.cpp checks it
// against the host). The operation (x87_exponent_operation_t):
//   round        a rounded to an integer by RC (FRNDINT): its bits below the
//                binary point dropped, the integer one more when RC rounds
//                away (C1, a carry out moving the exponent up; below 1: 0
//                or 1), PE when they were not all 0;
//   scale        a × 2^n, n b truncated to an integer (FSCALE; beyond 2^16
//                held there, which over- or underflows any a): a's
//                exponent moved, then normalized and rounded at 64 bits
//                whatever PC (x87_normalize.sv, x87_round.sv: the
//                denormals, OE, UE); beyond even the wrapped range (OE or
//                UE unmasked), the response with its flag (PE beside):
//                infinity (C1) or zero, whatever RC;
//   significand  a's significand at exponent 0 (FXTRACT's pushed value);
//   exponent     a's exponent as a value (FXTRACT's other).
// Its specials: an unsupported encoding or an SNaN raises IE; a NaN is the
// result (the larger significand of two, quieted), an invalid operation's
// the indefinite: scaling zero by +infinity or infinity by -infinity; a
// finite a scaled by infinity is infinity or zero by its sign, by zero a
// itself (a denormal unwrapped, a pseudo-denormal at exponent 1); zero's
// and infinity's are themselves, but FXTRACT's exponent of zero is -infinity
// (ZE) and of infinity +infinity; a denormal operand raises DE. Three
// stages, a clock each in the x87 port (PIPELINED; else combinational, for
// that check):
//   unpack     the classes and specials; round's bits split at the binary
//              point (the integer, the guard bit, the rest); scale's n;
//              a's leading zeros;
//   shift      round's integer, one more when rounded up, back in place;
//              scale's value normalized (x87_normalize.sv); the
//              significand's leading zeros shifted out; the exponent's
//              magnitude and its leading zeros;
//   finish     scale's rounding (x87_round.sv), or its response beyond the
//              wrapped range; the exponent's value.
module x87_exponent
  import hpro_pkg::*;
#(
  parameter bit PIPELINED = 1'b1
) (
  input  logic                    clk,                 // (PIPELINED: the stages' flops)
  input  x87_value_t              a,
  input  x87_value_t              b,                   // (scale's n)
  input  x87_exponent_operation_t operation,
  input  logic [1:0]              rounding,            // the control word's RC
  input  logic                    overflow_masked,     // ... and OM, UM (unmasked: the wrapped result)
  input  logic                    underflow_masked,
  output x87_value_t              result,              // (PIPELINED: two clocks after its operands)
  output x87_raised_t             raised
);
  localparam x87_value_t INFINITY = '{1'b0, 15'h7FFF, 64'h8000_0000_0000_0000};

  // ---- unpack ----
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
  function automatic logic [5:0] leading_zeros(input logic [63:0] significand);
    leading_zeros = 6'd63;
    for (int i = 0; i < 64; i++) if (significand[i]) leading_zeros = 6'(63 - i);
  endfunction
  // a value's exponent, unbiased (a denormal's at exponent 1, its significand as it is)
  function automatic logic signed [17:0] exponent_of(input x87_value_t v);
    exponent_of = 18'(v.exponent == '0 ? 15'd1 : v.exponent) - 18'sd16383;
  endfunction

  typedef struct packed {
    x87_exponent_operation_t operation;
    logic                    special;          // the result is special_result
    x87_value_t              special_result;
    x87_raised_t             special_raised;
    logic                    sign, denormal;
    x87_value_t              a;
    logic [5:0]              zeros;            // a's significand's leading zeros
    logic signed [17:0]      exponent;         // a's exponent, unbiased
    logic [63:0]             integer_part;     // round: the bits above the binary point, in place below it
    logic [6:0]              fraction_bits;    // ... how many bits are below it (64: a below 1)
    logic                    up, inexact;      // ... the integer one more; any bit below it
    logic signed [17:0]      n;                // scale's
    logic [1:0]              rounding;
    logic                    overflow_masked, underflow_masked;
  } unpacked_t;
  unpacked_t unpacked, unpacked_q;
  always_comb begin
    class_t             a_class, b_class;
    logic signed [17:0] b_exponent;
    logic [5:0]         shift;             // round: the bits below the binary point (a from 1 to 2^63)
    logic [127:0]       split;             // ... a's significand shifted there: the integer, then the fraction
    logic               below_one, guard, rest;
    a_class = class_of(a);
    b_class = class_of(b);
    unpacked.operation = operation;
    unpacked.sign = a.sign;
    unpacked.a = a;
    unpacked.denormal = a_class.denormal || operation == EXPONENT_SCALE && b_class.denormal;
    unpacked.zeros = leading_zeros(a.significand);
    unpacked.exponent = exponent_of(a);
    unpacked.rounding = rounding;
    unpacked.overflow_masked = overflow_masked;
    unpacked.underflow_masked = underflow_masked;

    // round: a's bits split at the binary point (from 2^63 on none below it: a special; below 1 all of them,
    // the guard bit a's top one only from 1/2)
    below_one = unpacked.exponent < 18'sd0;
    shift = 6'(18'sd63 - unpacked.exponent);
    split = {a.significand, 64'd0} >> shift;
    guard = below_one ? unpacked.exponent == -18'sd1 && a.significand[63] : split[63];
    rest = below_one ? (unpacked.exponent == -18'sd1 ? a.significand[62:0] != '0 : a.significand != '0)
                     : split[62:0] != '0;
    unpacked.integer_part = below_one ? '0 : split[127:64];
    unpacked.fraction_bits = below_one ? 7'd64 : 7'(shift);
    unpacked.inexact = guard || rest;
    unpacked.up = x87_round_up(rounding, a.sign, !below_one && split[64], guard, rest);

    // scale: n, b truncated (|b| below 1: 0; from 2^16 on: 2^16, by its sign)
    b_exponent = exponent_of(b);
    if (b_exponent < 18'sd0) unpacked.n = '0;
    else if (b_exponent >= 18'sd16) unpacked.n = 18'sd65536;
    else unpacked.n = 18'(b.significand >> (7'd63 - 7'(b_exponent)));
    if (b.sign) unpacked.n = -unpacked.n;

    // the specials
    unpacked.special = 1'b1;
    unpacked.special_raised = '0;
    unpacked.special_raised.exceptions[X87_DE] = unpacked.denormal;
    unpacked.special_result = a;                                     // (a pseudo-denormal: at exponent 1)
    if (a_class.denormal && a.significand[63]) unpacked.special_result.exponent = 15'd1;
    if (a_class.unsupported || operation == EXPONENT_SCALE && b_class.unsupported) begin
      unpacked.special_raised.exceptions = 6'b000001;
      unpacked.special_result = X87_INDEFINITE;
    end else if (a_class.nan || operation == EXPONENT_SCALE && b_class.nan) begin
      unpacked.special_result = operation != EXPONENT_SCALE || !b_class.nan
                                || a_class.nan && {a.significand[62:0], !a.sign} >= {b.significand[62:0], !b.sign} ? a : b;
      unpacked.special_result.significand[62] = 1'b1;
      unpacked.special_raised.exceptions = '0;
      unpacked.special_raised.exceptions[X87_IE] = a_class.signaling
                                                  || operation == EXPONENT_SCALE && b_class.signaling;
    end else
      case (operation)
        EXPONENT_ROUND: unpacked.special = a_class.zero || a_class.infinity || unpacked.exponent >= 18'sd63;
        EXPONENT_SCALE:
          if (b_class.infinity) begin
            if (a_class.zero && !b.sign || a_class.infinity && b.sign) begin
              unpacked.special_raised.exceptions = 6'b000001;
              unpacked.special_result = X87_INDEFINITE;
            end else if (!a_class.zero && !a_class.infinity)
              unpacked.special_result = b.sign ? '{a.sign, 15'd0, 64'd0} : '{a.sign, 15'h7FFF, INFINITY.significand};
          end else unpacked.special = a_class.zero || a_class.infinity || b_class.zero;
        EXPONENT_SIGNIFICAND: unpacked.special = a_class.zero || a_class.infinity;
        default:                                   // EXPONENT_EXPONENT
          if (a_class.zero) begin
            unpacked.special_result = '{1'b1, 15'h7FFF, INFINITY.significand};
            unpacked.special_raised.exceptions[X87_ZE] = 1'b1;
          end else if (a_class.infinity) unpacked.special_result = INFINITY;
          else unpacked.special = 1'b0;
      endcase
  end

  // ---- shift ----
  typedef struct packed {
    x87_exponent_operation_t operation;
    logic                    special;
    x87_value_t              special_result;
    x87_raised_t             special_raised;
    logic                    sign, denormal;
    x87_value_t              rounded;          // round's result
    logic                    up, inexact;
    logic [127:0]            normalized;       // scale's (x87_normalize.sv)
    logic signed [17:0]      exponent, unbounded;
    logic [63:0]             significand;      // a's, its leading zeros shifted out
    logic [14:0]             magnitude;        // the exponent's, and its sign
    logic                    negative;
    logic [1:0]              rounding;
    logic                    overflow_masked, underflow_masked;
  } shifted_t;
  shifted_t shifted, shifted_q;
  logic [127:0]       scale_normalized;
  logic signed [17:0] scale_exponent, scale_unbounded;
  x87_normalize u_normalize (.value({unpacked_q.a.significand, 64'd0}),
                             .top_exponent(unpacked_q.exponent + unpacked_q.n + 18'sd16383),
                             .bounded(unpacked_q.underflow_masked), .normalized(scale_normalized),
                             .exponent(scale_exponent), .unbounded(scale_unbounded));
  always_comb begin
    logic [64:0]        sum, placed;       // round's integer, one more at its last bit if up; back in place
    logic signed [17:0] exponent;          // a's normalized
    shifted.operation = unpacked_q.operation;
    shifted.special = unpacked_q.special;
    shifted.special_result = unpacked_q.special_result;
    shifted.special_raised = unpacked_q.special_raised;
    shifted.sign = unpacked_q.sign;
    shifted.denormal = unpacked_q.denormal;
    shifted.up = unpacked_q.up;
    shifted.inexact = unpacked_q.inexact;
    shifted.rounding = unpacked_q.rounding;
    shifted.overflow_masked = unpacked_q.overflow_masked;
    shifted.underflow_masked = unpacked_q.underflow_masked;

    // round: below 1, 0 or 1; else the integer in place, a carry out moving the exponent up
    sum = {1'b0, unpacked_q.integer_part} + 65'(unpacked_q.up);
    placed = sum << unpacked_q.fraction_bits[5:0];
    if (unpacked_q.fraction_bits == 7'd64)
      shifted.rounded = unpacked_q.up ? '{unpacked_q.sign, 15'h3FFF, 64'h8000_0000_0000_0000}
                                      : '{unpacked_q.sign, 15'd0, 64'd0};
    else if (placed[64])
      shifted.rounded = '{unpacked_q.sign, unpacked_q.a.exponent + 15'd1, 64'h8000_0000_0000_0000};
    else shifted.rounded = '{unpacked_q.sign, unpacked_q.a.exponent, placed[63:0]};

    shifted.normalized = scale_normalized;
    shifted.exponent = scale_exponent;
    shifted.unbounded = scale_unbounded;

    exponent = unpacked_q.exponent - 18'(unpacked_q.zeros);
    shifted.significand = unpacked_q.a.significand << unpacked_q.zeros;
    shifted.negative = exponent < 18'sd0;
    shifted.magnitude = 15'(shifted.negative ? -exponent : exponent);
  end

  // ---- finish ----
  x87_value_t  scaled;
  x87_raised_t scaled_raised;
  x87_round u_round (.sign(shifted_q.sign), .normalized(shifted_q.normalized), .exponent(shifted_q.exponent),
                     .unbounded(shifted_q.unbounded), .precision(2'd3), .rounding(shifted_q.rounding),
                     .overflow_masked(shifted_q.overflow_masked), .underflow_masked(shifted_q.underflow_masked),
                     .result(scaled), .raised(scaled_raised));
  // scale's result beyond the wrapped range: above 7FFEh after the wrap down by 24576, below 1 after the one up
  logic beyond_over, beyond_under;
  assign beyond_over = !shifted_q.overflow_masked && shifted_q.unbounded > 18'sd32766 + 18'sd24576;
  assign beyond_under = !shifted_q.underflow_masked && shifted_q.unbounded < 18'sd1 - 18'sd24576;
  always_comb begin
    logic [3:0] zeros;                     // the exponent's magnitude's leading zeros (of 15 bits)
    zeros = 4'd15;
    for (int i = 0; i < 15; i++) if (shifted_q.magnitude[i]) zeros = 4'(14 - i);
    raised = '0;
    raised.exceptions[X87_DE] = shifted_q.denormal;
    case (shifted_q.operation)
      EXPONENT_ROUND: begin
        result = shifted_q.rounded;
        raised.exceptions[X87_PE] = shifted_q.inexact;
        raised.round_up = shifted_q.up;
      end
      EXPONENT_SCALE: begin
        result = scaled;
        raised = scaled_raised;
        if (beyond_over) begin
          result = '{shifted_q.sign, 15'h7FFF, INFINITY.significand};
          raised = '0;
          raised.exceptions[X87_OE] = 1'b1;
          raised.exceptions[X87_PE] = 1'b1;
          raised.round_up = 1'b1;
        end
        if (beyond_under) begin
          result = '{shifted_q.sign, 15'd0, 64'd0};
          raised = '0;
          raised.exceptions[X87_UE] = 1'b1;
          raised.exceptions[X87_PE] = 1'b1;
        end
        raised.exceptions[X87_DE] = shifted_q.denormal;
      end
      EXPONENT_SIGNIFICAND: result = '{shifted_q.sign, 15'h3FFF, shifted_q.significand};
      default:                                     // EXPONENT_EXPONENT: 0, or the magnitude normalized
        result = shifted_q.magnitude == '0 ? '{1'b0, 15'd0, 64'd0}
               : '{shifted_q.negative, 15'(16383 + 14) - 15'(zeros), {shifted_q.magnitude << zeros, 49'd0}};
    endcase
    if (shifted_q.special) begin
      result = shifted_q.special_result;
      raised = shifted_q.special_raised;
    end
  end

  generate
    if (PIPELINED) begin : g_pipelined
      always_ff @(posedge clk) begin
        unpacked_q <= unpacked;
        shifted_q <= shifted;
      end
    end else begin : g_combinational
      assign unpacked_q = unpacked;
      assign shifted_q = shifted;
    end
  endgenerate
endmodule
