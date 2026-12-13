// routine: the sequencer's routines (spec §4, step4_plan.md M3d2): the
// micro-ops of an instruction too irregular for the decoder's roles, four a
// clock (`step`: the clock within the instruction), with this clock's count
// and whether another clock follows. The front end holds the instruction
// meanwhile. Each has no more micro-ops than the Pentium Pro's microcode
// (Agner Fog's counts), given four a clock as its are:
//   PUSHA (17; the P6 18)  each register stored below ESP (ESP as it was),
//                          then ESP's move;
//   POPA (8; 10)           each register but ESP loaded from ESP up, then
//                          ESP's move (a word with 66h, merged);
//   ENTER (i, 0: 4; 14;    EBP pushed; with a nesting level L (the model's
//     L: 3L + 3; 18 + 4L)  imm8 & 31), the L - 1 frame pointers below EBP
//                          copied (a clock each: load, store), then the new
//                          frame pushed; EBP the new frame (merged with 66h),
//                          ESP below it by imm16;
//   BT* m, r (5, 7; 8, 10) the address the bit offset reaches (the model's:
//                          the ModRM's plus the operand's size times the
//                          offset shifted down by its bits, signed) into the
//                          second temporary, the operand loaded into the
//                          temporary, the operation, and (BTS, BTR, BTC) the
//                          store; 66h: the offset sign-extended first (one
//                          more);
//   CPUID (4; 23-48)       EBX, ECX, EDX, then EAX, each a value of the leaf
//                          in EAX (integer_unit.sv);
//   RDTSC (2; 31)          the counter's low half into EAX, then its high
//                          half into EDX (corrected by the low half read);
//   SGDT, SIDT (4; the     GDTR's or IDTR's limit stored as a word at the
//     i486's 10 clocks)    ModRM's address, its base as a dword after it;
//   LGDT, LIDT (2; 12)     ... loaded into them (step4_plan.md M6a: renamed
//                          registers);
//   MOV Sreg, r (2; 8),    the selector (from its register, else loaded or
//     m (3; 8), POP Sreg   moved into the third temporary); its descriptor,
//     (4; 9), LDS, LES,    eight bytes linear at GDTR's base plus the
//     LFS, LGS, LSS (5;    selector's offset (load_port.sv: it checks the
//     11), far JMP (5;     descriptor for its purpose, after a far pointer's
//     22), far CALL (10;   or a return's offset is read: the model reads
//     33), RETF (6; 26)    every operand first; staged as it commits), its
//                          base into the second temporary; a far pointer's
//                          offset, or a far transfer's target, into the
//                          temporary; a far CALL's pushes of CS and EIP; the
//                          selector's
//                          register, whose commit puts the staged descriptor
//                          in the hidden part; then POP's, a far CALL's or
//                          RETF's ESP, the far pointer's offset into its
//                          register, or a far transfer's jump, to the base
//                          plus the target (step4_plan.md M6b: nothing that
//                          writes the machine before the check; M6b3). In
//                          the long form of an assist (the accessed bit
//                          clear, or a GDT not 4-aligned), the descriptor's
//                          high dword is read and checked (unlocked: a
//                          locked read that faulted would leave the bus
//                          locked), then read locked, its bit set and
//                          written, and the descriptor read as two dwords at
//                          the selector's offset (into the second temporary),
//                          its base made of them.
//   LAR, LSL (6, 8; the    the selector (from its register, else loaded into
//     i486's 10), VERR,    the temporary); its offset in the GDT, 0 when it
//     VERW (5; 10)         names no descriptor there; the descriptor's high
//                          dword (LSL: and low) at it; the level it must
//                          allow (none at offset 0); LSL's limit; the probe,
//                          ZF; LAR's and LSL's register written when ZF is
//                          set (step4_plan.md M6b4);
//   LTR (8; 20)            the descriptor's high dword read and checked, then
//                          read locked, its busy bit set (staged too) and
//                          written, the low dword read (staged), then TR's
//                          selector, whose commit takes the staged descriptor;
//   an event's delivery    the dword at the gate's byte 2 (its selector, the
//     (18, 20 with an      gate's type above it), the gate checked
//     error code; the      (PROTECTION_GATE), the handler's code
//                          descriptor (as a far transfer's, or its long
//     i486's 44): INT n,   form), the gate's offset as two words, the
//     INT 3, the front     handler's linear address, EFLAGS (RF set by a
//     end's pseudo         fault), CS, EIP and the error code pushed, the
//     instruction          flags (IF cleared by an interrupt gate), CS's
//                          selector, ESP, and a jump that always redirects
//                          (step4_plan.md M6c1);
//   IRET (10; 20)          CS's selector and EIP popped, EFLAGS's read
//                          checked, CS's descriptor, the linear address,
//                          EFLAGS popped (POPF's: FLAGS_LOAD), CS, ESP, the
//                          same jump.
// Combinational.
module routine
  import hpro_pkg::*;
(
  input  logic [4:0]  step,
  input  logic        two_byte,
  input  logic [7:0]  opcode,
  input  logic [2:0]  reg_field,      // the ModRM's (0F 01's: SGDT, SIDT, LGDT, LIDT; a segment load's)
  input  logic [2:0]  rm,             // ... and its r/m (MOV Sreg, r's register)
  input  logic        memory,         // ... a memory form
  input  logic        long_form,      // an assist's (a segment load's accessed bit)
  input  logic        operand16,
  input  uop_t        modrm_address,  // the ModRM's address: its segment, base, index, scale and displacement
  input  uop_t        operation,      // BT*'s, on the temporary (the decoder's)
  input  register_t   bit_offset,     // BT*'s register operand
  input  logic [15:0] frame_size,     // ENTER's imm16
  input  logic [4:0]  level,          // ENTER's nesting level
  input  logic [31:0] far_offset,     // EA's and 9A's offset (zero-extended with 66h)
  input  logic [15:0] last_word,      // the instruction's last word: EA's and 9A's selector, CA's bytes
  input  logic [31:0] return_eip,     // a far CALL's return address (the next instruction's EIP)
  input  logic        delivers,       // an event's delivery: INT n's, INT 3's, or the front end's (an event's)
  input  delivery_t   delivery,       // ... its vector, error code and pushed EIP
  input  logic [31:0] flags_image,    // the decoded flags before it (hpro_pkg's image_of)
  output uop_t [UOPS_PER_INSTRUCTION-1:0] uops,
  output logic [2:0]  count,
  output logic        more
);
  localparam register_t NO_REGISTER = '0;
  localparam register_t TEMPORARY_REGISTER = full_register(TEMPORARY);
  localparam register_t TEMPORARY2_REGISTER = full_register(TEMPORARY2);
  localparam register_t TEMPORARY3_REGISTER = full_register(TEMPORARY3);
  localparam register_t ESP = full_register(4);
  localparam register_t EBP = full_register(5);
  localparam register_t GDT_BASE_REGISTER = full_register(GDT_BASE);
  localparam register_t IDT_BASE_REGISTER = full_register(IDT_BASE);

  logic [1:0]  size;                   // the operand's: a word with 66h, else a dword
  logic [31:0] bytes;                  // ... in bytes: the stack's step
  assign size = operand16 ? 2'd1 : 2'd2;
  assign bytes = operand16 ? 32'd2 : 32'd4;
  // n stack slots in bytes (a shift: a multiply would be a DSP block in the decoder's clock)
  function automatic logic [31:0] stack_bytes(input logic [31:0] n);
    stack_bytes = operand16 ? n << 1 : n << 2;
  endfunction
  function automatic register_t gpr(input logic [2:0] number);
    gpr.valid = 1'b1;
    gpr.number = register_number_t'(number);
    gpr.high_byte = 1'b0;
  endfunction

  // the micro-ops they are made of
  function automatic uop_t lea(input register_t destination, input register_t a, input register_t b,
                               input logic [1:0] scale, input logic [31:0] offset, input logic [1:0] at_size);
    lea = '0;
    lea.kind = KIND_LEA;
    lea.size = at_size;
    lea.destination = destination;
    lea.source_a = a;
    lea.source_b = b;
    lea.scale = scale;
    lea.immediate = offset;
  endfunction
  function automatic uop_t stack_access(input kind_t kind, input register_t base, input logic [31:0] offset);
    stack_access = lea(NO_REGISTER, base, NO_REGISTER, 2'd0, offset, size);
    stack_access.kind = kind;
    stack_access.segment = SEGMENT_SS;
  endfunction
  function automatic uop_t load_into(input uop_t from, input register_t destination, input logic merges);
    load_into = from;
    load_into.destination = destination;
    load_into.function_code[LOAD_MERGES] = merges;
  endfunction
  function automatic uop_t data_of(input uop_t store_address, input register_t data);
    data_of = store_address;
    data_of.kind = KIND_STORE_DATA;
    data_of.source_a = NO_REGISTER;
    data_of.source_b = data;
    data_of.scale = 2'd0;
  endfunction
  // the k-th micro-op of a store's address and data pairs below ESP: the address at even k, the data odd
  function automatic uop_t push_part(input logic data, input logic [31:0] offset, input register_t value);
    push_part = stack_access(KIND_STORE_ADDRESS, ESP, offset);
    if (data) push_part = data_of(push_part, value);
  endfunction

  // a processor's value (KIND_SYSTEM) into a register, of a
  function automatic uop_t system(input system_function_t which, input register_t destination, input register_t a);
    system = '0;
    system.kind = KIND_SYSTEM;
    system.function_code = 4'(which);
    system.size = 2'd2;
    system.destination = destination;
    system.source_a = a;
  endfunction

  logic pusha, popa, enter, cpuid, rdtsc, tables;
  assign pusha = !two_byte && opcode == 8'h60;
  assign popa = !two_byte && opcode == 8'h61;
  assign enter = !two_byte && opcode == 8'hC8;
  assign cpuid = two_byte && opcode == 8'hA2;
  assign rdtsc = two_byte && opcode == 8'h31;
  assign tables = two_byte && opcode == 8'h01;
  // the descriptor table's registers (IDTR's for reg 1 and 3), and the limit's and base's places
  register_t table_limit, table_base;
  uop_t      limit_at, base_at;
  always_comb begin
    table_limit = full_register(reg_field[0] ? IDT_LIMIT : GDT_LIMIT);
    table_base = full_register(reg_field[0] ? IDT_BASE : GDT_BASE);
    limit_at = modrm_address;
    limit_at.kind = reg_field[1] ? KIND_LOAD : KIND_STORE_ADDRESS;
    limit_at.size = 2'd1;
    base_at = limit_at;
    base_at.size = 2'd2;
    base_at.immediate = modrm_address.immediate + 32'd2;
  end
  // a segment load's: which, and its selector's register; a far transfer's (CS's)
  logic      moves_segment, pops_segment, far_pointer, loads_segment;
  logic      far_direct, far_indirect, far_return, far_call, far_transfer, pointer_in_memory;
  logic      returns_from_interrupt, enters_handler;   // IRET; an event's delivery or IRET (their jump: always)
  segment_t  loaded;
  register_t selector;
  assign moves_segment = !two_byte && opcode == 8'h8E;
  assign pops_segment = !two_byte && (opcode == 8'h07 || opcode == 8'h17 || opcode == 8'h1F)
                     || two_byte && (opcode == 8'hA1 || opcode == 8'hA9);
  assign far_pointer = !two_byte && (opcode == 8'hC4 || opcode == 8'hC5)
                    || two_byte && (opcode == 8'hB2 || opcode == 8'hB4 || opcode == 8'hB5);
  assign far_direct = !two_byte && (opcode == 8'hEA || opcode == 8'h9A);
  assign far_indirect = !two_byte && opcode == 8'hFF && (reg_field == 3'd3 || reg_field == 3'd5);
  assign far_return = !two_byte && (opcode == 8'hCA || opcode == 8'hCB);
  assign far_call = !two_byte && (opcode == 8'h9A || opcode == 8'hFF && reg_field == 3'd3);
  assign returns_from_interrupt = !two_byte && opcode == 8'hCF;
  assign enters_handler = delivers || returns_from_interrupt;
  assign far_transfer = far_direct || far_indirect || far_return || enters_handler;
  assign pointer_in_memory = far_pointer || far_indirect;   // (the offset, then the selector)
  assign loads_segment = moves_segment || pops_segment || far_pointer || far_transfer;
  assign loaded = far_transfer ? SEGMENT_CS : moves_segment ? segment_t'(reg_field)
                : pops_segment ? segment_t'(opcode[5:3])
                : two_byte ? segment_t'(opcode[2:0]) : opcode[0] ? SEGMENT_DS : SEGMENT_ES;
  assign selector = moves_segment && !memory ? gpr(rm) : TEMPORARY3_REGISTER;
  // what the descriptor is for: the load port checks it so (hpro_pkg's descriptor_use_t, step4_plan.md M6c2b)
  descriptor_use_t purpose;
  assign purpose = far_direct || far_indirect ? USE_TRANSFER : far_return || returns_from_interrupt ? USE_RETURN
                 : delivers ? (delivery.software ? USE_HANDLER : USE_HANDLER_EXTERNAL)
                 : loaded == SEGMENT_SS ? USE_STACK : USE_DATA;
  // a long form's (and LTR's) check: the high dword read, unlocked (a locked read that faulted would leave the
  // bus locked), the selector its index (masked), checked for `for_purpose`; its value unused
  function automatic uop_t checked_high(input register_t index, input descriptor_use_t for_purpose);
    checked_high = load_into(descriptor_access(KIND_LOAD, index, 32'd4, 2'd2), NO_REGISTER, 1'b0);
    checked_high.descriptor_use = for_purpose;
  endfunction
  // ... then its read locked, at the offset (index) SYSTEM_DESCRIPTOR_OFFSET gives
  function automatic uop_t locked_high(input register_t destination);
    locked_high = load_into(descriptor_access(KIND_LOAD, TEMPORARY2_REGISTER, 32'd4, 2'd2), destination, 1'b0);
    locked_high.function_code[1:0] = 2'(LOAD_LOCKED);
  endfunction
  // a descriptor's access at GDTR's base plus an index (the selector, or its offset) and `offset`
  function automatic uop_t descriptor_access(input kind_t kind, input register_t index, input logic [31:0] offset,
                                             input logic [1:0] at_size);
    descriptor_access = lea(NO_REGISTER, GDT_BASE_REGISTER, index, 2'd0, offset, at_size);
    descriptor_access.kind = kind;
    descriptor_access.segment = SEGMENT_LINEAR;
  endfunction
  // an event's gate: IDTR's base plus the vector's offset and `offset`
  function automatic uop_t gate_access(input logic [31:0] offset, input logic [1:0] at_size);
    gate_access = lea(NO_REGISTER, IDT_BASE_REGISTER, NO_REGISTER, 2'd0,
                      {21'd0, delivery.vector_number, 3'd0} + offset, at_size);
    gate_access.kind = KIND_LOAD;
    gate_access.segment = SEGMENT_LINEAR;
  endfunction
  // the delivery's frame: a dword `below` bytes under ESP (a 32-bit gate's, whatever the operand size)
  function automatic uop_t frame_part(input logic data, input logic [31:0] below, input register_t value,
                                      input logic [31:0] constant);
    frame_part = stack_access(KIND_STORE_ADDRESS, ESP, -below);
    frame_part.size = 2'd2;
    if (data) begin
      frame_part = data_of(frame_part, value);
      frame_part.use_immediate = !value.valid;
      frame_part.immediate = constant;
    end
  endfunction
  function automatic uop_t staged(input uop_t load, input commit_kind_t action);   // a descriptor's load, staged
    staged = load;
    staged.commit_action.kind = action;
  endfunction
  function automatic uop_t move(input register_t destination, input register_t from, input logic [31:0] value,
                                input logic [1:0] at_size);   // (from NO_REGISTER: the value)
    move = '0;
    move.kind = KIND_MOVE;
    move.size = at_size;
    move.destination = destination;
    if (at_size != 2'd2) move.source_a = destination;   // (a narrow move merges into it)
    move.source_b = from;
    move.use_immediate = !from.valid;
    move.immediate = value;
  endfunction
  localparam register_t CS_SELECTOR = full_register(SELECTOR + int'(SEGMENT_CS));
  logic [31:0] frame;                  // a delivery's frame bytes: EFLAGS, CS, EIP, and an error code
  assign frame = delivery.has_code ? 32'd16 : 32'd12;
  // the offset (through the segment as it was, before the selector's move): before the descriptor in the
  // short form, as the model reads every operand before it checks; after it in the long form (which clobbers
  // the temporary; its short form ran the same reads first)
  logic loads_offset, offset_first;
  uop_t offset_load;
  assign offset_first = !long_form;
  always_comb begin
    loads_offset = pointer_in_memory || far_return || returns_from_interrupt;
    offset_load = load_into(stack_access(KIND_LOAD, ESP, 32'd0), TEMPORARY_REGISTER, 1'b0);
    if (pointer_in_memory) begin
      offset_load = load_into(modrm_address, TEMPORARY_REGISTER, 1'b0);
      offset_load.kind = KIND_LOAD;
      offset_load.size = size;
    end
  end
  uop_t [27:0] segment_uops;
  logic [4:0]  segment_count;
  always_comb begin
    automatic int n = 0;
    segment_uops = '0;
    // the selector
    if (pops_segment) segment_uops[n++] = load_into(stack_access(KIND_LOAD, ESP, 32'd0), TEMPORARY3_REGISTER, 1'b0);
    if (far_return) begin
      segment_uops[n] = load_into(stack_access(KIND_LOAD, ESP, bytes), TEMPORARY3_REGISTER, 1'b0);
      segment_uops[n++].size = 2'd1;
    end
    if (moves_segment && memory || pointer_in_memory) begin
      segment_uops[n] = load_into(modrm_address, TEMPORARY3_REGISTER, 1'b0);
      segment_uops[n].kind = KIND_LOAD;
      segment_uops[n].size = 2'd1;
      if (pointer_in_memory) segment_uops[n].immediate = modrm_address.immediate + bytes;
      n++;
    end
    if (far_direct) segment_uops[n++] = move(TEMPORARY3_REGISTER, NO_REGISTER, 32'(last_word), 2'd2);
    if (delivers) begin              // (the dword at the gate's byte 2: the selector, the gate's type above it)
      segment_uops[n++] = load_into(gate_access(32'd2, 2'd2), TEMPORARY3_REGISTER, 1'b0);
      segment_uops[n] = '0;          // the gate checked
      segment_uops[n].kind = KIND_PROTECTION;
      segment_uops[n].function_code = 4'(PROTECTION_GATE);
      segment_uops[n].size = 2'd2;
      segment_uops[n].source_a = TEMPORARY3_REGISTER;
      segment_uops[n].source_b = full_register(IDT_LIMIT);
      segment_uops[n++].immediate = gate_check_t'{software: delivery.software, external: !delivery.software,
                                                  vector_number: delivery.vector_number, default: '0};
    end
    if (returns_from_interrupt) begin
      segment_uops[n] = load_into(stack_access(KIND_LOAD, ESP, bytes), TEMPORARY3_REGISTER, 1'b0);
      segment_uops[n++].size = 2'd1;
    end
    if (loads_offset && offset_first) segment_uops[n++] = offset_load;
    if (returns_from_interrupt && offset_first)   // (EFLAGS's read checked too, before the descriptor)
      segment_uops[n++] = load_into(stack_access(KIND_LOAD, ESP, stack_bytes(32'd2)), NO_REGISTER, 1'b0);
    // the descriptor, checked, and its base into the second temporary
    if (!long_form) begin
      segment_uops[n] = staged(load_into(descriptor_access(KIND_LOAD, selector, 32'd0, 2'd3), TEMPORARY2_REGISTER,
                                         1'b0), COMMIT_DESCRIPTOR);
      segment_uops[n].descriptor_use = purpose;
      segment_uops[n++].x87_format = X87_FORMAT_DESCRIPTOR;
    end else begin                   // the accessed bit set by a locked read-modify-write, then two dwords
      segment_uops[n++] = checked_high(selector, purpose);
      segment_uops[n++] = system(SYSTEM_DESCRIPTOR_OFFSET, TEMPORARY2_REGISTER, selector);
      segment_uops[n++] = locked_high(TEMPORARY_REGISTER);
      segment_uops[n++] = system(SYSTEM_DESCRIPTOR_ACCESSED, TEMPORARY_REGISTER, TEMPORARY_REGISTER);
      segment_uops[n] = descriptor_access(KIND_STORE_ADDRESS, TEMPORARY2_REGISTER, 32'd4, 2'd2);
      segment_uops[n++].function_code[STORE_UNLOCKS] = 1'b1;
      segment_uops[n++] = data_of(descriptor_access(KIND_STORE_ADDRESS, TEMPORARY2_REGISTER, 32'd4, 2'd2),
                                  TEMPORARY_REGISTER);
      segment_uops[n++] = staged(load_into(descriptor_access(KIND_LOAD, TEMPORARY2_REGISTER, 32'd0, 2'd2),
                                           TEMPORARY_REGISTER, 1'b0), COMMIT_DESCRIPTOR_LOW);
      segment_uops[n++] = staged(load_into(descriptor_access(KIND_LOAD, TEMPORARY2_REGISTER, 32'd4, 2'd2),
                                           TEMPORARY2_REGISTER, 1'b0), COMMIT_DESCRIPTOR_HIGH);
      segment_uops[n] = system(SYSTEM_DESCRIPTOR_BASE, TEMPORARY2_REGISTER, TEMPORARY_REGISTER);
      segment_uops[n++].source_b = TEMPORARY2_REGISTER;
    end
    if (loads_offset && !offset_first) segment_uops[n++] = offset_load;
    if (delivers) begin              // the gate's offset: its high word, shifted, its low word merged
      segment_uops[n++] = load_into(gate_access(32'd6, 2'd1), TEMPORARY_REGISTER, 1'b0);
      segment_uops[n] = '0;
      segment_uops[n].kind = KIND_SHIFT;
      segment_uops[n].function_code = 4'd4;          // (SHL's; the flags untouched)
      segment_uops[n].size = 2'd2;
      segment_uops[n].destination = TEMPORARY_REGISTER;
      segment_uops[n].source_a = TEMPORARY_REGISTER;
      segment_uops[n].use_immediate = 1'b1;
      segment_uops[n++].immediate = 32'd16;
      segment_uops[n++] = load_into(gate_access(32'd0, 2'd1), TEMPORARY_REGISTER, 1'b1);
    end
    if (enters_handler)              // the handler's (the return's) linear address
      segment_uops[n++] = lea(TEMPORARY_REGISTER, TEMPORARY_REGISTER, TEMPORARY2_REGISTER, 2'd0, 32'd0, 2'd2);
    if (delivers) begin              // EFLAGS (RF set by a fault), CS and EIP pushed, and the error code
      segment_uops[n] = '0;
      segment_uops[n].kind = KIND_FLAGS;
      segment_uops[n].function_code = 4'(FLAGS_PUSHF);
      segment_uops[n].size = 2'd2;
      segment_uops[n].reads_flags = 1'b1;
      segment_uops[n].destination = TEMPORARY2_REGISTER;
      segment_uops[n++].immediate = flags_image | 32'(delivery.fault) << 16;
      segment_uops[n++] = frame_part(1'b0, 32'd4, NO_REGISTER, 32'd0);   // (each store's data right after its
      segment_uops[n++] = frame_part(1'b1, 32'd4, TEMPORARY2_REGISTER, 32'd0);   // address: the store queue's)
      segment_uops[n++] = frame_part(1'b0, 32'd8, NO_REGISTER, 32'd0);
      segment_uops[n++] = frame_part(1'b1, 32'd8, CS_SELECTOR, 32'd0);
      segment_uops[n++] = frame_part(1'b0, 32'd12, NO_REGISTER, 32'd0);
      segment_uops[n++] = frame_part(1'b1, 32'd12, NO_REGISTER, delivery.eip);
      if (delivery.has_code) begin
        segment_uops[n++] = frame_part(1'b0, 32'd16, NO_REGISTER, 32'd0);
        segment_uops[n++] = frame_part(1'b1, 32'd16, NO_REGISTER, {16'd0, delivery.code});
      end
    end
    if (returns_from_interrupt)      // EFLAGS popped
      segment_uops[n++] = load_into(stack_access(KIND_LOAD, ESP, stack_bytes(32'd2)), TEMPORARY2_REGISTER, 1'b0);
    if (enters_handler) begin        // the flags: IRET's popped (IF kept: bit 24), a delivery's (an interrupt
      segment_uops[n] = '0;          // gate's IF cleared: its type's bit 0 at the selector's bit 24)
      segment_uops[n].kind = KIND_FLAGS;
      segment_uops[n].function_code = 4'(FLAGS_LOAD);
      segment_uops[n].size = delivers ? 2'd2 : size;
      segment_uops[n].source_a = TEMPORARY2_REGISTER;
      segment_uops[n].source_b = delivers ? TEMPORARY3_REGISTER : NO_REGISTER;
      segment_uops[n].use_immediate = returns_from_interrupt;
      segment_uops[n].immediate = flags_image | 32'h0100_0000;
      segment_uops[n].writes_flags = returns_from_interrupt;
      segment_uops[n++].writes_decoded_flags = 1'b1;
    end
    if (far_direct) segment_uops[n++] = move(TEMPORARY_REGISTER, NO_REGISTER, far_offset, 2'd2);
    if (far_call) begin              // CS and EIP pushed (CS's selector as it was)
      segment_uops[n++] = push_part(1'b0, -bytes, NO_REGISTER);
      segment_uops[n++] = push_part(1'b1, -bytes, CS_SELECTOR);
      segment_uops[n++] = push_part(1'b0, -stack_bytes(32'd2), NO_REGISTER);
      segment_uops[n] = push_part(1'b1, -stack_bytes(32'd2), NO_REGISTER);
      segment_uops[n].use_immediate = 1'b1;
      segment_uops[n++].immediate = return_eip;
    end
    // the selector's register (a word, merged: its upper half stays 0); a far JMP's or CALL's with CPL's RPL
    if (far_direct || far_indirect || delivers) begin
      segment_uops[n] = system(SYSTEM_CODE_SELECTOR, CS_SELECTOR, selector);
      segment_uops[n].source_b = CS_SELECTOR;
    end else segment_uops[n] = move(full_register(SELECTOR + int'(loaded)), selector, 32'd0, 2'd1);
    segment_uops[n++].commit_action = '{kind: COMMIT_SEGMENT, segment: loaded};
    if (pops_segment) segment_uops[n++] = lea(ESP, ESP, NO_REGISTER, 2'd0, bytes, 2'd2);
    if (far_call) segment_uops[n++] = lea(ESP, ESP, NO_REGISTER, 2'd0, -stack_bytes(32'd2), 2'd2);
    if (delivers) segment_uops[n++] = lea(ESP, ESP, NO_REGISTER, 2'd0, -frame, 2'd2);
    if (returns_from_interrupt) segment_uops[n++] = lea(ESP, ESP, NO_REGISTER, 2'd0, stack_bytes(32'd3), 2'd2);
    if (far_return)                  // (RETF imm16, CA: the bytes it pops too)
      segment_uops[n++] = lea(ESP, ESP, NO_REGISTER, 2'd0, stack_bytes(32'd2) + (opcode[0] ? 32'd0 : 32'(last_word)), 2'd2);
    if (far_pointer) segment_uops[n++] = move(gpr(reg_field), TEMPORARY_REGISTER, 32'd0, size);
    if (enters_handler) begin        // the jump: to the handler's (the return's) linear address, always
      segment_uops[n] = '0;          // redirecting (fetch and the decoded flags start again from commit's)
      segment_uops[n].kind = KIND_JUMP;
      segment_uops[n].function_code[JUMP_ALWAYS] = 1'b1;
      segment_uops[n].size = 2'd2;
      segment_uops[n++].source_a = TEMPORARY_REGISTER;
    end else if (far_transfer) begin // the jump: to the new base plus the target, predicted as a near one's
      segment_uops[n] = '0;
      segment_uops[n].kind = KIND_JUMP;
      segment_uops[n].function_code[JUMP_FAR] = 1'b1;
      segment_uops[n].size = size;
      segment_uops[n].source_a = TEMPORARY_REGISTER;
      segment_uops[n].source_b = TEMPORARY2_REGISTER;
      segment_uops[n++].branch = far_return ? BRANCH_RETURN
                               : far_direct ? (far_call ? BRANCH_CALL : BRANCH_JUMP)
                               : far_call ? BRANCH_INDIRECT_CALL : BRANCH_INDIRECT;
    end
    segment_count = 5'(n);
  end

  // the protection instructions' (0F 00 /3 to /5, 0F 02, 0F 03), step4_plan.md M6b4
  logic      probes, loads_task, lar, lsl, verifies;
  register_t probed;                   // the selector's register
  assign loads_task = two_byte && opcode == 8'h00 && reg_field == 3'd3;
  assign verifies = two_byte && opcode == 8'h00 && (reg_field == 3'd4 || reg_field == 3'd5);
  assign lar = two_byte && opcode == 8'h02;
  assign lsl = two_byte && opcode == 8'h03;
  assign probes = lar || lsl || verifies;
  assign probed = memory ? TEMPORARY_REGISTER : gpr(rm);
  function automatic uop_t protection(input protection_function_t which, input register_t destination,
                                      input register_t a, input register_t b);
    protection = '0;
    protection.kind = KIND_PROTECTION;
    protection.function_code = 4'(which);
    protection.size = 2'd2;
    protection.destination = destination;
    protection.source_a = a;
    protection.source_b = b;
  endfunction
  uop_t [15:0] protection_uops;
  logic [4:0] protection_count;
  always_comb begin
    automatic int n = 0;
    protection_uops = '0;
    if (memory) begin                  // the selector, a word
      protection_uops[n] = load_into(modrm_address, TEMPORARY_REGISTER, 1'b0);
      protection_uops[n].kind = KIND_LOAD;
      protection_uops[n++].size = 2'd1;
    end
    if (probes) begin
      protection_uops[n++] = protection(PROTECTION_OFFSET, TEMPORARY3_REGISTER, probed,
                                        full_register(GDT_LIMIT));
      protection_uops[n++] = load_into(descriptor_access(KIND_LOAD, TEMPORARY3_REGISTER, 32'd4, 2'd2),
                                       TEMPORARY2_REGISTER, 1'b0);
      protection_uops[n++] = protection(PROTECTION_LEVEL, TEMPORARY_REGISTER, probed, CS_SELECTOR);
      protection_uops[n++] = protection(PROTECTION_REACH, TEMPORARY_REGISTER, TEMPORARY_REGISTER,
                                        TEMPORARY3_REGISTER);
      if (lsl) begin
        protection_uops[n++] = load_into(descriptor_access(KIND_LOAD, TEMPORARY3_REGISTER, 32'd0, 2'd2),
                                         TEMPORARY3_REGISTER, 1'b0);
        protection_uops[n++] = protection(PROTECTION_LIMIT, TEMPORARY3_REGISTER, TEMPORARY3_REGISTER,
                                          TEMPORARY2_REGISTER);
      end
      protection_uops[n] = protection(lar ? PROTECTION_LAR : lsl ? PROTECTION_LSL
                                      : reg_field[0] ? PROTECTION_VERW : PROTECTION_VERR,
                                      lar ? TEMPORARY2_REGISTER : NO_REGISTER, TEMPORARY2_REGISTER,
                                      TEMPORARY_REGISTER);
      protection_uops[n].reads_flags = 1'b1;       // (ZF alone written: the rest kept)
      protection_uops[n++].writes_flags = 1'b1;
      if (lar || lsl) begin            // the register, with ZF set (JZ's condition)
        protection_uops[n] = move(gpr(reg_field), lar ? TEMPORARY2_REGISTER : TEMPORARY3_REGISTER, 32'd0, size);
        protection_uops[n].kind = KIND_SELECT;
        protection_uops[n].function_code = 4'h4;
        protection_uops[n].source_a = gpr(reg_field);
        protection_uops[n++].reads_flags = 1'b1;
      end
    end else begin                     // LTR: the busy bit set by a locked read-modify-write
      protection_uops[n++] = checked_high(probed, USE_TASK);
      protection_uops[n++] = system(SYSTEM_DESCRIPTOR_OFFSET, TEMPORARY2_REGISTER, probed);
      protection_uops[n++] = locked_high(TEMPORARY3_REGISTER);
      protection_uops[n++] = staged(protection(PROTECTION_BUSY, TEMPORARY3_REGISTER, TEMPORARY3_REGISTER,
                                               NO_REGISTER), COMMIT_DESCRIPTOR_HIGH);
      protection_uops[n] = descriptor_access(KIND_STORE_ADDRESS, TEMPORARY2_REGISTER, 32'd4, 2'd2);
      protection_uops[n++].function_code[STORE_UNLOCKS] = 1'b1;
      protection_uops[n++] = data_of(descriptor_access(KIND_STORE_ADDRESS, TEMPORARY2_REGISTER, 32'd4, 2'd2),
                                     TEMPORARY3_REGISTER);
      protection_uops[n++] = staged(load_into(descriptor_access(KIND_LOAD, TEMPORARY2_REGISTER, 32'd0, 2'd2),
                                              NO_REGISTER, 1'b0), COMMIT_DESCRIPTOR_LOW);
      protection_uops[n] = move(full_register(TASK_SELECTOR), probed, 32'd0, 2'd1);
      protection_uops[n++].commit_action = '{kind: COMMIT_TASK, segment: SEGMENT_LINEAR};
    end
    protection_count = 5'(n);
  end

  // a long sequence's clock: from its 4 * step-th micro-op, how many, and whether more follow
  function automatic logic [2:0] count_at(input logic [4:0] total, input logic [4:0] at_step);
    count_at = total - {at_step[2:0], 2'd0} > 5'd4 ? 3'd4 : 3'(total - {at_step[2:0], 2'd0});
  endfunction
  function automatic logic more_at(input logic [4:0] total, input logic [4:0] at_step);
    more_at = total - {at_step[2:0], 2'd0} > 5'd4;
  endfunction

  // PUSHA's register in a clock's k-th micro-op (two each: address, data); POPA's slot above ESP (ESP's, 3,
  // skipped)
  function automatic logic [2:0] pushed(input logic [4:0] at_step, input int k);
    pushed = {at_step[1:0], 1'b0} + 3'(k >> 1);
  endfunction
  function automatic logic [2:0] popped(input logic [4:0] at_step, input int k);
    popped = 3'(4 * int'(at_step[0]) + k + (at_step[0] || k == 3 ? 1 : 0));
  endfunction
  logic [31:0] below;                  // ENTER: the new frame's push, below ESP as it was
  assign below = stack_bytes(32'(level) + 32'd1);

  // BT* m, r's micro-ops, all of them (two clocks)
  logic        writes;                 // BTS, BTR, BTC: the operand stored back
  uop_t [7:0]  bit_uops;
  uop_t        at_bit;                 // the operand's address: the second temporary, in the ModRM's segment
  always_comb begin
    writes = opcode[4:3] != 2'd0;
    at_bit = modrm_address;
    at_bit.source_a = TEMPORARY2_REGISTER;
    at_bit.source_b = NO_REGISTER;
    at_bit.scale = 2'd0;
    at_bit.immediate = 32'd0;
    at_bit.size = size;
    bit_uops = '0;
    // the dwords (words) past the ModRM's address: the offset shifted down by 5 (4), signed
    bit_uops[0].kind = KIND_SHIFT;
    bit_uops[0].function_code = 4'd7;                  // (SAR's; the flags untouched)
    bit_uops[0].size = 2'd2;
    bit_uops[0].destination = TEMPORARY2_REGISTER;
    bit_uops[0].source_a = operand16 ? TEMPORARY2_REGISTER : bit_offset;
    bit_uops[0].use_immediate = 1'b1;
    bit_uops[0].immediate = operand16 ? 32'd4 : 32'd5;
    bit_uops[1] = lea(TEMPORARY_REGISTER, modrm_address.source_a, modrm_address.source_b, modrm_address.scale,
                      modrm_address.immediate, 2'd2);
    bit_uops[2] = lea(TEMPORARY2_REGISTER, TEMPORARY_REGISTER, TEMPORARY2_REGISTER, operand16 ? 2'd1 : 2'd2, 32'd0, 2'd2);
    bit_uops[3] = load_into(at_bit, TEMPORARY_REGISTER, 1'b0);
    bit_uops[3].kind = KIND_LOAD;
    bit_uops[4] = operation;
    bit_uops[5] = at_bit;
    bit_uops[5].kind = KIND_STORE_ADDRESS;
    bit_uops[6] = data_of(bit_uops[5], TEMPORARY_REGISTER);
    if (operand16) begin                               // (the word offset sign-extended first)
      bit_uops[7:1] = bit_uops[6:0];
      bit_uops[0] = '0;
      bit_uops[0].kind = KIND_CONVERT;
      bit_uops[0].function_code = 4'(CONVERT_SIGN16);
      bit_uops[0].size = 2'd2;
      bit_uops[0].destination = TEMPORARY2_REGISTER;
      bit_uops[0].source_b = bit_offset;
    end
  end

  always_comb begin
    uops = '0;
    count = 3'd4;
    more = 1'b0;
    if (pusha) begin                   // 8 stores, ESP's move: 4, 4, 4, 4, 1
      for (int k = 0; k < UOPS_PER_INSTRUCTION; k++)
        uops[k] = push_part(k[0], -stack_bytes(32'(pushed(step, k)) + 32'd1), gpr(pushed(step, k)));
      if (step == 5'd4) begin
        uops[0] = lea(ESP, ESP, NO_REGISTER, 2'd0, -(bytes << 3), 2'd2);
        count = 3'd1;
      end
      more = step != 5'd4;
    end else if (popa) begin           // 7 loads from ESP up into EDI ... EAX (ESP's slot skipped), ESP's move
      for (int k = 0; k < UOPS_PER_INSTRUCTION; k++)
        uops[k] = load_into(stack_access(KIND_LOAD, ESP, stack_bytes(32'(popped(step, k)))), gpr(3'd7 - popped(step, k)),
                            operand16);
      if (step[0]) uops[3] = lea(ESP, ESP, NO_REGISTER, 2'd0, bytes << 3, 2'd2);
      more = !step[0];
    end else if (enter) begin          // EBP pushed; L - 1 frame pointers copied; the frame pushed, EBP, ESP
      if (step == 5'd0) begin
        uops[0] = push_part(1'b0, -bytes, NO_REGISTER);
        uops[1] = push_part(1'b1, -bytes, gpr(3'd5));
        count = 3'd2;
      end else if (step != level) begin
        uops[0] = load_into(stack_access(KIND_LOAD, EBP, -stack_bytes(32'(step))), TEMPORARY_REGISTER, 1'b0);
        uops[1] = push_part(1'b0, -stack_bytes(32'(step) + 32'd1), NO_REGISTER);
        uops[2] = push_part(1'b1, -stack_bytes(32'(step) + 32'd1), TEMPORARY_REGISTER);
        count = 3'd3;
      end
      if (step == level) begin         // (L = 0: after EBP's push, in the same clock)
        uops[level == 5'd0 ? 2 : 0] = lea(gpr(3'd5), ESP, NO_REGISTER, 2'd0, -bytes, size);
        if (level != 5'd0) begin
          uops[1] = push_part(1'b0, -below, NO_REGISTER);
          uops[2] = push_part(1'b1, -below, EBP);
        end
        uops[3] = lea(ESP, ESP, NO_REGISTER, 2'd0, -(below + {16'd0, frame_size}), 2'd2);
        count = 3'd4;
      end
      more = step != level;
    end else if (cpuid) begin          // (EAX, the leaf, last)
      uops[0] = system(SYSTEM_CPUID_EBX, gpr(3'd3), gpr(3'd0));
      uops[1] = system(SYSTEM_CPUID_ECX, gpr(3'd1), gpr(3'd0));
      uops[2] = system(SYSTEM_CPUID_EDX, gpr(3'd2), gpr(3'd0));
      uops[3] = system(SYSTEM_CPUID_EAX, gpr(3'd0), gpr(3'd0));
    end else if (rdtsc) begin
      uops[0] = system(SYSTEM_TSC_LOW, gpr(3'd0), NO_REGISTER);
      uops[1] = system(SYSTEM_TSC_HIGH, gpr(3'd2), gpr(3'd0));
      count = 3'd2;
    end else if (tables) begin
      if (reg_field[1]) begin          // LGDT, LIDT
        uops[0] = load_into(limit_at, table_limit, 1'b0);
        uops[1] = load_into(base_at, table_base, 1'b0);
        count = 3'd2;
      end else begin                   // SGDT, SIDT
        uops[0] = limit_at;
        uops[1] = data_of(limit_at, table_limit);
        uops[2] = base_at;
        uops[3] = data_of(base_at, table_base);
      end
    end else if (loads_segment) begin
      for (int k = 0; k < UOPS_PER_INSTRUCTION; k++) uops[k] = segment_uops[4 * int'(step[2:0]) + k];
      count = count_at(segment_count, step);
      more = more_at(segment_count, step);
    end else if (probes || loads_task) begin
      for (int k = 0; k < UOPS_PER_INSTRUCTION; k++) uops[k] = protection_uops[4 * int'(step[1:0]) + k];
      count = count_at(protection_count, step);
      more = more_at(protection_count, step);
    end else begin                     // BT* m, r
      for (int k = 0; k < UOPS_PER_INSTRUCTION; k++) uops[k] = bit_uops[4 * int'(step[0]) + k];
      count = step[0] ? 3'(1) + 3'(writes) * 3'd2 + 3'(operand16) : 3'd4;
      more = !step[0];
    end
  end
endmodule
