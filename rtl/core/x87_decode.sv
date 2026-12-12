// x87_decode: an x87 instruction (D8h to DFh) for the decoder (step4_plan.md
// M5): its operation micro-op, its operands named by the value names the
// stack's slots hold (hpro_pkg's x87_stack_t, the decoders' state in program
// order), the stack after it, and its effect at retirement (x87_effect_t).
// A push takes the name of the slot below TOP; FXCH swaps two slots' names,
// so it moves no value and its micro-op has no work (done at allocation, as
// FNOP, FINCSTP, FDECSTP and FFREE). M5a1's set: the register forms that
// move values, the constants, FCHS, FABS, FXCH, FNOP, FINCSTP, FDECSTP,
// FFREE, FST(P) ST(i), FNCLEX, FNINIT, FNSTSW AX, and DB E0, E1, E4 (the
// i487's no-ops); M5a2a's, the loads: FLD m32, FLD m64 and FLDCW, a converted
// load (hpro_pkg's x87_format_t) into the pushed name or the control word;
// M5a2b's, the stores: FST(P) m32 and m64 (converted),
// FNSTCW, and FNSTSW m16 (the status word, KIND_X87_STATE, into the
// temporary, then stored);
// M5a3b's: FLD m80 (its significand into the x87 temporary, the sign and
// exponent into the pushed name, joined: X87_JOIN) and FSTP m80 (the
// significand stored, then the sign and exponent), their bits as they are;
// M5b2's: FADD, FSUB and FSUBR, their popping forms and m32 and m64 (the
// operand loaded into the x87 temporary first), FSUBR as FSUB with its
// operands swapped; M5b3's compares: FCOM, FCOMP (D8, DC's aliases, m32,
// m64), FCOMPP, FUCOM, FUCOMP, FUCOMPP, FTST and FXAM (an empty ST(0) is
// the decoder's to say), setting all four condition codes; M5b3b's
// integers: FILD m16, m32, m64 and FIST(P) m16, m32, FISTP m64 (an integer
// format), FIADD, FISUB, FISUBR, FICOM and FICOMP m16 and m32 (the m32 and
// m64 forms' with the operand an integer); M5b4b's FMUL, FMULP and FIMUL,
// in the arithmetic forms' places (/1); M5c2's FDIV, FDIVR, their popping
// forms, FIDIV and FIDIVR (/6, /7), and FSQRT; M5d2's FPREM and FPREM1 (the
// divider's), FRNDINT, FSCALE and FXTRACT (the exponent unit's: FXTRACT
// two micro-ops, `second_operation` its exponent's), FBLD and FBSTP (the
// BCD unit's: FBLD loaded as FLD m80, converted in place of the join;
// FBSTP converted into the x87 temporary, stored from it as FSTP m80);
// M5d3's FSIN, FCOS, FSINCOS, FPTAN, FPATAN, F2XM1, FYL2X and FYL2XP1 (the
// transcendental unit's: FSINCOS two, its cosine pushed first, its sine
// `second_operation`; FPTAN two, its 1.0 pushed first, its tangent
// `second_operation`); M5d4's images, FNSTENV, FLDENV, FNSAVE and FRSTOR
// (x87_image.sv's micro-ops; FNSAVE's effect FNINIT's, FLDENV's and
// FRSTOR's none, their loads' state words applied as they commit).
// The decoder puts a memory form's register, size and format in its
// load or store micro-ops (m80's: the significand's; the decoder adds the
// sign and exponent's word). A stack fault (a read of an empty register, a
// push onto a full one) is known here, from the state (M5d1): the
// instruction takes the assist, and its long form is its masked response,
// X87_STACK_FAULT micro-ops (`fault_operation`, and `fault_second` for FXCH
// of two empty registers and FXTRACT) writing the indefinite where it writes
// a value:
// its load, if any, a dword into the temporary (FDP's), its store, if any,
// the x87 temporary's (the indefinite in its format). The slot it writes is
// full after it. Combinational.
module x87_decode
  import hpro_pkg::*;
(
  input  logic [2:0]  escape,            // the opcode less D8h
  input  logic [7:0]  modrm,
  input  x87_stack_t  stack_before,           // the stack before it
  output logic        known,             // in the set
  output logic        faults,            // ... with a stack fault: the masked response (its long form):
  output uop_t        fault_operation,   // ... the indefinite where it writes, IE, SF
  output uop_t        fault_second,      // ... and a second register it writes (FXCH of two empty, FXTRACT,
                                         // FSINCOS)
  output uop_t        operation,
  output uop_t        second_operation,  // a second operation (FXTRACT's exponent, FSINCOS's sine: its form's
                                         // post)
  output logic [1:0]  memory_size,       // a memory form's operand: its size (hpro_pkg's)
  output register_t   memory_register,   // ... the register its load writes or its store stores
  output x87_format_t memory_format,     // ... its format
  output logic        memory_stores,     // ... a store (else a load)
  output logic        data_pointer,      // ... and whether FDP takes its offset (not a control instruction)
  output x87_effect_t effect,            // (`after`: the stack after it)
  output logic        stack_unknown      // FLDENV, FRSTOR: the stack after it is its image's (front_end.sv)
);
  logic [2:0] reg_field, i;
  assign reg_field = modrm[5:3];
  assign i = modrm[2:0];

  // ST(k)'s slot, name and emptiness; the slot a push fills
  function automatic logic [2:0] slot(input logic [2:0] k);
    slot = stack_before.top + k;
  endfunction
  function automatic register_t name_register(input logic [2:0] name);
    name_register = '{valid: 1'b1, number: 5'(X87_NAME) + 5'(name), high_byte: 1'b0};
  endfunction
  logic [2:0] pushed;
  assign pushed = stack_before.top - 3'd1;
  register_t st0, st1, sti, new_top;
  assign st0 = name_register(stack_before.names[slot(3'd0)]);
  assign st1 = name_register(stack_before.names[slot(3'd1)]);
  assign sti = name_register(stack_before.names[slot(i)]);
  assign new_top = name_register(stack_before.names[pushed]);
  logic st0_empty, st1_empty, sti_empty, push_full;
  assign st0_empty = stack_before.empty[slot(3'd0)];
  assign st1_empty = stack_before.empty[slot(3'd1)];
  assign sti_empty = stack_before.empty[slot(i)];
  assign push_full = !stack_before.empty[pushed];

  localparam register_t AX = '{valid: 1'b1, number: 5'd0, high_byte: 1'b0};
  localparam register_t CONTROL_REGISTER = '{valid: 1'b1, number: 5'(CONTROL), high_byte: 1'b0};
  localparam register_t TEMPORARY_REGISTER = '{valid: 1'b1, number: 5'(TEMPORARY), high_byte: 1'b0};
  localparam register_t X87_TEMPORARY_REGISTER = '{valid: 1'b1, number: 5'(X87_TEMPORARY), high_byte: 1'b0};

  // an operation of the adder's: destination = first + second, or first - second
  function automatic uop_t arithmetic(input x87_function_t which, input register_t destination, input register_t first,
                                      input register_t second);
    arithmetic = '0;
    arithmetic.kind = KIND_X87;
    arithmetic.size = 2'd2;
    arithmetic.function_code = 4'(which);
    arithmetic.destination = destination;
    arithmetic.source_a = first;
    arithmetic.source_b = second;
  endfunction
  // a memory form's operand, by its escape's group (D8 and D9: m32; DC, DD: m64; DA, DB: an m32 integer; DE,
  // DF: an m16 integer), but for DF's m64 integer (FILD /5, FISTP /7)
  logic [1:0]  operand_size;
  x87_format_t operand_format;
  always_comb begin
    case (escape[2:1])
      2'b00: {operand_size, operand_format} = {2'd2, X87_FORMAT_SINGLE};
      2'b10: {operand_size, operand_format} = {2'd3, X87_FORMAT_DOUBLE};
      2'b01: {operand_size, operand_format} = {2'd2, X87_FORMAT_INTEGER};
      default: {operand_size, operand_format} = {escape[0] && reg_field[2] ? 2'd3 : 2'd1, X87_FORMAT_INTEGER};
    endcase
  end
  // an operation's memory operand's format (its load raises no DE: the operation does)
  function automatic x87_format_t as_operand(input x87_format_t format);
    case (format)
      X87_FORMAT_SINGLE: as_operand = X87_FORMAT_SINGLE_OPERAND;
      X87_FORMAT_DOUBLE: as_operand = X87_FORMAT_DOUBLE_OPERAND;
      default:           as_operand = format;
    endcase
  endfunction
  // the arithmetic forms by ModRM's reg: /0 FADD, /1 FMUL, /4 FSUB, /5 FSUBR, /6 FDIV, /7 FDIVR (/5 and /7 the
  // operation of /4 and /6, its operands swapped: `reversed`)
  logic          arithmetic_form, reversed;
  x87_function_t arithmetic_function;
  assign arithmetic_form = reg_field != 3'd2 && reg_field != 3'd3;
  assign reversed = reg_field == 3'd5 || reg_field == 3'd7;
  always_comb
    case (reg_field)
      3'd1:       arithmetic_function = X87_MULTIPLY;
      3'd4, 3'd5: arithmetic_function = X87_SUBTRACT;
      3'd6, 3'd7: arithmetic_function = X87_DIVIDER;   // (the immediate 0: DIVIDER_QUOTIENT)
      default:    arithmetic_function = X87_ADD;
    endcase
  // a compare's or FXAM's micro-op: ST(0) against b, the condition codes its result
  function automatic uop_t compare(input x87_function_t which, input register_t second);
    compare = '0;
    compare.kind = KIND_X87;
    compare.size = 2'd2;
    compare.function_code = 4'(which);
    compare.source_a = st0;
    compare.source_b = second;
  endfunction
  // the register compares: FCOM, FCOMP ST(i) (D8 D0-DF; DC's the same), FUCOM, FUCOMP ST(i) (DD E0-EF), and
  // FCOMPP (DE D9), FUCOMPP (DA E9) against ST(1) (their i), popping twice
  logic       register_compare;
  logic [1:0] compare_pops;
  assign register_compare = (escape == 3'd0 || escape == 3'd4) && reg_field[2:1] == 2'b01
                         || escape == 3'd5 && reg_field[2:1] == 2'b10
                         || escape == 3'd6 && modrm == 8'hD9 || escape == 3'd2 && modrm == 8'hE9;
  assign compare_pops = escape == 3'd6 || escape == 3'd2 ? 2'd2 : 2'(reg_field[0]);

  logic      in_set, control;            // control: FIP and FOP stay (the model's control instructions)
  logic      loads_image;                // FLDENV, FRSTOR: no effect of their own (their loads' state words)
  register_t written;                    // the register a stack fault's response writes (none: a compare's)
  register_t written_second;             // ... and a second one (none: '0)
  logic      overflow;                   // ... a push onto a full register (C1), else a read of an empty one
                                         // (which comes first when both: the host's)
  x87_stack_t after;
  always_comb begin
    operation = '0;
    operation.kind = KIND_NOP;
    operation.size = 2'd2;
    after = stack_before;
    in_set = 1'b0;
    faults = 1'b0;
    written = '0;
    written_second = '0;
    second_operation = '0;
    overflow = 1'b0;
    control = 1'b0;
    loads_image = 1'b0;
    effect = '0;
    memory_size = 2'd2;
    memory_register = '0;
    memory_format = X87_FORMAT_NONE;
    memory_stores = 1'b0;
    if (modrm[7:6] != 2'd3)
      case ({escape, reg_field})
        {3'd1, 3'd0}, {3'd5, 3'd0}, {3'd3, 3'd0}, {3'd7, 3'd0}, {3'd7, 3'd5}: begin   // FLD, FILD; FILD m64
          in_set = 1'b1;
          faults = push_full;
          {written, overflow} = {new_top, 1'b1};
          memory_size = operand_size;
          memory_register = new_top;
          memory_format = operand_format;
          after.top = pushed;
          after.empty[pushed] = 1'b0;
          effect.condition_mask[1] = 1'b1;
        end
        {3'd0, 3'd0}, {3'd0, 3'd1}, {3'd0, 3'd4}, {3'd0, 3'd5}, {3'd0, 3'd6}, {3'd0, 3'd7},   // FADD ... FDIVR
        {3'd4, 3'd0}, {3'd4, 3'd1}, {3'd4, 3'd4}, {3'd4, 3'd5}, {3'd4, 3'd6}, {3'd4, 3'd7},
        {3'd2, 3'd0}, {3'd2, 3'd1}, {3'd2, 3'd4}, {3'd2, 3'd5}, {3'd2, 3'd6}, {3'd2, 3'd7},   // FIADD ... FIDIVR
        {3'd6, 3'd0}, {3'd6, 3'd1}, {3'd6, 3'd4}, {3'd6, 3'd5}, {3'd6, 3'd6}, {3'd6, 3'd7}: begin
          in_set = 1'b1;
          faults = st0_empty;
          operation = reversed ? arithmetic(arithmetic_function, st0, X87_TEMPORARY_REGISTER, st0)
                               : arithmetic(arithmetic_function, st0, st0, X87_TEMPORARY_REGISTER);
          written = st0;
          after.empty[slot(3'd0)] = 1'b0;
          memory_size = operand_size;
          memory_register = X87_TEMPORARY_REGISTER;
          memory_format = as_operand(operand_format);
          operation.x87_format = memory_format;
          effect.condition_mask[1] = 1'b1;
        end
        {3'd0, 3'd2}, {3'd0, 3'd3}, {3'd4, 3'd2}, {3'd4, 3'd3},          // FCOM, FCOMP
        {3'd2, 3'd2}, {3'd2, 3'd3}, {3'd6, 3'd2}, {3'd6, 3'd3}: begin    // FICOM, FICOMP
          in_set = 1'b1;
          faults = st0_empty;
          operation = compare(X87_COMPARE, X87_TEMPORARY_REGISTER);
          memory_size = operand_size;
          memory_register = X87_TEMPORARY_REGISTER;
          memory_format = as_operand(operand_format);
          operation.x87_format = memory_format;
          if (reg_field[0]) begin
            after.empty[slot(3'd0)] = 1'b1;
            after.top = stack_before.top + 3'd1;
          end
          effect.condition_mask = 4'b1111;
        end
        {3'd3, 3'd5}, {3'd7, 3'd4}: begin                 // FLD m80, FBLD
          in_set = 1'b1;
          faults = push_full;
          {written, overflow} = {new_top, 1'b1};
          operation = arithmetic(escape[2] ? X87_BCD : X87_JOIN, new_top, X87_TEMPORARY_REGISTER, new_top);
          operation.immediate = 32'(BCD_LOAD);
          memory_size = 2'd3;
          memory_register = X87_TEMPORARY_REGISTER;
          memory_format = X87_FORMAT_SIGNIFICAND;
          after.top = pushed;
          after.empty[pushed] = 1'b0;
          effect.condition_mask[1] = 1'b1;
        end
        {3'd3, 3'd7}, {3'd7, 3'd6}: begin                 // FSTP m80, FBSTP
          in_set = 1'b1;
          faults = st0_empty;
          written = X87_TEMPORARY_REGISTER;
          if (escape[2]) begin
            operation = arithmetic(X87_BCD, X87_TEMPORARY_REGISTER, st0, st0);
            operation.immediate = 32'(BCD_STORE);
          end
          memory_size = 2'd3;
          memory_register = escape[2] ? X87_TEMPORARY_REGISTER : st0;
          memory_format = X87_FORMAT_SIGNIFICAND;
          memory_stores = 1'b1;
          after.empty[slot(3'd0)] = 1'b1;
          after.top = stack_before.top + 3'd1;
          effect.condition_mask[1] = 1'b1;
        end
        {3'd1, 3'd5}: begin                               // FLDCW
          in_set = 1'b1;
          control = 1'b1;
          memory_size = 2'd1;
          memory_register = CONTROL_REGISTER;
          memory_format = X87_FORMAT_CONTROL_WORD;
        end
        {3'd1, 3'd2}, {3'd1, 3'd3}, {3'd5, 3'd2}, {3'd5, 3'd3},          // FST(P) m32, m64
        {3'd3, 3'd2}, {3'd3, 3'd3}, {3'd7, 3'd2}, {3'd7, 3'd3}, {3'd7, 3'd7}: begin   // FIST(P); FISTP m64
          in_set = 1'b1;
          faults = st0_empty;
          written = X87_TEMPORARY_REGISTER;
          memory_size = operand_size;
          memory_register = st0;
          memory_format = operand_format;
          memory_stores = 1'b1;
          if (reg_field[0]) begin
            after.empty[slot(3'd0)] = 1'b1;
            after.top = stack_before.top + 3'd1;
          end
          effect.condition_mask[1] = 1'b1;
        end
        {3'd1, 3'd7}: begin                               // FNSTCW
          in_set = 1'b1;
          control = 1'b1;
          memory_size = 2'd1;
          memory_register = CONTROL_REGISTER;
          memory_stores = 1'b1;
        end
        {3'd1, 3'd4}, {3'd5, 3'd4}, {3'd1, 3'd6}: begin   // FLDENV, FRSTOR, FNSTENV (x87_image.sv's micro-ops;
          in_set = 1'b1;                                  // an image's stack is the loads', applied as they
          control = 1'b1;                                 // commit: `stack_unknown`)
          loads_image = !reg_field[1];
        end
        {3'd5, 3'd6}: begin                               // FNSAVE: its stores, then FNINIT's state
          in_set = 1'b1;
          control = 1'b1;
          effect.action = STATUS_INITIALIZE;
          after.top = 3'd0;
          after.empty = 8'hFF;
        end
        {3'd5, 3'd7}: begin                               // FNSTSW m16
          in_set = 1'b1;
          control = 1'b1;
          operation.kind = KIND_X87_STATE;
          operation.x87_state = STATE_STATUS;
          operation.size = 2'd1;
          operation.destination = TEMPORARY_REGISTER;
          memory_size = 2'd1;
          memory_register = TEMPORARY_REGISTER;
          memory_stores = 1'b1;
        end
        default: ;
      endcase
    else if (register_compare) begin
      in_set = 1'b1;
      faults = st0_empty || sti_empty;
      operation = compare(escape == 3'd2 || escape == 3'd5 ? X87_COMPARE_UNORDERED : X87_COMPARE, sti);
      if (compare_pops != 2'd0) begin
        after.empty[slot(3'd0)] = 1'b1;
        after.empty[slot(3'd1)] = compare_pops == 2'd2 || stack_before.empty[slot(3'd1)];
        after.top = stack_before.top + 3'(compare_pops);
      end
      effect.condition_mask = 4'b1111;
    end else
      case (escape)
        3'd1:
          case (reg_field)
            3'd0: begin                                   // FLD ST(i)
              in_set = 1'b1;
              faults = sti_empty || push_full;
              {written, overflow} = {new_top, push_full && !sti_empty};
              operation.kind = KIND_X87;
              operation.function_code = 4'(X87_MOVE);
              operation.destination = new_top;
              operation.source_b = sti;
              after.top = pushed;
              after.empty[pushed] = 1'b0;
              effect.condition_mask[1] = 1'b1;
            end
            3'd1: begin                                   // FXCH ST(i): the names swapped
              in_set = 1'b1;
              faults = st0_empty || sti_empty;
              written = st0_empty ? st0 : sti;
              written_second = st0_empty && sti_empty ? sti : '0;
              after.names[slot(3'd0)] = stack_before.names[slot(i)];
              after.names[slot(i)] = stack_before.names[slot(3'd0)];
              after.empty[slot(3'd0)] = 1'b0;
              after.empty[slot(i)] = 1'b0;
              effect.condition_mask[1] = 1'b1;
            end
            3'd2: in_set = i == 3'd0;                     // FNOP
            3'd4:
              if (i == 3'd4 || i == 3'd5) begin           // FTST, FXAM (an empty ST(0) examined: no fault)
                in_set = 1'b1;
                faults = i == 3'd4 && st0_empty;
                operation = compare(i[0] ? X87_EXAMINE : X87_TEST, '0);
                operation.immediate[0] = st0_empty;
                effect.condition_mask = 4'b1111;
              end else begin                              // FCHS, FABS
                in_set = i == 3'd0 || i == 3'd1;
                faults = st0_empty;
                written = st0;
                after.empty[slot(3'd0)] = 1'b0;
                operation = arithmetic(X87_SIGN, st0, '0, st0);
                operation.immediate[0] = i[0];            // (FABS: the sign cleared)
                effect.condition_mask[1] = 1'b1;
              end
            3'd5: begin                                   // FLD1 FLDL2T FLDL2E FLDPI FLDLG2 FLDLN2 FLDZ
              in_set = i != 3'd7;
              faults = push_full;
              {written, overflow} = {new_top, 1'b1};
              operation.kind = KIND_X87;
              operation.function_code = 4'(X87_CONSTANT);
              operation.immediate = 32'(i);
              operation.destination = new_top;
              after.top = pushed;
              after.empty[pushed] = 1'b0;
              effect.condition_mask[1] = 1'b1;
            end
            3'd6:
              if (i == 3'd5) begin                        // FPREM1
                in_set = 1'b1;
                faults = st0_empty || st1_empty;
                written = st0;
                after.empty[slot(3'd0)] = 1'b0;
                operation = arithmetic(X87_DIVIDER, st0, st0, st1);
                operation.immediate = 32'(DIVIDER_REMAINDER_NEAREST);
                effect.condition_mask = 4'b1111;
              end else if (i == 3'd4) begin               // FXTRACT: the significand pushed, then the exponent
                in_set = 1'b1;                            // into ST(0)'s register (read by both)
                faults = st0_empty || push_full;
                {written, overflow} = {new_top, push_full && !st0_empty};
                written_second = st0;
                operation = arithmetic(X87_EXPONENT, new_top, st0, st0);
                operation.immediate = 32'(EXPONENT_SIGNIFICAND);
                second_operation = arithmetic(X87_EXPONENT, st0, st0, st0);
                second_operation.immediate = 32'(EXPONENT_EXPONENT);
                after.top = pushed;
                after.empty[pushed] = 1'b0;
                after.empty[slot(3'd0)] = 1'b0;
                effect.condition_mask[1] = 1'b1;
              end else if (i == 3'd2) begin               // FPTAN: 1.0 pushed (a special's value; none out of
                in_set = 1'b1;                            // range: C2), then the tangent into ST(0)'s register
                faults = st0_empty || push_full;
                {written, overflow} = {new_top, push_full && !st0_empty};
                written_second = st0;
                operation = arithmetic(X87_CONSTANT, new_top, '0, st0);
                operation.immediate = 32'(CONSTANT_TANGENT_ONE);
                second_operation = arithmetic(X87_TRANSCENDENTAL, st0, '0, st0);
                second_operation.immediate = 32'(TRANSCENDENTAL_TANGENT);
                after.top = pushed;
                after.empty[pushed] = 1'b0;
                after.empty[slot(3'd0)] = 1'b0;
                effect.condition_mask = 4'b0110;
              end else if (i == 3'd3 || i == 3'd1) begin  // FPATAN, FYL2X: atan(ST(1) / ST(0)), ST(1) log2 ST(0)
                in_set = 1'b1;                            // into ST(1), popped
                faults = st0_empty || st1_empty;
                written = st1;
                operation = arithmetic(X87_TRANSCENDENTAL, st1, st1, st0);
                operation.immediate = i[1] ? 32'(TRANSCENDENTAL_ARCTANGENT) : 32'(TRANSCENDENTAL_LOGARITHM);
                after.empty[slot(3'd0)] = 1'b1;
                after.empty[slot(3'd1)] = 1'b0;
                after.top = stack_before.top + 3'd1;
                effect.condition_mask[1] = 1'b1;
              end else if (i == 3'd0) begin               // F2XM1
                in_set = 1'b1;
                faults = st0_empty;
                written = st0;
                after.empty[slot(3'd0)] = 1'b0;
                operation = arithmetic(X87_TRANSCENDENTAL, st0, '0, st0);
                operation.immediate = 32'(TRANSCENDENTAL_EXPONENTIAL);
                effect.condition_mask[1] = 1'b1;
              end else begin                              // FDECSTP (F6), FINCSTP (F7)
                in_set = i == 3'd6 || i == 3'd7;
                after.top = i[0] ? stack_before.top + 3'd1 : pushed;
                effect.condition_mask[1] = 1'b1;
              end
            3'd7:
              if (i == 3'd2) begin                        // FSQRT
                in_set = 1'b1;
                faults = st0_empty;
                written = st0;
                after.empty[slot(3'd0)] = 1'b0;
                operation = arithmetic(X87_DIVIDER, st0, st0, st0);
                operation.immediate = 32'(DIVIDER_ROOT);
                effect.condition_mask[1] = 1'b1;
              end else if (i == 3'd1) begin               // FYL2XP1: ST(1) log2(1 + ST(0)) into ST(1), popped
                in_set = 1'b1;
                faults = st0_empty || st1_empty;
                written = st1;
                operation = arithmetic(X87_TRANSCENDENTAL, st1, st1, st0);
                operation.immediate = 32'(TRANSCENDENTAL_LOGARITHM_PLUS_ONE);
                after.empty[slot(3'd0)] = 1'b1;
                after.empty[slot(3'd1)] = 1'b0;
                after.top = stack_before.top + 3'd1;
                effect.condition_mask[1] = 1'b1;
              end else if (i == 3'd0) begin               // FPREM
                in_set = 1'b1;
                faults = st0_empty || st1_empty;
                written = st0;
                after.empty[slot(3'd0)] = 1'b0;
                operation = arithmetic(X87_DIVIDER, st0, st0, st1);
                operation.immediate = 32'(DIVIDER_REMAINDER);
                effect.condition_mask = 4'b1111;
              end else if (i == 3'd4 || i == 3'd5) begin  // FRNDINT, FSCALE (by ST(1))
                in_set = 1'b1;
                faults = st0_empty || i[0] && st1_empty;
                written = st0;
                after.empty[slot(3'd0)] = 1'b0;
                operation = arithmetic(X87_EXPONENT, st0, st0, st1);
                operation.immediate = i[0] ? 32'(EXPONENT_SCALE) : 32'(EXPONENT_ROUND);
                effect.condition_mask[1] = 1'b1;
              end else if (i == 3'd6 || i == 3'd7) begin  // FSIN, FCOS (out of range: C2, unchanged)
                in_set = 1'b1;
                faults = st0_empty;
                written = st0;
                after.empty[slot(3'd0)] = 1'b0;
                operation = arithmetic(X87_TRANSCENDENTAL, st0, '0, st0);
                operation.immediate = i[0] ? 32'(TRANSCENDENTAL_COSINE) : 32'(TRANSCENDENTAL_SINE);
                effect.condition_mask = 4'b0110;
              end else if (i == 3'd3) begin               // FSINCOS: the cosine pushed, then the sine into
                in_set = 1'b1;                            // ST(0)'s register (read by both)
                faults = st0_empty || push_full;
                {written, overflow} = {new_top, push_full && !st0_empty};
                written_second = st0;
                operation = arithmetic(X87_TRANSCENDENTAL, new_top, '0, st0);
                operation.immediate = 32'(TRANSCENDENTAL_COSINE);
                second_operation = arithmetic(X87_TRANSCENDENTAL, st0, '0, st0);
                second_operation.immediate = 32'(TRANSCENDENTAL_SINCOS_SINE);   // (C1 the cosine's)
                after.top = pushed;
                after.empty[pushed] = 1'b0;
                after.empty[slot(3'd0)] = 1'b0;
                effect.condition_mask = 4'b0110;
              end
            default: ;
          endcase
        3'd3: begin                                       // DB E0-E4: FENI, FDISI (no-ops), FNCLEX, FNINIT,
          in_set = reg_field == 3'd4 && i <= 3'd4;        // FSETPM (a no-op)
          control = 1'b1;
          if (i == 3'd2) effect.action = STATUS_CLEAR;
          if (i == 3'd3) begin                            // FNINIT: the control word 037Fh, the stack empty
            effect.action = STATUS_INITIALIZE;
            operation.kind = KIND_MOVE;
            operation.destination = CONTROL_REGISTER;
            operation.use_immediate = 1'b1;
            operation.immediate = 32'h037F;
            after.top = 3'd0;
            after.empty = 8'hFF;
          end
        end
        3'd0:                                             // FADD, FMUL, FSUB, FSUBR, FDIV, FDIVR ST, ST(i)
          if (arithmetic_form) begin
            in_set = 1'b1;
            faults = st0_empty || sti_empty;
            written = st0;
            after.empty[slot(3'd0)] = 1'b0;
            operation = reversed ? arithmetic(arithmetic_function, st0, sti, st0) : arithmetic(arithmetic_function, st0, st0, sti);
            effect.condition_mask[1] = 1'b1;
          end
        3'd4, 3'd6:                                       // FADD, FMUL, FSUBR (E0), FSUB (E8), FDIVR (F0), FDIV
          if (arithmetic_form) begin                      // (F8) ST(i), ST; DE: and pop
            in_set = 1'b1;
            faults = st0_empty || sti_empty;
            written = sti;
            after.empty[slot(i)] = 1'b0;
            operation = reversed ? arithmetic(arithmetic_function, sti, sti, st0) : arithmetic(arithmetic_function, sti, st0, sti);
            if (escape[1]) begin
              after.empty[slot(3'd0)] = 1'b1;
              after.top = stack_before.top + 3'd1;
            end
            effect.condition_mask[1] = 1'b1;
          end
        3'd5:
          case (reg_field)
            3'd0: begin                                   // FFREE ST(i) (C1 cleared: the host's x87)
              in_set = 1'b1;
              after.empty[slot(i)] = 1'b1;
              effect.condition_mask[1] = 1'b1;
            end
            3'd2, 3'd3: begin                             // FST ST(i), FSTP ST(i)
              in_set = 1'b1;
              faults = st0_empty;
              written = sti;
              operation.kind = KIND_X87;
              operation.function_code = 4'(X87_MOVE);
              operation.destination = sti;
              operation.source_b = st0;
              after.empty[slot(i)] = 1'b0;
              if (reg_field[0]) begin
                after.empty[slot(3'd0)] = 1'b1;
                after.top = stack_before.top + 3'd1;
              end
              effect.condition_mask[1] = 1'b1;
            end
            default: ;
          endcase
        3'd7: begin                                       // FNSTSW AX
          in_set = modrm == 8'hE0;
          control = 1'b1;
          operation.kind = KIND_X87_STATE;
          operation.x87_state = STATE_STATUS;
          operation.size = 2'd1;
          operation.destination = AX;
        end
        default: ;
      endcase
    effect.valid = !loads_image;
    stack_unknown = loads_image;
    effect.after = after;
    effect.pointers = !control;
    effect.opcode = {escape, modrm};
    // a stack fault's masked response: the indefinite written, a load's operand only read (FDP's), a store's
    // data the x87 temporary
    fault_operation = '0;
    fault_operation.kind = KIND_X87;
    fault_operation.size = 2'd2;
    fault_operation.function_code = 4'(X87_STACK_FAULT);
    fault_operation.destination = written;
    fault_operation.immediate[0] = overflow;
    fault_operation.immediate[1] = operation.kind == KIND_X87 && (operation.function_code == 4'(X87_COMPARE)
                                   || operation.function_code == 4'(X87_COMPARE_UNORDERED)
                                   || operation.function_code == 4'(X87_TEST));   // (unordered)
    fault_second = '0;
    if (written_second.valid) begin
      fault_second = fault_operation;
      fault_second.destination = written_second;
    end
    if (faults && memory_format != X87_FORMAT_NONE)
      if (memory_stores) memory_register = X87_TEMPORARY_REGISTER;
      else begin
        memory_register = TEMPORARY_REGISTER;
        memory_format = X87_FORMAT_NONE;
        memory_size = memory_size == 2'd1 ? 2'd1 : 2'd2;
      end
  end
  assign data_pointer = modrm[7:6] != 2'd3 && !control;
  assign known = in_set;
endmodule
