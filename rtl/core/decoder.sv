// decoder: milestone M3d's decoder (step4_plan.md): one instruction, lined
// up at byte 0 by the aligner, into its micro-ops (hpro_pkg), up to four a
// clock. Its form (opcode_form.sv, worked out by the fetch queue and kept
// in the ring with the bytes: the shape) gives their roles in order; each
// role's micro-op is built whole, and each position takes its role's (an
// AND-OR). Past four the decoder is the sequencer (spec §4): it gives the
// instruction's micro-ops over as many clocks as they take (`step`, from
// 0; `more` while another follows), four a clock, the roles past four in
// the second, a routine's (FORM_ROUTINE: PUSHA, POPA, ENTER, BT* m, r,
// CPUID, RDTSC, SGDT, SIDT, LGDT, LIDT)
// from routine.sv, an x87 image's (FNSTENV, FLDENV, FNSAVE, FRSTOR) from
// x87_image.sv, an x87 flow's (the eight transcendentals) from x87_flows.sv, or an assist's long form (an x87 instruction whose
// eight-byte access was not 4-aligned, or with a stack fault: align.sv
// gives it as FORM_ROUTINE; below); the front end holds the instruction
// meanwhile. An x87 instruction with a stack fault is, until then, one
// micro-op that takes the assist. A string
// instruction (FORM_STRING) it describes (`string_instruction`) for the
// string sequencer (string_sequencer.sv), whose micro-ops the front end
// takes in place of these.
// Between them a value goes through the temporary register: a load writes
// it, the operation reads it (and writes it when the result is stored), the
// store data reads it. The roles:
//   load           from memory (the ModRM's address, the stack's, a moffs,
//                  XLAT's table) or a port (IN, OUT);
//   pre, post      the moves around the operation (XCHG through the
//                  temporary, LEAVE's EBP from it, XLAT's index from AL,
//                  OUT's eAX into the temporary, which the port write takes,
//                  XADD's), its second half (MUL's high half, DIV's
//                  remainder: into eDX; CMPXCHG's destination), or what it
//                  needs first (CMPXCHG's compare, SHLD by CL's count); an
//                  m80's second access, the sign and exponent's word (FLD
//                  m80's load; FSTP m80's store address and data);
//   operation      the instruction's own;
//   store address  to memory (the ModRM's address, below ESP, a moffs);
//   store data     a register, an immediate, the temporary, or CALL's
//                  return address;
//   adjust         ESP's move (PUSH, POP, CALL, RET, LEAVE);
//   branch         the jump that ends CALL, RET, LOOP and JMP m.
// The second temporary takes a second value where two pass at once (SHLD m,
// r, CL's count beside the loaded operand). Its set: opcode_form's, LOCK
// locking only the i486's lockable forms (a locked instruction's load is
// LOAD_LOCKED, its store address unlocking; XCHG m is locked without it;
// elsewhere LOCK is ignored, as the model ignores it).
// Anything else is one
// micro-op raising #UD (step4_plan.md M6c1). An instruction whose bytes
// reach a block fetch couldn't map (M6e: a faulted block, fetch_queue.sv)
// is, before all, one micro-op done as it is allocated with its page miss:
// its `fetched` reaches the first faulted byte (its first, or its next
// block's first), CR2's on a #PF. The
// decoded flags are the decoders' (as hpro_pkg says): each takes them from
// the instruction before and passes them on, changed by CLD, STD, CLI and
// STI. So are the prefixes an
// instruction's earlier ones leave (FORM_PREFIX: no micro-op), with the
// first one's address, the instruction's.
// A branch's kind and a direct one's target (and whether it goes back) are
// given for its prediction, the next clock's (decode_prediction.sv), which
// also puts the target in a direct branch's micro-op (the adder's path kept
// off the immediates').
// Combinational.
module decoder
  import hpro_pkg::*;
#(
  parameter bit SEQUENCER = 1'b1         // past four micro-ops (the first decoder's: the aligner pairs none)
) (
  input  logic [15:0][7:0] window,       // the instruction, from byte 0
  input  logic [3:0]       length,       // its length (the aligner's): an immediate ends it
  input  logic [31:0]      eip,          // its first byte's linear address (after the prefixes passed on)
  input  logic [31:0]      fetch_base,   // the frame of the linear addresses (core.sv): EIP is an address less it
  input  shape_t           shape,        // its form and count
  input  logic             long_form,    // ... an assist's, in its long form (an image's: x87_image.sv)
  input  transfer_form_t   transfer_form,   // ... a far transfer's form (routine.sv)
  input  logic             inward_expected, // ... a delivery above CPL 0 decoded inward (front_end.sv)
  input  logic             delivers,     // ... the front end's pseudo instruction for an event: its delivery
  input  delivery_t        delivery,     // ... (its vector, error code and pushed EIP)
  input  decoded_flags_t   flags,        // the decoded flags before it
  input  logic [1:0]       cpl,          // the committed CS selector's RPL (a change of it refetches: rob.sv)
  input  logic             general_detect,   // DR7.GD, committed (a write to DR7 refetches: rob.sv)
  input  logic             escape_unavailable,   // CR0's EM or TS, committed: an escape's #NM (a change of EM,
  input  logic             wait_unavailable,     // TS or MP refetches: rob.sv); TS and MP: WAIT's
  input  x87_stack_t       x87_stack,    // the x87 stack before it (x87_decode.sv)
  input  prefixes_t        prefixes,     // the prefixes before its own
  input  logic [4:0]       step,         // the sequencer's clock within the instruction (0: its first)
  input  logic             flow_special, // ... an x87 flow's class answer (FSIN's, FCOS's: x special; front_end.sv)
  input  logic             missed,       // its bytes reach a faulted block (M6e)
  input  logic             missed_first, // ... its first byte's
  output uop_t [UOPS_PER_INSTRUCTION-1:0] uops,   // the first `count` are the instruction's, this clock's
  output logic [2:0]       count,
  output logic             more,         // another clock follows (the instruction stays)
  output logic             flow_waits,   // ... this clock's micro-ops wait for the flow's class answer
  output decoded_flags_t   flags_after,
  output x87_stack_t       x87_stack_after,
  output logic             x87,          // an x87 instruction (D8h to DFh)
  output logic             x87_stack_unknown,   // ... the stack after it its image's (FLDENV, FRSTOR)
  output prefixes_t        prefixes_after,
  output branch_t          branch,       // the instruction's branch (none: no branch)
  output logic [31:0]      direct_target,   // ... a direct one's target
  output logic             backward,     // ... below the instruction's first byte
  output logic [31:0]      next_eip,     // the next instruction's address
  output logic             immediate_move,   // MOV r32, imm32 (B8h-BFh, or C7h to a register): its one micro-op
  output logic [31:0]      immediate32,      // ... moves this, the instruction's last dword
  output string_t          string_instruction
);
  form_t     form;
  logic      known;                      // in the set: the shape's (x87_decode's within the escapes)
  sequence_t roles;
  assign form = shape.opcode.form;
  assign roles = form_sequence(form);

  // its prefixes: its own (byte 0, counted with it, or alone: FORM_PREFIX) after those passed on (the last
  // segment override and REP counts, as the model's); then the opcode (after 0Fh in the two-byte map), the
  // ModRM byte and its fields
  prefixes_t  own;                       // its prefixes with its own
  logic       operand16, two_byte, overridden;
  segment_t   override;                  // a segment override's segment
  logic [3:0] at;                        // the opcode's position
  logic [7:0] opcode, modrm;
  logic [1:0] mod;
  logic [2:0] reg_field, rm;
  logic       memory;                    // the ModRM names memory
  always_comb begin
    own = prefixes;
    if (!prefixes.pending) own.eip = eip;
    own.pending = 1'b1;
    if (shape.prefixed || form == FORM_PREFIX)
      case (window[0])
        8'h26:   {own.overridden, own.segment} = {1'b1, SEGMENT_ES};
        8'h2E:   {own.overridden, own.segment} = {1'b1, SEGMENT_CS};
        8'h36:   {own.overridden, own.segment} = {1'b1, SEGMENT_SS};
        8'h3E:   {own.overridden, own.segment} = {1'b1, SEGMENT_DS};
        8'h64:   {own.overridden, own.segment} = {1'b1, SEGMENT_FS};
        8'h65:   {own.overridden, own.segment} = {1'b1, SEGMENT_GS};
        8'h66:   own.operand16 = 1'b1;
        8'hF0:   own.lock = 1'b1;
        8'hF2:   own.repeat_prefix = REPEAT_NE;
        default: own.repeat_prefix = REPEAT_E;          // F3h
      endcase
    prefixes_after = form == FORM_PREFIX ? own : '0;
    overridden = own.overridden;
    override = own.overridden ? own.segment : SEGMENT_DS;
    operand16 = own.operand16;
    two_byte = shape.two_byte;
    at = 4'(shape.prefixed) + 4'(shape.two_byte);
  end
  assign opcode = window[at];
  assign modrm = window[at + 4'd1];
  assign mod = modrm[7:6];
  assign reg_field = modrm[5:3];
  assign rm = modrm[2:0];
  assign memory = mod != 2'd3;
  // LOCK's instructions (the i486's): a read-modify-write of memory by ADD..XOR (not CMP), INC, DEC, NOT, NEG,
  // BTS, BTR, BTC (r, imm8), XADD, CMPXCHG, XCHG (locked without it); LOCK on any other is ignored (the model's:
  // no #UD)
  logic lockable, locked;
  always_comb
    if (!memory) lockable = 1'b0;
    else if (two_byte)
      lockable = opcode == 8'hAB || opcode == 8'hB3 || opcode == 8'hBB || opcode[7:1] == 7'b1100000
              || opcode[7:1] == 7'b1011000 || opcode == 8'hBA && reg_field > 3'd4;
    else
      lockable = opcode[7:6] == 2'd0 && opcode[2:1] == 2'd0 && opcode[5:3] != 3'd7
              || opcode[7:2] == 6'b100000 && reg_field != 3'd7
              || opcode[7:1] == 7'b1111011 && reg_field[2:1] == 2'b01
              || opcode[7:1] == 7'b1111111 && reg_field[2:1] == 2'b00
              || opcode[7:1] == 7'b1000011;
  // an x87 instruction: x87_decode's (its set within the escapes; a stack fault's response)
  logic        x87_known, x87_faults;
  uop_t        x87_operation, x87_second, x87_fault_operation, x87_fault_second;
  x87_effect_t x87_effect;
  logic [1:0]  x87_memory_size;
  register_t   x87_memory_register;
  x87_format_t x87_memory_format;
  logic        x87_memory_stores;
  logic        x87_data_pointer;
  logic        x87_image_loads;
  // unavailable (M6g): an escape while CR0's EM or TS is set, WAIT while TS and MP are; its #NM the model's,
  // after its opcode's fetch and before its ModRM's (refused, below), so before a later byte's page miss
  logic       escape, unavailable;
  logic [3:0] through_opcode, missed_at; // its bytes through its opcode; its first faulted byte's place (both
                                         // from its first prefix)
  assign escape = !two_byte && opcode[7:3] == 5'b11011;
  assign through_opcode = 4'(eip - own.eip) + at + 4'd1;
  assign missed_at = (missed_first ? eip[3:0] : 4'd0) - own.eip[3:0];
  assign unavailable = !delivers && (!missed || through_opcode <= missed_at)
                    && (escape ? escape_unavailable : !two_byte && opcode == 8'h9B && wait_unavailable);
  assign x87 = !missed && escape && !unavailable;
  logic m80;                             // an m80 (FLD, FSTP, FBLD, FBSTP: the significand's format first)
  assign m80 = x87_memory_format == X87_FORMAT_SIGNIFICAND;
  x87_decode u_x87_decode (.escape(opcode[2:0]), .modrm, .stack_before(x87_stack), .known(x87_known),
                           .faults(x87_faults), .fault_operation(x87_fault_operation),
                           .fault_second(x87_fault_second), .operation(x87_operation), .second_operation(x87_second), .memory_size(x87_memory_size),
                           .memory_register(x87_memory_register), .memory_format(x87_memory_format), .memory_stores(x87_memory_stores),
                           .data_pointer(x87_data_pointer),
                           .effect(x87_effect), .stack_unknown(x87_image_loads));
  assign known = shape.opcode.known && !(x87 && !x87_known);
  assign x87_stack_after = x87 && known ? x87_effect.after : x87_stack;
  assign x87_stack_unknown = x87 && known && x87_image_loads;
  assign locked = known && (own.lock && lockable || form == FORM_EXCHANGE);
  logic one_byte_map;                    // (an opcode compare below is the one-byte map's unless it says)
  assign one_byte_map = !two_byte;

  // little-endian immediates and displacements at a byte position
  function automatic logic [31:0] dword_at(input logic [15:0][7:0] bytes, input logic [3:0] position);
    dword_at = {bytes[position + 4'd3], bytes[position + 4'd2], bytes[position + 4'd1], bytes[position]};
  endfunction
  function automatic logic [31:0] word_at(input logic [15:0][7:0] bytes, input logic [3:0] position);
    word_at = {16'd0, bytes[position + 4'd1], bytes[position]};
  endfunction
  function automatic logic [31:0] byte_at(input logic [15:0][7:0] bytes, input logic [3:0] position, input logic sign);
    byte_at = {{24{sign & bytes[position][7]}}, bytes[position]};
  endfunction

  // a GPR operand at a size: byte registers 4-7 are AH CH DH BH, the high bytes of 0-3
  function automatic register_t gpr(input logic [2:0] number, input logic [1:0] size);
    gpr.valid = 1'b1;
    gpr.number = size == 2'd0 ? register_number_t'(number[1:0]) : register_number_t'(number);
    gpr.high_byte = size == 2'd0 && number[2];
  endfunction
  localparam register_t NO_REGISTER = '0;
  localparam register_t TEMPORARY_REGISTER = full_register(TEMPORARY);
  localparam register_t TEMPORARY2_REGISTER = full_register(TEMPORARY2);
  localparam register_t CONTROL_REGISTER = full_register(CONTROL);
  localparam register_t CR0_REGISTER = full_register(CR0);
  function automatic register_t control_register(input logic [2:0] n);   // CR0, CR2, CR3 (opcode_form's set)
    control_register = full_register(n == 3'd0 ? CR0 : n == 3'd2 ? CR2 : CR3);
  endfunction
  function automatic register_t debug_register(input logic [2:0] n);     // DR0-DR3, DR6, DR7 (DR4, DR5: DR6's
    debug_register = full_register(!n[2] ? DR0 + int'(n) : n[0] ? DR7 : DR6);   // and DR7's names)
  endfunction
  function automatic register_t selector_register(input logic [2:0] segment);   // ES ... GS (segment_t's)
    selector_register = full_register(SELECTOR + int'(segment));
  endfunction
  localparam register_t EAX = full_register(0);
  localparam register_t ECX = full_register(1);
  localparam register_t EDX = full_register(2);
  localparam register_t EBX = full_register(3);
  localparam register_t ESP = full_register(4);
  localparam register_t EBP = full_register(5);

  // the base a result written whole into a register merges into: the register itself when narrow; none for
  // a dword or the temporary (whose bits above the size no one reads), so no false dependency
  function automatic register_t merge_base(input register_t destination, input logic [1:0] size);
    merge_base = size != 2'd2 && destination != TEMPORARY_REGISTER ? destination : NO_REGISTER;
  endfunction

  // the operand size of the byte/full groups (bit 0 of the opcode picks byte or full)
  logic [1:0] full_size, group_size;
  assign full_size = operand16 ? 2'd1 : 2'd2;
  assign group_size = opcode[0] ? full_size : 2'd0;

  // the r/m operand: the register, or the temporary a load fills and a store empties
  function automatic register_t rm_operand(input logic [2:0] number, input logic [1:0] size, input logic in_memory);
    rm_operand = in_memory ? TEMPORARY_REGISTER : gpr(number, size);
  endfunction

  // the ModRM's address: a SIB byte after the ModRM when rm = 4; then the displacement
  logic        has_sib;
  logic [7:0]  sib;
  logic [3:0]  displacement_bytes, displacement_at;
  logic [31:0] displacement;
  register_t   base, index;
  always_comb begin
    has_sib = memory && rm == 3'd4;
    sib = window[at + 4'd2];
    displacement_at = at + 4'd2 + 4'(has_sib);
    case (mod)
      2'd1:    displacement_bytes = 4'd1;
      2'd2:    displacement_bytes = 4'd4;
      2'd0:    displacement_bytes = (rm == 3'd5 || (has_sib && sib[2:0] == 3'd5)) ? 4'd4 : 4'd0;
      default: displacement_bytes = 4'd0;
    endcase
    displacement = displacement_bytes == 4'd1 ? byte_at(window, displacement_at, 1'b1)
                 : displacement_bytes == 4'd4 ? dword_at(window, displacement_at) : 32'd0;
    base = NO_REGISTER;
    index = NO_REGISTER;
    if (has_sib) begin
      if (!(mod == 2'd0 && sib[2:0] == 3'd5)) base = gpr(sib[2:0], 2'd2);
      if (sib[5:3] != 3'd4) index = gpr(sib[5:3], 2'd2);
    end else if (!(mod == 2'd0 && rm == 3'd5)) base = gpr(rm, 2'd2);
  end

  // the instruction's end: its immediate (it ends the instruction), the next instruction's address, a relative
  // branch's target (its own add, kept off the other paths: rel8 for EB, 70-7F, E0-E3; rel32 for E8, E9, 0F 8x)
  logic [31:0] immediate8, immediate8_signed, immediate16, group_immediate, relative_target;
  assign immediate8 = byte_at(window, length - 4'd1, 1'b0);
  assign immediate8_signed = byte_at(window, length - 4'd1, 1'b1);
  assign immediate16 = word_at(window, length - 4'd2);
  assign immediate32 = dword_at(window, length - 4'd4);
  assign immediate_move = !missed && !two_byte && !operand16 && (opcode[7:3] == 5'b10111 || opcode == 8'hC7 && !memory);
  assign group_immediate = group_size == 2'd0 ? immediate8 : group_size == 2'd1 ? immediate16 : immediate32;
  assign next_eip = eip + 32'(length);
  // (eip + length + displacement: one carry-save step, then one adder, not two in a row; 66h: rel16, and the
  // target's EIP wraps at 64 KB, the model's)
  logic [31:0] displacement_branch, target_sum, target_carry, target;
  assign displacement_branch = !(two_byte || opcode == 8'hE8 || opcode == 8'hE9) ? immediate8_signed
                             : operand16 ? {{16{immediate16[15]}}, immediate16[15:0]} : immediate32;
  assign target_sum = eip ^ 32'(length) ^ displacement_branch;
  assign target_carry = {(eip[30:0] & 31'(length)) | (eip[30:0] & displacement_branch[30:0])
                         | (31'(length) & displacement_branch[30:0]), 1'b0};
  assign target = target_sum + target_carry;
  assign relative_target = operand16 ? fetch_base + {16'd0, 16'(target - fetch_base)} : target;
  // EIP's: the return address a call pushes; and a far JMP or CALL's target (EA, 9A), predicted in this frame
  // (its offset: the dword, or word with 66h, before the selector: step4_plan.md M6b3)
  // (eip + length - fetch_base as the target is: one carry-save step, the subtract's ~fetch_base + 1 with
  // its 1 in the carry's free bit 0)
  logic [31:0] return_eip, return_sum, return_carry, far_offset;
  logic        far_direct;
  assign return_sum = eip ^ 32'(length) ^ ~fetch_base;
  assign return_carry = {(eip[30:0] & 31'(length)) | (eip[30:0] & ~fetch_base[30:0])
                         | (31'(length) & ~fetch_base[30:0]), 1'b1};
  assign return_eip = return_sum + return_carry;
  assign far_direct = !two_byte && (opcode == 8'hEA || opcode == 8'h9A);
  assign far_offset = operand16 ? word_at(window, length - 4'd4) : dword_at(window, length - 4'd6);
  assign direct_target = far_direct ? fetch_base + far_offset : relative_target;

  // an address: the ModRM's (SS for an ESP or EBP base), the stack's (ESP + an offset), a moffs, XLAT's
  // table (EBX + the temporary), a port (DX or the immediate: no segment); a segment override where it applies
  typedef enum logic [2:0] {ADDRESS_MODRM, ADDRESS_STACK, ADDRESS_MOFFS, ADDRESS_TABLE, ADDRESS_PORT} address_t;
  function automatic uop_t address(input address_t kind, input logic [31:0] stack_offset);
    address = '0;
    address.segment = overridden ? override : SEGMENT_DS;
    case (kind)
      ADDRESS_MODRM: begin
        address.source_a = base;
        address.source_b = index;
        address.scale = sib[7:6] & {2{has_sib}};
        address.immediate = displacement;
        if (!overridden && base.valid && (base.number == ESP.number || base.number == EBP.number)) address.segment = SEGMENT_SS;
      end
      ADDRESS_STACK: begin
        address.source_a = ESP;
        address.immediate = stack_offset;
        address.segment = SEGMENT_SS;
      end
      ADDRESS_MOFFS: address.immediate = immediate32;
      ADDRESS_TABLE: begin
        address.source_a = EBX;
        address.source_b = TEMPORARY_REGISTER;
      end
      default: begin                     // ADDRESS_PORT
        address.source_a = opcode[3] ? EDX : NO_REGISTER;
        address.immediate = opcode[3] ? 32'd0 : immediate8;
        address.function_code = opcode[1] ? 4'(LOAD_OUT) : 4'(LOAD_IN);
      end
    endcase
  endfunction

  // the operation (in memory forms, on the temporary), the moves around it, and a load's or store's size where
  // it isn't the stack's or the operation's
  uop_t       operation, pre, post;
  logic [1:0] access_size;
  always_comb begin
    operation = '0;
    operation.kind = KIND_NOP;
    pre = '0;
    post = '0;
    access_size = group_size;

    if (two_byte)
      casez (opcode)
        8'b1000????: begin                // Jcc rel32
          operation.kind = KIND_BRANCH;
          operation.conditional = 1'b1;
          operation.function_code = opcode[3:0];
        end
        8'b1001????: begin                // SETcc r/m8 (memory: into the temporary, then stored)
          operation.kind = KIND_SETCC;
          operation.function_code = opcode[3:0];
          operation.destination = rm_operand(rm, 2'd0, memory);
          operation.source_a = merge_base(operation.destination, 2'd0);
          access_size = 2'd0;
        end
        8'hB6, 8'hB7, 8'hBE, 8'hBF: begin // MOVZX, MOVSX r, r/m8 or r/m16
          operation.kind = KIND_CONVERT;
          operation.function_code = !opcode[3] ? (opcode[0] ? 4'(CONVERT_ZERO16) : 4'(CONVERT_ZERO8))
                                               : (opcode[0] ? 4'(CONVERT_SIGN16) : 4'(CONVERT_SIGN8));
          operation.size = full_size;
          operation.destination = gpr(reg_field, full_size);
          operation.source_a = merge_base(operation.destination, full_size);
          operation.source_b = rm_operand(rm, opcode[0] ? 2'd1 : 2'd0, memory);
          access_size = opcode[0] ? 2'd1 : 2'd0;
        end
        8'hAF: begin                      // IMUL r, r/m
          operation.kind = KIND_MULTIPLY;
          operation.function_code[MULTIPLY_SIGNED] = 1'b1;
          operation.size = full_size;
          operation.destination = gpr(reg_field, full_size);
          operation.source_a = operation.destination;
          operation.source_b = rm_operand(rm, full_size, memory);
        end
        8'hA3, 8'hAB, 8'hB3, 8'hBB, 8'hBA: begin   // BT, BTS, BTR, BTC r/m, r (BA /4-/7: r/m, imm8)
          operation.kind = KIND_BIT;
          operation.function_code = {2'd0, opcode == 8'hBA ? reg_field[1:0] : opcode[4:3]};
          operation.size = full_size;
          access_size = full_size;
          operation.source_a = rm_operand(rm, full_size, memory);
          operation.destination = operation.function_code == 4'(BIT_TEST) ? NO_REGISTER : operation.source_a;
          if (opcode == 8'hBA) begin
            operation.use_immediate = 1'b1;
            operation.immediate = immediate8;
          end else operation.source_b = gpr(reg_field, full_size);
        end
        8'hBC, 8'hBD: begin               // BSF, BSR r, r/m (a source of 0 keeps the destination: a)
          operation.kind = KIND_BIT;
          operation.function_code = opcode[0] ? 4'(BIT_SCAN_REVERSE) : 4'(BIT_SCAN_FORWARD);
          operation.size = full_size;
          access_size = full_size;
          operation.destination = gpr(reg_field, full_size);
          operation.source_a = operation.destination;
          operation.source_b = rm_operand(rm, full_size, memory);
        end
        8'hA4, 8'hA5, 8'hAC, 8'hAD: begin // SHLD, SHRD r/m, r, imm8 (a count of 0: nothing) or CL (pre: the count
          operation.kind = KIND_SHIFT;    // with the flags it keeps; m: into the second temporary)
          operation.function_code = opcode[3] ? 4'(SHIFT_SHRD) : 4'(SHIFT_SHLD);
          operation.size = full_size;
          access_size = full_size;
          operation.destination = rm_operand(rm, full_size, memory);
          operation.source_a = gpr(reg_field, full_size);
          if (opcode[0]) begin
            operation.source_b = memory ? TEMPORARY2_REGISTER : TEMPORARY_REGISTER;
            pre.kind = KIND_FLAGS;
            pre.function_code = 4'(FLAGS_WITH_COUNT);
            pre.size = 2'd2;
            pre.destination = operation.source_b;
            pre.source_a = ECX;
            pre.reads_flags = 1'b1;
          end else if (immediate8[4:0] != 5'd0) begin
            operation.use_immediate = 1'b1;
            operation.immediate = immediate8;
          end else begin                  // (a count of 0: nothing)
            operation = '0;
            operation.kind = KIND_NOP;
          end
        end
        8'hB0, 8'hB1: begin               // CMPXCHG r/m, r: CMP eAX, r/m; eAX takes r/m if they differ; r/m takes r
          pre.kind = KIND_ALU;            // if they are equal (m: stored either way, the i486's)
          pre.function_code = 4'd7;
          pre.size = group_size;
          pre.source_a = gpr(3'd0, group_size);
          pre.source_b = rm_operand(rm, group_size, memory);
          pre.writes_flags = 1'b1;
          operation.kind = KIND_SELECT;
          operation.function_code = 4'h5;                 // (JNE's)
          operation.size = group_size;
          operation.destination = gpr(3'd0, group_size);
          operation.source_a = operation.destination;
          operation.source_b = pre.source_b;
          post = operation;
          post.function_code = 4'h4;                      // (JE's)
          post.destination = pre.source_b;
          post.source_a = post.destination;
          post.source_b = gpr(reg_field, group_size);
          post.reads_flags = 1'b1;
        end
        8'hC0, 8'hC1: begin               // XADD r/m, r: r takes r/m (paired, so the add reads r as it was), r/m
          operation.kind = KIND_ALU;      // takes the sum; r8, r8 in one register: the sum into the temporary
          operation.size = group_size;    // first, r/m from it last
          operation.source_a = rm_operand(rm, group_size, memory);
          operation.source_b = gpr(reg_field, group_size);
          operation.destination = operation.source_a;
          pre.kind = KIND_MOVE;
          pre.function_code = 4'(1 << MOVE_PAIRED);
          pre.size = group_size;
          pre.destination = operation.source_b;
          pre.source_a = merge_base(operation.source_b, group_size);
          pre.source_b = operation.source_a;
          if (!memory && byte_halves(opcode, modrm)) begin
            post.kind = KIND_MOVE;
            post.destination = operation.source_a;
            post.source_a = operation.source_a;
            post.source_b = TEMPORARY_REGISTER;
            pre = operation;
            pre.destination = TEMPORARY_REGISTER;
            pre.writes_flags = 1'b1;
            operation.kind = KIND_MOVE;
            operation.destination = operation.source_b;
            operation.source_b = operation.source_a;
            operation.source_a = operation.destination;
          end
        end
        8'h06: begin                      // CLTS
          operation.kind = KIND_SYSTEM;
          operation.function_code = 4'(SYSTEM_CLTS);
          operation.size = 2'd2;
          operation.destination = CR0_REGISTER;
          operation.source_a = CR0_REGISTER;
        end
        8'h08, 8'h09:                     // INVD, WBINVD: the data cache's walk as it commits (INVD's writes back
          operation.commit_action.kind = COMMIT_WRITE_BACK;   // too: step4_plan.md M6a)
        8'h00: begin                      // STR r/m (0F 00 /1; a register: its operand's size, zero-extended;
          operation.kind = KIND_MOVE;     // memory: a word); LTR, VERR, VERW: routines
          operation.size = full_size;
          operation.destination = gpr(rm, full_size);
          operation.source_a = merge_base(operation.destination, full_size);
          operation.source_b = full_register(TASK_SELECTOR);
          access_size = 2'd1;
        end
        8'h20: begin                      // MOV r32, CRn (any mod: a register form)
          operation.kind = KIND_MOVE;
          operation.size = 2'd2;
          operation.destination = gpr(rm, 2'd2);
          operation.source_b = control_register(reg_field);
        end
        8'h22:                            // MOV CRn, r32: CR2 moved; CR0 and CR3 as the model keeps them
          if (reg_field == 3'd2) begin
            operation.kind = KIND_MOVE;
            operation.size = 2'd2;
            operation.destination = control_register(reg_field);
            operation.source_b = gpr(rm, 2'd2);
          end else begin
            operation.kind = KIND_SYSTEM;
            operation.function_code = reg_field == 3'd0 ? 4'(SYSTEM_CR0) : 4'(SYSTEM_MASK);
            operation.size = 2'd2;
            operation.destination = control_register(reg_field);
            operation.source_a = gpr(rm, 2'd2);
            operation.use_immediate = 1'b1;
            operation.immediate = 32'hFFFFF018;
          end
        8'h21, 8'h24: begin               // MOV r32, DRn; MOV r32, TRn (TR3-TR7: opcode_form's set)
          operation.kind = KIND_MOVE;
          operation.size = 2'd2;
          operation.destination = gpr(rm, 2'd2);
          operation.source_b = opcode[0] ? debug_register(reg_field) : full_register(TR3 - 3 + int'(reg_field));
        end
        8'h23:                            // MOV DRn, r32: DR6's and DR7's bits as the model keeps them
          if (!reg_field[2]) begin
            operation.kind = KIND_MOVE;
            operation.size = 2'd2;
            operation.destination = debug_register(reg_field);
            operation.source_b = gpr(rm, 2'd2);
          end else begin
            operation.kind = KIND_SYSTEM;
            operation.function_code = 4'(SYSTEM_MASK);
            operation.size = 2'd2;
            operation.destination = debug_register(reg_field);
            operation.source_a = gpr(rm, 2'd2);
            operation.use_immediate = 1'b1;
            operation.immediate = reg_field[0] ? 32'hFFFF23FF : 32'h0000E00F;
          end
        8'h26: begin                      // MOV TRn, r32
          operation.kind = KIND_MOVE;
          operation.size = 2'd2;
          operation.destination = full_register(TR3 - 3 + int'(reg_field));
          operation.source_b = gpr(rm, 2'd2);
        end
        default: begin                    // BSWAP r32 (66h, undefined: the low word cleared, the model's:
          operation.kind = KIND_CONVERT;  // nothing's bytes swapped, merged)
          operation.function_code = 4'(CONVERT_BSWAP);
          operation.size = full_size;
          operation.destination = gpr(opcode[2:0], full_size);
          operation.source_a = merge_base(operation.destination, full_size);
          operation.source_b = operand16 ? NO_REGISTER : operation.destination;
        end
      endcase
    else
      casez (opcode)
        8'h90, 8'h9B: ;                   // NOP, WAIT
        8'b11011???: begin                        // the x87's escapes (FXTRACT's second: its post)
          operation = x87_operation;
          post = x87_second;
        end
        8'b00???0??: begin                // the ALU group: r/m, r (d = 0) or r, r/m (d = 1)
          operation.kind = KIND_ALU;
          operation.function_code = {1'b0, opcode[5:3]};
          operation.size = group_size;
          if (opcode[1]) begin
            operation.source_a = gpr(reg_field, group_size);
            operation.source_b = rm_operand(rm, group_size, memory);
          end else begin
            operation.source_a = rm_operand(rm, group_size, memory);
            operation.source_b = gpr(reg_field, group_size);
          end
          operation.destination = opcode[5:3] == 3'd7 ? NO_REGISTER : operation.source_a;
        end
        8'b00???10?: begin                // AL / eAX, immediate
          operation.kind = KIND_ALU;
          operation.function_code = {1'b0, opcode[5:3]};
          operation.size = group_size;
          operation.source_a = gpr(3'd0, group_size);
          operation.destination = opcode[5:3] == 3'd7 ? NO_REGISTER : operation.source_a;
          operation.use_immediate = 1'b1;
          operation.immediate = group_immediate;
        end
        8'b0100????: begin                // INC r, DEC r
          operation.kind = KIND_INC_DEC;
          operation.function_code = {3'd0, opcode[3]};
          operation.size = full_size;
          operation.source_a = gpr(opcode[2:0], full_size);
          operation.destination = operation.source_a;
          operation.use_immediate = 1'b1;
          operation.immediate = 32'd1;
        end
        8'b0111????, 8'hEB, 8'hE9: begin  // Jcc rel8, JMP rel8, JMP rel32
          operation.kind = KIND_BRANCH;
          operation.conditional = opcode[7:4] == 4'h7;
          operation.function_code = opcode[3:0];
        end
        8'h80, 8'h81, 8'h82, 8'h83: begin // the ALU group, r/m, immediate (83h's byte widens with its sign;
          operation.kind = KIND_ALU;      // 82h: 80h's alias, the model's)
          operation.function_code = {1'b0, reg_field};
          operation.size = group_size;
          operation.source_a = rm_operand(rm, operation.size, memory);
          operation.destination = reg_field == 3'd7 ? NO_REGISTER : operation.source_a;
          operation.use_immediate = 1'b1;
          operation.immediate = opcode == 8'h81 ? (operand16 ? immediate16 : immediate32)
                              : opcode == 8'h83 ? immediate8_signed : immediate8;
          access_size = operation.size;
        end
        8'h84, 8'h85, 8'hA8, 8'hA9: begin // TEST r/m, r; TEST AL / eAX, immediate (AND without a result)
          operation.kind = KIND_ALU;
          operation.function_code = 4'd4;
          operation.size = group_size;
          if (opcode[5]) begin
            operation.source_a = gpr(3'd0, group_size);
            operation.use_immediate = 1'b1;
            operation.immediate = group_immediate;
          end else begin
            operation.source_a = rm_operand(rm, group_size, memory);
            operation.source_b = gpr(reg_field, group_size);
          end
        end
        // XCHG: the temporary takes x, x takes y, y takes the temporary; XCHG m, r: the register takes the
        // loaded temporary (stored itself before)
        8'h86, 8'h87, 8'h91, 8'h92, 8'h93, 8'h94, 8'h95, 8'h96, 8'h97: begin   // (x: the operation's destination,
          operation.kind = KIND_MOVE;                                          // y: its source)
          operation.size = opcode[4] ? full_size : group_size;
          operation.destination = opcode[4] ? gpr(3'd0, operation.size)
                                : memory ? gpr(reg_field, operation.size) : gpr(rm, operation.size);
          operation.source_a = merge_base(operation.destination, operation.size);
          operation.source_b = opcode[4] ? gpr(opcode[2:0], operation.size)
                             : memory ? TEMPORARY_REGISTER : gpr(reg_field, operation.size);
          pre.kind = KIND_MOVE;
          pre.size = operation.size;
          pre.destination = TEMPORARY_REGISTER;
          pre.source_b = operation.destination;
          post.kind = KIND_MOVE;
          post.size = operation.size;
          post.destination = operation.source_b;
          post.source_a = merge_base(post.destination, operation.size);
          post.source_b = TEMPORARY_REGISTER;
        end
        8'h88, 8'h89, 8'h8A, 8'h8B: begin // MOV r/m, r and MOV r, r/m
          operation.kind = KIND_MOVE;
          operation.size = group_size;
          operation.destination = opcode[1] ? gpr(reg_field, group_size) : gpr(rm, group_size);
          operation.source_a = merge_base(operation.destination, group_size);
          operation.source_b = opcode[1] ? rm_operand(rm, group_size, memory) : gpr(reg_field, group_size);
        end
        8'h63: begin                      // ARPL r/m16, r16 (memory: the word written back, unchanged when ZF is
          operation.kind = KIND_PROTECTION;   // clear: step4_plan.md M6b4)
          operation.function_code = 4'(PROTECTION_ARPL);
          operation.size = 2'd1;
          operation.destination = rm_operand(rm, 2'd1, memory);
          operation.source_a = operation.destination;
          operation.source_b = gpr(reg_field, 2'd1);
          operation.reads_flags = 1'b1;   // (ZF alone written: the rest kept)
          operation.writes_flags = 1'b1;
          access_size = 2'd1;
        end
        8'h8C: begin                      // MOV r/m, Sreg (a register: its operand's size, zero-extended; memory:
          operation.kind = KIND_MOVE;     // a word)
          operation.size = full_size;
          operation.destination = gpr(rm, full_size);
          operation.source_a = merge_base(operation.destination, full_size);
          operation.source_b = selector_register(reg_field);
          access_size = 2'd1;
        end
        8'h8D: begin                      // LEA r, m (r16: merged into its old value, the third source)
          operation.kind = KIND_LEA;
          operation.size = full_size;
          operation.destination = gpr(reg_field, full_size);
          operation.source_a = base;
          operation.source_b = index;
          operation.scale = sib[7:6] & {2{has_sib}};
          operation.immediate = displacement;
        end
        8'h98, 8'h99: begin               // CBW / CWDE (98), CWD / CDQ (99)
          operation.kind = KIND_CONVERT;
          operation.function_code = {2'd0, opcode[0], !operand16};
          operation.size = full_size;
          operation.destination = gpr(opcode[0] ? 3'd2 : 3'd0, full_size);
          operation.source_a = merge_base(operation.destination, full_size);
          operation.source_b = EAX;       // what is extended
        end
        8'h9E, 8'h9F: begin               // SAHF (AH into SF ZF AF PF CF), LAHF (them into AH)
          operation.kind = KIND_FLAGS;
          operation.function_code = opcode[0] ? 4'(FLAGS_LAHF) : 4'(FLAGS_SAHF);
          operation.size = 2'd0;
          operation.source_a = gpr(3'd4, 2'd0);
          if (opcode[0]) operation.destination = gpr(3'd4, 2'd0);
        end
        8'b1011????: begin                // MOV r, immediate (B0-B7 bytes, B8-BF full)
          operation.kind = KIND_MOVE;
          operation.size = opcode[3] ? full_size : 2'd0;
          operation.destination = gpr(opcode[2:0], operation.size);
          operation.source_a = merge_base(operation.destination, operation.size);
          operation.use_immediate = 1'b1;
          operation.immediate = !opcode[3] ? immediate8 : operand16 ? immediate16 : immediate32;
        end
        8'hC0, 8'hC1, 8'hD0, 8'hD1, 8'hD2, 8'hD3: begin             // shifts by imm8, by 1, by CL
          operation.kind = KIND_SHIFT;
          operation.function_code = {1'b0, reg_field};
          operation.size = group_size;
          operation.source_a = rm_operand(rm, group_size, memory);
          operation.destination = operation.source_a;
          if (opcode[7:4] == 4'hD && opcode[1]) operation.source_b = ECX;   // CL
          else begin
            operation.use_immediate = 1'b1;
            operation.immediate = opcode[7:4] == 4'hC ? immediate8 : 32'd1;
          end
        end
        8'hC6, 8'hC7: begin               // MOV r/m, immediate (memory: the store alone, its data the immediate)
          operation.kind = KIND_MOVE;
          operation.size = group_size;
          operation.destination = gpr(rm, group_size);
          operation.source_a = merge_base(operation.destination, group_size);
          operation.use_immediate = 1'b1;
          operation.immediate = group_immediate;
        end
        8'hC9: begin                      // LEAVE: EBP from the temporary last (66h: merged into BP)
          post.kind = KIND_MOVE;
          post.size = full_size;
          post.destination = EBP;
          post.source_a = merge_base(EBP, full_size);
          post.source_b = TEMPORARY_REGISTER;
        end
        8'hE6, 8'hE7, 8'hEE, 8'hEF: begin // OUT: eAX into the temporary first (the port write takes it at the head)
          pre.kind = KIND_MOVE;
          pre.size = 2'd2;
          pre.destination = TEMPORARY_REGISTER;
          pre.source_b = gpr(3'd0, 2'd2);
        end
        8'hD7: begin                      // XLAT: the temporary from AL, then the load at EBX + it into AL
          pre.kind = KIND_CONVERT;
          pre.function_code = 4'(CONVERT_ZERO8);
          pre.size = 2'd2;
          pre.destination = TEMPORARY_REGISTER;
          pre.source_b = gpr(3'd0, 2'd0);
          access_size = 2'd0;
        end
        8'hE0, 8'hE1, 8'hE2: begin        // LOOPNE, LOOPE, LOOP: ECX's decrement first (the flags kept)
          operation.kind = KIND_LEA;
          operation.size = 2'd2;
          operation.destination = ECX;
          operation.source_a = ECX;
          operation.immediate = 32'hFFFF_FFFF;
        end
        8'hE3: begin                      // JECXZ
          operation.kind = KIND_LOOP;
          operation.function_code = 4'(LOOP_JECXZ);
          operation.size = 2'd2;
          operation.source_a = ECX;
        end
        8'hF5, 8'hF8, 8'hF9: begin        // CMC, CLC, STC
          operation.kind = KIND_FLAGS;
          operation.function_code = opcode == 8'hF8 ? 4'(FLAGS_CLC) : opcode == 8'hF9 ? 4'(FLAGS_STC) : 4'(FLAGS_CMC);
        end
        8'hFA, 8'hFB, 8'hFC, 8'hFD: begin   // CLI, STI, CLD, STD (CLI and STI at CPL above IOPL: refused)
          operation.kind = KIND_FLAGS;
          operation.function_code = 4'(FLAGS_DECODED);
          operation.size = 2'd2;
          operation.immediate = image_of(flags_after);
          operation.writes_decoded_flags = 1'b1;
          if (flags_after.interrupts && !flags.interrupts) operation.after = AFTER_SHADOW;   // (STI from IF clear)
        end
        8'hF4: begin                      // HLT: the core rests once it retires (M6d)
          operation.kind = KIND_NOP;
          operation.after = AFTER_HLT;
        end
        8'hCE: begin                      // INTO: #OF, a trap, when OF is set
          operation.kind = KIND_EVENT;
          operation.function_code[EVENT_ON_OVERFLOW] = 1'b1;
          operation.size = 2'd2;
          operation.reads_flags = 1'b1;
          operation.use_immediate = 1'b1;
          operation.immediate = event_t'{software: 1'b1, trap: 1'b1, vector_number: VECTOR_OF, default: '0};
        end
        8'h9C: begin                      // PUSHF: the image into the temporary, the decoded flags the decoders'
          operation.kind = KIND_FLAGS;    // (RF clear, as after it)
          operation.function_code = 4'(FLAGS_PUSHF);
          operation.size = 2'd2;
          operation.destination = TEMPORARY_REGISTER;
          operation.immediate = image_of(flags_after);
        end
        8'h9D: begin                      // POPF: from the temporary; decoded flags other than the decoders' redirect
          operation.kind = KIND_FLAGS;    // (POPFW, the size a word, keeps ID)
          operation.function_code = 4'(FLAGS_POPF);
          operation.size = full_size;
          operation.source_a = TEMPORARY_REGISTER;
          operation.immediate = image_of(flags_after);   // (RF clear: one popped set redirects)
          operation.writes_decoded_flags = 1'b1;
        end
        8'h69, 8'h6B: begin               // IMUL r, r/m, imm (6Bh's byte widens with its sign)
          operation.kind = KIND_MULTIPLY;
          operation.function_code[MULTIPLY_SIGNED] = 1'b1;
          operation.size = full_size;
          operation.destination = gpr(reg_field, full_size);
          operation.source_a = rm_operand(rm, full_size, memory);
          operation.use_immediate = 1'b1;
          operation.immediate = opcode[1] ? immediate8_signed : operand16 ? immediate16 : immediate32;
        end
        8'hF6, 8'hF7: begin               // TEST r/m, imm; NOT; NEG; MUL, IMUL, DIV, IDIV
          operation.size = group_size;
          operation.source_a = rm_operand(rm, group_size, memory);
          case (reg_field)
            3'd0, 3'd1: begin             // (/1: TEST's alias, the model's)
              operation.kind = KIND_ALU;
              operation.function_code = 4'd4;
              operation.use_immediate = 1'b1;
              operation.immediate = group_immediate;
            end
            3'd2: begin operation.kind = KIND_NOT; operation.destination = operation.source_a; end
            3'd3: begin                   // NEG (the operand in b: the ALU computes 0 - b)
              operation.kind = KIND_NEG;
              operation.destination = operation.source_a;
              operation.source_b = operation.source_a;
            end
            3'd4, 3'd5: begin             // MUL, IMUL: the product of eAX and r/m; a byte's into AX, else the low
              operation.kind = KIND_MULTIPLY;     // half into eAX, the high half into eDX (post)
              operation.function_code[MULTIPLY_SIGNED] = reg_field[0];
              operation.destination = gpr(3'd0, group_size == 2'd0 ? 2'd1 : group_size);
              operation.source_a = gpr(3'd0, group_size);
              operation.source_b = rm_operand(rm, group_size, memory);
              post = operation;
              post.function_code[MULTIPLY_HIGH] = 1'b1;
              operation.function_code[MULTIPLY_PAIRED] = group_size != 2'd0;
              post.destination = gpr(3'd2, group_size);
            end
            default: begin                // DIV, IDIV: EDX:EAX (a byte's AX) by r/m: the quotient into eAX (a
              operation.kind = KIND_DIVIDE;       // byte's AL, AH the remainder), the remainder into eDX (post)
              operation.function_code[DIVIDE_SIGNED] = reg_field[0];
              operation.destination = gpr(3'd0, group_size == 2'd0 ? 2'd1 : group_size);
              operation.source_a = group_size == 2'd0 ? NO_REGISTER : gpr(3'd2, group_size);
              operation.source_b = rm_operand(rm, group_size, memory);
              post.kind = KIND_DIVIDE;
              post.function_code = 4'(1 << DIVIDE_REMAINDER);
              post.size = group_size;
              post.destination = gpr(3'd2, group_size);
              post.source_a = gpr(3'd0, group_size);   // (the quotient: so it is woken by it)
            end
          endcase
        end
        8'hFE, 8'hFF:                     // INC / DEC r/m; JMP r; CALL ESP's copy (CALL, JMP m, PUSH m: the roles
          if (reg_field == 3'd2) begin    // below)
            pre.kind = KIND_MOVE;
            pre.size = 2'd2;
            pre.destination = TEMPORARY_REGISTER;
            pre.source_b = ESP;
          end else if (reg_field == 3'd4) begin
            operation.kind = KIND_JUMP;
            operation.size = full_size;
            operation.source_a = gpr(rm, 2'd2);
          end else begin
            operation.kind = KIND_INC_DEC;
            operation.function_code = {3'd0, reg_field[0]};
            operation.size = group_size;
            operation.source_a = rm_operand(rm, group_size, memory);
            operation.destination = operation.source_a;
            operation.use_immediate = 1'b1;
            operation.immediate = 32'd1;
          end
        8'h5C, 8'h8F: begin               // POP SP (66h): the load into the temporary, ESP's step, then SP
          operation.kind = KIND_MOVE;     // merged into ESP as moved (POP's other forms: the roles below)
          operation.size = 2'd1;
          operation.destination = ESP;
          operation.source_a = ESP;
          operation.source_b = TEMPORARY_REGISTER;
        end
        default: ;                        // (PUSH, POP, the stores, OUT, RET, CALL: the roles below)
      endcase

    // what every kind reads and writes of the flags
    case (operation.kind)
      KIND_ALU:     begin operation.writes_flags = 1'b1; operation.reads_flags = operation.function_code[2:1] == 2'd1; end
      KIND_INC_DEC: begin operation.writes_flags = 1'b1; operation.reads_flags = 1'b1; end    // (CF kept)
      KIND_NEG:     operation.writes_flags = 1'b1;
      KIND_SHIFT:   begin                 // (a count of 0 keeps them, RCL, RCR read CF; a double shift's third
                      operation.writes_flags = 1'b1;   // source is the destination: by CL, its pre has them)
                      operation.reads_flags = !double_shift(operation);
                    end
      KIND_BIT:     begin operation.writes_flags = 1'b1; operation.reads_flags = !operation.function_code[2]; end
      KIND_SELECT:  operation.reads_flags = 1'b1;
      KIND_FLAGS:                         // (CLD, STD, CLI, STI: neither; LAHF, PUSHF read; POPF writes; the rest
        case (operation.function_code)    // both)
          4'(FLAGS_DECODED): ;
          4'(FLAGS_LAHF), 4'(FLAGS_PUSHF): operation.reads_flags = 1'b1;
          4'(FLAGS_CLC), 4'(FLAGS_STC), 4'(FLAGS_CMC), 4'(FLAGS_SAHF), 4'(FLAGS_WITH_COUNT):
            begin operation.reads_flags = 1'b1; operation.writes_flags = 1'b1; end
          default: operation.writes_flags = 1'b1;   // POPF
        endcase
      KIND_SETCC:   operation.reads_flags = 1'b1;
      KIND_MULTIPLY: operation.writes_flags = 1'b1;   // (post, the high half, writes none: the same flags)
      KIND_BRANCH:  operation.reads_flags = operation.conditional;
      default: ;
    endcase
  end

  // the memory roles: the load's and the store's addresses, the load's destination, the store's data, ESP's move
  logic        stack_form;               // the stack's access (a dword)
  address_t    load_address, store_address;
  register_t   load_destination, store_source;
  logic [31:0] store_immediate, adjustment, stack_step;
  logic        moffs, port, pop_esp, pushes_segment, load_merges;
  logic        calls;                    // CALL's forms: the return address pushed
  assign calls = form == FORM_CALL || form == FORM_LOAD_CALL || form == FORM_PRE_CALL;
  assign moffs = one_byte_map && opcode[7:2] == 6'b101000;
  assign pop_esp = one_byte_map && (opcode == 8'h5C || opcode == 8'h8F && !memory && rm == 3'd4);
  assign pushes_segment = one_byte_map && (opcode == 8'h06 || opcode == 8'h0E || opcode == 8'h16 || opcode == 8'h1E)
                       || two_byte && (opcode == 8'hA0 || opcode == 8'hA8);   // PUSH Sreg (opcode bits 5:3)
  assign stack_step = operand16 ? 32'd2 : 32'd4;   // (the stack's accesses are the operand's size: SS is 32-bit)
  assign port = one_byte_map && opcode[7:4] == 4'hE && opcode[2];
  always_comb begin
    stack_form = form == FORM_PUSH || form == FORM_LOAD_PUSH || form == FORM_OPERATION_PUSH || form == FORM_POP
              || form == FORM_POP_STORE || form == FORM_POP_OPERATION || form == FORM_LEAVE || calls
              || form == FORM_RETURN || pop_esp;
    load_address = form == FORM_POP || form == FORM_POP_STORE || form == FORM_POP_OPERATION || form == FORM_LEAVE
                   || form == FORM_RETURN || pop_esp ? ADDRESS_STACK
                 : moffs ? ADDRESS_MOFFS : one_byte_map && opcode == 8'hD7 ? ADDRESS_TABLE
                 : port ? ADDRESS_PORT : ADDRESS_MODRM;
    store_address = form == FORM_PUSH || form == FORM_LOAD_PUSH || form == FORM_OPERATION_PUSH || calls
                    ? ADDRESS_STACK
                  : moffs ? ADDRESS_MOFFS : ADDRESS_MODRM;
    // the load straight into its register: MOV r, m, MOVZX r32, m, MOV eAX, moffs, IN, XLAT, POP, POP ESP (OUT
    // writes none); else the temporary. Into a register narrower than a dword it merges.
    case (form)
      FORM_LOAD:  load_destination = port || moffs ? gpr(3'd0, group_size) : pop_esp ? ESP
                                   : two_byte ? gpr(reg_field, 2'd2) : gpr(reg_field, group_size);
      FORM_TABLE: load_destination = gpr(3'd0, 2'd0);
      FORM_POP:   load_destination = gpr(opcode == 8'h8F ? rm : opcode[2:0], 2'd2);
      FORM_OUT:   load_destination = NO_REGISTER;
      default:    load_destination = TEMPORARY_REGISTER;
    endcase
    load_merges = (form == FORM_LOAD && !two_byte && !pop_esp && group_size != 2'd2)
               || form == FORM_TABLE || form == FORM_POP && operand16;
    // the store's data: the temporary, a register, an immediate (MOV m, imm; PUSH imm), the return address
    store_source = TEMPORARY_REGISTER;
    store_immediate = 32'd0;
    case (form)
      FORM_STORE:
        if (opcode[7:1] == 7'b1100011) begin store_source = NO_REGISTER; store_immediate = group_immediate; end
        else store_source = moffs ? gpr(3'd0, group_size) : opcode == 8'h8C ? selector_register(reg_field)
                          : two_byte && opcode == 8'h00 ? full_register(TASK_SELECTOR)   // STR m
                          : gpr(reg_field, group_size);
      FORM_PUSH:
        if (opcode == 8'h68 || opcode == 8'h6A) begin
          store_source = NO_REGISTER;
          store_immediate = opcode == 8'h6A ? immediate8_signed : operand16 ? immediate16 : immediate32;
        end else store_source = pushes_segment ? selector_register(opcode[5:3])
                              : opcode == 8'hFF ? gpr(rm, 2'd2) : gpr(opcode[2:0], 2'd2);
      FORM_EXCHANGE: store_source = gpr(reg_field, group_size);
      default: if (calls) begin store_source = NO_REGISTER; store_immediate = return_eip; end
    endcase
    adjustment = form == FORM_PUSH || form == FORM_LOAD_PUSH || form == FORM_OPERATION_PUSH || calls
               ? -stack_step
               : opcode == 8'hC2 ? stack_step + immediate16 : stack_step;
  end

  // refused, before anything else the instruction does: unavailable (above); at this CPL (step4_plan.md M6c4,
  // the model's need_cpl0 and need_iopl, a register form's #UD after it but LGDT's, LIDT's and INVLPG's): CPL 0's (HLT, LTR, LGDT,
  // LIDT, INVLPG, CLTS, INVD, WBINVD, MOV to and from CRn, DRn and TRn), IOPL's (IN, OUT, CLI, STI, and INS and
  // OUTS without REP: REP's is its setup's, when ECX isn't 0); and, after CPL 0's, MOV to or from DRn while
  // DR7's GD is set (M6f: GD's #DB, a fault)
  logic privileged, input_output, detected, refused;
  assign privileged = one_byte_map && opcode == 8'hF4
                   || two_byte && (opcode == 8'h06 || opcode == 8'h08 || opcode == 8'h09 || opcode[7:2] == 6'b001000
                                   || opcode == 8'h24 || opcode == 8'h26 || opcode == 8'h00 && reg_field == 3'd3
                                   || opcode == 8'h01 && memory && (reg_field == 3'd2 || reg_field == 3'd3
                                                                    || reg_field == 3'd7));
  assign input_output = one_byte_map && (opcode[7:2] == 6'b111001 || opcode[7:2] == 6'b111011 || opcode == 8'hFA
                                         || opcode == 8'hFB
                                         || opcode[7:2] == 6'b011011 && own.repeat_prefix == REPEAT_NONE);
  assign detected = two_byte && (opcode == 8'h21 || opcode == 8'h23) && general_detect;
  assign refused = !delivers && shape.opcode.form != FORM_PREFIX
                && (privileged && cpl != 2'd0 || input_output && cpl > flags.privilege || detected) || unavailable;
  // each role's micro-op whole
  uop_t load_uop, store_address_uop, store_data_uop, adjust_uop, branch_uop, unknown_uop, refused_uop, assist_uop;
  uop_t exponent_load, exponent_store_address, exponent_store_data, pre_uop, post_uop;
  uop_t low_load, high_load, low_store_address, low_store_data, high_store_address, high_store_data;
  uop_t [UOPS_PER_INSTRUCTION-1:0] long_uops;
  uop_t       leading;                   // a long form's operation before its accesses (a fault's, FBSTP's)
  assign leading = x87_faults ? x87_fault_operation : operation;
  logic [2:0] long_count;
  logic       long_more;
  always_comb begin
    load_uop = address(load_address, 32'd0);
    load_uop.kind = KIND_LOAD;
    load_uop.size = stack_form ? full_size : access_size;
    load_uop.destination = load_destination;
    load_uop.function_code[LOAD_MERGES] = load_merges;
    if (form == FORM_LEAVE) load_uop.source_a = EBP;          // (LEAVE's: at EBP, through SS)
    store_address_uop = address(store_address, -stack_step);   // (a push's store goes below ESP)
    if (form == FORM_POP_STORE && base.valid && base.number == ESP.number)
      store_address_uop.immediate = displacement + stack_step;   // (POP m's address, before the pop: ESP's after)
    store_address_uop.kind = KIND_STORE_ADDRESS;
    store_address_uop.size = stack_form ? full_size : access_size;
    store_data_uop = store_address_uop;
    store_data_uop.kind = KIND_STORE_DATA;
    store_data_uop.source_a = NO_REGISTER;
    store_data_uop.source_b = store_source;
    store_data_uop.scale = 2'd0;
    store_data_uop.use_immediate = store_source == NO_REGISTER;
    store_data_uop.immediate = store_immediate;
    // an x87 memory form (x87_decode's register, size and format): a load in its format into its register; a
    // store of its register, or converted (its value source a, the control word b); FDP from its address
    if (x87) begin
      load_uop.size = x87_memory_size;
      load_uop.destination = x87_memory_register;
      load_uop.x87_format = x87_memory_format;
      load_uop.function_code[LOAD_MERGES] = 1'b0;   // (66h's narrow operand is the integer forms')
      load_uop.data_pointer = x87_data_pointer;
      store_address_uop.size = x87_memory_size;
      store_address_uop.data_pointer = x87_data_pointer;
      store_data_uop.size = x87_memory_size;
      store_data_uop.source_a = x87_memory_format != X87_FORMAT_NONE ? x87_memory_register : NO_REGISTER;
      store_data_uop.source_b = x87_memory_format != X87_FORMAT_NONE ? CONTROL_REGISTER : x87_memory_register;
      store_data_uop.use_immediate = 1'b0;
      store_data_uop.x87_format = x87_memory_format;
    end
    // m80's second access: the sign and exponent's word, eight bytes on (FDP is the first's)
    exponent_load = load_uop;
    exponent_load.immediate = load_uop.immediate + 32'd8;
    exponent_load.size = 2'd1;
    exponent_load.destination = x87_operation.destination;
    exponent_load.x87_format = X87_FORMAT_SIGN_EXPONENT;
    exponent_load.data_pointer = 1'b0;
    exponent_store_address = store_address_uop;
    exponent_store_address.immediate = store_address_uop.immediate + 32'd8;
    exponent_store_address.size = 2'd1;
    exponent_store_address.data_pointer = 1'b0;
    exponent_store_data = exponent_store_address;
    exponent_store_data.kind = KIND_STORE_DATA;
    exponent_store_data.source_a = store_data_uop.source_a;
    exponent_store_data.source_b = store_data_uop.source_b;
    exponent_store_data.scale = 2'd0;
    exponent_store_data.x87_format = X87_FORMAT_SIGN_EXPONENT;
    pre_uop = form == FORM_LOAD_PRE_OPERATION ? exponent_load
            : form == FORM_TWO_STORES || form == FORM_OPERATION_TWO_STORES ? exponent_store_address : pre;
    post_uop = form == FORM_TWO_STORES || form == FORM_OPERATION_TWO_STORES ? exponent_store_data : post;
    // an assist's long form, of dwords (step4_plan.md M5a3c): a load's low dword into the temporary, its high
    // one merged with it (hpro_pkg's x87_format_t), so the eight bytes arrive whole; a store's data a dword of
    // its piece each. FLD m64 and FILD m64 2 micro-ops; FADD m64 and the like 3 (the operation after); FST(P)
    // m64 and FISTP m64 4; FLD m80 and FBLD 4 (the word, then the join or conversion); FSTP m80 6 (the word's
    // store in a second clock); FBSTP 7 (its conversion first: below)
    low_load = load_uop;
    low_load.size = 2'd2;
    low_load.destination = TEMPORARY_REGISTER;
    low_load.x87_format = X87_FORMAT_NONE;
    high_load = load_uop;
    high_load.immediate = load_uop.immediate + 32'd4;
    high_load.size = 2'd2;
    high_load.function_code[LOAD_MERGES] = 1'b1;
    high_load.data_pointer = 1'b0;
    low_store_address = store_address_uop;
    low_store_address.size = 2'd2;
    high_store_address = low_store_address;
    high_store_address.immediate = store_address_uop.immediate + 32'd4;
    high_store_address.data_pointer = 1'b0;
    low_store_data = store_data_uop;
    low_store_data.size = 2'd2;
    high_store_data = low_store_data;
    low_store_data.x87_format = x87_dword(x87_memory_format, 1'b0);
    high_store_data.x87_format = x87_dword(x87_memory_format, 1'b1);
    long_uops = '0;
    long_count = 3'd4;
    long_more = 1'b0;
    if (!x87_memory_stores) begin                  // FLD m64, an operation's m64, FLD m80
      long_uops = {operation, exponent_load, high_load, low_load};
      if (!m80) begin
        long_uops[2] = operation;
        long_count = operation.kind == KIND_X87 ? 3'd3 : 3'd2;
      end
    end else if (step == 5'd0) begin               // FST(P) m64, FSTP m80
      long_uops = {high_store_data, high_store_address, low_store_data, low_store_address};
      long_more = m80;
    end else begin                                 // FSTP m80's word
      long_uops[0] = exponent_store_address;
      long_uops[1] = exponent_store_data;
      long_count = 3'd2;
    end
    // a stack fault's long form (x87_decode.sv): the indefinite written (FXCH of two empty registers: both), a
    // load's operand read into the temporary first (its address FDP's), a store's from the x87 temporary
    // after (eight bytes or ten in dwords, the second clock's from the high one's data); FBSTP's as its m80
    // store's, its operation first
    if (x87_faults || x87_memory_stores && operation.kind == KIND_X87) begin
      long_uops = '0;
      long_more = 1'b0;
      if (!memory) begin
        long_uops[1:0] = {x87_fault_second, leading};
        long_count = x87_fault_second.kind == KIND_X87 ? 3'd2 : 3'd1;
      end else if (!x87_memory_stores) begin
        long_uops[1:0] = {leading, load_uop};
        long_count = 3'd2;
      end else if (x87_memory_size != 2'd3) begin
        long_uops[2:0] = {store_data_uop, store_address_uop, leading};
        long_count = 3'd3;
      end else if (step == 5'd0) begin
        long_uops = {high_store_address, low_store_data, low_store_address, leading};
        long_more = 1'b1;
      end else begin
        long_uops[2:0] = {exponent_store_data, exponent_store_address, high_store_data};
        long_count = m80 ? 3'd3 : 3'd1;
      end
    end
    adjust_uop = '0;
    adjust_uop.kind = KIND_LEA;
    adjust_uop.size = 2'd2;
    adjust_uop.destination = ESP;
    adjust_uop.source_a = form == FORM_LEAVE ? EBP : ESP;     // (LEAVE's: ESP past the frame's EBP)
    adjust_uop.immediate = adjustment;
    // the closing jump: LOOP's on ECX and ZF, CALL rel32's to its target, CALL r's to the register, RET's, JMP
    // m's, CALL m's and CALL ESP's to the temporary
    branch_uop = '0;
    branch_uop.size = full_size;               // (a jump to a register or the temporary: 66h takes its low word)
    if (form == FORM_LOOP) begin
      branch_uop.kind = KIND_LOOP;
      branch_uop.function_code = {2'd0, opcode[1:0]};
      branch_uop.source_a = ECX;
      branch_uop.reads_flags = !opcode[1];
    end else if (opcode == 8'hE8) branch_uop.kind = KIND_BRANCH;
    else begin
      branch_uop.kind = KIND_JUMP;
      branch_uop.source_a = form == FORM_CALL ? gpr(rm, 2'd2) : TEMPORARY_REGISTER;
    end
    // an instruction outside the set: one micro-op that raises #UD
    unknown_uop = '0;
    unknown_uop.kind = KIND_EVENT;
    unknown_uop.size = 2'd2;
    unknown_uop.use_immediate = 1'b1;
    unknown_uop.immediate = event_t'{vector_number: VECTOR_UD, default: '0};
    // an instruction refused: one micro-op that raises #NM (the x87 unavailable), or at this CPL #GP(0) (at CPL
    // 0, MOV DRn by GD: #DB, BD)
    refused_uop = unknown_uop;
    refused_uop.immediate = unavailable ? event_t'{vector_number: VECTOR_NM, default: '0}
                          : detected && cpl == 2'd0 ? event_t'{vector_number: VECTOR_DB, code: 16'd1 << DR6_BD,
                                                               default: '0}
                          : event_t'{vector_number: VECTOR_GP, has_code: 1'b1, default: '0};
    // an x87 instruction with a stack fault, before its long form: one micro-op that takes the assist
    assist_uop = '0;
    assist_uop.assists = 1'b1;
    assist_uop.kind = KIND_NOP;
  end

  always_comb begin                     // CLD, STD (FC, FD); CLI, STI (FA, FB)
    flags_after = flags;
    flags_after.resume = 1'b0;           // (as every instruction ends: POPF's and IRET's own, a redirect's)
    if (known && one_byte_map && opcode[7:1] == 7'b1111110) flags_after.direction = opcode[0];
    if (known && !refused && one_byte_map && opcode[7:1] == 7'b1111101) flags_after.interrupts = opcode[0];
  end

  // a string instruction, for the string sequencer: INS 6C, OUTS 6E, MOVS A4, CMPS A6, STOS AA, LODS AC, SCAS AE
  always_comb begin
    string_instruction.valid = SEQUENCER && !missed && known && !refused && form == FORM_STRING;
    case ({opcode[7], opcode[3:1]})
      4'b0110: string_instruction.operation = STRING_INS;
      4'b0111: string_instruction.operation = STRING_OUTS;
      4'b1010: string_instruction.operation = STRING_MOVS;
      4'b1011: string_instruction.operation = STRING_CMPS;
      4'b1101: string_instruction.operation = STRING_STOS;
      4'b1110: string_instruction.operation = STRING_LODS;
      default: string_instruction.operation = STRING_SCAS;
    endcase
    string_instruction.size = group_size;
    string_instruction.repeat_prefix = own.repeat_prefix;
    string_instruction.segment = override;
    string_instruction.direction = flags.direction;
    string_instruction.eip = own.eip;
    string_instruction.next_eip = eip + 32'(length);
    string_instruction.refused = opcode[7:2] == 6'b011011 && cpl > flags.privilege;   // (INS's and OUTS's with REP:
                                                                                      // their setup's check)
  end

  // the sequencer: a routine's micro-ops (routine.sv, x87_image.sv, x87_flows.sv, or an x87 long form's); a form past four
  // gives its first four, then the rest
  uop_t [UOPS_PER_INSTRUCTION-1:0] routine_uops;
  logic [2:0]  routine_count;
  logic        routine, routine_more, beyond_four;
  logic [2:0]  form_count;               // this clock's of a form's
  logic [UOPS_PER_INSTRUCTION-1:0][2:0] clock_roles;
  logic stack_faults;                    // an x87 instruction with a stack fault, before its long form: the assist
  assign stack_faults = x87 && x87_faults && !long_form;
  generate
  if (SEQUENCER) begin : g_sequencer
    uop_t [UOPS_PER_INSTRUCTION-1:0] integer_uops;
    logic [2:0]  integer_count;
    logic        integer_more;
    routine u_routine (.step, .two_byte, .opcode, .reg_field, .rm, .memory, .long_form, .form(transfer_form),
                       .inward_expected, .cpl, .operand16,
                       .modrm_address(address(ADDRESS_MODRM, 32'd0)),
                       .operation, .bit_offset(gpr(reg_field, full_size)),
                       .frame_size({window[at + 4'd2], window[at + 4'd1]}), .level(window[at + 4'd3][4:0]),
                       .far_offset, .last_word(immediate16[15:0]), .return_eip,
                       .delivers(delivers || !two_byte && (opcode == 8'hCC || opcode == 8'hCD)),
                       .delivery(delivers ? delivery : delivery_t'{vector_number: opcode[0] ? immediate8[7:0] : VECTOR_BP,
                                                         software: 1'b1, eip: return_eip, default: '0}),
                       .flags_image(image_of(flags)),
                       .uops(integer_uops), .count(integer_count), .more(integer_more));
    uop_t [UOPS_PER_INSTRUCTION-1:0] image_uops;
    logic [2:0]  image_count;
    logic        image_more, image;
    assign image = x87 && modrm[7:6] != 2'd3 && opcode[1:0] == 2'b01 && reg_field[2] && !reg_field[0];   // D9, DD /4, /6
    x87_image u_x87_image (.step, .registers(opcode[2]), .stores(reg_field[1]), .operand16, .long_form,
                           .modrm_address(address(ADDRESS_MODRM, 32'd0)), .stack(x87_stack),
                           .uops(image_uops), .count(image_count), .more(image_more));
    uop_t [UOPS_PER_INSTRUCTION-1:0] flow_uops;
    logic [2:0]  flow_count;
    logic        flow_more, flow_waiting, flows;
    // F2XM1, FYL2X, FPTAN, FPATAN, FYL2XP1, FSINCOS, FSIN, FCOS (their long form: a stack fault's)
    assign flows = x87 && opcode == 8'hD9 && (modrm == 8'hF0 || modrm == 8'hF1 || modrm == 8'hF2 || modrm == 8'hF3
                                              || modrm == 8'hF9 || modrm == 8'hFB || modrm == 8'hFE || modrm == 8'hFF)
                && !long_form;
    x87_flows u_x87_flows (.step, .stack(x87_stack),
                           .instruction(modrm == 8'hF0 ? FLOWS_F2XM1 : modrm == 8'hF1 ? FLOWS_FYL2X
                                        : modrm == 8'hF2 ? FLOWS_FPTAN : modrm == 8'hF3 ? FLOWS_FPATAN
                                        : modrm == 8'hF9 ? FLOWS_FYL2XP1
                                        : modrm == 8'hFB ? FLOWS_FSINCOS : modrm[0] ? FLOWS_FCOS : FLOWS_FSIN),
                           .special(flow_special), .uops(flow_uops), .count(flow_count), .more(flow_more),
                           .waits(flow_waiting));
    assign flow_waits = flows && flow_waiting && !missed && known && !stack_faults && !refused;
    assign routine_uops = image ? image_uops : flows ? flow_uops : x87 ? long_uops : integer_uops;
    assign routine_count = image ? image_count : flows ? flow_count : x87 ? long_count : integer_count;
    assign routine_more = image ? image_more : flows ? flow_more : x87 ? long_more : integer_more;
  end else begin : g_no_sequencer
    assign flow_waits = 1'b0;
    assign routine_uops = '0;
    assign routine_count = 3'd0;
    assign routine_more = 1'b0;
  end
  endgenerate
  assign routine = SEQUENCER && form == FORM_ROUTINE;
  assign beyond_four = SEQUENCER && shape.opcode.count > 3'd4;
  assign form_count = !beyond_four ? shape.opcode.count : step[0] ? shape.opcode.count - 3'd4 : 3'd4;
  assign clock_roles = step[0] ? roles.second : roles.first;
  assign count = missed || !known || stack_faults || refused ? 3'd1 : routine ? routine_count : form_count;
  assign more = !missed && known && !stack_faults && !refused && (routine ? routine_more : beyond_four && !step[0]);

  // placed: each position takes its role's micro-op (an AND-OR, not a chain of overrides), with the
  // instruction's address (its first prefix's); a locked instruction's load and store address marked; its
  // instruction's length
  function automatic uop_t when(input logic chosen, input uop_t uop);
    when = chosen ? uop : '0;
  endfunction
  // a micro-op with its branch's kind (the operation's and the closing jump's: the micro-ops that branch), made
  // before placement, so placing carries it (a routine's micro-ops come with their own)
  function automatic uop_t with_branch(input uop_t uop, input logic pushes, input logic returns, input logic call);
    with_branch = uop;
    if (uop.kind == KIND_BRANCH || uop.kind == KIND_LOOP || uop.kind == KIND_JUMP)
      with_branch.branch = uop.kind == KIND_JUMP ? (pushes ? BRANCH_INDIRECT_CALL
                                                   : returns ? BRANCH_RETURN : BRANCH_INDIRECT)
                         : uop.kind == KIND_LOOP || uop.conditional ? BRANCH_CONDITIONAL
                         : call ? BRANCH_CALL : BRANCH_JUMP;
  endfunction
  uop_t [UOPS_PER_INSTRUCTION-1:0] placed;
  // a page miss (at `missed_at`), unless the x87's #NM comes first
  uop_t missed_uop;
  logic misses;
  always_comb begin
    missed_uop = '0;
    missed_uop.kind = KIND_NOP;
    missed_uop.fetch_misses = 1'b1;
  end
  assign misses = missed && !unavailable;
  logic ordinary;                        // known, its form's roles
  assign ordinary = known && !routine && !stack_faults && !refused;
  // the bytes the model has fetched by the first micro-op, checked against CS's limit as it retires
  // (step4_plan.md M6c2c): the whole instruction (an unavailable one's through its opcode); an unknown one's
  // through its opcode, or through its ModRM and
  // displacement when the opcode is known (BT's group's imm8 not yet); one that reads its memory operand before
  // it fetches its immediate (the ALU group's, IMUL's, a shift's and TEST's with an immediate: the model's order)
  // all but the immediate, which its second micro-op, after the load, checks. The front end's pseudo instruction
  // checks none (its bytes were not fetched)
  logic [3:0] whole, immediate_bytes, head;
  logic       reads_before_immediate;
  assign whole = 4'(next_eip - own.eip);
  assign reads_before_immediate = ordinary && memory && one_byte_map
                               && (opcode[7:2] == 6'b100000 || opcode == 8'h69 || opcode == 8'h6B
                                   || opcode[7:1] == 7'b1100000 || opcode[7:1] == 7'b1111011 && reg_field[2:1] == 2'd0);
  assign immediate_bytes = opcode == 8'h81 || opcode == 8'h69 || opcode == 8'hF7 ? (operand16 ? 4'd2 : 4'd4) : 4'd1;
  assign head = refused ? (unavailable ? through_opcode : whole)
              : known ? (reads_before_immediate ? whole - immediate_bytes : whole)
              : shape.opcode.known_opcode ? whole - 4'(two_byte && opcode == 8'hBA)
              : through_opcode;
  // an instruction that waits (#MF as its first micro-op retires: rob.sv): an x87 one in the set but a control
  // one (the model's fpu_exec, after the ModRM and its #UD), or WAIT (the model's fpu_wait)
  logic waits;
  assign waits = !delivers && !missed && !refused
              && (x87 && known && x87_effect.pointers || one_byte_map && opcode == 8'h9B);
  // the boundary after a routine's instruction (M6d): MOV SS and POP SS take no event at the next (M6f: nor an
  // instruction breakpoint, and they take no single-step trap); IRET unblocks NMI
  after_t routine_after;
  assign routine_after = !two_byte && (opcode == 8'h8E && reg_field == 3'd2 || opcode == 8'h17) ? AFTER_STACK_SHADOW
                       : !two_byte && opcode == 8'hCF ? AFTER_IRET : AFTER_NOTHING;
  always_comb
    for (int k = 0; k < UOPS_PER_INSTRUCTION; k++) begin
      placed[k] = misses ? when(k == 0, missed_uop) :
                  when(refused && k == 0, refused_uop)
                | when(!known && !refused && k == 0, unknown_uop)
                | when(known && stack_faults && k == 0, assist_uop)
                | when(known && routine && !refused, routine_uops[k])
                | when(ordinary && clock_roles[k] == ROLE_LOAD, load_uop)
                | when(ordinary && clock_roles[k] == ROLE_PRE, pre_uop)
                | when(ordinary && clock_roles[k] == ROLE_OPERATION,
                       with_branch(operation, calls, form == FORM_RETURN, opcode == 8'hE8))
                | when(ordinary && clock_roles[k] == ROLE_POST, post_uop)
                | when(ordinary && clock_roles[k] == ROLE_STORE_ADDRESS, store_address_uop)
                | when(ordinary && clock_roles[k] == ROLE_STORE_DATA, store_data_uop)
                | when(ordinary && clock_roles[k] == ROLE_ADJUST, adjust_uop)
                | when(ordinary && clock_roles[k] == ROLE_BRANCH,
                       with_branch(branch_uop, calls, form == FORM_RETURN, opcode == 8'hE8));
      placed[k].eip = own.eip;
      placed[k].length = whole;
      placed[k].fetched = delivers || step != 5'd0 ? 4'd0
                        : misses ? (k == 0 ? missed_at + 4'd1 : 4'd0)
                        : k == 0 ? head : k == 1 && reads_before_immediate ? whole : 4'd0;
      placed[k].last = !more && 3'(k) == count - 3'd1;
      placed[k].waits = waits && k == 0 && step == 5'd0;
      if (!missed && known && routine && !refused && placed[k].last) placed[k].after = routine_after;
      if (x87 && placed[k].last) placed[k].x87 = x87_effect;
      if (locked && placed[k].kind == KIND_LOAD) placed[k].function_code[1:0] = 2'(LOAD_LOCKED);
      if (locked && placed[k].kind == KIND_STORE_ADDRESS) placed[k].function_code[STORE_UNLOCKS] = 1'b1;
    end

  // the instruction's branch (none: no branch), and whether a direct one goes back (below the instruction's first
  // byte: the model's)
  always_comb begin
    branch = BRANCH_NONE;
    for (int k = 0; k < UOPS_PER_INSTRUCTION; k++) if (3'(k) < count && placed[k].branch != BRANCH_NONE) branch = placed[k].branch;
  end
  assign backward = direct_target < own.eip;
  assign uops = placed;
endmodule
