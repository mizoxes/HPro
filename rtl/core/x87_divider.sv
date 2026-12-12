// x87_divider: the x87's divide and square root (step4_plan.md M5c), a / b
// or the root of a, in the register format, as the host's x87 does (its
// flags, and with OE or UE unmasked the wrapped result: x87_divider.cpp
// checks it against the host). One micro-
// op at a time, started in the x87 port's first execute stage:
//   unpack     (that clock) the classes and the special results: an
//              unsupported encoding or an SNaN raises IE; a NaN is the
//              result (as the adder's); infinity over infinity, zero over
//              zero, the root of a number below zero: the indefinite (IE);
//              a finite number over zero: infinity (ZE alone); else
//              infinity or zero (DE if the other operand is a denormal); a
//              denormal operand raises DE and is normalized;
//   setup      a quotient's first bit: the dividend prescaled into [D, 2D)
//              (D the divisor), so the bit is 1 and the remainder A - D; a
//              root's: the radicand into [1, 4) (its exponent made even),
//              the root's first bit 1 and the remainder the integer part
//              less 1;
//   digits     a radix-4 digit a clock, by restoring: the three candidates
//              subtracted from four times the remainder (the root's: with
//              the radicand's next four bits) at once, the largest digit
//              whose difference is not negative kept. A quotient's
//              candidates are D, 2D and 3D; a root's, for Q the root so far,
//              8Q + 1, 16Q + 4 and 24Q + 9, made from Q, 3Q, 3Q + 1 and
//              3Q + 2, which each digit updates by selection alone. 32, 27
//              or 12 digits by PC (the precision's bits, one more, and the
//              remainder's sticky bit); none for a special or a divisor of
//              significand 1.0 (the dividend is the quotient), which wait
//              four clocks instead;
//   normalize  (x87_normalize.sv) and
//   round      (x87_round.sv), then the write: 36, 31 or 16 clocks from
//              grant to a consumer by PC, else 8.
// The write is claimed seven clocks ahead (`claim`: the x87 queue's grants
// keep off it), the consumers woken three ahead (`waking`).
module x87_divider
  import hpro_pkg::*;
(
  input  logic        clk,
  input  logic        reset,
  input  logic        flush,               // the micro-op dropped
  input  logic        start,               // its operands now
  input  x87_value_t  a,
  input  x87_value_t  b,
  input  logic        root,                // a's root (else a / b)
  input  logic        denormal_operand,    // a memory operand was a denormal in its format (DE)
  input  logic [1:0]  precision,           // the control word's PC: 0 24 bits, 2 53, 3 64 (1 reserved: 64)
  input  logic [1:0]  rounding,            // ... and RC
  input  logic        overflow_masked,     // ... and OM, UM (unmasked: the wrapped result, x87_round.sv)
  input  logic        underflow_masked,
  output logic        busy,                // a micro-op started now would come before this one finished
  output logic        claim,               // it writes seven clocks from now
  output logic        waking,              // ... three
  output logic        finishing,           // its result now (the write next clock)
  output x87_value_t  result,
  output x87_raised_t raised
);
  localparam x87_value_t INDEFINITE = '{1'b1, 15'h7FFF, 64'hC000_0000_0000_0000};
  localparam int        R = 70;            // the remainder's bits (a root's: below 2Q + 1, Q to 65 bits, by 16)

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
  // a finite value normalized: its significand's leading zeros shifted out, its exponent (unbiased) lowered
  function automatic logic [5:0] leading_zeros(input logic [63:0] significand);
    leading_zeros = 6'd63;
    for (int i = 0; i < 64; i++) if (significand[i]) leading_zeros = 6'(63 - i);
  endfunction
  function automatic logic [63:0] normal_significand(input x87_value_t v);
    normal_significand = v.significand << leading_zeros(v.significand);
  endfunction
  function automatic logic signed [17:0] normal_exponent(input x87_value_t v);
    normal_exponent = 18'(v.exponent == '0 ? 15'd1 : v.exponent) - 18'sd16383 - 18'(leading_zeros(v.significand));
  endfunction

  typedef struct packed {
    logic               special, short_path;   // a special result; a divisor of significand 1.0
    x87_value_t         special_result;
    x87_raised_t        special_raised;
    logic               root, denormal, sign;
    logic [63:0]        x, y;                  // the significands normalized (a's, b's)
    logic signed [17:0] x_exponent, y_exponent;   // ... their exponents, unbiased
    logic [5:0]         digits;
    logic [1:0]         precision, rounding;
    logic               overflow_masked, underflow_masked;
  } unpacked_t;
  unpacked_t unpacked, u;
  always_comb begin
    class_t a_class, b_class;
    a_class = class_of(a);
    b_class = class_of(b);
    unpacked.root = root;
    unpacked.sign = root ? a.sign : a.sign ^ b.sign;
    unpacked.x = normal_significand(a);
    unpacked.y = normal_significand(b);
    unpacked.x_exponent = normal_exponent(a);
    unpacked.y_exponent = normal_exponent(b);
    unpacked.denormal = a_class.denormal || !root && b_class.denormal || denormal_operand;
    unpacked.precision = precision;
    unpacked.rounding = rounding;
    unpacked.overflow_masked = overflow_masked;
    unpacked.underflow_masked = underflow_masked;
    unpacked.special = 1'b1;
    unpacked.special_raised = '0;
    unpacked.special_result = INDEFINITE;
    if (a_class.unsupported || !root && b_class.unsupported)
      unpacked.special_raised.exceptions[X87_IE] = 1'b1;
    else if (a_class.nan || !root && b_class.nan) begin
      unpacked.special_result = root || !b_class.nan
                                || a_class.nan && {a.significand[62:0], !a.sign} >= {b.significand[62:0], !b.sign} ? a : b;
      unpacked.special_result.significand[62] = 1'b1;
      unpacked.special_raised.exceptions[X87_IE] = a_class.signaling || !root && b_class.signaling;
    end else if (root) begin
      if (a_class.zero) unpacked.special_result = a;
      else if (a.sign) unpacked.special_raised.exceptions[X87_IE] = 1'b1;
      else if (a_class.infinity) unpacked.special_result = a;
      else unpacked.special = 1'b0;
    end else if (a_class.infinity && b_class.infinity || a_class.zero && b_class.zero)
      unpacked.special_raised.exceptions[X87_IE] = 1'b1;
    else if (a_class.infinity || b_class.zero) begin
      unpacked.special_result = '{unpacked.sign, 15'h7FFF, 64'h8000_0000_0000_0000};
      unpacked.special_raised.exceptions[X87_ZE] = !a_class.infinity;   // (a denormal over zero: ZE alone)
      unpacked.special_raised.exceptions[X87_DE] = a_class.infinity && unpacked.denormal;
    end else if (b_class.infinity || a_class.zero) begin
      unpacked.special_result = '{unpacked.sign, 15'd0, 64'd0};
      unpacked.special_raised.exceptions[X87_DE] = unpacked.denormal;
    end else unpacked.special = 1'b0;
    unpacked.short_path = unpacked.special || !root && unpacked.y == 64'h8000_0000_0000_0000;
    case (precision)
      2'd0:    unpacked.digits = 6'd12;
      2'd2:    unpacked.digits = 6'd27;
      default: unpacked.digits = 6'd32;
    endcase
    if (unpacked.short_path) unpacked.digits = 6'd4;   // (waited: the claim seven clocks ahead)
  end

  // ---- the state: the clocks to the write, the remainder, the quotient or root, the candidates' parts ----
  logic               running, setting_up;
  logic [6:0]         to_write;            // clocks to the write (the setup's: digits + 3)
  logic [R-1:0]       remainder;
  logic [64:0]        q;                   // the quotient or root so far (up to 1 + 2 × 32 bits)
  logic [66:0]        q3, q3_1, q3_2;      // a root's 3Q, 3Q + 1, 3Q + 2
  logic [65:0]        d, d3;               // a divisor's D and 3D
  logic [127:0]       radicand;            // a root's radicand bits still to come, from the top
  logic signed [17:0] top_exponent;        // the result's, at the quotient's or root's first bit
  assign busy = running && to_write > 7'd2;   // (its grant two clocks before its start)
  assign claim = running && to_write == 7'd7;
  assign waking = running && to_write == 7'd3;
  assign finishing = running && to_write == 7'd1;

  // a digit: the candidates, their differences, the largest that fits
  logic [R-1:0] scaled;                    // four times the remainder (a root's: and the next four bits)
  logic [R-1:0] candidate [1:3];
  logic [R:0]   difference [1:3];
  logic [1:0]   digit;
  always_comb begin
    scaled = u.root ? {remainder[R-5:0], radicand[127:124]} : {remainder[R-3:0], 2'b00};
    candidate[1] = u.root ? R'({q, 3'b001}) : R'(d);
    candidate[2] = u.root ? R'({q, 4'b0100}) : R'({d, 1'b0});
    candidate[3] = u.root ? R'({q3_1, 3'b001}) : R'(d3);
    for (int j = 1; j <= 3; j++) difference[j] = {1'b0, scaled} - {1'b0, candidate[j]};
    digit = !difference[3][R] ? 2'd3 : !difference[2][R] ? 2'd2 : !difference[1][R] ? 2'd1 : 2'd0;
  end

  // the setup: the first bit
  logic [64:0]  dividend;                  // a's significand, prescaled into [D, 2D)
  logic         prescaled;
  logic         odd;                       // a root's exponent odd: its radicand doubled
  assign prescaled = u.x < u.y;
  assign dividend = prescaled ? {u.x, 1'b0} : {1'b0, u.x};
  assign odd = u.x_exponent[0];

  always_ff @(posedge clk) begin
    if (reset || flush) begin
      running <= 1'b0;
      setting_up <= 1'b0;
    end else if (start) begin
      running <= 1'b1;
      setting_up <= 1'b1;
      to_write <= 7'(unpacked.digits) + 7'd3;
      u <= unpacked;
    end else if (running) begin
      setting_up <= 1'b0;
      to_write <= to_write - 7'd1;
      if (finishing) running <= 1'b0;
    end
    if (setting_up) begin
      q <= 65'd1;
      if (u.root) begin
        remainder <= odd ? R'(u.x[63:62]) - R'(1) : '0;   // (the integer part, 1 to 3, less 1)
        radicand <= odd ? {u.x[61:0], 66'd0} : {u.x[62:0], 65'd0};
        {q3, q3_1, q3_2} <= {67'd3, 67'd4, 67'd5};
        top_exponent <= (u.x_exponent >>> 1) + 18'sd16383;
      end else begin
        remainder <= R'(dividend - 65'(u.y));
        d <= 66'(u.y);
        d3 <= 66'(u.y) + {1'b0, u.y, 1'b0};
        top_exponent <= u.x_exponent - u.y_exponent + 18'sd16383 - 18'(prescaled);
      end
    end else if (running && !u.short_path && to_write >= 7'd3) begin
      remainder <= digit == 2'd0 ? scaled : difference[digit][R-1:0];
      q <= {q[62:0], digit};
      radicand <= radicand << 4;
      case (digit)
        2'd0: {q3, q3_1, q3_2} <= {{q3[64:0], 2'b00}, {q3[64:0], 2'b01}, {q3[64:0], 2'b10}};
        2'd1: {q3, q3_1, q3_2} <= {{q3[64:0], 2'b11}, {q3_1[64:0], 2'b00}, {q3_1[64:0], 2'b01}};
        2'd2: {q3, q3_1, q3_2} <= {{q3_1[64:0], 2'b10}, {q3_1[64:0], 2'b11}, {q3_2[64:0], 2'b00}};
        default: {q3, q3_1, q3_2} <= {{q3_2[64:0], 2'b01}, {q3_2[64:0], 2'b10}, {q3_2[64:0], 2'b11}};
      endcase
    end
  end

  // ---- normalize (the clock after the last digit), round (the next) ----
  logic [127:0]       value, normalized, normalized_q;
  logic signed [17:0] exponent, unbounded, exponent_q, unbounded_q;
  always_comb begin
    // the quotient or root's 1 + 2 × digits bits from bit 127, the remainder's sticky bit below; a divisor of
    // significand 1.0: the dividend
    value = u.short_path ? {u.x, 64'd0} : ({q, 63'd0} << (6'd32 - u.digits) * 2) | 128'(remainder != '0);
  end
  x87_normalize u_normalize (.value, .top_exponent(u.short_path ? u.x_exponent - u.y_exponent + 18'sd16383 : top_exponent),
                             .bounded(u.underflow_masked),
                             .normalized, .exponent, .unbounded);
  always_ff @(posedge clk) {normalized_q, exponent_q, unbounded_q} <= {normalized, exponent, unbounded};
  x87_value_t  rounded;
  x87_raised_t rounded_raised;
  x87_round u_round (.sign(u.sign), .normalized(normalized_q), .exponent(exponent_q), .unbounded(unbounded_q),
                     .precision(u.precision), .rounding(u.rounding), .overflow_masked(u.overflow_masked),
                     .underflow_masked(u.underflow_masked), .result(rounded), .raised(rounded_raised));
  always_comb begin
    result = rounded;
    raised = rounded_raised;
    raised.exceptions[X87_DE] = u.denormal;
    if (u.special) begin
      result = u.special_result;
      raised = u.special_raised;
    end
  end
endmodule
