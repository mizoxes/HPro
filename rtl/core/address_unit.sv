// address_unit: a memory operand's linear address (spec §4): the segment's
// base + base + index << scale + displacement, modulo 2^32. (Limit and
// protection checks come with M6.) Combinational.
module address_unit (
  input  logic [31:0] segment_base,
  input  logic [31:0] base,              // 0 when the operand has none
  input  logic [31:0] index,             // 0 when the operand has none
  input  logic [1:0]  scale,
  input  logic [31:0] displacement,
  output logic [31:0] linear
);
  assign linear = segment_base + base + (index << scale) + displacement;
endmodule
