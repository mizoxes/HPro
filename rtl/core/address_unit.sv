// address_unit: a memory operand's address (spec §4): base + index << scale +
// displacement, modulo 2^32. For the linear address the displacement comes
// with the segment's base added, as the operand is read (a clock ahead: the
// address stage adds three, not four); for the offset, as it is.
// Combinational.
module address_unit (
  input  logic [31:0] base,              // 0 when the operand has none
  input  logic [31:0] index,             // 0 when the operand has none
  input  logic [1:0]  scale,
  input  logic [31:0] displacement,
  output logic [31:0] address
);
  assign address = base + (index << scale) + displacement;
endmodule
