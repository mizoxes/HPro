// integer_unit: one integer port's execution (spec §4): from a micro-op, its
// operands as operand read and the bypass prepared them, and the flags, the
// destination's whole register (a narrow result merged into the old value),
// the new flags, and a branch's outcome: a redirect when it went where fetch
// didn't, its target (the immediate, or operand a for an indirect jump,
// moved into fetch's frame: plus `fetch_base`; a far transfer's plus b, the
// new CS's base, step4_plan.md M6b3), and whether a relative one fell through. HSoC's ALU, shifter and bit unit do
// the arithmetic. Port 0 has the shifter (SHIFTER); the queue never sends a
// shift to port 1. A double shift (SHLD, SHRD) shifts its third source,
// the destination's old value, taking bits from a, by the count in b (by
// CL, b is FLAGS_WITH_COUNT's: the count, and the flags a count of 0 keeps).
// KIND_SYSTEM's and KIND_PROTECTION's micro-ops go to integer_check.sv (three
// clocks more, as a multiply). Combinational.
module integer_unit
  import hpro_pkg::*;
#(
  parameter bit SHIFTER = 1'b1
) (
  input  uop_t         uop,
  input  logic [31:0]  a,                // operand a: a high byte moved down; the bits above the size don't-care
  input  logic [31:0]  b,                // operand b the same, or the immediate
  input  logic [31:0]  base,             // source a's whole register: what a narrow result merges into
  input  logic [31:0]  c,                // the third source's whole register (hpro_pkg's reads_destination)
  input  logic [6:0]   shift_amount,     // a shift's count as the shifter takes it (shift_amount.sv)
  input  logic         shift_nothing,
  input  flags_t       flags_in,
  input  logic [1:0]   cpl,              // the committed CS selector's RPL (POPF's privilege rules)
  input  logic [31:0]  fetch_base,       // the frame of the linear addresses in flight (CS's base as of the last
                                         // flush)
  output logic [31:0]  value,            // the destination's whole register
  output flags_t       flags,            // all six, written or kept
  output logic         redirect,         // a branch taken
  output logic [31:0]  target,
  output logic         fell_through,     // ... a relative branch not taken (target: where it would have gone)
  output logic         raises            // an event (KIND_EVENT's: its value the event_t), taken at retirement
);
  // the ALU: the ALU group, INC/DEC (add or subtract the immediate 1), NEG (0 - b)
  logic [2:0]  alu_op;
  logic [31:0] alu_result;
  flags_t      alu_flags;
  assign alu_op = uop.kind == KIND_INC_DEC ? (uop.function_code[0] ? 3'd5 : 3'd0)
                : uop.kind == KIND_NEG ? 3'd5 : uop.function_code[2:0];
  alu u_alu (.a(uop.kind == KIND_NEG ? 32'd0 : a), .b, .op(alu_op), .size(uop.size), .carry_in(flags_in[CF]),
             .result(alu_result), .flags(alu_flags));

  logic        double;
  logic [31:0] shift_result;
  flags_t      shift_flags;
  assign double = double_shift(uop);
  generate
  if (SHIFTER) begin : g_shifter
    shifter u_shifter (.a(double ? c : a), .b(a), .amount(shift_amount), .nothing(shift_nothing),
                       .op(uop.function_code), .size(uop.size), .flags_in(double ? b[13:8] : flags_in),
                       .result(shift_result), .flags(shift_flags));
  end else begin : g_no_shifter
    assign shift_result = 'x;
    assign shift_flags = 'x;
  end
  endgenerate

  // the bit unit: BT* on a at b's bit (modulo the size), BSF / BSR of b at the size
  logic [31:0] bit_value, bit_result;
  logic        bit_writes;
  flags_t      bit_flags;
  assign bit_value = uop.function_code[2] ? (uop.size == 2'd1 ? {16'd0, b[15:0]} : b) : a;
  bit_unit u_bit (.value(bit_value), .bit_index(uop.size == 2'd1 ? {1'b0, b[3:0]} : b[4:0]),
                  .op(uop.function_code[2:0]), .flags_in, .result(bit_result), .writes(bit_writes), .flags(bit_flags));

  // a Jcc's, SETcc's or select's condition (its opcode's low nibble): the pair's first, inverted by bit 0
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
  // a LOOP's or JECXZ's: on ECX (operand a) and ZF
  logic ecx_zero, looping;
  assign ecx_zero = a == 32'd0;
  always_comb
    case (uop.function_code[1:0])
      2'(LOOP_NE):  looping = !ecx_zero && !flags_in[ZF];
      2'(LOOP_E):   looping = !ecx_zero && flags_in[ZF];
      2'(LOOP_ANY): looping = !ecx_zero;
      default:      looping = ecx_zero;            // JECXZ
    endcase
  // a POPF whose decoded flags are not the ones it was decoded with (its immediate's): to the next instruction.
  // POPFW pops no ID: it keeps the decoders'; IOPL changes only at CPL 0, IF only at CPL <= IOPL (the model's
  // privilege rules: kept, the decoders'). FLAGS_LOAD (IRET's, at the level it ran at) is POPF's image without
  // the redirect; FLAGS_HANDLER (a delivery's) the image pushed, TF and RF cleared, IF too by an interrupt gate
  logic        popf, flags_load, handler, popf_redirect;
  logic [31:0] popped, unwritable;       // (unwritable: the bits the decoders' image keeps)
  assign popf = uop.kind == KIND_FLAGS && uop.function_code == 4'(FLAGS_POPF);
  assign flags_load = uop.kind == KIND_FLAGS && uop.function_code == 4'(FLAGS_LOAD);
  assign handler = uop.kind == KIND_FLAGS && uop.function_code == 4'(FLAGS_HANDLER);
  assign unwritable = (uop.size == 2'd2 ? 32'd0 : 32'hFFFF_0000) | (cpl != 2'd0 ? 32'h3000 : 32'd0)
                    | (cpl > uop.immediate[IOPL+1:IOPL] ? 32'h0200 : 32'd0);
  assign popped = (a & ~unwritable | uop.immediate & unwritable)
                & ~(32'(handler && !b[24]) << IF | 32'(handler) << RF | 32'(handler) << TF);
  assign popf_redirect = popf && decoded_of(popped) != decoded_of(uop.immediate);
  // a branch redirects when it goes where fetch didn't: a relative one taken or not against its prediction, an
  // indirect one to a target other than the one predicted (its immediate); to where it goes, or a relative one
  // not taken to its fall-through (commit adds the length: the target stays, for the BTB). A far transfer
  // whose CS base isn't fetch's redirects too, to flush with the new frame (as it retires: integer_port.sv),
  // and a delivery's or IRET's always (JUMP_ALWAYS)
  logic        relative, taken, far;
  logic [31:0] jump_target;
  assign relative = uop.kind == KIND_BRANCH || uop.kind == KIND_LOOP;
  assign taken = uop.kind == KIND_BRANCH ? !uop.conditional || condition : looping;
  assign far = uop.function_code[JUMP_FAR];
  assign jump_target = (uop.size == 2'd1 ? {16'd0, a[15:0]} : a)
                     + (uop.function_code[JUMP_ALWAYS] ? 32'd0 : far ? b : fetch_base);
  assign redirect = relative && taken != uop.predicted_taken
                 || uop.kind == KIND_JUMP && (jump_target != uop.immediate || far && b != fetch_base
                                              || uop.function_code[JUMP_ALWAYS])
                 || popf_redirect;
  assign target = uop.kind == KIND_JUMP ? jump_target : popf ? uop.eip + 32'(uop.length) : uop.immediate;
  assign fell_through = relative && !taken;
  assign raises = uop.kind == KIND_EVENT && (!uop.function_code[EVENT_ON_OVERFLOW] || flags_in[OF]);

  // the result at the micro-op's size, then merged into the destination's old value (a's register; or the
  // third source: hpro_pkg's merges_into_third)
  logic [31:0] result, merged_into;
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
      KIND_CONVERT:
        case (uop.function_code)
          4'(CONVERT_CBW):    result = {16'd0, {8{b[7]}}, b[7:0]};
          4'(CONVERT_CWDE):   result = {{16{b[15]}}, b[15:0]};
          4'(CONVERT_CWD):    result = {16'd0, {16{b[15]}}};
          4'(CONVERT_CDQ):    result = {32{b[31]}};
          4'(CONVERT_ZERO8):  result = {24'd0, b[7:0]};
          4'(CONVERT_ZERO16): result = {16'd0, b[15:0]};
          4'(CONVERT_SIGN8):  result = {{24{b[7]}}, b[7:0]};
          4'(CONVERT_SIGN16): result = {{16{b[15]}}, b[15:0]};
          default:            result = {b[7:0], b[15:8], b[23:16], b[31:24]};   // BSWAP
        endcase
      KIND_FLAGS:
        case (uop.function_code)
          4'(FLAGS_CLC):  flags[CF] = 1'b0;
          4'(FLAGS_STC):  flags[CF] = 1'b1;
          4'(FLAGS_CMC):  flags[CF] = !flags_in[CF];
          4'(FLAGS_LAHF): result = {24'd0, flags_in[SF], flags_in[ZF], 1'b0, flags_in[AF], 1'b0, flags_in[PF], 1'b1,
                                    flags_in[CF]};
          4'(FLAGS_SAHF): flags = {flags_in[OF], a[7], a[6], a[4], a[2], a[0]};
          4'(FLAGS_DECODED): result = uop.immediate;
          4'(FLAGS_PUSHF): result = uop.immediate | {20'd0, flags_in[OF], 3'd0, flags_in[SF], flags_in[ZF], 1'b0,
                                    flags_in[AF], 1'b0, flags_in[PF], 1'b1, flags_in[CF]};
          4'(FLAGS_WITH_COUNT): result = {18'd0, flags_in, a[7:0]};
          default:        begin                                                          // POPF, FLAGS_LOAD, FLAGS_HANDLER: the image's
                            flags = {a[11], a[7], a[6], a[4], a[2], a[0]};               // flags, and its decoded ones
                            result = popped;                                             // on to commit
                          end
        endcase
      KIND_SETCC:   result = {31'd0, condition};
      KIND_SELECT:  result = condition ? b : a;
      KIND_BIT:     begin result = bit_writes ? bit_result : a; flags = bit_flags; end
      KIND_EVENT:   result = b;
      default: ;
    endcase
    merged_into = merges_into_third(uop) ? c : base;
    case (popf || flags_load ? 2'd2 : uop.size)   // (POPF's value is the image whole: its size is what it popped)
      2'd0: value = uop.destination.high_byte ? {merged_into[31:16], result[7:0], merged_into[7:0]}
                                              : {merged_into[31:8], result[7:0]};
      2'd1: value = {merged_into[31:16], result[15:0]};
      default: value = result;
    endcase
  end
endmodule
