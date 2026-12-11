// decoder: milestone M2a's decoder (step4_plan.md): one instruction, lined
// up at byte 0 by the aligner, into up to four micro-ops (hpro_pkg) in the
// order instruction_shape gives: a load, the operation, a store's address
// and data, ESP's adjustment. Between them a value goes through the
// temporary register: the load writes it, the operation reads it (and
// writes it when the result is stored), the store data reads it.
// Its subset (random_program.py's `memory` mode): the ALU group, TEST, MOV,
// INC/DEC, NOT/NEG, the shifts and rotates on registers and memory; LEA;
// CBW/CWDE/CWD/CDQ, CLC/STC/CMC, NOP; PUSH and POP of 32-bit registers,
// PUSH of immediates; Jcc and JMP; IN and OUT (random_program.py's `io`
// mode: a load of function IN or OUT, whose address is the port: DX or the
// immediate). One prefix, 66h. Anything else is a
// single `unknown` micro-op (rename stops at it; the testbench reports it).
// Combinational. (M3 replaces it with the full decoders.)
module decoder
  import hpro_pkg::*;
(
  input  logic [15:0][7:0] window,       // the instruction, from byte 0
  input  logic [3:0]       length,       // its length (the aligner's): an immediate ends it
  input  logic [31:0]      eip,          // its first byte's address
  output uop_t [UOPS_PER_INSTRUCTION-1:0] uops,   // the first `count` are the instruction's
  output logic [2:0]       count
);
  // the shape: which micro-ops, in order
  logic loads, operates, stores, adjusts_stack;
  instruction_shape u_shape (.bytes(window[2:0]), .loads, .operates, .stores, .adjusts_stack, .count);

  logic       unknown;                   // the opcode is outside the subset
  // the prefix, the opcode, the ModRM byte and its fields
  logic       operand16;                 // a 66h prefix
  logic [3:0] at;                        // the opcode's position: 0, or 1 after the prefix
  logic [7:0] opcode, second, modrm;
  logic [1:0] mod;
  logic [2:0] reg_field, rm;
  logic       memory;                    // the ModRM names memory
  assign operand16 = window[0] == 8'h66;
  assign at = operand16 ? 4'd1 : 4'd0;
  assign opcode = window[at];
  assign second = window[at + 4'd1];     // a 0Fh opcode's second byte, or the ModRM
  assign modrm = second;
  assign mod = modrm[7:6];
  assign reg_field = modrm[5:3];
  assign rm = modrm[2:0];
  assign memory = mod != 2'd3;
  logic       stack_access;              // PUSH or POP: the access at ESP
  assign stack_access = opcode[7:4] == 4'h5 || opcode == 8'h68 || opcode == 8'h6A;
  logic       port_access, port_out, port_dx;   // IN or OUT (E4-E7, EC-EF); OUT; the port in DX
  assign port_access = opcode[7:4] == 4'hE && opcode[2];
  assign port_out = opcode[1];
  assign port_dx = opcode[3];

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
    gpr.number = size == 2'd0 ? {2'b0, number[1:0]} : {1'b0, number};
    gpr.high_byte = size == 2'd0 && number[2];
  endfunction
  localparam register_t NO_REGISTER = '0;
  localparam register_t TEMPORARY_REGISTER = '{valid: 1'b1, number: 4'(TEMPORARY), high_byte: 1'b0};
  localparam register_t ESP = '{valid: 1'b1, number: 4'd4, high_byte: 1'b0};
  localparam register_t DX = '{valid: 1'b1, number: 4'd2, high_byte: 1'b0};

  // the operand size of the byte/full groups (bit 0 of the opcode picks byte or full)
  logic [1:0] full_size, group_size;
  assign full_size = operand16 ? 2'd1 : 2'd2;
  assign group_size = opcode[0] ? full_size : 2'd0;

  // the r/m operand: the register, or the temporary the load fills and the store empties
  function automatic register_t rm_operand(input logic [2:0] number, input logic [1:0] size, input logic in_memory);
    rm_operand = in_memory ? TEMPORARY_REGISTER : gpr(number, size);
  endfunction

  // the ModRM's address: a SIB byte after the ModRM when rm = 4; then the displacement
  logic       has_sib;
  logic [7:0] sib;
  logic [3:0] displacement_bytes, displacement_at;
  logic [31:0] displacement;
  register_t  base, index;
  segment_t   segment;                   // SS for an ESP or EBP base, else DS
  assign has_sib = memory && rm == 3'd4;
  assign sib = window[at + 4'd2];
  assign displacement_at = at + 4'd2 + 4'(has_sib);
  always_comb begin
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
    segment = base.valid && (base.number == 4'd4 || base.number == 4'd5) ? SEGMENT_SS : SEGMENT_DS;
  end

  // the operation (in memory forms, on the temporary), and what a store writes
  uop_t       operation;
  register_t  store_source;              // the store's data: a register, or with none the immediate
  logic [31:0] store_immediate;
  always_comb begin
    logic [3:0]  immediate_bytes;
    operation = '0;
    operation.kind = KIND_NOP;
    unknown = 1'b0;
    immediate_bytes = 4'd0;
    store_source = TEMPORARY_REGISTER;
    store_immediate = 32'd0;

    casez (opcode)
      8'b00???0??: begin                  // the ALU group: r/m, r (d = 0) or r, r/m (d = 1); 0F, segment pushes excluded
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
      8'b00???10?: begin                  // AL / eAX, immediate
        operation.kind = KIND_ALU;
        operation.function_code = {1'b0, opcode[5:3]};
        operation.size = group_size;
        operation.source_a = gpr(3'd0, group_size);
        operation.destination = opcode[5:3] == 3'd7 ? NO_REGISTER : operation.source_a;
        operation.use_immediate = 1'b1;
        immediate_bytes = group_size == 2'd0 ? 4'd1 : group_size == 2'd1 ? 4'd2 : 4'd4;
      end
      8'b0100????: begin                  // INC r, DEC r
        operation.kind = KIND_INC_DEC;
        operation.function_code = {3'd0, opcode[3]};
        operation.size = full_size;
        operation.source_a = gpr(opcode[2:0], full_size);
        operation.destination = operation.source_a;
        operation.use_immediate = 1'b1;
        operation.immediate = 32'd1;
      end
      8'b01010???: begin                  // PUSH r32: the store's data
        store_source = gpr(opcode[2:0], 2'd2);
        unknown = operand16;
      end
      8'b01011???: unknown = operand16;   // POP r32: the load
      8'h68, 8'h6A: begin                 // PUSH immediate: the store's data
        store_source = NO_REGISTER;
        store_immediate = opcode == 8'h68 ? dword_at(window, length - 4'd4) : byte_at(window, length - 4'd1, 1'b1);
        unknown = operand16;
      end
      8'b0111????, 8'hEB, 8'hE9: begin    // Jcc rel8, JMP rel8, JMP rel32
        operation.kind = KIND_BRANCH;
        operation.conditional = opcode[7:4] == 4'h7;
        operation.function_code = opcode[3:0];
        immediate_bytes = opcode == 8'hE9 ? 4'd4 : 4'd1;
        unknown = operand16;              // (a 16-bit target: outside the subset)
      end
      8'h0F: begin                        // Jcc rel32
        operation.kind = KIND_BRANCH;
        operation.conditional = 1'b1;
        operation.function_code = second[3:0];
        immediate_bytes = 4'd4;
        unknown = second[7:4] != 4'h8 || operand16;
      end
      8'h80, 8'h81, 8'h83: begin          // the ALU group, r/m, immediate
        operation.kind = KIND_ALU;
        operation.function_code = {1'b0, reg_field};
        operation.size = opcode == 8'h80 ? 2'd0 : full_size;
        operation.source_a = rm_operand(rm, operation.size, memory);
        operation.destination = reg_field == 3'd7 ? NO_REGISTER : operation.source_a;
        operation.use_immediate = 1'b1;
        immediate_bytes = opcode == 8'h81 ? (operand16 ? 4'd2 : 4'd4) : 4'd1;
      end
      8'h84, 8'h85: begin                 // TEST r/m, r
        operation.kind = KIND_ALU;
        operation.function_code = 4'd4;   // AND, without a result
        operation.size = group_size;
        operation.source_a = rm_operand(rm, group_size, memory);
        operation.source_b = gpr(reg_field, group_size);
      end
      8'h88, 8'h89, 8'h8A, 8'h8B: begin   // MOV r/m, r and MOV r, r/m
        operation.kind = KIND_MOVE;
        operation.size = group_size;
        operation.destination = opcode[1] ? gpr(reg_field, group_size) : gpr(rm, group_size);
        operation.source_b = opcode[1] ? rm_operand(rm, group_size, memory) : gpr(reg_field, group_size);
        if (group_size != 2'd2) operation.source_a = operation.destination;    // the merge
        store_source = gpr(reg_field, group_size);
      end
      8'h8D: begin                        // LEA r32, m (32-bit addresses and operands only)
        operation.kind = KIND_LEA;
        operation.size = 2'd2;
        operation.destination = gpr(reg_field, 2'd2);
        operation.source_a = base;
        operation.source_b = index;
        operation.scale = sib[7:6] & {2{has_sib}};
        operation.immediate = displacement;
        unknown = !memory || operand16;
      end
      8'h90: operation.kind = KIND_NOP;
      8'h98, 8'h99: begin                 // CBW / CWDE (98), CWD / CDQ (99)
        operation.kind = KIND_EXTEND;
        operation.function_code = {2'd0, opcode[0], !operand16};
        operation.size = full_size;
        operation.destination = gpr(opcode[0] ? 3'd2 : 3'd0, full_size);
        operation.source_a = gpr(opcode[0] ? 3'd2 : 3'd0, 2'd2);   // the merge base (CBW, CWD) or EAX
        operation.source_b = gpr(3'd0, 2'd2);                       // EAX: what is extended
      end
      8'b1011????: begin                  // MOV r, immediate (B0-B7 bytes, B8-BF full)
        operation.kind = KIND_MOVE;
        operation.size = opcode[3] ? full_size : 2'd0;
        operation.destination = gpr(opcode[2:0], operation.size);
        if (operation.size != 2'd2) operation.source_a = operation.destination;
        operation.use_immediate = 1'b1;
        immediate_bytes = !opcode[3] ? 4'd1 : operand16 ? 4'd2 : 4'd4;
      end
      8'hC0, 8'hC1, 8'hD0, 8'hD1, 8'hD2, 8'hD3: begin             // shifts by imm8, by 1, by CL
        operation.kind = KIND_SHIFT;
        operation.function_code = {1'b0, reg_field};
        operation.size = group_size;
        operation.source_a = rm_operand(rm, group_size, memory);
        operation.destination = operation.source_a;
        operation.reads_flags = 1'b1;     // (a count of 0 keeps them; RCL and RCR rotate CF in)
        if (opcode[7:4] == 4'hD && opcode[1]) operation.source_b = gpr(3'd1, 2'd2);   // CL
        else begin
          operation.use_immediate = 1'b1;
          if (opcode[7:4] == 4'hC) immediate_bytes = 4'd1;
          else operation.immediate = 32'd1;
        end
      end
      8'hC6, 8'hC7: begin                 // MOV r/m, immediate
        operation.kind = KIND_MOVE;
        operation.size = group_size;
        operation.destination = gpr(rm, group_size);
        if (group_size != 2'd2) operation.source_a = operation.destination;
        operation.use_immediate = 1'b1;
        immediate_bytes = group_size == 2'd0 ? 4'd1 : group_size == 2'd1 ? 4'd2 : 4'd4;
        store_source = NO_REGISTER;
        unknown = reg_field != 3'd0;
      end
      8'hE4, 8'hE5, 8'hEC, 8'hED: begin   // IN: a narrow one merges the port's value (the temporary) into EAX
        operation.kind = KIND_MOVE;
        operation.size = group_size;
        operation.destination = gpr(3'd0, group_size);
        operation.source_a = operation.destination;
        operation.source_b = TEMPORARY_REGISTER;
      end
      8'hE6, 8'hE7, 8'hEE, 8'hEF: operation.size = group_size;   // OUT: no operation (its size, the load's)
      8'hF5, 8'hF8, 8'hF9: begin          // CMC, CLC, STC
        operation.kind = KIND_FLAGS;
        operation.function_code = opcode == 8'hF8 ? 4'd0 : opcode == 8'hF9 ? 4'd1 : 4'd2;
      end
      8'hF6, 8'hF7: begin                 // TEST r/m, imm; NOT; NEG
        operation.size = group_size;
        operation.source_a = rm_operand(rm, group_size, memory);
        case (reg_field)
          3'd0: begin
            operation.kind = KIND_ALU;
            operation.function_code = 4'd4;
            operation.use_immediate = 1'b1;
            immediate_bytes = group_size == 2'd0 ? 4'd1 : group_size == 2'd1 ? 4'd2 : 4'd4;
          end
          3'd2: begin operation.kind = KIND_NOT; operation.destination = operation.source_a; end
          3'd3: begin                     // (the operand in b: the ALU computes 0 - b)
            operation.kind = KIND_NEG;
            operation.destination = operation.source_a;
            operation.source_b = operation.source_a;
          end
          default: unknown = 1'b1;
        endcase
      end
      8'hFE, 8'hFF: begin                 // INC / DEC r/m
        operation.kind = KIND_INC_DEC;
        operation.function_code = {3'd0, reg_field[0]};
        operation.size = group_size;
        operation.source_a = rm_operand(rm, group_size, memory);
        operation.destination = operation.source_a;
        operation.use_immediate = 1'b1;
        operation.immediate = 32'd1;
        unknown = reg_field[2:1] != 2'd0;
      end
      default: unknown = 1'b1;
    endcase

    // what every kind reads and writes of the flags
    case (operation.kind)
      KIND_ALU:     begin operation.writes_flags = 1'b1; operation.reads_flags = operation.function_code[2:1] == 2'd1; end
      KIND_INC_DEC: begin operation.writes_flags = 1'b1; operation.reads_flags = 1'b1; end    // (CF kept)
      KIND_NEG:     operation.writes_flags = 1'b1;
      KIND_SHIFT:   operation.writes_flags = 1'b1;
      KIND_FLAGS:   begin operation.writes_flags = 1'b1; operation.reads_flags = 1'b1; end
      KIND_BRANCH:  operation.reads_flags = operation.conditional;
      default: ;
    endcase

    // the immediate (it ends the instruction), a branch's target
    if (operation.kind == KIND_BRANCH)
      operation.immediate = eip + 32'(length) + (immediate_bytes == 4'd1 ? byte_at(window, length - 4'd1, 1'b1)
                                                                         : dword_at(window, length - 4'd4));
    else if (operation.use_immediate && immediate_bytes != 4'd0) begin
      // (83h's byte widens with its sign; the others' bytes are byte operands or shift counts)
      operation.immediate = immediate_bytes == 4'd1 ? byte_at(window, length - 4'd1, opcode == 8'h83)
                          : immediate_bytes == 4'd2 ? word_at(window, length - 4'd2) : dword_at(window, length - 4'd4);
    end
    if (store_source == NO_REGISTER && !stack_access) store_immediate = operation.immediate;   // MOV r/m, immediate
  end

  // the micro-ops in the shape's order, each at its position
  logic [1:0] operation_at, store_at, adjustment_at;
  assign operation_at = 2'(loads);
  assign store_at = operation_at + 2'(operates);
  assign adjustment_at = store_at + {stores, 1'b0};
  uop_t memory_access;                    // the load's and the store address's common part
  always_comb begin
    memory_access = '0;
    memory_access.size = stack_access ? 2'd2 : operation.size;
    memory_access.source_a = stack_access ? ESP : port_access ? (port_dx ? DX : NO_REGISTER) : base;
    memory_access.source_b = stack_access || port_access ? NO_REGISTER : index;
    memory_access.scale = stack_access || port_access ? 2'd0 : sib[7:6] & {2{has_sib}};
    // (a push's store goes below ESP; a port is DX, or the byte after the opcode)
    memory_access.immediate = port_access ? (port_dx ? 32'd0 : {24'd0, window[at + 4'd1]})
                            : !stack_access ? displacement : stores ? 32'hFFFF_FFFC : 32'd0;
    memory_access.function_code = !port_access ? 4'(LOAD_MEMORY) : port_out ? 4'(LOAD_OUT) : 4'(LOAD_IN);
    memory_access.segment = stack_access ? SEGMENT_SS : segment;
    memory_access.eip = eip;
  end
  // each micro-op whole, then placed: a position takes the one micro-op the shape puts there (an AND-OR, not
  // a chain of overrides)
  uop_t load_uop, operation_uop, store_address_uop, store_data_uop, adjustment_uop, unknown_uop;
  always_comb begin
    load_uop = memory_access;
    load_uop.kind = KIND_LOAD;
    // (straight into the register: MOV r32, m, POP and IN EAX; else the temporary; OUT writes none)
    load_uop.destination = stack_access ? gpr(opcode[2:0], 2'd2)
                         : port_access && port_out ? NO_REGISTER
                         : operates || stores ? TEMPORARY_REGISTER : gpr(port_access ? 3'd0 : reg_field, 2'd2);
    operation_uop = operation;
    operation_uop.eip = eip;
    store_address_uop = memory_access;
    store_address_uop.kind = KIND_STORE_ADDRESS;
    store_data_uop = memory_access;
    store_data_uop.kind = KIND_STORE_DATA;
    store_data_uop.source_a = NO_REGISTER;
    store_data_uop.source_b = store_source;
    store_data_uop.use_immediate = store_source == NO_REGISTER;
    store_data_uop.immediate = store_immediate;
    adjustment_uop = '0;
    adjustment_uop.kind = KIND_LEA;
    adjustment_uop.size = 2'd2;
    adjustment_uop.destination = ESP;
    adjustment_uop.source_a = ESP;
    adjustment_uop.immediate = stores ? 32'hFFFF_FFFC : 32'd4;
    adjustment_uop.eip = eip;
    // an instruction outside the subset: one micro-op that stops rename
    unknown_uop = '0;
    unknown_uop.unknown = 1'b1;
    unknown_uop.kind = KIND_NOP;
  end
  function automatic uop_t when(input logic chosen, input uop_t uop);
    when = chosen ? uop : '0;
  endfunction
  always_comb
    for (int k = 0; k < UOPS_PER_INSTRUCTION; k++) begin
      uops[k] = when(unknown && k == 0, unknown_uop)
              | when(!unknown && loads && k == 0, load_uop)
              | when(!unknown && operates && 2'(k) == operation_at, operation_uop)
              | when(!unknown && stores && 2'(k) == store_at, store_address_uop)
              | when(!unknown && stores && 2'(k) == store_at + 2'd1, store_data_uop)
              | when(!unknown && adjusts_stack && 2'(k) == adjustment_at, adjustment_uop);
      uops[k].last = 2'(k) == count[1:0] - 2'd1;
    end
endmodule
