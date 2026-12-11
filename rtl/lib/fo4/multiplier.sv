// multiplier, as the FO4 flow sees it (spec §3 rules 1 and 11): rtl/lib/multiplier.sv's ports as a black box.
// Its product is formed in the DSP blocks between their own registers, which the flow's cells (osu035) don't
// have; so its inputs end paths and its output starts them, as the blocks' registers do.
(* blackbox *)
module multiplier (
  input  logic               clk,
  input  logic signed [32:0] a,
  input  logic signed [32:0] b,
  output logic        [63:0] product           // a * b, of the operands captured three edges ago
);
endmodule
