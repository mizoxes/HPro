// shifter: the two clocks of the shifter joined without their register, for
// the block testbench (the CPU registers shifter_window's outputs in EX).
module shifter (
  input  logic [31:0] a, b,
  input  logic [4:0]  count,
  input  logic [3:0]  op,
  input  logic [1:0]  size,
  input  logic [5:0]  flags_in,
  output logic [31:0] result,
  output logic [5:0]  flags
);
  logic [65:0] window;
  logic [6:0]  amount;
  logic [1:0]  carry_from;
  logic        overflow, nothing, rotate;
  shifter_window u_window (.a, .b, .count, .op, .size, .carry_in(flags_in[0]), .window, .amount, .carry_from,
                           .overflow, .nothing, .rotate);
  shifter_result u_result (.a, .window, .amount, .carry_from, .overflow, .nothing, .rotate, .size, .flags_in,
                           .result, .flags);
endmodule
