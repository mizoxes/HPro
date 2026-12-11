// shift_amount: what the shifter takes from a count (HSoC's shifter_window,
// its count half): the amount the window is shifted right, and whether
// nothing changes. Apart from the window, so an integer port decodes each
// place the count may come from (the read value or immediate, each write
// stage's result) side by side and the bypass only chooses among them: a
// shift's count from its producer costs no clock. Combinational.
//
// A left shift by n is the window shifted right by 32 - n; RCL and RCR rotate
// width + 1 bits, by the count modulo width + 1 (a table: 5 bits in).
module shift_amount (
  input  logic [4:0]  count,       // masked to 5 bits
  input  logic [3:0]  op,          // 0 ROL 1 ROR 2 RCL 3 RCR 4 SHL 5 SHR 6 SAL 7 SAR 8 SHLD 9 SHRD
  input  logic [1:0]  size,        // 0 byte, 1 word, 2 dword
  output logic [6:0]  amount,
  output logic        nothing      // a count of 0, or RCL / RCR by a multiple of width + 1
);
  logic [4:0] rc_count;
  always_comb
    case (size)
      2'd0:    rc_count = count >= 5'd27 ? count - 5'd27 : count >= 5'd18 ? count - 5'd18 : count >= 5'd9 ? count - 5'd9 : count;
      2'd1:    rc_count = count >= 5'd17 ? count - 5'd17 : count;
      default: rc_count = count;
    endcase
  logic [6:0] from_left;           // 32 - count (the left forms' right shift)
  assign from_left = 7'd32 - {2'd0, count};
  always_comb
    case (op)
      4'd0, 4'd4, 4'd6, 4'd8: amount = from_left;
      4'd2:    amount = (size == 2'd0 ? 7'd9 : size == 2'd1 ? 7'd17 : 7'd33) - {2'd0, rc_count};
      4'd3:    amount = {2'd0, rc_count};
      default: amount = {2'd0, count};
    endcase
  assign nothing = count == 5'd0 || ((op == 4'd2 || op == 4'd3) && rc_count == 5'd0);
endmodule
