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
// CPUID's values are HSoC's (its model's exec.c).
// Combinational.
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
  input  logic [63:0]  tsc,              // the time-stamp counter (clocks since reset)
  input  logic [1:0]   cpl,              // the committed CS selector's RPL (PROTECTION_GATE's)
  input  descriptor_t  source_part,      // the committed hidden parts the checks read (a REP string's source
  input  descriptor_t  destination_part, // segment's and ES's, an image's segment's: integer_port.sv)
  input  descriptor_t  task_part,        // ... TR's (PROTECTION_TASK_STACK's)
  input  logic [31:0]  fetch_base,       // the frame of the linear addresses in flight (CS's base as of the last
                                         // flush)
  output logic [31:0]  value,            // the destination's whole register
  output flags_t       flags,            // all six, written or kept
  output logic         redirect,         // a branch taken
  output logic [31:0]  target,
  output logic         fell_through,     // ... a relative branch not taken (target: where it would have gone)
  output string_batch_t string_batch,    // a REP string's setup's or check's (the sequencer's)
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
  // the redirect; FLAGS_HANDLER (a delivery's) the image pushed, RF cleared, IF too by an interrupt gate
  logic        popf, flags_load, handler, popf_redirect;
  logic [31:0] popped, unwritable;       // (unwritable: the bits the decoders' image keeps)
  assign popf = uop.kind == KIND_FLAGS && uop.function_code == 4'(FLAGS_POPF);
  assign flags_load = uop.kind == KIND_FLAGS && uop.function_code == 4'(FLAGS_LOAD);
  assign handler = uop.kind == KIND_FLAGS && uop.function_code == 4'(FLAGS_HANDLER);
  assign unwritable = (uop.size == 2'd2 ? 32'd0 : 32'hFFFF_0000) | (cpl != 2'd0 ? 32'h3000 : 32'd0)
                    | (cpl > uop.immediate[IOPL+1:IOPL] ? 32'h0200 : 32'd0);
  assign popped = (a & ~unwritable | uop.immediate & unwritable) & ~(32'(handler && !b[24]) << IF | 32'(handler) << RF);
  assign popf_redirect = popf && decoded_of(popped) != decoded_of(uop.immediate);
  // a REP string's setup or check: the batch, from ECX (the third source), ESI and EDI (a, b), for the
  // sequencer. A check whose batch isn't the one predicted redirects to the instruction itself, to run again,
  // ECX kept (one predicted without pairs is right: the sequencer then moves an element at a time); else ECX
  // moves past the batch (when the batch moves it: string_setup_t). The batch ends before its first element
  // whose segment check would fail (step4_plan.md M6c3a: a fault then comes only at a batch's first element,
  // the registers moved for the batches before); when that is its first, it is that element alone, and ECX
  // stays (the element raises the event)
  string_setup_t setup;
  logic          string_setup, string_mispredicted;
  string_batch_t by_ecx;                 // the batch ECX makes
  logic          source_faults, destination_faults, first_faults;
  logic          source_second_faults, destination_second_faults;   // (none: an element or a unit is a dword)
  assign setup = string_setup_t'(uop.immediate[$bits(string_setup_t)-1:0]);
  assign by_ecx = batch_of(c, a, b, setup);
  // (the two checks are an image's too: its first unit's, at a, and its last's: PROTECTION_IMAGE's, below)
  image_check_t image_check;
  logic         image;
  logic [1:0]   unit_size;
  logic [31:0]  first_unit, last_unit;
  assign image = uop.kind == KIND_PROTECTION && uop.function_code == 4'(PROTECTION_IMAGE);
  assign image_check = image_check_t'(uop.immediate);
  assign unit_size = image_check.dwords ? 2'd2 : 2'd1;
  assign first_unit = a - 32'(image_check.below);
  assign last_unit = first_unit + 32'(image_check.extent) - (image_check.dwords ? 32'd3 : 32'd1);
  segment_check u_source_check (.descriptor(source_part),
                                .offset(image ? first_unit : a),
                                .size(image ? unit_size : setup.size), .write(1'b0), .faults(source_faults),
                                .second_faults(source_second_faults));
  segment_check u_destination_check (.descriptor(destination_part),
                                     .offset(image ? last_unit : b), .size(image ? unit_size : setup.size),
                                     .write(!image && setup.destination_written), .faults(destination_faults),
                                     .second_faults(destination_second_faults));
  assign first_faults = setup.sourced && source_faults || setup.destined && destination_faults;
  // the elements from one at `offset` (its check passing) up to the segment's bound in the pointer's direction:
  // up, to the limit or an expand-down segment's top (the bound less the offset, plus one, by the size); down,
  // to 0 or past an expand-down segment's limit. (Up to 4 G's wrap only: past it the next setup counts on)
  function automatic logic [32:0] elements_within(input descriptor_t d, input logic [31:0] offset);
    logic        expand_down;
    logic [31:0] limit, top;
    expand_down = expands_down(d);
    limit = limit_of(d);
    top = expand_down ? (d.high[22] ? 32'hFFFF_FFFF : 32'h0000_FFFF) : limit;
    elements_within = !setup.direction ? ({1'b0, top} - {1'b0, offset} + 33'd1) >> setup.size
                    : ({1'b0, expand_down ? offset - limit - 32'd1 : offset} >> setup.size) + 33'd1;
  endfunction
  // The batch is one of four, each made beside the others with ECX after it (less its count, when the batch moves
  // ECX) and whether it is the one predicted, then chosen (so no adder follows the choice): ECX's; the room of
  // the pointer whose segment ends first (each pointer's: its elements from the first whose checks pass), when
  // that is fewer; or the first element alone, when its check fails
  typedef struct packed {
    string_batch_t batch;
    logic [31:0]   ecx;
    logic          predicted;
  } batch_choice_t;
  function automatic batch_choice_t choice(input logic [12:0] count, input logic more);
    choice.batch = '{pairs: by_ecx.pairs, more: more, count: count};
    choice.ecx = setup.moves_ecx ? c - 32'(count) : c;
    choice.predicted = count == setup.predicted.count && more == setup.predicted.more
                    && !(setup.predicted.pairs && !by_ecx.pairs);
  endfunction
  logic [32:0]   source_room, destination_room;
  logic          source_least, room_limits;   // the source's room is the lesser; ... the lesser is below ECX's
  batch_choice_t chosen;
  always_comb begin
    source_room = setup.sourced ? elements_within(source_part, a) : '1;
    destination_room = setup.destined ? elements_within(destination_part, b) : '1;
    source_least = source_room < destination_room;
    room_limits = source_least ? source_room < 33'(by_ecx.count) : destination_room < 33'(by_ecx.count);
    chosen = first_faults ? choice(13'(by_ecx.count != 13'd0), 1'b0)
           : !room_limits ? choice(by_ecx.count, by_ecx.more)
           : source_least ? choice(13'(source_room), 1'b1) : choice(13'(destination_room), 1'b1);
    string_batch = string_refused ? '0 : chosen.batch;
  end
  assign string_setup = sets_up_batch(uop);
  // REP INS or OUTS at CPL above IOPL: #GP(0) unless ECX is 0 (the model's check, in its first element)
  logic string_refused;
  assign string_refused = string_setup && setup.refused && c != 32'd0;
  assign string_mispredicted = string_setup && !string_refused && uop.function_code == 4'(SYSTEM_STRING_CHECK)
                            && !chosen.predicted;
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
                 || popf_redirect || string_mispredicted;
  assign target = uop.kind == KIND_JUMP ? jump_target : string_mispredicted ? uop.eip
                : popf ? uop.eip + 32'(uop.length) : uop.immediate;
  assign fell_through = relative && !taken;
  // PROTECTION_GATE's event (the model's interrupt(), in its order): the gate past the IDT's limit (b) or not a
  // 32-bit interrupt or trap gate, #GP(vector * 8 + 2 + EXT); a software event's gate below CPL, the same
  // without EXT; a gate not present, #NP
  gate_check_t gate;
  logic [15:0] gate_code;
  logic        gate_faults;
  event_t      gate_event;
  assign gate = gate_check_t'(uop.immediate);
  assign gate_code = {5'd0, gate.vector_number, 2'b01, gate.external};
  always_comb begin
    gate_faults = 1'b1;
    gate_event = '{vector_number: VECTOR_GP, has_code: 1'b1, code: gate_code, default: '0};
    if ({21'd0, gate.vector_number, 3'b111} > b || a[28:24] != 5'd14 && a[28:24] != 5'd15) ;
    else if (gate.software && cpl > a[30:29]) ;
    else if (!a[31]) gate_event.vector_number = VECTOR_NP;
    else gate_faults = 1'b0;
  end
  // PROTECTION_IMAGE's event: a unit of the image fails its check, as the model reads it unit by unit, when its
  // first or last does, or one lies across 4 G (the offset wraps, as the model's: an image across 4 G whose
  // first and last units pass is in a flat segment, every unit within, as no other bound allows both)
  logic         image_crosses, image_aligned, image_faults;
  event_t       image_event;
  assign image_crosses = {1'b0, first_unit} + 33'(image_check.extent) > 33'h0_FFFF_FFFF;
  assign image_aligned = image_check.dwords ? first_unit[1:0] == 2'd0 : !first_unit[0];
  assign image_faults = source_faults || destination_faults || image_crosses && !image_aligned;
  assign image_event = '{vector_number: uop.segment == SEGMENT_SS ? VECTOR_SS : VECTOR_GP, has_code: 1'b1,
                         default: '0};
  // a ring change's stack checks (step4_plan.md M6c4), each raising the immediate's event: the new SS (a) not
  // at the level (b's RPL), or a frame's room not there (b's TI, PROTECTION_ROOM's, differing), with a's
  // selector; the TSS's field for the level (a's RPL) past TR's limit, or TR not present, with TR's (b); the
  // room: a frame of the immediate's bytes below ESP (a) within the stack of high dword b, low dword c (the
  // model's: its first byte to its last, not across 4 G; an expand-down stack's above the limit)
  stack_check_t stack_check;
  logic         level_faults, task_faults, fits;
  logic [31:0]  task_field, frame_first, frame_last, stack_limit;
  event_t       stack_event;
  assign stack_check = stack_check_t'(uop.immediate);
  assign level_faults = uop.kind == KIND_PROTECTION && uop.function_code == 4'(PROTECTION_STACK_LEVEL)
                     && a[2:0] != b[2:0];
  assign task_field = 32'd4 + {27'd0, a[1:0], 3'd0};
  assign task_faults = uop.kind == KIND_PROTECTION && uop.function_code == 4'(PROTECTION_TASK_STACK)
                    && (!task_part.high[15] || {1'b0, task_field} + 33'd5 > {1'b0, limit_of(task_part)});
  assign frame_first = a - 32'(stack_check.frame_bytes);
  assign frame_last = a - 32'd1;
  assign stack_limit = limit_of('{high: b, low: c});
  assign fits = frame_first <= frame_last
             && (expands_down('{high: b, low: c}) ? frame_first > stack_limit : frame_last <= stack_limit);
  assign stack_event = '{vector_number: stack_check.vector_number, has_code: 1'b1,
                         code: {task_faults ? b[15:2] : a[15:2], 1'b0, stack_check.external}, default: '0};
  assign raises = uop.kind == KIND_EVENT && (!uop.function_code[EVENT_ON_OVERFLOW] || flags_in[OF])
               || uop.kind == KIND_PROTECTION && uop.function_code == 4'(PROTECTION_GATE) && gate_faults
               || image && image_faults || level_faults || task_faults || string_refused;

  // KIND_SYSTEM's value: CPUID's register for the leaf (leaf 0: the highest leaf, 1, and "HSoC-486-CPU" in EBX,
  // EDX, ECX; leaf 1: family 4 model 8, an FPU and the TSC; others 0), a half of the counter, or CR0 or CR3 as
  // a write leaves it (the model's), or a segment load's piece (step4_plan.md M6b)
  function automatic logic [31:0] system_value(input system_function_t which,
                                               input logic [31:0] operand,   // a: CPUID's leaf, TSC_HIGH's low
                                                                             // half, a control register's value,
                                                                             // a selector, a descriptor's dword
                                               input logic [31:0] second,    // b: a descriptor's high dword, CS's
                                                                             // selector
                                               input logic [63:0] counter);
    system_value = 32'd0;
    case (which)
      SYSTEM_CPUID_EAX: system_value = operand == 32'd0 ? 32'd1 : operand == 32'd1 ? 32'h480 : 32'd0;
      SYSTEM_CPUID_EBX: system_value = operand == 32'd0 ? 32'h436F5348 : 32'd0;
      SYSTEM_CPUID_ECX: system_value = operand == 32'd0 ? 32'h5550432D : 32'd0;
      SYSTEM_CPUID_EDX: system_value = operand == 32'd0 ? 32'h3638342D : operand == 32'd1 ? 32'h11 : 32'd0;
      SYSTEM_TSC_LOW:   system_value = counter[31:0];
      SYSTEM_TSC_HIGH:  system_value = counter[63:32] - 32'(counter[31:0] < operand);
      SYSTEM_CR0:       system_value = operand & 32'hE001000E | 32'h31;   // (M6c4: NW without CD, #GP)
      SYSTEM_CR3:       system_value = operand & 32'hFFFFF018;
      SYSTEM_CLTS:      system_value = operand & ~32'h8;
      SYSTEM_DESCRIPTOR_OFFSET: system_value = operand & 32'hFFF8;
      SYSTEM_DESCRIPTOR_ACCESSED: system_value = operand | 32'h100;
      SYSTEM_DESCRIPTOR_BASE: system_value = base_of('{high: second, low: operand});
      SYSTEM_CODE_SELECTOR: system_value = {16'd0, operand[15:2], second[1:0]};
      SYSTEM_HANDLER_SELECTOR: system_value = {operand[31:2], second[14:13]};
      default: ;
    endcase
  endfunction

  // KIND_PROTECTION's value, and its ZF (the model's system.c: lar_lsl, verify, load_tr; exec.c: ARPL). A probe's
  // level is 4 when its selector names no descriptor
  function automatic logic [32:0] protection(input protection_function_t which, input logic [31:0] operand,
                                             input logic [31:0] second);   // {ZF, the value}
    logic [3:0]  type_bits;
    logic        system, code, conforming, visible, reachable;
    logic [16:0] last;                   // the descriptor's last byte's offset
    logic [19:0] limit;
    type_bits = operand[11:8];
    system = !operand[12];
    code = !system && type_bits[3];
    conforming = code && type_bits[2];
    reachable = second[2:0] != 3'd4;
    visible = reachable && (conforming || {1'b0, operand[14:13]} >= second[2:0]);
    last = {1'b0, operand[15:3], 3'd7};
    limit = {second[19:16], operand[15:0]};
    protection = '0;
    case (which)
      PROTECTION_OFFSET: protection[31:0] = operand[15:2] == '0 || operand[2] || last > {1'b0, second[15:0]}
                                          ? 32'd0 : {16'd0, operand[15:3], 3'd0};
      PROTECTION_LEVEL:  protection[31:0] = {30'd0, operand[1:0] > second[1:0] ? operand[1:0] : second[1:0]};
      PROTECTION_REACH:  protection[31:0] = second == 32'd0 ? 32'd4 : operand;
      PROTECTION_LAR, PROTECTION_LSL:    // (a code or data segment, or a TSS, available or busy)
        protection = {visible && (!system || type_bits == 4'd9 || type_bits == 4'd11), operand & 32'h00F0FF00};
      PROTECTION_VERR:   protection[32] = visible && !system && (!code || type_bits[1]);
      PROTECTION_VERW:   protection[32] = visible && !system && !code && type_bits[1];
      PROTECTION_LIMIT:  protection[31:0] = second[23] ? {limit, 12'hFFF} : {12'd0, limit};
      PROTECTION_ARPL:   protection = operand[1:0] < second[1:0] ? {1'b1, operand[31:2], second[1:0]}
                                                                 : {1'b0, operand};
      PROTECTION_BUSY:   protection[31:0] = operand | 32'h200;
      default: ;
    endcase
  endfunction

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
                                    flags_in[AF], 1'b0, flags_in[PF], 1'b1, flags_in[CF]};   // (TF clear: M6f)
          4'(FLAGS_WITH_COUNT): result = {18'd0, flags_in, a[7:0]};
          default:        begin                                                          // POPF, FLAGS_LOAD, FLAGS_HANDLER: the image's
                            flags = {a[11], a[7], a[6], a[4], a[2], a[0]};               // flags, and its decoded ones
                            result = popped;                                             // on to commit
                          end
        endcase
      KIND_SETCC:   result = {31'd0, condition};
      KIND_SYSTEM:  result = string_refused ? 32'(event_t'{vector_number: VECTOR_GP, has_code: 1'b1, default: '0})
                           : !string_setup ? system_value(system_function_t'(uop.function_code), a, b, tsc)
                           : string_mispredicted || first_faults ? c : chosen.ecx;                // ECX
      KIND_SELECT:  result = condition ? b : a;
      KIND_PROTECTION: if (uop.function_code == 4'(PROTECTION_GATE)) result = gate_event;
                       else if (image) result = image_event;
                       else if (uop.function_code == 4'(PROTECTION_STACK_LEVEL)) result = stack_event;
                       else if (uop.function_code == 4'(PROTECTION_TASK_STACK))
                         result = task_faults ? stack_event : base_of(task_part) + task_field;
                       else if (uop.function_code == 4'(PROTECTION_ROOM)) result = fits ? 32'd0 : 32'd4;
                       else {flags[ZF], result} = protection(protection_function_t'(uop.function_code), a, b);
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
