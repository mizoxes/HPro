// ref_adder: the timing flow's yardstick, a registered 32-bit adder. In
// osu035 it measures about 10.4 FO4 (tools/timing.sh, target 20); a change to the flow that moves this
// figure moves every figure.
module ref_adder (
  input  logic        clk,     // the clock
  input  logic [31:0] augend,  // first operand, registered on entry
  input  logic [31:0] addend,  // second operand, registered on entry
  output logic [31:0] sum      // augend + addend, registered
);
  logic [31:0] augend_q, addend_q;  // the operands' input registers
  always_ff @(posedge clk) begin
    augend_q <= augend;
    addend_q <= addend;
    sum      <= augend_q + addend_q;
  end
endmodule
