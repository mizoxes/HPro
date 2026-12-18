// multiplier: a pipelined 33x33 signed multiplier on the FPGA's DSP blocks
// (spec §3 rule 11; the ZCU104's DSP48E2s): the operands captured at a
// clock's end, the product three clock edges later (registered at the
// operands, the product and the output, as the blocks' own registers), one a
// clock.
module multiplier (
  input  logic               clk,
  input  logic signed [32:0] a,
  input  logic signed [32:0] b,
  output logic        [63:0] product           // a * b, of the operands captured three edges ago
);
  logic signed [32:0] a_q, b_q;
  logic signed [65:0] product_q;
  always_ff @(posedge clk) begin
    a_q <= a;
    b_q <= b;
    product_q <= a_q * b_q;
    product <= product_q[63:0];
  end
endmodule
