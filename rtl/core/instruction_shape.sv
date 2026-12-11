`include "predecode.svh"
// instruction_shape: what an instruction starting at a byte would be: its
// length and its shape (hpro_pkg), from the predecode bits and the bytes
// from there on, and the opcode shapes of the bytes where its opcode may be.
// A prefix directly before the opcode is counted with its instruction; a
// prefix before another prefix is an instruction of its own (FORM_PREFIX,
// length 1), whose prefix the decoders pass on (step4_plan.md, M3d1). 66h
// changes a length (an immediate's size) and a shape: the prefix's own, or
// one passed on from a prefix alone before (operand16_ahead).
// Combinational.
module instruction_shape (
  input  logic [4:0][`PD_BITS-1:0]               predecoded,   // bytes 0-4 (a prefix, then four)
  input  logic [2:0][7:0]                        bytes,        // bytes 0-2 (a prefix, 0Fh, the opcode)
  input  hpro_pkg::opcode_shape_t [2:0][1:0][1:0] opcode_shape, // [byte][two-byte map][66h]: as an opcode
  input  logic                                   operand16_ahead,
  output logic [3:0]                             length,       // 0: none of 1-12 (not yet known)
  output hpro_pkg::shape_t                       shape
);
  `PREDECODE_FIELDS
  logic        prefix, alone, operand16, two_byte;
  logic [12:1] plain, prefixed;                // the length from byte 0; from byte 1, after the prefix
  logic        plain_prefix, prefixed_prefix;
  assign prefix = predecoded[0][PREFIX];
  assign alone = prefix && predecoded[1][PREFIX];
  assign operand16 = operand16_ahead || (prefix && bytes[0] == 8'h66);
  instruction_length u_plain (.byte0(predecoded[0]), .byte1(predecoded[1]), .byte2(predecoded[2]),
                              .byte3(predecoded[3]), .opsize16(operand16_ahead), .prefix(plain_prefix),
                              .length(plain));
  instruction_length u_prefixed (.byte0(predecoded[1]), .byte1(predecoded[2]), .byte2(predecoded[3]),
                                 .byte3(predecoded[4]), .opsize16(operand16), .prefix(prefixed_prefix),
                                 .length(prefixed));
  assign two_byte = bytes[prefix] == 8'h0F;
  assign shape = alone ? hpro_pkg::PREFIX_SHAPE
               : {prefix, two_byte, opcode_shape[int'(prefix) + int'(two_byte)][two_byte][operand16]};
  always_comb begin
    length = alone ? 4'd1 : 4'd0;
    for (int n = 1; n <= 12; n++) begin
      if (!alone && prefix && prefixed[n]) length = 4'(n + 1);
      if (!prefix && plain[n]) length = 4'(n);
    end
  end
endmodule
