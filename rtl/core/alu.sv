// alu: add, subtract and the logic operations, with the i486's status flags
// (spec §2, the model's alu()). Combinational; in EX.
//
// Laid out for the whole-CPU timing (D75; Fable's measured block):
// - no masks in front of the adder: a carry out of bit 7 or 15 doesn't
//   depend on the bits above it, so the size only picks the flags' taps;
// - the adder written out (propagate and generate, a Sklansky prefix tree):
//   CF, AF and OF are its own carries, taken at the size's bits;
// - ZF without the sum: a + b + c is zero over the low n bits exactly when
//   each bit's a ^ b equals the carry a zero sum would bring into it (c at bit
//   0, a | b of the bit below elsewhere): one XNOR a bit and an AND tree;
// - the result isn't masked: the bits above the size are don't-care (WB
//   writes only the size's lanes; a store writes only the size's bytes).
// Subtraction adds ~b with the carry in inverted.
module alu (
  input  logic [31:0] a,
  input  logic [31:0] b,
  input  logic [2:0]  op,          // 0 ADD, 1 OR, 2 ADC, 3 SBB, 4 AND, 5 SUB, 6 XOR, 7 CMP (ModRM.reg's order)
  input  logic [1:0]  size,        // 0 byte, 1 word, 2 dword
  input  logic        carry_in,    // CF, for ADC and SBB
  output logic [31:0] result,      // the low `size` bytes are the result; the bits above are don't-care
  output logic [5:0]  flags        // {OF, SF, ZF, AF, PF, CF}
);
  logic subtract, use_carry, logic_op;
  assign subtract  = op == 3'd3 || op == 3'd5 || op == 3'd7;
  assign use_carry = op == 3'd2 || op == 3'd3;
  assign logic_op  = op == 3'd1 || op == 3'd4 || op == 3'd6;
  logic [2:0] size_hot;                         // byte, word, dword
  assign size_hot = {size == 2'd2, size == 2'd1, size == 2'd0};

  // the adder: propagate and generate, then the prefix carries (5 levels)
  logic [31:0] bx, p, g;
  logic        c0;
  assign bx = subtract ? ~b : b;
  assign c0 = use_carry ? (carry_in ^ subtract) : subtract;
  assign p = a ^ bx;
  assign g = a & bx;
  logic [5:0][31:0] gg /* verilator split_var */, pp /* verilator split_var */;   // level l: the group generate and propagate ending at each bit
  assign gg[0] = g;
  assign pp[0] = p;
  genvar l, i;                                  // (Quartus Standard: genvars declared apart, inside generate)
  generate
  for (l = 0; l < 5; l++) begin : g_level
    for (i = 0; i < 32; i++) begin : g_bit
      // (bit i joins the group below it when its bit l is set: Sklansky)
      localparam int J = ((i >> l) << l) - 1;
      if (((i >> l) & 1) == 1 && J >= 0) begin : g_join
        assign gg[l + 1][i] = gg[l][i] | (pp[l][i] & gg[l][J]);
        assign pp[l + 1][i] = pp[l][i] & pp[l][J];
      end else begin : g_pass
        assign gg[l + 1][i] = gg[l][i];
        assign pp[l + 1][i] = pp[l][i];
      end
    end
  end
  endgenerate
  logic [32:0] carry;                           // carry[i]: into bit i
  assign carry[0] = c0;
  generate
  for (i = 0; i < 32; i++) begin : g_carry
    assign carry[i + 1] = gg[5][i] | (pp[5][i] & c0);
  end
  endgenerate
  logic [31:0] sum, logic_result;
  assign sum = p ^ carry[31:0];
  assign logic_result = op == 3'd1 ? a | b : op == 3'd4 ? a & b : a ^ b;
  assign result = logic_op ? logic_result : sum;

  // the flags: the adder's carries at the size's bits; ZF beside the adder
  logic carry_top, carry_below_top, sign;
  assign carry_top       = (size_hot[0] & carry[8])  | (size_hot[1] & carry[16]) | (size_hot[2] & carry[32]);
  assign carry_below_top = (size_hot[0] & carry[7])  | (size_hot[1] & carry[15]) | (size_hot[2] & carry[31]);
  assign sign            = (size_hot[0] & result[7]) | (size_hot[1] & result[15]) | (size_hot[2] & result[31]);
  logic [31:0] zero_bit;
  assign zero_bit = logic_op ? ~logic_result : ~(p ^ {a[30:0] | bx[30:0], c0});
  logic z8, z16, z32;
  assign z8  = &zero_bit[7:0];
  assign z16 = z8 && &zero_bit[15:8];
  assign z32 = z16 && &zero_bit[31:16];
  assign flags[0] = !logic_op && (carry_top ^ subtract);               // CF (a borrow when subtracting)
  assign flags[1] = ~^result[7:0];                                     // PF: an even count of ones in the low byte
  assign flags[2] = !logic_op && (carry[4] ^ subtract);                // AF (a borrow when subtracting)
  assign flags[3] = (size_hot[0] & z8) | (size_hot[1] & z16) | (size_hot[2] & z32);   // ZF
  assign flags[4] = sign;                                              // SF
  assign flags[5] = !logic_op && (carry_top ^ carry_below_top);        // OF
endmodule
