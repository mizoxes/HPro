// explore_fp_adder: the x87 adder's datapath, pipelined in three clocks,
// alone, to measure its ALMs and Fmax (step 3: the performance model's
// fp_add latency of 3). Not a design block: extended-precision operands
// (sign, 15-bit exponent, 64-bit significand with its explicit integer
// bit), normal numbers only (special values are left to microcode), round
// to nearest even at 64 bits. Clock 1: compare the exponents, swap, align
// the smaller (guard, round, sticky). Clock 2: add or subtract. Clock 3:
// count leading zeros, normalise, round.
module explore_fp_adder (
  input  logic        clk,
  input  logic        a_sign, b_sign,
  input  logic [14:0] a_exponent, b_exponent,
  input  logic [63:0] a_significand, b_significand,
  input  logic        subtract,                   // a - b
  output logic        sum_sign,
  output logic [14:0] sum_exponent,
  output logic [63:0] sum_significand
);
  // the operands, registered
  logic        a_sign_q, b_sign_q;           // (b_sign_q has the subtraction folded in)
  logic [14:0] a_exponent_q, b_exponent_q;
  logic [63:0] a_significand_q, b_significand_q;
  always_ff @(posedge clk) begin
    a_sign_q <= a_sign; b_sign_q <= b_sign ^ subtract;
    a_exponent_q <= a_exponent; b_exponent_q <= b_exponent;
    a_significand_q <= a_significand; b_significand_q <= b_significand;
  end

  // clock 1: the larger operand first, the smaller shifted right by the exponents' difference
  logic        swap;
  logic [14:0] difference;
  logic [63:0] larger, smaller;
  logic [129:0] shifted;
  logic [66:0] aligned;                           // the smaller, with guard, round and sticky bits
  always_comb begin
    swap = {b_exponent_q, b_significand_q} > {a_exponent_q, a_significand_q};
    difference = swap ? b_exponent_q - a_exponent_q : a_exponent_q - b_exponent_q;
    larger = swap ? b_significand_q : a_significand_q;
    smaller = swap ? a_significand_q : b_significand_q;
    shifted = {smaller, 66'b0} >> difference;
    aligned = difference > 66 ? {66'b0, |smaller} : {shifted[129:64], |shifted[63:0]};
  end
  logic        sign_1, effective_subtract_1;
  logic [14:0] exponent_1;
  logic [63:0] larger_1;
  logic [66:0] aligned_1;
  always_ff @(posedge clk) begin
    sign_1 <= swap ? b_sign_q : a_sign_q;
    effective_subtract_1 <= a_sign_q != b_sign_q;
    exponent_1 <= swap ? b_exponent_q : a_exponent_q;
    larger_1 <= larger;
    aligned_1 <= aligned;
  end

  // clock 2: the sum (a carry out shifts it right by one in clock 3)
  logic        sign_2;
  logic [14:0] exponent_2;
  logic [67:0] sum_2;                             // carry, 64 bits, guard, round, sticky
  always_ff @(posedge clk) begin
    sign_2 <= sign_1;
    exponent_2 <= exponent_1;
    sum_2 <= effective_subtract_1 ? {1'b0, larger_1, 3'b0} - {1'b0, aligned_1}
                                  : {1'b0, larger_1, 3'b0} + {1'b0, aligned_1};
  end

  // clock 3: normalise (a carry: right by one; else left by the leading zeros), round to nearest even
  logic [6:0]  zeros;
  logic [66:0] normalised;                        // [66:3] the significand, [2] guard, [1:0] round, sticky
  logic [14:0] exponent_3;
  logic [64:0] rounded;
  always_comb begin
    zeros = 7'd67;
    for (int bit_index = 0; bit_index < 67; bit_index++) if (sum_2[bit_index]) zeros = 7'(66 - bit_index);
    if (sum_2[67]) begin
      normalised = {sum_2[67:2], sum_2[1] | sum_2[0]};
      exponent_3 = exponent_2 + 15'd1;
    end else begin
      normalised = sum_2[66:0] << zeros;
      exponent_3 = exponent_2 - 15'(zeros);
    end
    rounded = {1'b0, normalised[66:3]} +
              65'(normalised[2] && (normalised[1] || normalised[0] || normalised[3]));
  end
  always_ff @(posedge clk) begin
    sum_sign <= sign_2;
    sum_exponent <= rounded[64] ? exponent_3 + 15'd1 : exponent_3;
    sum_significand <= rounded[64] ? rounded[64:1] : rounded[63:0];
  end
endmodule
