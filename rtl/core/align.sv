`include "predecode.svh"
// align: finds the next two instructions at the fetch queue's head and lines
// each up at byte 0 for its decoder (spec §4). The length of an instruction
// starting at each of the first 14 bytes is computed at once from the
// predecode bits (HSoC's instruction_length, D20), so the second
// instruction's length is a choice among them by the first's, not a second
// decode. A 66h prefix is taken with its instruction; another prefix is an
// instruction of its own, length 1 (M1's decoder doesn't know it). A length
// counts every byte it looks at, so an instruction whose bytes aren't all
// in the queue comes out longer than what is there, or 0 (a byte past the
// end has no predecode bits). Combinational.
module align (
  input  logic [31:0][7:0]          bytes,         // the fetch queue, its head at 0
  input  logic [31:0][`PD_BITS-1:0] predecoded,
  input  logic [5:0]                available,
  output logic [1:0]                valid,         // whole instructions: the first, and the second after it
  output logic [1:0][3:0]           length,
  output logic [1:0][15:0][7:0]     window         // each instruction at byte 0
);
  localparam int STARTS = 14;                      // where the second can start: up to the longest first, 13

  // at[i]: the length of an instruction starting at byte i, one-hot (bit n: n bytes)
  logic [STARTS-1:0][13:1] at;
  genvar i;
  generate
  for (i = 0; i < STARTS; i++) begin : g_start
    logic [12:1] plain, prefixed;                  // from byte i; from byte i + 1 with 16-bit operands
    logic        plain_prefix, prefixed_prefix;    // (unused: a prefix's length, 1, is in the length)
    instruction_length u_plain (.byte0(predecoded[i]), .byte1(predecoded[i + 1]), .byte2(predecoded[i + 2]),
                                .byte3(predecoded[i + 3]), .opsize16(1'b0), .prefix(plain_prefix), .length(plain));
    instruction_length u_prefixed (.byte0(predecoded[i + 1]), .byte1(predecoded[i + 2]),
                                   .byte2(predecoded[i + 3]), .byte3(predecoded[i + 4]), .opsize16(1'b1),
                                   .prefix(prefixed_prefix), .length(prefixed));
    assign at[i] = bytes[i] == 8'h66 ? {prefixed, 1'b0} : {1'b0, plain};
  end
  endgenerate

  function automatic logic [3:0] binary(input logic [13:1] one_hot);
    binary = 4'd0;
    for (int n = 1; n <= 13; n++) if (one_hot[n]) binary = 4'(n);
  endfunction

  // the second: where the first ends
  logic [13:1] first, second;
  always_comb begin
    first = at[0];
    second = '0;
    window[1] = '0;
    for (int s = 1; s <= 13; s++)
      if (first[s]) begin
        second = second | at[s];
        window[1] = window[1] | bytes[s +: 16];
      end
  end
  assign window[0] = bytes[15:0];
  assign length[0] = binary(first);
  assign length[1] = binary(second);
  logic first_whole;
  assign first_whole = |first && 6'(length[0]) <= available;
  assign valid = {first_whole && |second && 6'(length[0]) + 6'(length[1]) <= available, first_whole};
endmodule
