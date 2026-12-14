// x87_load_integer: FILD's conversion (step4_plan.md M5b3b): a word, dword or
// qword integer, sign-extended to 64 bits, to the register format, exactly
// (raising none), as the host's x87 does (checked against it:
// tb/core/x87_load_integer.cpp): its magnitude normalized by its leading
// zeros, the top bit at 2^63 for the exponent 16446. Combinational. The
// leading zeros are counted beside the negate, not after it: a negative
// integer's magnitude ~x + 1 has as many as ~x, but for -2^j (~x + 1 then a
// power of 2, its significand 2^63, one zero fewer: -1's, 2^0, the count's
// top of 63 gives as it is)
module x87_load_integer
  import hpro_pkg::*;
(
  input  logic [63:0] integer_value,     // (sign-extended)
  output x87_value_t  value
);
  logic        negative, power;          // power: -2^j for j from 1 to 63 (ones above zeros, one zero at least)
  logic [63:0] magnitude, counted;       // counted: the magnitude's leading zeros but for a power
  logic [5:0]  zeros;
  assign negative = integer_value[63];
  assign power = negative && !integer_value[0] && (~integer_value[63:1] & integer_value[62:0]) == '0;
  assign magnitude = negative ? -integer_value : integer_value;
  assign counted = negative ? ~integer_value : integer_value;
  always_comb begin
    zeros = 6'd63;
    for (int b = 0; b < 64; b++) if (counted[b]) zeros = 6'(63 - b);
  end
  assign value = integer_value == '0 ? '0
               : power ? '{1'b1, 15'd16447 - 15'(zeros), 64'h8000_0000_0000_0000}
               : '{negative, 15'd16446 - 15'(zeros), magnitude << zeros};
endmodule
