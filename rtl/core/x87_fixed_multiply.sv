// x87_fixed_multiply: a product, pipelined: a × b, STAGES clocks after its
// operands (registers after the product, for the synthesis to take into the
// DSPs' pipeline). Signed or not (SIGNED). The transcendental unit's
// (x87_transcendental.sv).
module x87_fixed_multiply #(
  parameter int A_BITS = 84,
  parameter int B_BITS = 84,
  parameter int STAGES = 3,
  parameter bit SIGNED = 1'b0
) (
  input  logic                       clk,
  input  logic [A_BITS-1:0]          a,
  input  logic [B_BITS-1:0]          b,
  output logic [A_BITS+B_BITS-1:0]   product
);
  logic [A_BITS+B_BITS-1:0] stage [STAGES];
  always_ff @(posedge clk) begin
    stage[0] <= SIGNED ? (A_BITS + B_BITS)'($signed(a) * $signed(b)) : (A_BITS + B_BITS)'(a) * (A_BITS + B_BITS)'(b);
    for (int i = 1; i < STAGES; i++) stage[i] <= stage[i - 1];
  end
  assign product = stage[STAGES - 1];
endmodule
