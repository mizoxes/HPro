// prefix_add: a + b + cin, written out as a Sklansky prefix adder (log2 W
// levels of group generate and propagate). For adds whose other operand is a
// small value (a pointer step, a count's decrement): the tools simplify
// such a `+` into a carry chain; the tree written out stays a tree (the
// whole-CPU timing, D76). With KOGGE_STONE set, each level joins every bit
// with the one 2^l below it: the same log2 W levels, every node driving two
// (Sklansky's last level drives W/2 bits through a buffer tree), for the adds
// on a path where that buffering counts. Combinational.
module prefix_add #(
  parameter int W = 32,
  parameter bit KOGGE_STONE = 1'b0,
  parameter int L = $clog2(W)
) (
  input  logic [W-1:0] a,
  input  logic [W-1:0] b,
  input  logic         cin,
  output logic [W-1:0] sum,
  output logic         cout
);
  logic [L:0][W-1:0] gg /* verilator split_var */, pp /* verilator split_var */;
  assign gg[0] = a & b;
  assign pp[0] = a ^ b;
  genvar l, i;                                  // (Quartus Lite: genvars declared apart, inside generate)
  generate
  for (l = 0; l < L; l++) begin : g_level
    for (i = 0; i < W; i++) begin : g_bit
      // (the bit joined at this level: Sklansky's, the top of the block below; Kogge-Stone's, 2^l below)
      localparam int J = KOGGE_STONE ? i - (1 << l) : ((i >> l) << l) - 1;
      if ((KOGGE_STONE || ((i >> l) & 1) == 1) && J >= 0) begin : g_join
        assign gg[l + 1][i] = gg[l][i] | (pp[l][i] & gg[l][J]);
        assign pp[l + 1][i] = pp[l][i] & pp[l][J];
      end else begin : g_pass
        assign gg[l + 1][i] = gg[l][i];
        assign pp[l + 1][i] = pp[l][i];
      end
    end
  end
  endgenerate
  logic [W:0] carry;                            // carry[i]: into bit i
  assign carry[0] = cin;
  generate
  for (i = 0; i < W; i++) begin : g_carry
    assign carry[i + 1] = gg[L][i] | (pp[L][i] & cin);
  end
  endgenerate
  assign sum  = pp[0] ^ carry[W-1:0];
  assign cout = carry[W];
endmodule
