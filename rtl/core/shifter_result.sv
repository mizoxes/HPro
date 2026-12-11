// shifter_result: the shifter's result (from shifter_window's window and
// shift_amount's amount): one funnel, the window shifted right by the
// amount, and the flags. The window carries a guard bit below it, so the bit shifted out
// below the result needs no index. Combinational.
module shifter_result (
  input  logic [31:0] a,           // the original operand (a count of 0 returns it)
  input  logic [65:0] window,
  input  logic [6:0]  amount,
  input  logic [1:0]  carry_from,
  input  logic        overflow, nothing, rotate,
  input  logic [1:0]  size,
  input  logic [5:0]  flags_in,    // {OF, SF, ZF, AF, PF, CF}
  output logic [31:0] result,
  output logic [5:0]  flags
);
  logic [66:0] shifted;
  assign shifted = {window, 1'b0} >> amount;     // shifted[0]: the bit just below the result
  logic [31:0] value, mask;
  logic        top, above;
  always_comb
    case (size)
      2'd0:    begin mask = 32'hFF;   top = shifted[8];  above = shifted[9];  end
      2'd1:    begin mask = 32'hFFFF; top = shifted[16]; above = shifted[17]; end
      default: begin mask = '1;       top = shifted[32]; above = shifted[33]; end
    endcase
  assign value = shifted[32:1] & mask;
  logic carry;
  always_comb
    case (carry_from)
      2'd0:    carry = shifted[0];
      2'd1:    carry = above;
      2'd2:    carry = shifted[1];          // ROL: the result's low bit
      default: carry = top;                 // ROR: its top bit
    endcase
  assign result = nothing ? (a & mask) : value;
  always_comb begin
    if (nothing)     flags = flags_in;
    else if (rotate) flags = {overflow, flags_in[4:1], carry};
    else             flags = {overflow, top, value == 32'd0, 1'b0, ~^value[7:0], carry};
  end
endmodule
