// x87_compare: the x87's compares and FXAM (step4_plan.md M5b3), one clock in
// the x87 port, as the host's x87 does with its exceptions masked:
//   compare   a against b (FCOM, FUCOM, FTST's b zero): C3 C2 C0 000 when a
//             is greater, 001 less, 100 equal (zeros of either sign), 111
//             unordered (a NaN or an unsupported encoding: IE, but for
//             FUCOM's QNaNs); a denormal operand raises DE when ordered;
//             C1 0;
//   examine   a's class (FXAM): C3 C2 C0 000 unsupported, 001 NaN, 010
//             normal, 011 infinity, 100 zero, 101 empty (the decoder knows),
//             110 denormal; C1 its sign.
// Combinational.
module x87_compare
  import hpro_pkg::*;
(
  input  x87_value_t  a,
  input  x87_value_t  b,
  input  logic        denormal_operand,    // a memory operand was a denormal in its format (DE, as a denormal's)
  input  logic        unordered_quiet,     // FUCOM: only an SNaN or an unsupported encoding raises IE
  input  logic        examine,             // FXAM: a's class
  input  logic        empty,               // ... a is empty
  output x87_raised_t raised               // the condition codes, IE and DE
);
  function automatic logic unsupported(input x87_value_t v);
    unsupported = !v.significand[63] && v.exponent != '0;
  endfunction
  function automatic logic nan(input x87_value_t v);
    nan = v.exponent == 15'h7FFF && v.significand[63] && v.significand[62:0] != '0;
  endfunction
  function automatic logic signaling(input x87_value_t v);
    signaling = nan(v) && !v.significand[62];
  endfunction
  function automatic logic zero(input x87_value_t v);
    zero = v.exponent == '0 && v.significand == '0;
  endfunction
  function automatic logic denormal(input x87_value_t v);
    denormal = v.exponent == '0 && v.significand != '0;
  endfunction
  // the magnitude, a denormal's exponent 1 (so a pseudo-denormal equals the normal it stands for)
  function automatic logic [78:0] magnitude(input x87_value_t v);
    magnitude = {v.exponent == '0 ? 15'd1 : v.exponent, v.significand};
  endfunction

  logic unordered, invalid, equal, less;
  assign unordered = unsupported(a) || unsupported(b) || nan(a) || nan(b);
  assign invalid = unsupported(a) || unsupported(b) || signaling(a) || signaling(b)
                || !unordered_quiet && (nan(a) || nan(b));
  assign equal = zero(a) && zero(b) || a.sign == b.sign && magnitude(a) == magnitude(b);
  assign less = !equal && (a.sign != b.sign ? a.sign : a.sign ^ (magnitude(a) < magnitude(b)));

  logic [2:0] class_code;                  // FXAM's C3 C2 C0
  always_comb begin
    if (empty) class_code = 3'b101;
    else if (unsupported(a)) class_code = 3'b000;
    else if (nan(a)) class_code = 3'b001;
    else if (a.exponent == 15'h7FFF) class_code = 3'b011;
    else if (zero(a)) class_code = 3'b100;
    else if (denormal(a)) class_code = 3'b110;
    else class_code = 3'b010;
  end

  logic [2:0] codes;                       // C3 C2 C0
  always_comb begin
    raised = '0;
    if (examine) begin
      codes = class_code;
      raised.condition[1] = a.sign;
    end else begin
      codes = unordered ? 3'b111 : equal ? 3'b100 : less ? 3'b001 : 3'b000;
      raised.exceptions[X87_IE] = invalid;
      raised.exceptions[X87_DE] = !unordered && (denormal(a) || denormal(b) || denormal_operand);
    end
    raised.condition[3] = codes[2];
    raised.condition[2] = codes[1];
    raised.condition[0] = codes[0];
  end
endmodule
