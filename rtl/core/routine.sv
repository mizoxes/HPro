// routine: the sequencer's routines (spec §4, step4_plan.md M3d2): the
// micro-ops of an instruction too irregular for the decoder's roles, four a
// clock (`step`: the clock within the instruction), with this clock's count
// and whether another clock follows. The front end holds the instruction
// meanwhile. Each has no more micro-ops than the Pentium Pro's microcode
// (Agner Fog's counts), given four a clock as its are:
//   PUSHA (17; the P6 18)  each register stored below ESP (ESP as it was),
//                          then ESP's move;
//   POPA (10; 10)          its pops checked as an image (PROTECTION_IMAGE)
//                          and their pages touched to its reach, so none
//                          can fault once one has written (M6e); each
//                          register but ESP loaded from ESP up, then ESP's
//                          move (a word with 66h, merged);
//   ENTER (i, 0: 4; 12;    EBP pushed; with a nesting level L (the model's
//     1: 7, L: 3L + 4;     imm8 & 31) the new frame pointer made ahead, the
//     ca. 18 + 4L)         L - 1 frame pointers below EBP copied (a clock
//                          each: load, store), then the new one pushed; EBP
//                          the new frame (merged with 66h), ESP below it by
//                          imm16 (after every push: a fault leaves them);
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
//                          dword (LSL: and low) by the selector (USE_PROBE:
//                          none read when it names none, as the model's);
//                          the level it must
//                          allow (none at offset 0); LSL's limit; the probe,
//                          ZF; LAR's and LSL's register written when ZF is
//                          set (step4_plan.md M6b4);
//   LTR (8; 20)            the descriptor's high dword read and checked, then
//                          read locked, its busy bit set (staged too) and
//                          written, the low dword read (staged), then TR's
//                          selector, whose commit takes the staged descriptor;
//   an event's delivery    the gate's first dword read, the dword at its
//     (20, 22 with an      byte 2 (its selector, the gate's type above it),
//     error code; the      its second dword (the two values unused: a #PF's
//     i486's 44): INT n,   CR2 the model's), the gate checked
//     INT 3, the front     (PROTECTION_GATE), the handler's code descriptor
//     end's pseudo         (as a far transfer's, or its long form), the
//     instruction          gate's offset (its second dword, the word at its
//                          byte 0 merged), the handler's linear address,
//                          EFLAGS (RF set by a fault), then CS, EIP and the
//                          error code pushed, the flags (IF cleared by an
//                          interrupt gate), CS's selector, ESP, and a jump
//                          that always redirects (step4_plan.md M6c1);
//   IRET (10; 20)          CS's selector and EIP popped, EFLAGS's read
//                          checked, CS's descriptor, the linear address,
//                          EFLAGS popped (POPF's: FLAGS_LOAD), CS, ESP, the
//                          same jump;
//   IRET, RETF to an       (the ring-change form: its CS descriptor's load
//     outer level (15,     took the assist, step4_plan.md M6c4) the frame's
//     14; IRET's 36, the   offset, CS's selector and EFLAGS read; CS's
//     i486's 33)           descriptor checked (as a return's), its base and
//                          the linear address; the outer ESP and SS's
//                          selector read, SS's level and descriptor checked
//                          (staged); then, nothing left to fault, EFLAGS,
//                          SS's selector, ESP, CS's descriptor again
//                          (staged), CS's selector and the jump. A descriptor
//                          whose accessed bit is clear (or a GDT not
//                          4-aligned) took the assist again: in its long
//                          form (transfer_form_t) it is read as dwords, its
//                          bit set locked, and the values its sequence's
//                          registers held read again.
// Combinational. Its helper functions read only their arguments (Yosys,
// which counts FO4, cannot fold a call that reaches one reading the module's
// signals).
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
  input  transfer_form_t form,        // ... a far transfer's (its descriptor's assist's value)
  input  logic        inward_expected, // a delivery above CPL 0 decoded inward, before any assist
  input  logic [1:0]  cpl,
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
  localparam register_t TEMPORARY4_REGISTER = full_register(TEMPORARY4);
  localparam register_t TEMPORARY5_REGISTER = full_register(TEMPORARY5);
  localparam register_t ESP = full_register(4);
  localparam register_t EBP = full_register(5);
  localparam register_t GDT_BASE_REGISTER = full_register(GDT_BASE);
  localparam register_t IDT_BASE_REGISTER = full_register(IDT_BASE);
  localparam register_t CS_SELECTOR = full_register(SELECTOR + int'(SEGMENT_CS));
  localparam register_t SS_SELECTOR = full_register(SELECTOR + int'(SEGMENT_SS));

  logic [1:0]  size;                   // the operand's: a word with 66h, else a dword
  logic [31:0] bytes;                  // ... in bytes: the stack's step
  assign size = operand16 ? 2'd1 : 2'd2;
  assign bytes = operand16 ? 32'd2 : 32'd4;
  // n stack slots in bytes, of words (66h) or dwords (a shift: a multiply would be a DSP block in the decoder's
  // clock)
  function automatic logic [31:0] stack_bytes(input logic [31:0] n, input logic words);
    stack_bytes = words ? n << 1 : n << 2;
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
  function automatic uop_t stack_access(input kind_t kind, input register_t base, input logic [31:0] offset,
                                        input logic [1:0] at_size);
    stack_access = lea(NO_REGISTER, base, NO_REGISTER, 2'd0, offset, at_size);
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
  function automatic uop_t push_part(input logic data, input logic [31:0] offset, input register_t value,
                                     input logic [1:0] at_size);
    push_part = stack_access(KIND_STORE_ADDRESS, ESP, offset, at_size);
    if (data) push_part = data_of(push_part, value);
  endfunction
  // an image's check (PROTECTION_IMAGE: its units of `extent` + 1 bytes from offset `base` in SS, its reach into
  // the temporary), and the touch of its pages to the reach (LOAD_TOUCHES), after which its loads can't fault
  function automatic uop_t image_checked(input register_t base, input logic dwords, input logic [6:0] extent);
    image_checked = '0;
    image_checked.kind = KIND_PROTECTION;
    image_checked.function_code = 4'(PROTECTION_IMAGE);
    image_checked.size = 2'd2;
    image_checked.destination = TEMPORARY_REGISTER;
    image_checked.source_a = base;
    image_checked.segment = SEGMENT_SS;
    image_checked.immediate = image_check_t'{dwords: dwords, extent: extent, default: '0};
  endfunction
  function automatic uop_t range_touch(input register_t base, input logic [6:0] extent);
    range_touch = stack_access(KIND_LOAD, base, 32'(extent), 2'd2);
    range_touch.source_b = TEMPORARY_REGISTER;
    range_touch.function_code[LOAD_TOUCHES] = 1'b1;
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

  logic pusha, popa, enter, cpuid, rdtsc, tables, invalidates;
  assign pusha = !two_byte && opcode == 8'h60;
  assign popa = !two_byte && opcode == 8'h61;
  assign enter = !two_byte && opcode == 8'hC8;
  assign cpuid = two_byte && opcode == 8'hA2;
  assign rdtsc = two_byte && opcode == 8'h31;
  assign tables = two_byte && opcode == 8'h01 && reg_field != 3'd7;
  assign invalidates = two_byte && opcode == 8'h01 && reg_field == 3'd7;   // INVLPG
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
  function automatic uop_t locked_high(input register_t destination, input register_t index);
    locked_high = load_into(descriptor_access(KIND_LOAD, index, 32'd4, 2'd2), destination, 1'b0);
    locked_high.function_code[1:0] = 2'(LOAD_LOCKED);
  endfunction
  // a long form's accessed bit set (after its check): the selector's offset into `index`, the high dword read
  // locked into `high`, its bit set, and written (unlocking)
  function automatic uop_t [4:0] accessed_set(input register_t selector_at, input register_t index,
                                              input register_t high);
    accessed_set[0] = system(SYSTEM_DESCRIPTOR_OFFSET, index, selector_at);
    accessed_set[1] = locked_high(high, index);
    accessed_set[2] = system(SYSTEM_DESCRIPTOR_ACCESSED, high, high);
    accessed_set[3] = descriptor_access(KIND_STORE_ADDRESS, index, 32'd4, 2'd2);
    accessed_set[3].function_code[STORE_UNLOCKS] = 1'b1;
    accessed_set[4] = data_of(descriptor_access(KIND_STORE_ADDRESS, index, 32'd4, 2'd2), high);
  endfunction
  // a descriptor read whole (eight bytes), checked for `for_purpose`, staged; its base into `destination`
  function automatic uop_t whole(input register_t selector_at, input descriptor_use_t for_purpose,
                                 input register_t destination);
    whole = staged(load_into(descriptor_access(KIND_LOAD, selector_at, 32'd0, 2'd3), destination, 1'b0),
                   COMMIT_DESCRIPTOR);
    whole.descriptor_use = for_purpose;
    whole.x87_format = X87_FORMAT_DESCRIPTOR;
  endfunction
  // ... or as two dwords at the offset (index), staged, into `destination`
  function automatic uop_t [1:0] halves(input register_t index, input register_t destination);
    halves[0] = staged(load_into(descriptor_access(KIND_LOAD, index, 32'd0, 2'd2), destination, 1'b0),
                       COMMIT_DESCRIPTOR_LOW);
    halves[1] = staged(load_into(descriptor_access(KIND_LOAD, index, 32'd4, 2'd2), destination, 1'b0),
                       COMMIT_DESCRIPTOR_HIGH);
  endfunction
  // a descriptor's access at GDTR's base plus an index (the selector, or its offset) and `offset`
  function automatic uop_t descriptor_access(input kind_t kind, input register_t index, input logic [31:0] offset,
                                             input logic [1:0] at_size);
    descriptor_access = lea(NO_REGISTER, GDT_BASE_REGISTER, index, 2'd0, offset, at_size);
    descriptor_access.kind = kind;
    descriptor_access.segment = SEGMENT_LINEAR;
  endfunction
  // an event's gate: IDTR's base plus the vector's offset and `offset`
  function automatic uop_t gate_access(input logic [7:0] vector, input logic [31:0] offset, input logic [1:0] at_size);
    gate_access = lea(NO_REGISTER, IDT_BASE_REGISTER, NO_REGISTER, 2'd0, {21'd0, vector, 3'd0} + offset, at_size);
    gate_access.kind = KIND_LOAD;
    gate_access.segment = SEGMENT_LINEAR;
  endfunction
  // the delivery's frame: a dword `below` bytes under ESP (a 32-bit gate's, whatever the operand size)
  function automatic uop_t frame_part(input logic data, input logic [31:0] below, input register_t value,
                                      input logic [31:0] constant);
    frame_part = stack_access(KIND_STORE_ADDRESS, ESP, -below, 2'd2);
    if (data) begin
      frame_part = data_of(frame_part, value);
      frame_part.use_immediate = !value.valid;
      frame_part.immediate = constant;
    end
  endfunction
  // a delivery's gate checked (PROTECTION_GATE: its dword at byte 2, in the third temporary)
  function automatic uop_t gate_checked(input delivery_t of);
    gate_checked = '0;
    gate_checked.kind = KIND_PROTECTION;
    gate_checked.function_code = 4'(PROTECTION_GATE);
    gate_checked.size = 2'd2;
    gate_checked.source_a = TEMPORARY3_REGISTER;
    gate_checked.source_b = full_register(IDT_LIMIT);
    gate_checked.immediate = gate_check_t'{software: of.software, external: !of.software,
                                           vector_number: of.vector_number, default: '0};
  endfunction
  // the gate read as the model reads it, its two dwords in order before its check, so the delivery's first
  // access to a gate byte not present is the model's (a #PF's CR2 the model's, wherever the gate's pages part):
  // its first dword, the dword at byte 2 (the gate's: below), its second dword, each faulting only on bytes past
  // those before it; the two dwords' values unused. The first's index is a zero made by the micro-op before
  // (`gate_pace`), so the dword at byte 2, which the delivery waits on, takes the load port first
  function automatic uop_t gate_pace();
    gate_pace = move(TEMPORARY2_REGISTER, NO_REGISTER, 32'd0, 2'd2);
  endfunction
  function automatic uop_t [1:0] gate_read(input logic [7:0] vector);
    for (int i = 0; i < 2; i++) gate_read[i] = load_into(gate_access(vector, 32'(4 * i), 2'd2), NO_REGISTER, 1'b0);
    gate_read[0].source_b = TEMPORARY2_REGISTER;
  endfunction
  // ... its offset into the temporary: its second dword (the offset's high word above the type), its low word
  // merged
  function automatic uop_t [1:0] gate_offset(input logic [7:0] vector);
    gate_offset[0] = load_into(gate_access(vector, 32'd4, 2'd2), TEMPORARY_REGISTER, 1'b0);
    gate_offset[1] = load_into(gate_access(vector, 32'd0, 2'd1), TEMPORARY_REGISTER, 1'b1);
  endfunction
  // ... EFLAGS to push (`image`: RF set by a fault's) into `destination`, read in flight
  function automatic uop_t pushed_flags(input register_t destination, input logic [31:0] image);
    pushed_flags = '0;
    pushed_flags.kind = KIND_FLAGS;
    pushed_flags.function_code = 4'(FLAGS_PUSHF);
    pushed_flags.size = 2'd2;
    pushed_flags.reads_flags = 1'b1;
    pushed_flags.destination = destination;
    pushed_flags.immediate = image;
  endfunction
  // ... the handler's flags from the pushed (a): an interrupt gate's IF cleared (its type's bit 0 at the gate's
  // dword's bit 24, in the third temporary); TF and RF cleared
  function automatic uop_t handler_flags(input register_t pushed, input logic [31:0] image);
    handler_flags = '0;
    handler_flags.kind = KIND_FLAGS;
    handler_flags.function_code = 4'(FLAGS_HANDLER);
    handler_flags.size = 2'd2;
    handler_flags.source_a = pushed;
    handler_flags.source_b = TEMPORARY3_REGISTER;
    handler_flags.immediate = image;
    handler_flags.writes_decoded_flags = 1'b1;
  endfunction
  // ... IRET's EFLAGS from the popped (a), by the masks of the level it ran at
  function automatic uop_t returned_flags(input register_t popped, input logic [1:0] at_size,
                                          input logic [31:0] image);
    returned_flags = '0;
    returned_flags.kind = KIND_FLAGS;
    returned_flags.function_code = 4'(FLAGS_LOAD);
    returned_flags.size = at_size;
    returned_flags.source_a = popped;
    returned_flags.immediate = image;
    returned_flags.writes_flags = 1'b1;
    returned_flags.writes_decoded_flags = 1'b1;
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
  // the always-redirecting jump to a register's linear address (fetch and the decoded flags start again from
  // commit's): a handler's, a return's
  function automatic uop_t always_jump(input register_t to);
    always_jump = '0;
    always_jump.kind = KIND_JUMP;
    always_jump.function_code[JUMP_ALWAYS] = 1'b1;
    always_jump.size = 2'd2;
    always_jump.source_a = to;
  endfunction
  logic [31:0] frame;                  // a delivery's frame bytes: EFLAGS, CS, EIP, and an error code
  logic [31:0] pushed_image;           // ... its EFLAGS pushed (RF set by a fault)
  assign frame = delivery.has_code ? 32'd16 : 32'd12;
  assign pushed_image = flags_image | 32'(delivery.fault) << 16;
  // the offset (through the segment as it was, before the selector's move): before the descriptor in the
  // short form, as the model reads every operand before it checks; after it in the long form (which clobbers
  // the temporary; its short form ran the same reads first)
  logic loads_offset;
  uop_t offset_load;
  always_comb begin
    loads_offset = pointer_in_memory || far_return || returns_from_interrupt;
    offset_load = load_into(stack_access(KIND_LOAD, ESP, 32'd0, size), TEMPORARY_REGISTER, 1'b0);
    if (pointer_in_memory) begin
      offset_load = load_into(modrm_address, TEMPORARY_REGISTER, 1'b0);
      offset_load.kind = KIND_LOAD;
      offset_load.size = size;
    end
  end

  // The long sequences (a segment load's, a ring change's, a protection instruction's) are lists of items, each
  // a micro-op made from the instruction as it stands. Which items a list holds, in which order, depends on its
  // form alone (the instruction, the assist's long forms, an error code): each list's order is a function of
  // its form, evaluated for every form as the design is built, into a table; a clock's micro-ops are its form's
  // items at the clock's places (step4_plan.md, 2026-12-13: the places counted item by item as the instruction
  // decoded were 15 adders in a row, the decode clock's longest path).

  // a segment load's list, the segment loaded by
  typedef enum logic [3:0] {BY_MOVE, BY_MOVE_FROM_MEMORY, BY_POP, BY_POINTER, BY_JUMP, BY_CALL, BY_JUMP_INDIRECT,
                            BY_CALL_INDIRECT, BY_RETURN, BY_IRET, BY_DELIVERY} segment_kind_t;
  typedef struct packed {
    segment_kind_t kind;
    logic          long_form;          // the descriptor's accessed bit set in the assist's long form
    logic          has_code;           // a delivery's error code pushed
  } segment_form_t;
  typedef enum logic [5:0] {
    SEG_NONE, SEG_POPPED_SELECTOR, SEG_STACK_SELECTOR, SEG_MODRM_SELECTOR, SEG_DIRECT_SELECTOR, SEG_GATE_PACE,
    SEG_GATE_READ[2], SEG_GATE,
    SEG_GATE_CHECKED, SEG_OFFSET, SEG_EFLAGS_CHECKED, SEG_WHOLE, SEG_HIGH_CHECKED, SEG_SET[5], SEG_LOW, SEG_HIGH,
    SEG_BASE, SEG_GATE_OFFSET[2], SEG_HANDLER_ADDRESS, SEG_PUSHED_FLAGS, SEG_FRAME[8],
    SEG_POPPED_EFLAGS, SEG_FLAGS, SEG_DIRECT_OFFSET, SEG_CALL[4], SEG_SELECTOR_REGISTER,
    SEG_STACK_MOVE, SEG_POINTER_REGISTER, SEG_HANDLER_JUMP, SEG_FAR_JUMP, SEG_ITEMS
  } segment_item_t;
  typedef struct packed {
    logic [4:0]           count;
    segment_item_t [31:0] items;       // (eight clocks of four)
  } segment_order_t;
  function automatic segment_order_t segment_order(input segment_form_t of);
    automatic logic by_pop = of.kind == BY_POP, by_return = of.kind == BY_RETURN, by_iret = of.kind == BY_IRET;
    automatic logic by_delivery = of.kind == BY_DELIVERY, by_pointer = of.kind == BY_POINTER;
    automatic logic by_direct = of.kind == BY_JUMP || of.kind == BY_CALL;
    automatic logic by_indirect = of.kind == BY_JUMP_INDIRECT || of.kind == BY_CALL_INDIRECT;
    automatic logic by_call = of.kind == BY_CALL || of.kind == BY_CALL_INDIRECT;
    automatic logic pointer_read = by_pointer || by_indirect;            // (the offset, then the selector)
    automatic logic offset_read = pointer_read || by_return || by_iret;
    automatic logic to_handler = by_delivery || by_iret;                  // (the jump: always redirecting)
    automatic int n = 0;
    segment_order = '0;
    // the selector
    if (by_pop) segment_order.items[n++] = SEG_POPPED_SELECTOR;
    if (by_return) segment_order.items[n++] = SEG_STACK_SELECTOR;
    if (of.kind == BY_MOVE_FROM_MEMORY || pointer_read) segment_order.items[n++] = SEG_MODRM_SELECTOR;
    if (by_direct) segment_order.items[n++] = SEG_DIRECT_SELECTOR;
    if (by_delivery) begin             // (the gate read, the dword at its byte 2 the selector, the gate's type
      segment_order.items[n++] = SEG_GATE_PACE;    // above it)
      segment_order.items[n++] = SEG_GATE_READ0;
      segment_order.items[n++] = SEG_GATE;
      segment_order.items[n++] = SEG_GATE_READ1;
      segment_order.items[n++] = SEG_GATE_CHECKED;
    end
    if (by_iret) segment_order.items[n++] = SEG_STACK_SELECTOR;
    if (offset_read && !of.long_form) segment_order.items[n++] = SEG_OFFSET;
    if (by_iret && !of.long_form) segment_order.items[n++] = SEG_EFLAGS_CHECKED;   // (before the descriptor)
    // the descriptor, checked, and its base into the second temporary
    if (!of.long_form) segment_order.items[n++] = SEG_WHOLE;
    else begin                         // the accessed bit set by a locked read-modify-write, then two dwords
      segment_order.items[n++] = SEG_HIGH_CHECKED;
      for (int i = 0; i < 5; i++) segment_order.items[n++] = segment_item_t'(int'(SEG_SET0) + i);
      segment_order.items[n++] = SEG_LOW;
      segment_order.items[n++] = SEG_HIGH;
      segment_order.items[n++] = SEG_BASE;
    end
    if (offset_read && of.long_form) segment_order.items[n++] = SEG_OFFSET;
    if (by_delivery) for (int i = 0; i < 2; i++) segment_order.items[n++] = segment_item_t'(int'(SEG_GATE_OFFSET0) + i);
    if (to_handler) segment_order.items[n++] = SEG_HANDLER_ADDRESS;
    if (by_delivery) begin             // EFLAGS (RF set by a fault), CS and EIP pushed, and the error code
      segment_order.items[n++] = SEG_PUSHED_FLAGS;
      for (int i = 0; i < (of.has_code ? 8 : 6); i++) segment_order.items[n++] = segment_item_t'(int'(SEG_FRAME0) + i);
    end
    if (by_iret) segment_order.items[n++] = SEG_POPPED_EFLAGS;
    if (to_handler) segment_order.items[n++] = SEG_FLAGS;
    if (by_direct) segment_order.items[n++] = SEG_DIRECT_OFFSET;
    if (by_call) begin                 // CS and EIP pushed (CS's selector as it was)
      for (int i = 0; i < 4; i++) segment_order.items[n++] = segment_item_t'(int'(SEG_CALL0) + i);
    end
    segment_order.items[n++] = SEG_SELECTOR_REGISTER;
    if (by_pop || by_call || by_delivery || by_iret || by_return) segment_order.items[n++] = SEG_STACK_MOVE;
    if (by_pointer) segment_order.items[n++] = SEG_POINTER_REGISTER;
    if (to_handler) segment_order.items[n++] = SEG_HANDLER_JUMP;
    else if (by_direct || by_indirect || by_return) segment_order.items[n++] = SEG_FAR_JUMP;
    segment_order.count = 5'(n);
  endfunction
  localparam int SEGMENT_FORMS = 2 ** $bits(segment_form_t);
  typedef segment_order_t [SEGMENT_FORMS-1:0] segment_orders_t;
  function automatic segment_orders_t every_segment_order();
    for (logic [$bits(segment_form_t):0] f = '0; int'(f) < SEGMENT_FORMS; f++)
      every_segment_order[f] = segment_order(segment_form_t'(f[$bits(segment_form_t)-1:0]));
  endfunction
  localparam segment_orders_t SEGMENT_ORDERS = every_segment_order();
  segment_kind_t  segment_kind;
  segment_order_t segment_listed;
  assign segment_kind = delivers ? BY_DELIVERY : returns_from_interrupt ? BY_IRET : far_return ? BY_RETURN
                      : far_direct ? (far_call ? BY_CALL : BY_JUMP)
                      : far_indirect ? (far_call ? BY_CALL_INDIRECT : BY_JUMP_INDIRECT)
                      : far_pointer ? BY_POINTER : pops_segment ? BY_POP : memory ? BY_MOVE_FROM_MEMORY : BY_MOVE;
  assign segment_listed = SEGMENT_ORDERS[{segment_kind, long_form, delivery.has_code}];
  uop_t segment_items [SEG_ITEMS];
  always_comb begin
    automatic uop_t [4:0] sets = accessed_set(selector, TEMPORARY2_REGISTER, TEMPORARY_REGISTER);
    automatic uop_t [1:0] read = halves(TEMPORARY2_REGISTER, TEMPORARY_REGISTER);
    automatic uop_t [1:0] offset_of_gate = gate_offset(delivery.vector_number);
    automatic uop_t [1:0] read_of_gate = gate_read(delivery.vector_number);
    automatic uop_t       modrm_selector = load_into(modrm_address, TEMPORARY3_REGISTER, 1'b0);
    automatic logic [31:0] stack_move;  // the stack's move: a pop's, a far CALL's, a delivery's, IRET's, RETF's
    modrm_selector.kind = KIND_LOAD;
    modrm_selector.size = 2'd1;
    if (pointer_in_memory) modrm_selector.immediate = modrm_address.immediate + bytes;
    case (segment_kind)
      BY_POP:                    stack_move = bytes;
      BY_CALL, BY_CALL_INDIRECT: stack_move = -stack_bytes(32'd2, operand16);
      BY_DELIVERY:               stack_move = -frame;
      BY_IRET:                   stack_move = stack_bytes(32'd3, operand16);
      default:                   stack_move = stack_bytes(32'd2, operand16) + (opcode[0] ? 32'd0 : 32'(last_word));
    endcase                      // (RETF imm16, CA: the bytes it pops too)
    segment_items[SEG_NONE] = '0;
    segment_items[SEG_POPPED_SELECTOR] = load_into(stack_access(KIND_LOAD, ESP, 32'd0, size), TEMPORARY3_REGISTER,
                                                   1'b0);
    segment_items[SEG_STACK_SELECTOR] = load_into(stack_access(KIND_LOAD, ESP, bytes, 2'd1), TEMPORARY3_REGISTER,
                                                  1'b0);
    segment_items[SEG_MODRM_SELECTOR] = modrm_selector;
    segment_items[SEG_DIRECT_SELECTOR] = move(TEMPORARY3_REGISTER, NO_REGISTER, 32'(last_word), 2'd2);
    segment_items[SEG_GATE_PACE] = gate_pace();
    for (int i = 0; i < 2; i++) segment_items[int'(SEG_GATE_READ0) + i] = read_of_gate[i];
    segment_items[SEG_GATE] = load_into(gate_access(delivery.vector_number, 32'd2, 2'd2), TEMPORARY3_REGISTER, 1'b0);
    segment_items[SEG_GATE_CHECKED] = gate_checked(delivery);
    segment_items[SEG_OFFSET] = offset_load;
    segment_items[SEG_EFLAGS_CHECKED] = load_into(stack_access(KIND_LOAD, ESP, stack_bytes(32'd2, operand16), size),
                                                  NO_REGISTER, 1'b0);
    segment_items[SEG_WHOLE] = whole(selector, purpose, TEMPORARY2_REGISTER);
    segment_items[SEG_HIGH_CHECKED] = checked_high(selector, purpose);
    for (int i = 0; i < 5; i++) segment_items[int'(SEG_SET0) + i] = sets[i];
    segment_items[SEG_LOW] = read[0];
    segment_items[SEG_HIGH] = read[1];
    segment_items[SEG_HIGH].destination = TEMPORARY2_REGISTER;
    segment_items[SEG_BASE] = system(SYSTEM_DESCRIPTOR_BASE, TEMPORARY2_REGISTER, TEMPORARY_REGISTER);
    segment_items[SEG_BASE].source_b = TEMPORARY2_REGISTER;
    for (int i = 0; i < 2; i++) segment_items[int'(SEG_GATE_OFFSET0) + i] = offset_of_gate[i];
    // the handler's (the return's) linear address
    segment_items[SEG_HANDLER_ADDRESS] = lea(TEMPORARY_REGISTER, TEMPORARY_REGISTER, TEMPORARY2_REGISTER, 2'd0,
                                             32'd0, 2'd2);
    segment_items[SEG_PUSHED_FLAGS] = pushed_flags(TEMPORARY2_REGISTER, pushed_image);
    // (each store's data right after its address: the store queue's)
    segment_items[SEG_FRAME0] = frame_part(1'b0, 32'd4, NO_REGISTER, 32'd0);
    segment_items[SEG_FRAME1] = frame_part(1'b1, 32'd4, TEMPORARY2_REGISTER, 32'd0);
    segment_items[SEG_FRAME2] = frame_part(1'b0, 32'd8, NO_REGISTER, 32'd0);
    segment_items[SEG_FRAME3] = frame_part(1'b1, 32'd8, CS_SELECTOR, 32'd0);
    segment_items[SEG_FRAME4] = frame_part(1'b0, 32'd12, NO_REGISTER, 32'd0);
    segment_items[SEG_FRAME5] = frame_part(1'b1, 32'd12, NO_REGISTER, delivery.eip);
    segment_items[SEG_FRAME6] = frame_part(1'b0, 32'd16, NO_REGISTER, 32'd0);
    segment_items[SEG_FRAME7] = frame_part(1'b1, 32'd16, NO_REGISTER, {16'd0, delivery.code});
    segment_items[SEG_POPPED_EFLAGS] = load_into(stack_access(KIND_LOAD, ESP, stack_bytes(32'd2, operand16), size),
                                                 TEMPORARY2_REGISTER, 1'b0);
    // the flags: IRET's popped, a delivery's
    segment_items[SEG_FLAGS] = returns_from_interrupt ? returned_flags(TEMPORARY2_REGISTER, size, flags_image)
                                                      : handler_flags(TEMPORARY2_REGISTER, flags_image);
    segment_items[SEG_DIRECT_OFFSET] = move(TEMPORARY_REGISTER, NO_REGISTER, far_offset, 2'd2);
    segment_items[SEG_CALL0] = push_part(1'b0, -bytes, NO_REGISTER, size);
    segment_items[SEG_CALL1] = push_part(1'b1, -bytes, CS_SELECTOR, size);
    segment_items[SEG_CALL2] = push_part(1'b0, -stack_bytes(32'd2, operand16), NO_REGISTER, size);
    segment_items[SEG_CALL3] = push_part(1'b1, -stack_bytes(32'd2, operand16), NO_REGISTER, size);
    segment_items[SEG_CALL3].use_immediate = 1'b1;
    segment_items[SEG_CALL3].immediate = return_eip;
    // the selector's register (a word, merged: its upper half stays 0); a far JMP's or CALL's with CPL's RPL
    if (far_direct || far_indirect || delivers) begin
      segment_items[SEG_SELECTOR_REGISTER] = system(SYSTEM_CODE_SELECTOR, CS_SELECTOR, selector);
      segment_items[SEG_SELECTOR_REGISTER].source_b = CS_SELECTOR;
    end else segment_items[SEG_SELECTOR_REGISTER] = move(full_register(SELECTOR + int'(loaded)), selector, 32'd0, 2'd1);
    segment_items[SEG_SELECTOR_REGISTER].commit_action = '{kind: COMMIT_SEGMENT, segment: loaded};
    segment_items[SEG_STACK_MOVE] = lea(ESP, ESP, NO_REGISTER, 2'd0, stack_move, 2'd2);
    segment_items[SEG_POINTER_REGISTER] = move(gpr(reg_field), TEMPORARY_REGISTER, 32'd0, size);
    // the jump: to the handler's (the return's) linear address, always redirecting; a far transfer's to the new
    // base plus the target, predicted as a near one's
    segment_items[SEG_HANDLER_JUMP] = always_jump(TEMPORARY_REGISTER);
    segment_items[SEG_FAR_JUMP] = '0;
    segment_items[SEG_FAR_JUMP].kind = KIND_JUMP;
    segment_items[SEG_FAR_JUMP].function_code[JUMP_FAR] = 1'b1;
    segment_items[SEG_FAR_JUMP].size = size;
    segment_items[SEG_FAR_JUMP].source_a = TEMPORARY_REGISTER;
    segment_items[SEG_FAR_JUMP].source_b = TEMPORARY2_REGISTER;
    segment_items[SEG_FAR_JUMP].branch = far_return ? BRANCH_RETURN
                                       : far_direct ? (far_call ? BRANCH_CALL : BRANCH_JUMP)
                                       : far_call ? BRANCH_INDIRECT_CALL : BRANCH_INDIRECT;
  end

  // the ring-change forms (step4_plan.md M6c4), once the CS descriptor's load took the assist (a delivery above
  // CPL 0: at once, as predicted, its handler's load taking the assist back if it keeps the level): nothing that
  // writes the machine before the last check, the new stack's descriptor staged and SS's selector moved
  // before CS's descriptor is staged again (one stage). IRET's and RETF's to an outer level: the temporaries
  // hold the linear address (the fourth: the offset first), CS's selector (the third), EFLAGS (the fifth), the
  // outer ESP (the first) and SS's selector (the second); a long form's accessed bit reuses the first and
  // fifth, read again after it. A delivery's to an inner level: the third holds the gate's dword (its selector
  // made the handler's level), the fourth the new ESP, the fifth SS's selector (both from the TSS's field for
  // the level), the second the frame's linear top; the frame stored linear before SS, ESP and CS move
  logic           ring_form;
  logic [31:0]    popped_bytes;        // RETF imm16's (CA)
  logic [31:0]    outer_at;            // the outer ESP's place above ESP: past the frame
  logic [31:0]    inner_frame;         // a delivery's frame bytes: SS, ESP, EFLAGS, CS, EIP, an error code
  descriptor_use_t inner_handler, inner_stack;
  assign ring_form = form.ring_change && (far_return || returns_from_interrupt || delivers)
                  || delivers && inward_expected && cpl != 2'd0 && !long_form && form == '0;   // (predicted)
  assign popped_bytes = far_return && !opcode[0] ? 32'(last_word) : 32'd0;
  assign outer_at = stack_bytes(returns_from_interrupt ? 32'd3 : 32'd2, operand16) + popped_bytes;
  assign inner_frame = frame + 32'd8;
  assign inner_handler = delivery.software ? USE_INNER_HANDLER : USE_INNER_HANDLER_EXTERNAL;
  assign inner_stack = delivery.software ? USE_INNER_STACK : USE_INNER_STACK_EXTERNAL;
  // a stack check (PROTECTION_STACK_LEVEL, _TASK_STACK, _ROOM) of a and b, its immediate `check` (below)
  function automatic uop_t stack_checked(input protection_function_t which, input register_t destination,
                                         input register_t a, input register_t b, input stack_check_t check);
    stack_checked = '0;
    stack_checked.kind = KIND_PROTECTION;
    stack_checked.function_code = 4'(which);
    stack_checked.size = 2'd2;
    stack_checked.destination = destination;
    stack_checked.source_a = a;
    stack_checked.source_b = b;
    stack_checked.immediate = check;
  endfunction
  // ... raising #GP, #TS or #SS (the frame's bytes, and whether the event is external, for each)
  stack_check_t raising_gp, raising_ts, raising_ss;
  assign raising_gp = '{frame_bytes: 5'(inner_frame), external: delivers && !delivery.software,
                        vector_number: VECTOR_GP, default: '0};
  assign raising_ts = '{frame_bytes: 5'(inner_frame), external: delivers && !delivery.software,
                        vector_number: VECTOR_TS, default: '0};
  assign raising_ss = '{frame_bytes: 5'(inner_frame), external: delivers && !delivery.software,
                        vector_number: VECTOR_SS, default: '0};
  // a linear load (the TSS's field) at a register plus `offset`
  function automatic uop_t linear_load(input register_t destination, input register_t at, input logic [31:0] offset,
                                       input logic [1:0] at_size);
    linear_load = lea(destination, at, NO_REGISTER, 2'd0, offset, at_size);
    linear_load.kind = KIND_LOAD;
    linear_load.segment = SEGMENT_LINEAR;
  endfunction
  // ... a frame's dword stored linear `below` its top (the second temporary): the address at even k, the data odd
  function automatic uop_t frame_store(input logic data, input logic [31:0] below, input register_t value,
                                       input logic [31:0] constant);
    frame_store = lea(NO_REGISTER, TEMPORARY2_REGISTER, NO_REGISTER, 2'd0, -below, 2'd2);
    frame_store.kind = KIND_STORE_ADDRESS;
    frame_store.segment = SEGMENT_LINEAR;
    if (data) begin
      frame_store = data_of(frame_store, value);
      frame_store.use_immediate = !value.valid;
      frame_store.immediate = constant;
    end
  endfunction
  typedef enum logic [1:0] {OUTWARD_RETURN, OUTWARD_IRET, INWARD_DELIVERY} ring_kind_t;
  typedef struct packed {
    ring_kind_t kind;
    logic       code_long;             // CS's descriptor in the assist's long form
    logic       stack_long;            // ... SS's
    logic       has_code;              // a delivery's error code pushed
  } ring_form_t;
  typedef enum logic [6:0] {
    RING_NONE, RING_OFFSET, RING_SELECTOR, RING_EFLAGS, RING_CODE_WHOLE, RING_CODE_HIGH, RING_CODE_SET[5],
    RING_SECOND_LOW, RING_SECOND_HIGH, RING_DESCRIPTOR_BASE, RING_LINEAR, RING_OUTER_ESP, RING_OUTER_SELECTOR,
    RING_OUTER_LEVEL, RING_OUTER_WHOLE, RING_OUTER_HIGH, RING_OUTER_SET[5], RING_FIFTH_LOW, RING_FIFTH_HIGH,
    RING_RETURNED_FLAGS, RING_OUTER_SS, RING_OUTER_ESP_MOVE, RING_CODE_STAGED, RING_CODE_OFFSET, RING_GATE_PACE,
    RING_GATE_READ[2], RING_GATE,
    RING_GATE_CHECKED, RING_HANDLER_WHOLE, RING_HANDLER_HIGH, RING_HANDLER_CHECKED, RING_HANDLER_SELECTOR,
    RING_TASK_STACK, RING_INNER_ESP, RING_INNER_SELECTOR, RING_INNER_LEVEL, RING_INNER_WHOLE, RING_INNER_HIGH,
    RING_INNER_SET[5], RING_STACK_OFFSET, RING_ROOM, RING_DIFFERENCE, RING_DIFFERENCE_LEVEL, RING_STACK_BASE,
    RING_FRAME_TOP, RING_PUSHED_FLAGS, RING_FRAME[12], RING_HANDLER_FLAGS, RING_INNER_SS, RING_INNER_ESP_MOVE,
    RING_HANDLER_BASE, RING_HANDLER_OFFSET, RING_GATE_OFFSET[2], RING_HANDLER_LINEAR, RING_CS, RING_JUMP, RING_ITEMS
  } ring_item_t;
  typedef struct packed {
    logic [5:0]        count;
    ring_item_t [59:0] items;          // (fifteen clocks of four)
  } ring_order_t;
  function automatic ring_order_t ring_order(input ring_form_t of);
    automatic logic iret = of.kind == OUTWARD_IRET;
    automatic int n = 0;
    ring_order = '0;
    if (of.kind != INWARD_DELIVERY) begin
      // the frame, in the model's order: the offset, CS's selector, EFLAGS
      ring_order.items[n++] = RING_OFFSET;
      ring_order.items[n++] = RING_SELECTOR;
      if (iret) ring_order.items[n++] = RING_EFLAGS;
      // CS's descriptor checked, its base into the second temporary; the linear address
      if (!of.code_long) ring_order.items[n++] = RING_CODE_WHOLE;
      else begin
        ring_order.items[n++] = RING_CODE_HIGH;
        for (int i = 0; i < 5; i++) ring_order.items[n++] = ring_item_t'(int'(RING_CODE_SET0) + i);
        ring_order.items[n++] = RING_SECOND_LOW;
        ring_order.items[n++] = RING_SECOND_HIGH;
        ring_order.items[n++] = RING_DESCRIPTOR_BASE;
      end
      ring_order.items[n++] = RING_LINEAR;
      // the outer stack: ESP, SS's selector, its level (CS's), its descriptor checked and staged
      ring_order.items[n++] = RING_OUTER_ESP;
      ring_order.items[n++] = RING_OUTER_SELECTOR;
      ring_order.items[n++] = RING_OUTER_LEVEL;
      if (!of.stack_long) ring_order.items[n++] = RING_OUTER_WHOLE;
      else begin
        ring_order.items[n++] = RING_OUTER_HIGH;
        for (int i = 0; i < 5; i++) ring_order.items[n++] = ring_item_t'(int'(RING_OUTER_SET0) + i);
        ring_order.items[n++] = RING_FIFTH_LOW;
        ring_order.items[n++] = RING_FIFTH_HIGH;
        ring_order.items[n++] = RING_OUTER_ESP;   // (read again: the first and fifth temporaries were the bit's)
        if (iret) ring_order.items[n++] = RING_EFLAGS;
      end
      // nothing left to fault: EFLAGS (POPF's), SS, ESP, CS (its descriptor staged again), the jump
      if (iret) ring_order.items[n++] = RING_RETURNED_FLAGS;
      ring_order.items[n++] = RING_OUTER_SS;
      ring_order.items[n++] = RING_OUTER_ESP_MOVE;
      if (!of.code_long) ring_order.items[n++] = RING_CODE_STAGED;
      else begin
        ring_order.items[n++] = RING_CODE_OFFSET;
        ring_order.items[n++] = RING_FIFTH_LOW;
        ring_order.items[n++] = RING_FIFTH_HIGH;
      end
    end else begin
      // the gate; the handler's descriptor checked (as a handler's), its high dword into the temporary; the
      // gate's selector made the handler's level (its DPL)
      ring_order.items[n++] = RING_GATE_PACE;
      ring_order.items[n++] = RING_GATE_READ0;
      ring_order.items[n++] = RING_GATE;
      ring_order.items[n++] = RING_GATE_READ1;
      ring_order.items[n++] = RING_GATE_CHECKED;
      if (!of.code_long) begin
        ring_order.items[n++] = RING_HANDLER_WHOLE;
        ring_order.items[n++] = RING_HANDLER_HIGH;
      end else begin
        ring_order.items[n++] = RING_HANDLER_CHECKED;
        for (int i = 0; i < 5; i++) ring_order.items[n++] = ring_item_t'(int'(RING_CODE_SET0) + i);   // (its high
      end                                                                                           // dword left in
      ring_order.items[n++] = RING_HANDLER_SELECTOR;                                                // the temporary)
      // the TSS's SS:ESP for the level; SS's level and descriptor checked
      ring_order.items[n++] = RING_TASK_STACK;
      ring_order.items[n++] = RING_INNER_ESP;
      ring_order.items[n++] = RING_INNER_SELECTOR;
      ring_order.items[n++] = RING_INNER_LEVEL;
      if (!of.stack_long) ring_order.items[n++] = RING_INNER_WHOLE;
      else begin
        ring_order.items[n++] = RING_INNER_HIGH;
        for (int i = 0; i < 5; i++) ring_order.items[n++] = ring_item_t'(int'(RING_INNER_SET0) + i);
      end
      // the frame's room: the descriptor's dwords (staged), the check, its TI made a difference from SS's
      ring_order.items[n++] = RING_STACK_OFFSET;
      ring_order.items[n++] = RING_SECOND_LOW;
      ring_order.items[n++] = RING_SECOND_HIGH;
      ring_order.items[n++] = RING_ROOM;
      ring_order.items[n++] = RING_DIFFERENCE;
      ring_order.items[n++] = RING_DIFFERENCE_LEVEL;
      // nothing left to fault: the frame's linear top (the stack's base plus the new ESP), the frame stored
      if (!of.stack_long) ring_order.items[n++] = RING_STACK_BASE;
      else begin
        ring_order.items[n++] = RING_STACK_OFFSET;
        ring_order.items[n++] = RING_SECOND_LOW;
        ring_order.items[n++] = RING_SECOND_HIGH;
        ring_order.items[n++] = RING_DESCRIPTOR_BASE;
      end
      ring_order.items[n++] = RING_FRAME_TOP;
      ring_order.items[n++] = RING_PUSHED_FLAGS;
      for (int i = 0; i < (of.has_code ? 12 : 10); i++) ring_order.items[n++] = ring_item_t'(int'(RING_FRAME0) + i);
      // the flags, SS, ESP, CS (its descriptor staged again, its base), the handler's linear address
      ring_order.items[n++] = RING_HANDLER_FLAGS;
      ring_order.items[n++] = RING_INNER_SS;
      ring_order.items[n++] = RING_INNER_ESP_MOVE;
      if (!of.code_long) ring_order.items[n++] = RING_HANDLER_BASE;
      else begin
        ring_order.items[n++] = RING_HANDLER_OFFSET;
        ring_order.items[n++] = RING_SECOND_LOW;
        ring_order.items[n++] = RING_SECOND_HIGH;
        ring_order.items[n++] = RING_DESCRIPTOR_BASE;
      end
      for (int i = 0; i < 2; i++) ring_order.items[n++] = ring_item_t'(int'(RING_GATE_OFFSET0) + i);
      ring_order.items[n++] = RING_HANDLER_LINEAR;
    end
    ring_order.items[n++] = RING_CS;
    ring_order.items[n++] = RING_JUMP;
    ring_order.count = 6'(n);
  endfunction
  localparam int RING_FORMS = 2 ** $bits(ring_form_t);
  typedef ring_order_t [RING_FORMS-1:0] ring_orders_t;
  function automatic ring_orders_t every_ring_order();
    for (logic [$bits(ring_form_t):0] f = '0; int'(f) < RING_FORMS; f++)
      every_ring_order[f] = ring_order(ring_form_t'(f[$bits(ring_form_t)-1:0]));
  endfunction
  localparam ring_orders_t RING_ORDERS = every_ring_order();
  ring_kind_t  ring_kind;
  ring_order_t ring_listed;
  assign ring_kind = delivers ? INWARD_DELIVERY : returns_from_interrupt ? OUTWARD_IRET : OUTWARD_RETURN;
  assign ring_listed = RING_ORDERS[{ring_kind, form.code_long, form.stack_long, delivery.has_code}];
  uop_t ring_items [RING_ITEMS];
  always_comb begin
    automatic uop_t [4:0] code_sets = accessed_set(TEMPORARY3_REGISTER, TEMPORARY2_REGISTER, TEMPORARY_REGISTER);
    automatic uop_t [4:0] outer_sets = accessed_set(TEMPORARY2_REGISTER, TEMPORARY5_REGISTER, TEMPORARY_REGISTER);
    automatic uop_t [4:0] inner_sets = accessed_set(TEMPORARY5_REGISTER, TEMPORARY2_REGISTER, TEMPORARY_REGISTER);
    automatic uop_t [1:0] at_second = halves(TEMPORARY2_REGISTER, TEMPORARY_REGISTER);
    automatic uop_t [1:0] at_fifth = halves(TEMPORARY5_REGISTER, TEMPORARY_REGISTER);
    automatic uop_t [1:0] offset_of_gate = gate_offset(delivery.vector_number);
    automatic uop_t [1:0] read_of_gate = gate_read(delivery.vector_number);
    ring_items[RING_NONE] = '0;
    ring_items[RING_OFFSET] = load_into(stack_access(KIND_LOAD, ESP, 32'd0, size), TEMPORARY4_REGISTER, 1'b0);
    ring_items[RING_SELECTOR] = load_into(stack_access(KIND_LOAD, ESP, bytes, 2'd1), TEMPORARY3_REGISTER, 1'b0);
    ring_items[RING_EFLAGS] = load_into(stack_access(KIND_LOAD, ESP, stack_bytes(32'd2, operand16), size),
                                        TEMPORARY5_REGISTER, 1'b0);
    ring_items[RING_CODE_WHOLE] = whole(TEMPORARY3_REGISTER, USE_OUTER_RETURN, TEMPORARY2_REGISTER);
    ring_items[RING_CODE_HIGH] = checked_high(TEMPORARY3_REGISTER, USE_OUTER_RETURN);
    for (int i = 0; i < 5; i++) ring_items[int'(RING_CODE_SET0) + i] = code_sets[i];
    ring_items[RING_SECOND_LOW] = at_second[0];
    ring_items[RING_SECOND_HIGH] = at_second[1];
    ring_items[RING_SECOND_HIGH].destination = TEMPORARY2_REGISTER;
    ring_items[RING_DESCRIPTOR_BASE] = system(SYSTEM_DESCRIPTOR_BASE, TEMPORARY2_REGISTER, TEMPORARY_REGISTER);
    ring_items[RING_DESCRIPTOR_BASE].source_b = TEMPORARY2_REGISTER;
    ring_items[RING_LINEAR] = lea(TEMPORARY4_REGISTER, TEMPORARY4_REGISTER, TEMPORARY2_REGISTER, 2'd0, 32'd0, 2'd2);
    ring_items[RING_OUTER_ESP] = load_into(stack_access(KIND_LOAD, ESP, outer_at, size), TEMPORARY_REGISTER, 1'b0);
    ring_items[RING_OUTER_SELECTOR] = load_into(stack_access(KIND_LOAD, ESP, outer_at + bytes, 2'd1),
                                                TEMPORARY2_REGISTER, 1'b0);
    ring_items[RING_OUTER_LEVEL] = stack_checked(PROTECTION_STACK_LEVEL, NO_REGISTER, TEMPORARY2_REGISTER,
                                                 TEMPORARY3_REGISTER, raising_gp);
    ring_items[RING_OUTER_WHOLE] = whole(TEMPORARY2_REGISTER, USE_OUTER_STACK, NO_REGISTER);
    ring_items[RING_OUTER_HIGH] = checked_high(TEMPORARY2_REGISTER, USE_OUTER_STACK);
    for (int i = 0; i < 5; i++) ring_items[int'(RING_OUTER_SET0) + i] = outer_sets[i];
    ring_items[RING_FIFTH_LOW] = at_fifth[0];
    ring_items[RING_FIFTH_HIGH] = at_fifth[1];
    ring_items[RING_RETURNED_FLAGS] = returned_flags(TEMPORARY5_REGISTER, size, flags_image);
    ring_items[RING_OUTER_SS] = move(SS_SELECTOR, TEMPORARY2_REGISTER, 32'd0, 2'd1);
    ring_items[RING_OUTER_SS].commit_action = '{kind: COMMIT_SEGMENT, segment: SEGMENT_SS};
    ring_items[RING_OUTER_ESP_MOVE] = lea(ESP, TEMPORARY_REGISTER, NO_REGISTER, 2'd0, popped_bytes, 2'd2);
    ring_items[RING_CODE_STAGED] = whole(TEMPORARY3_REGISTER, USE_NONE, NO_REGISTER);
    ring_items[RING_CODE_OFFSET] = system(SYSTEM_DESCRIPTOR_OFFSET, TEMPORARY5_REGISTER, TEMPORARY3_REGISTER);
    ring_items[RING_GATE_PACE] = gate_pace();
    for (int i = 0; i < 2; i++) ring_items[int'(RING_GATE_READ0) + i] = read_of_gate[i];
    ring_items[RING_GATE] = load_into(gate_access(delivery.vector_number, 32'd2, 2'd2), TEMPORARY3_REGISTER, 1'b0);
    ring_items[RING_GATE_CHECKED] = gate_checked(delivery);
    ring_items[RING_HANDLER_WHOLE] = whole(TEMPORARY3_REGISTER, inner_handler, NO_REGISTER);
    ring_items[RING_HANDLER_HIGH] = checked_high(TEMPORARY3_REGISTER, inner_handler);
    ring_items[RING_HANDLER_HIGH].destination = TEMPORARY_REGISTER;
    ring_items[RING_HANDLER_CHECKED] = checked_high(TEMPORARY3_REGISTER, inner_handler);
    ring_items[RING_HANDLER_SELECTOR] = system(SYSTEM_HANDLER_SELECTOR, TEMPORARY3_REGISTER, TEMPORARY3_REGISTER);
    ring_items[RING_HANDLER_SELECTOR].source_b = TEMPORARY_REGISTER;
    ring_items[RING_TASK_STACK] = stack_checked(PROTECTION_TASK_STACK, TEMPORARY2_REGISTER, TEMPORARY3_REGISTER,
                                                full_register(TASK_SELECTOR), raising_ts);
    ring_items[RING_INNER_ESP] = linear_load(TEMPORARY4_REGISTER, TEMPORARY2_REGISTER, 32'd0, 2'd2);
    ring_items[RING_INNER_SELECTOR] = linear_load(TEMPORARY5_REGISTER, TEMPORARY2_REGISTER, 32'd4, 2'd1);
    ring_items[RING_INNER_LEVEL] = stack_checked(PROTECTION_STACK_LEVEL, NO_REGISTER, TEMPORARY5_REGISTER,
                                                 TEMPORARY3_REGISTER, raising_ts);
    ring_items[RING_INNER_WHOLE] = whole(TEMPORARY5_REGISTER, inner_stack, NO_REGISTER);
    ring_items[RING_INNER_HIGH] = checked_high(TEMPORARY5_REGISTER, inner_stack);
    for (int i = 0; i < 5; i++) ring_items[int'(RING_INNER_SET0) + i] = inner_sets[i];
    ring_items[RING_STACK_OFFSET] = system(SYSTEM_DESCRIPTOR_OFFSET, TEMPORARY2_REGISTER, TEMPORARY5_REGISTER);
    ring_items[RING_ROOM] = stack_checked(PROTECTION_ROOM, TEMPORARY_REGISTER, TEMPORARY4_REGISTER,
                                          TEMPORARY2_REGISTER, raising_ss);
    ring_items[RING_DIFFERENCE] = '0;   // (XOR, the flags unwritten)
    ring_items[RING_DIFFERENCE].kind = KIND_ALU;
    ring_items[RING_DIFFERENCE].function_code = 4'd6;
    ring_items[RING_DIFFERENCE].size = 2'd2;
    ring_items[RING_DIFFERENCE].destination = TEMPORARY_REGISTER;
    ring_items[RING_DIFFERENCE].source_a = TEMPORARY_REGISTER;
    ring_items[RING_DIFFERENCE].source_b = TEMPORARY5_REGISTER;
    ring_items[RING_DIFFERENCE_LEVEL] = stack_checked(PROTECTION_STACK_LEVEL, NO_REGISTER, TEMPORARY5_REGISTER,
                                                      TEMPORARY_REGISTER, raising_ss);
    ring_items[RING_STACK_BASE] = whole(TEMPORARY5_REGISTER, USE_NONE, TEMPORARY2_REGISTER);
    ring_items[RING_FRAME_TOP] = lea(TEMPORARY2_REGISTER, TEMPORARY2_REGISTER, TEMPORARY4_REGISTER, 2'd0, 32'd0,
                                     2'd2);
    ring_items[RING_PUSHED_FLAGS] = pushed_flags(TEMPORARY_REGISTER, pushed_image);
    ring_items[RING_FRAME0] = frame_store(1'b0, 32'd4, NO_REGISTER, 32'd0);
    ring_items[RING_FRAME1] = frame_store(1'b1, 32'd4, SS_SELECTOR, 32'd0);
    ring_items[RING_FRAME2] = frame_store(1'b0, 32'd8, NO_REGISTER, 32'd0);
    ring_items[RING_FRAME3] = frame_store(1'b1, 32'd8, ESP, 32'd0);
    ring_items[RING_FRAME4] = frame_store(1'b0, 32'd12, NO_REGISTER, 32'd0);
    ring_items[RING_FRAME5] = frame_store(1'b1, 32'd12, TEMPORARY_REGISTER, 32'd0);
    ring_items[RING_FRAME6] = frame_store(1'b0, 32'd16, NO_REGISTER, 32'd0);
    ring_items[RING_FRAME7] = frame_store(1'b1, 32'd16, CS_SELECTOR, 32'd0);
    ring_items[RING_FRAME8] = frame_store(1'b0, 32'd20, NO_REGISTER, 32'd0);
    ring_items[RING_FRAME9] = frame_store(1'b1, 32'd20, NO_REGISTER, delivery.eip);
    ring_items[RING_FRAME10] = frame_store(1'b0, 32'd24, NO_REGISTER, 32'd0);
    ring_items[RING_FRAME11] = frame_store(1'b1, 32'd24, NO_REGISTER, {16'd0, delivery.code});
    ring_items[RING_HANDLER_FLAGS] = handler_flags(TEMPORARY_REGISTER, flags_image);
    ring_items[RING_INNER_SS] = move(SS_SELECTOR, TEMPORARY5_REGISTER, 32'd0, 2'd1);
    ring_items[RING_INNER_SS].commit_action = '{kind: COMMIT_SEGMENT, segment: SEGMENT_SS};
    ring_items[RING_INNER_ESP_MOVE] = lea(ESP, TEMPORARY4_REGISTER, NO_REGISTER, 2'd0, -inner_frame, 2'd2);
    ring_items[RING_HANDLER_BASE] = whole(TEMPORARY3_REGISTER, USE_NONE, TEMPORARY2_REGISTER);
    ring_items[RING_HANDLER_OFFSET] = system(SYSTEM_DESCRIPTOR_OFFSET, TEMPORARY2_REGISTER, TEMPORARY3_REGISTER);
    for (int i = 0; i < 2; i++) ring_items[int'(RING_GATE_OFFSET0) + i] = offset_of_gate[i];
    ring_items[RING_HANDLER_LINEAR] = lea(TEMPORARY4_REGISTER, TEMPORARY_REGISTER, TEMPORARY2_REGISTER, 2'd0, 32'd0,
                                          2'd2);
    ring_items[RING_CS] = move(CS_SELECTOR, TEMPORARY3_REGISTER, 32'd0, 2'd1);
    ring_items[RING_CS].commit_action = '{kind: COMMIT_SEGMENT, segment: SEGMENT_CS};
    ring_items[RING_JUMP] = always_jump(TEMPORARY4_REGISTER);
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
  typedef enum logic [1:0] {PROBE_LAR, PROBE_LSL, PROBE_VERIFY, TASK_LOAD} protection_kind_t;
  typedef struct packed {
    protection_kind_t kind;
    logic             memory;          // the selector a word in memory
  } protection_form_t;
  typedef enum logic [4:0] {
    PROT_NONE, PROT_SELECTOR, PROT_OFFSET, PROT_HIGH, PROT_LEVEL, PROT_REACH, PROT_LOW, PROT_LIMIT, PROT_PROBE,
    PROT_REGISTER, PROT_TASK_HIGH, PROT_TASK_OFFSET, PROT_TASK_LOCKED, PROT_BUSY, PROT_TASK_ADDRESS, PROT_TASK_DATA,
    PROT_TASK_LOW, PROT_TASK_REGISTER, PROT_ITEMS
  } protection_item_t;
  typedef struct packed {
    logic [4:0]              count;
    protection_item_t [15:0] items;    // (four clocks of four)
  } protection_order_t;
  function automatic protection_order_t protection_order(input protection_form_t of);
    automatic int n = 0;
    protection_order = '0;
    if (of.memory) protection_order.items[n++] = PROT_SELECTOR;
    if (of.kind != TASK_LOAD) begin
      protection_order.items[n++] = PROT_OFFSET;
      protection_order.items[n++] = PROT_HIGH;
      if (of.kind == PROBE_LSL) protection_order.items[n++] = PROT_LOW;   // (by the selector, before LEVEL's write)
      protection_order.items[n++] = PROT_LEVEL;
      protection_order.items[n++] = PROT_REACH;
      if (of.kind == PROBE_LSL) protection_order.items[n++] = PROT_LIMIT;
      protection_order.items[n++] = PROT_PROBE;
      if (of.kind == PROBE_LAR || of.kind == PROBE_LSL) protection_order.items[n++] = PROT_REGISTER;
    end else begin                     // LTR: the busy bit set by a locked read-modify-write
      protection_order.items[n++] = PROT_TASK_HIGH;
      protection_order.items[n++] = PROT_TASK_OFFSET;
      protection_order.items[n++] = PROT_TASK_LOCKED;
      protection_order.items[n++] = PROT_BUSY;
      protection_order.items[n++] = PROT_TASK_ADDRESS;
      protection_order.items[n++] = PROT_TASK_DATA;
      protection_order.items[n++] = PROT_TASK_LOW;
      protection_order.items[n++] = PROT_TASK_REGISTER;
    end
    protection_order.count = 5'(n);
  endfunction
  localparam int PROTECTION_FORMS = 2 ** $bits(protection_form_t);
  typedef protection_order_t [PROTECTION_FORMS-1:0] protection_orders_t;
  function automatic protection_orders_t every_protection_order();
    for (logic [$bits(protection_form_t):0] f = '0; int'(f) < PROTECTION_FORMS; f++)
      every_protection_order[f] = protection_order(protection_form_t'(f[$bits(protection_form_t)-1:0]));
  endfunction
  localparam protection_orders_t PROTECTION_ORDERS = every_protection_order();
  protection_kind_t  protection_kind;
  protection_order_t protection_listed;
  assign protection_kind = lar ? PROBE_LAR : lsl ? PROBE_LSL : verifies ? PROBE_VERIFY : TASK_LOAD;
  assign protection_listed = PROTECTION_ORDERS[{protection_kind, memory}];
  uop_t protection_items [PROT_ITEMS];
  always_comb begin
    protection_items[PROT_NONE] = '0;
    protection_items[PROT_SELECTOR] = load_into(modrm_address, TEMPORARY_REGISTER, 1'b0);   // (a word)
    protection_items[PROT_SELECTOR].kind = KIND_LOAD;
    protection_items[PROT_SELECTOR].size = 2'd1;
    protection_items[PROT_OFFSET] = protection(PROTECTION_OFFSET, TEMPORARY3_REGISTER, probed,
                                               full_register(GDT_LIMIT));
    protection_items[PROT_HIGH] = load_into(descriptor_access(KIND_LOAD, probed, 32'd4, 2'd2),
                                            TEMPORARY2_REGISTER, 1'b0);
    protection_items[PROT_HIGH].descriptor_use = USE_PROBE;
    protection_items[PROT_LEVEL] = protection(PROTECTION_LEVEL, TEMPORARY_REGISTER, probed, CS_SELECTOR);
    protection_items[PROT_REACH] = protection(PROTECTION_REACH, TEMPORARY_REGISTER, TEMPORARY_REGISTER,
                                              TEMPORARY3_REGISTER);
    protection_items[PROT_LOW] = load_into(descriptor_access(KIND_LOAD, probed, 32'd0, 2'd2),
                                           TEMPORARY4_REGISTER, 1'b0);
    protection_items[PROT_LOW].descriptor_use = USE_PROBE;
    protection_items[PROT_LIMIT] = protection(PROTECTION_LIMIT, TEMPORARY3_REGISTER, TEMPORARY4_REGISTER,
                                              TEMPORARY2_REGISTER);
    protection_items[PROT_PROBE] = protection(lar ? PROTECTION_LAR : lsl ? PROTECTION_LSL
                                              : reg_field[0] ? PROTECTION_VERW : PROTECTION_VERR,
                                              lar ? TEMPORARY2_REGISTER : NO_REGISTER, TEMPORARY2_REGISTER,
                                              TEMPORARY_REGISTER);
    protection_items[PROT_PROBE].reads_flags = 1'b1;   // (ZF alone written: the rest kept)
    protection_items[PROT_PROBE].writes_flags = 1'b1;
    // the register, with ZF set (JZ's condition)
    protection_items[PROT_REGISTER] = move(gpr(reg_field), lar ? TEMPORARY2_REGISTER : TEMPORARY3_REGISTER, 32'd0,
                                           size);
    protection_items[PROT_REGISTER].kind = KIND_SELECT;
    protection_items[PROT_REGISTER].function_code = 4'h4;
    protection_items[PROT_REGISTER].source_a = gpr(reg_field);
    protection_items[PROT_REGISTER].reads_flags = 1'b1;
    protection_items[PROT_TASK_HIGH] = checked_high(probed, USE_TASK);
    protection_items[PROT_TASK_OFFSET] = system(SYSTEM_DESCRIPTOR_OFFSET, TEMPORARY2_REGISTER, probed);
    protection_items[PROT_TASK_LOCKED] = locked_high(TEMPORARY3_REGISTER, TEMPORARY2_REGISTER);
    protection_items[PROT_BUSY] = staged(protection(PROTECTION_BUSY, TEMPORARY3_REGISTER, TEMPORARY3_REGISTER,
                                                    NO_REGISTER), COMMIT_DESCRIPTOR_HIGH);
    protection_items[PROT_TASK_ADDRESS] = descriptor_access(KIND_STORE_ADDRESS, TEMPORARY2_REGISTER, 32'd4, 2'd2);
    protection_items[PROT_TASK_ADDRESS].function_code[STORE_UNLOCKS] = 1'b1;
    protection_items[PROT_TASK_DATA] = data_of(descriptor_access(KIND_STORE_ADDRESS, TEMPORARY2_REGISTER, 32'd4,
                                                                 2'd2), TEMPORARY3_REGISTER);
    protection_items[PROT_TASK_LOW] = staged(load_into(descriptor_access(KIND_LOAD, TEMPORARY2_REGISTER, 32'd0, 2'd2),
                                                       NO_REGISTER, 1'b0), COMMIT_DESCRIPTOR_LOW);
    protection_items[PROT_TASK_REGISTER] = move(full_register(TASK_SELECTOR), probed, 32'd0, 2'd1);
    protection_items[PROT_TASK_REGISTER].commit_action = '{kind: COMMIT_TASK, segment: SEGMENT_LINEAR};
  end

  // a long sequence's clock: from its 4 * step-th micro-op, how many, and whether more follow
  function automatic logic [2:0] count_at(input logic [5:0] total, input logic [4:0] at_step);
    count_at = total - {at_step[3:0], 2'd0} > 6'd4 ? 3'd4 : 3'(total - {at_step[3:0], 2'd0});
  endfunction
  function automatic logic more_at(input logic [5:0] total, input logic [4:0] at_step);
    more_at = total - {at_step[3:0], 2'd0} > 6'd4;
  endfunction

  // PUSHA's register in a clock's k-th micro-op (two each: address, data); POPA's slot above ESP (ESP's, 3,
  // skipped)
  function automatic logic [2:0] pushed(input logic [4:0] at_step, input int k);
    pushed = {at_step[1:0], 1'b0} + 3'(k >> 1);
  endfunction
  function automatic logic [2:0] popped(input logic [4:0] at_step, input int k);   // (after the check and touch)
    logic [2:0] n;                     // the pop's
    n = 3'(4 * int'(at_step) + k - 2);
    popped = n < 3'd3 ? n : n + 3'd1;
  endfunction
  logic [31:0] below;                  // ENTER: the new frame's push, below ESP as it was
  assign below = stack_bytes(32'(level) + 32'd1, operand16);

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
    bit_uops[2] = lea(TEMPORARY2_REGISTER, TEMPORARY_REGISTER, TEMPORARY2_REGISTER, operand16 ? 2'd1 : 2'd2, 32'd0,
                      2'd2);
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
        uops[k] = push_part(k[0], -stack_bytes(32'(pushed(step, k)) + 32'd1, operand16), gpr(pushed(step, k)),
                            size);
      if (step == 5'd4) begin
        uops[0] = lea(ESP, ESP, NO_REGISTER, 2'd0, -(bytes << 3), 2'd2);
        count = 3'd1;
      end
      more = step != 5'd4;
    end else if (popa) begin           // the pops checked as an image and their pages touched (M6e: the model
                                       // writes no register of a POPA that faults); 7 loads from ESP up into
                                       // EDI ... EAX (ESP's slot skipped); ESP's move
      for (int k = 0; k < UOPS_PER_INSTRUCTION; k++)
        uops[k] = load_into(stack_access(KIND_LOAD, ESP, stack_bytes(32'(popped(step, k)), operand16), size),
                            gpr(3'd7 - popped(step, k)), operand16);
      if (step == 5'd0) begin
        uops[0] = image_checked(ESP, !operand16, 7'(stack_bytes(32'd8, operand16) - 32'd1));
        uops[1] = range_touch(ESP, 7'(stack_bytes(32'd8, operand16) - 32'd1));
      end
      if (step == 5'd2) begin
        uops[1] = lea(ESP, ESP, NO_REGISTER, 2'd0, bytes << 3, 2'd2);
        count = 3'd2;
      end
      more = step != 5'd2;
    end else if (enter) begin          // EBP pushed; L - 1 frame pointers copied; the frame pushed, EBP, ESP
      // (the new frame pointer made in a temporary ahead, EBP moved after the last push: a push that faults
      // leaves the registers as they were, x86's rule, the pushes before it in memory)
      if (step == 5'd0) begin
        uops[0] = push_part(1'b0, -bytes, NO_REGISTER, size);
        uops[1] = push_part(1'b1, -bytes, gpr(3'd5), size);
        if (level == 5'd0) begin         // (L = 0: all of it in this clock)
          uops[2] = lea(gpr(3'd5), ESP, NO_REGISTER, 2'd0, -bytes, size);
          uops[3] = lea(ESP, ESP, NO_REGISTER, 2'd0, -(below + {16'd0, frame_size}), 2'd2);
        end else uops[2] = lea(TEMPORARY2_REGISTER, ESP, NO_REGISTER, 2'd0, -bytes, size);
        count = level == 5'd0 ? 3'd4 : 3'd3;
      end else if (step != level) begin
        uops[0] = load_into(stack_access(KIND_LOAD, EBP, -stack_bytes(32'(step), operand16), size),
                            TEMPORARY_REGISTER, 1'b0);
        uops[1] = push_part(1'b0, -stack_bytes(32'(step) + 32'd1, operand16), NO_REGISTER, size);
        uops[2] = push_part(1'b1, -stack_bytes(32'(step) + 32'd1, operand16), TEMPORARY_REGISTER, size);
        count = 3'd3;
      end else begin                     // the frame pointer's push, then EBP and ESP
        uops[0] = push_part(1'b0, -below, NO_REGISTER, size);
        uops[1] = push_part(1'b1, -below, TEMPORARY2_REGISTER, size);
        uops[2] = move(gpr(3'd5), TEMPORARY2_REGISTER, 32'd0, size);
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
    end else if (invalidates) begin    // its operand's offset, its page dropped as it commits
      uops[0] = lea(TEMPORARY_REGISTER, modrm_address.source_a, modrm_address.source_b, modrm_address.scale,
                    modrm_address.immediate, 2'd2);
      uops[0].commit_action = '{kind: COMMIT_INVLPG, segment: modrm_address.segment};
      count = 3'd1;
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
    end else if (ring_form) begin
      for (int k = 0; k < UOPS_PER_INSTRUCTION; k++) uops[k] = ring_items[ring_listed.items[4 * int'(step[3:0]) + k]];
      count = count_at(ring_listed.count, step);
      more = more_at(ring_listed.count, step);
    end else if (loads_segment) begin
      for (int k = 0; k < UOPS_PER_INSTRUCTION; k++)
        uops[k] = segment_items[segment_listed.items[4 * int'(step[2:0]) + k]];
      count = count_at(6'(segment_listed.count), step);
      more = more_at(6'(segment_listed.count), step);
    end else if (probes || loads_task) begin
      for (int k = 0; k < UOPS_PER_INSTRUCTION; k++)
        uops[k] = protection_items[protection_listed.items[4 * int'(step[1:0]) + k]];
      count = count_at(6'(protection_listed.count), step);
      more = more_at(6'(protection_listed.count), step);
    end else begin                     // BT* m, r
      for (int k = 0; k < UOPS_PER_INSTRUCTION; k++) uops[k] = bit_uops[4 * int'(step[0]) + k];
      count = step[0] ? 3'(1) + 3'(writes) * 3'd2 + 3'(operand16) : 3'd4;
      more = !step[0];
    end
  end
endmodule
