// shifter: HSoC's shifter in one clock: the window (shifter_window.sv), and
// the result and flags from it (shifter_result.sv), by the amount its count
// gives (shift_amount.sv, decoded by the port). Combinational.
module shifter (
  input  logic [31:0] a, b,
  input  logic [6:0]  amount,      // shift_amount's
  input  logic        nothing,
  input  logic [3:0]  op,
  input  logic [1:0]  size,
  input  logic [5:0]  flags_in,
  output logic [31:0] result,
  output logic [5:0]  flags
);
  logic [65:0] window;
  logic [1:0]  carry_from;
  logic        overflow, rotate;
  shifter_window u_window (.a, .b, .op, .size, .carry_in(flags_in[0]), .window, .carry_from, .overflow, .rotate);
  shifter_result u_result (.a, .window, .amount, .carry_from, .overflow, .nothing, .rotate, .size, .flags_in,
                           .result, .flags);
endmodule
