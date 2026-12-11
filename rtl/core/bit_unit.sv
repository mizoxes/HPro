// bit_unit: BT, BTS, BTR, BTC on a value at a bit, and BSF, BSR (spec §2,
// the model's bit_op() and bit_scan()): HSoC's, its loops written for
// Quartus Lite (no genvar declared in a loop). Combinational.
module bit_unit (
  input  logic [31:0] value,       // the operand: BT*'s value, BSF/BSR's source (at its size)
  input  logic [4:0]  bit_index,   // BT*: the bit (the offset modulo the operand's width)
  input  logic [2:0]  op,          // 0 BT, 1 BTS, 2 BTR, 3 BTC, 4 BSF, 5 BSR
  input  logic [5:0]  flags_in,    // {OF, SF, ZF, AF, PF, CF}
  output logic [31:0] result,      // BT*: the value changed; BSF/BSR: the index
  output logic        writes,      // the result is written (not BT; not BSF/BSR of 0)
  output logic [5:0]  flags
);
  logic [31:0] one_hot;
  assign one_hot = 32'd1 << bit_index;
  logic tested;
  assign tested = (value & one_hot) != 0;

  // BSF: the lowest set bit; BSR: the highest. One scan, no chain: BSR scans the
  // value reversed; the lowest set bit alone is v & -v (the negation is a
  // prefix adder), and its index five ORs over the one-hot bit
  logic [31:0] scanned, lowest_bit;
  always_comb for (int k = 0; k < 32; k++) scanned[k] = op[0] ? value[31 - k] : value[k];
  logic [31:0] negated;
  logic        negated_unused;
  prefix_add #(.W(32)) u_negate (.a(~scanned), .b(32'd0), .cin(1'b1), .sum(negated), .cout(negated_unused));
  assign lowest_bit = scanned & negated;
  logic [4:0] position;
  always_comb begin
    position = '0;
    for (int k = 0; k < 32; k++) if (lowest_bit[k]) position = position | 5'(k);
  end
  logic [4:0] low, high;
  assign low  = position;
  assign high = ~position;                            // (31 - the reversed position)
  logic [4:0] index;
  logic       zero;
  assign index = op == 3'd5 ? high : low;
  assign zero  = value == 32'd0;
  always_comb begin
    if (op[2]) begin                                  // BSF, BSR
      result = {27'd0, index};
      writes = !zero;
      // ZF from the source; SF 0; PF of the index (0 for a zero source); CF OF AF 0
      flags  = {1'b0, 1'b0, zero, 1'b0, zero ? 1'b1 : ~^index, 1'b0};
    end else begin
      result = op == 3'd1 ? value | one_hot : op == 3'd2 ? value & ~one_hot : op == 3'd3 ? value ^ one_hot : value;
      writes = op != 3'd0;
      flags  = {flags_in[5:1], tested};
    end
  end
endmodule
