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
//                          registers).
// Combinational.
module routine
  import hpro_pkg::*;
(
  input  logic [4:0]  step,
  input  logic        two_byte,
  input  logic [7:0]  opcode,
  input  logic [2:0]  reg_field,      // the ModRM's (0F 01's: SGDT, SIDT, LGDT, LIDT)
  input  logic        operand16,
  input  uop_t        modrm_address,  // the ModRM's address: its segment, base, index, scale and displacement
  input  uop_t        operation,      // BT*'s, on the temporary (the decoder's)
  input  register_t   bit_offset,     // BT*'s register operand
  input  logic [15:0] frame_size,     // ENTER's imm16
  input  logic [4:0]  level,          // ENTER's nesting level
  output uop_t [UOPS_PER_INSTRUCTION-1:0] uops,
  output logic [2:0]  count,
  output logic        more
);
  localparam register_t NO_REGISTER = '0;
  localparam register_t TEMPORARY_REGISTER = '{valid: 1'b1, number: 5'(TEMPORARY), high_byte: 1'b0};
  localparam register_t TEMPORARY2_REGISTER = '{valid: 1'b1, number: 5'(TEMPORARY2), high_byte: 1'b0};
  localparam register_t ESP = '{valid: 1'b1, number: 5'd4, high_byte: 1'b0};
  localparam register_t EBP = '{valid: 1'b1, number: 5'd5, high_byte: 1'b0};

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
    gpr.number = {2'b0, number};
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
    table_limit = '{valid: 1'b1, number: reg_field[0] ? 5'(IDT_LIMIT) : 5'(GDT_LIMIT), high_byte: 1'b0};
    table_base = '{valid: 1'b1, number: reg_field[0] ? 5'(IDT_BASE) : 5'(GDT_BASE), high_byte: 1'b0};
    limit_at = modrm_address;
    limit_at.kind = reg_field[1] ? KIND_LOAD : KIND_STORE_ADDRESS;
    limit_at.size = 2'd1;
    base_at = limit_at;
    base_at.size = 2'd2;
    base_at.immediate = modrm_address.immediate + 32'd2;
  end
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
    end else begin                     // BT* m, r
      for (int k = 0; k < UOPS_PER_INSTRUCTION; k++) uops[k] = bit_uops[4 * int'(step[0]) + k];
      count = step[0] ? 3'(1) + 3'(writes) * 3'd2 + 3'(operand16) : 3'd4;
      more = !step[0];
    end
  end
endmodule
