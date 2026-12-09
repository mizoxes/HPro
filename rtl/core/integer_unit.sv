// integer_unit: one integer port's execution (spec §4): from a micro-op and
// its sources' whole registers and flags, the destination's whole register
// (a narrow result merged into the old value), the new flags, and a branch's
// outcome. HSoC's ALU and shifter do the arithmetic. Port 0 has the shifter
// (SHIFTER); the queue never sends a shift to port 1. Combinational.
module integer_unit
  import hpro_pkg::*;
#(
  parameter bit SHIFTER = 1'b1
) (
  input  uop_t         uop,
  input  logic [31:0]  a_register,       // source a's whole register: the merge base (0 without one)
  input  logic [31:0]  b_register,       // source b's whole register (0 without one)
  input  flags_t       flags_in,
  output logic [31:0]  value,            // the destination's whole register
  output flags_t       flags,            // all six, written or kept
  output logic         redirect,         // a branch taken
  output logic [31:0]  target
);
  // the operands: a byte source may be a high byte; the bits above the size are don't-care
  logic [31:0] a, b;
  assign a = uop.source_a.high_byte ? {24'd0, a_register[15:8]} : a_register;
  assign b = uop.use_immediate ? uop.immediate
           : uop.source_b.high_byte ? {24'd0, b_register[15:8]} : b_register;

  // the ALU: the ALU group, INC/DEC (add or subtract 1), NEG (0 - a)
  logic [2:0]  alu_op;
  logic [31:0] alu_a, alu_b, alu_result;
  flags_t      alu_flags;
  always_comb begin
    alu_op = uop.function_code[2:0];
    alu_a = a;
    alu_b = b;
    case (uop.kind)
      KIND_INC_DEC: begin alu_op = uop.function_code[0] ? 3'd5 : 3'd0; alu_b = 32'd1; end
      KIND_NEG:     begin alu_op = 3'd5; alu_a = 32'd0; alu_b = a; end
      default: ;
    endcase
  end
  alu u_alu (.a(alu_a), .b(alu_b), .op(alu_op), .size(uop.size), .carry_in(flags_in[CF]),
             .result(alu_result), .flags(alu_flags));

  logic [31:0] shift_result;
  flags_t      shift_flags;
  generate
  if (SHIFTER) begin : g_shifter
    shifter u_shifter (.a, .b(32'd0), .count(b[4:0]), .op(uop.function_code), .size(uop.size),
                       .flags_in, .result(shift_result), .flags(shift_flags));
  end else begin : g_no_shifter
    assign shift_result = 'x;
    assign shift_flags = 'x;
  end
  endgenerate

  // a Jcc's condition (its opcode's low nibble): the pair's first, inverted by bit 0
  logic condition;
  always_comb begin
    case (uop.function_code[3:1])
      3'd0: condition = flags_in[OF];
      3'd1: condition = flags_in[CF];
      3'd2: condition = flags_in[ZF];
      3'd3: condition = flags_in[CF] | flags_in[ZF];
      3'd4: condition = flags_in[SF];
      3'd5: condition = flags_in[PF];
      3'd6: condition = flags_in[SF] ^ flags_in[OF];
      default: condition = (flags_in[SF] ^ flags_in[OF]) | flags_in[ZF];
    endcase
    condition = condition ^ uop.function_code[0];
  end
  assign redirect = uop.kind == KIND_BRANCH && (!uop.conditional || condition);
  assign target = uop.immediate;

  // the result at the micro-op's size, then merged into the destination's old value
  logic [31:0] result;
  always_comb begin
    result = alu_result;
    flags = flags_in;
    case (uop.kind)
      KIND_ALU:     flags = alu_flags;
      KIND_INC_DEC: flags = {alu_flags[5:1], flags_in[CF]};
      KIND_NEG:     flags = alu_flags;
      KIND_NOT:     result = ~a;
      KIND_MOVE:    result = b;
      KIND_SHIFT:   begin result = shift_result; flags = shift_flags; end
      KIND_LEA:     result = a + (b << uop.scale) + uop.immediate;
      KIND_EXTEND:
        case (uop.function_code[1:0])
          2'd0: result = {16'd0, {8{b[7]}}, b[7:0]};          // CBW
          2'd1: result = {{16{b[15]}}, b[15:0]};              // CWDE
          2'd2: result = {16'd0, {16{b[15]}}};                // CWD
          default: result = {32{b[31]}};                      // CDQ
        endcase
      KIND_FLAGS:
        case (uop.function_code[1:0])
          2'd0: flags[CF] = 1'b0;                             // CLC
          2'd1: flags[CF] = 1'b1;                             // STC
          default: flags[CF] = !flags_in[CF];                 // CMC
        endcase
      default: ;
    endcase
    case (uop.size)
      2'd0: value = uop.destination.high_byte ? {a_register[31:16], result[7:0], a_register[7:0]}
                                              : {a_register[31:8], result[7:0]};
      2'd1: value = {a_register[31:16], result[15:0]};
      default: value = result;
    endcase
  end
endmodule
