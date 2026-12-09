// decoder: milestone M1's decoder (step4_plan.md): one instruction a clock
// from the fetch queue's window, into one micro-op (hpro_pkg). Its subset is
// the register and immediate integer instructions and the relative jumps
// (random_program.py's `reg` mode): the ALU group, TEST, MOV, INC/DEC,
// NOT/NEG, the shifts and rotates, LEA, CBW/CWDE/CWD/CDQ, CLC/STC/CMC, NOP,
// Jcc and JMP. One prefix, 66h. Anything else is `unknown` (the testbench
// stops on it). Combinational. (M3 replaces it with the full decoders.)
module decoder
  import hpro_pkg::*;
(
  input  logic [15:0][7:0] window,       // the fetch queue's first bytes
  input  logic [4:0]       available,    // how many are valid
  input  logic [31:0]      eip,          // the first byte's address
  output logic             valid,        // a whole instruction is in the window
  output logic [3:0]       length,
  output logic             unknown,      // its opcode is outside the subset
  output uop_t             uop
);
  // the prefix, the opcode, the ModRM byte and its fields
  logic       operand16;                 // a 66h prefix
  logic [3:0] at;                        // the opcode's position: 0, or 1 after the prefix
  logic [7:0] opcode, second, modrm;
  logic [1:0] mod;
  logic [2:0] reg_field, rm;
  assign operand16 = window[0] == 8'h66;
  assign at = operand16 ? 4'd1 : 4'd0;
  assign opcode = window[at];
  assign second = window[at + 4'd1];     // a 0Fh opcode's second byte, or the ModRM
  assign modrm = second;
  assign mod = modrm[7:6];
  assign reg_field = modrm[5:3];
  assign rm = modrm[2:0];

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
    gpr.number = size == 2'd0 ? {1'b0, number[1:0]} : number;
    gpr.high_byte = size == 2'd0 && number[2];
  endfunction
  localparam register_t NO_REGISTER = '0;

  // the operand size of the byte/full groups (bit 0 of the opcode picks byte or full)
  logic [1:0] full_size, group_size;
  assign full_size = operand16 ? 2'd1 : 2'd2;
  assign group_size = opcode[0] ? full_size : 2'd0;

  // LEA's address: a SIB byte after the ModRM when rm = 4; the displacement after them
  logic       has_sib;
  logic [7:0] sib;
  logic [3:0] displacement_bytes;
  assign has_sib = mod != 2'd3 && rm == 3'd4;
  assign sib = window[at + 4'd2];
  always_comb begin
    case (mod)
      2'd1:    displacement_bytes = 4'd1;
      2'd2:    displacement_bytes = 4'd4;
      2'd0:    displacement_bytes = (rm == 3'd5 || (has_sib && sib[2:0] == 3'd5)) ? 4'd4 : 4'd0;
      default: displacement_bytes = 4'd0;
    endcase
  end

  always_comb begin
    logic [3:0]  modrm_end;               // the position after the ModRM (and SIB and displacement)
    logic [3:0]  immediate_bytes;
    logic        has_modrm, two_byte;
    uop = '0;
    uop.kind = KIND_NOP;
    unknown = 1'b0;
    has_modrm = 1'b0;
    two_byte = 1'b0;
    immediate_bytes = 4'd0;
    modrm_end = at + 4'd2 + (has_sib ? 4'd1 : 4'd0) + displacement_bytes;

    casez (opcode)
      8'b00???0??: begin                  // the ALU group: r/m, r (d = 0) or r, r/m (d = 1); 0F, segment pushes excluded
        has_modrm = 1'b1;
        uop.kind = KIND_ALU;
        uop.function_code = {1'b0, opcode[5:3]};
        uop.size = group_size;
        if (opcode[1]) begin uop.source_a = gpr(reg_field, group_size); uop.source_b = gpr(rm, group_size); end
        else begin uop.source_a = gpr(rm, group_size); uop.source_b = gpr(reg_field, group_size); end
        uop.destination = opcode[5:3] == 3'd7 ? NO_REGISTER : uop.source_a;
        unknown = mod != 2'd3;
      end
      8'b00???10?: begin                  // AL / eAX, immediate
        uop.kind = KIND_ALU;
        uop.function_code = {1'b0, opcode[5:3]};
        uop.size = group_size;
        uop.source_a = gpr(3'd0, group_size);
        uop.destination = opcode[5:3] == 3'd7 ? NO_REGISTER : uop.source_a;
        uop.use_immediate = 1'b1;
        immediate_bytes = group_size == 2'd0 ? 4'd1 : group_size == 2'd1 ? 4'd2 : 4'd4;
      end
      8'b0100????: begin                  // INC r, DEC r
        uop.kind = KIND_INC_DEC;
        uop.function_code = {3'd0, opcode[3]};
        uop.size = full_size;
        uop.source_a = gpr(opcode[2:0], full_size);
        uop.destination = uop.source_a;
      end
      8'b0111????, 8'hEB, 8'hE9: begin    // Jcc rel8, JMP rel8, JMP rel32
        uop.kind = KIND_BRANCH;
        uop.conditional = opcode[7:4] == 4'h7;
        uop.function_code = opcode[3:0];
        immediate_bytes = opcode == 8'hE9 ? 4'd4 : 4'd1;
        unknown = operand16;              // (a 16-bit target: outside the subset)
      end
      8'h0F: begin                        // Jcc rel32
        two_byte = 1'b1;
        uop.kind = KIND_BRANCH;
        uop.conditional = 1'b1;
        uop.function_code = second[3:0];
        immediate_bytes = 4'd4;
        unknown = second[7:4] != 4'h8 || operand16;
      end
      8'h80, 8'h81, 8'h83: begin          // the ALU group, r/m, immediate
        has_modrm = 1'b1;
        uop.kind = KIND_ALU;
        uop.function_code = {1'b0, reg_field};
        uop.size = opcode == 8'h80 ? 2'd0 : full_size;
        uop.source_a = gpr(rm, uop.size);
        uop.destination = reg_field == 3'd7 ? NO_REGISTER : uop.source_a;
        uop.use_immediate = 1'b1;
        immediate_bytes = opcode == 8'h81 ? (operand16 ? 4'd2 : 4'd4) : 4'd1;
        unknown = mod != 2'd3;
      end
      8'h84, 8'h85: begin                 // TEST r/m, r
        has_modrm = 1'b1;
        uop.kind = KIND_ALU;
        uop.function_code = 4'd4;         // AND, without a result
        uop.size = group_size;
        uop.source_a = gpr(rm, group_size);
        uop.source_b = gpr(reg_field, group_size);
        unknown = mod != 2'd3;
      end
      8'h88, 8'h89, 8'h8A, 8'h8B: begin   // MOV r/m, r and MOV r, r/m
        has_modrm = 1'b1;
        uop.kind = KIND_MOVE;
        uop.size = group_size;
        uop.destination = opcode[1] ? gpr(reg_field, group_size) : gpr(rm, group_size);
        uop.source_b = opcode[1] ? gpr(rm, group_size) : gpr(reg_field, group_size);
        if (group_size != 2'd2) uop.source_a = uop.destination;    // the merge
        unknown = mod != 2'd3;
      end
      8'h8D: begin                        // LEA r32, m (32-bit addresses and operands only)
        has_modrm = 1'b1;
        uop.kind = KIND_LEA;
        uop.size = 2'd2;
        uop.destination = gpr(reg_field, 2'd2);
        if (has_sib) begin
          if (!(mod == 2'd0 && sib[2:0] == 3'd5)) uop.source_a = gpr(sib[2:0], 2'd2);
          if (sib[5:3] != 3'd4) uop.source_b = gpr(sib[5:3], 2'd2);
          uop.scale = sib[7:6];
        end else if (!(mod == 2'd0 && rm == 3'd5)) uop.source_a = gpr(rm, 2'd2);
        uop.immediate = displacement_bytes == 4'd1 ? byte_at(window, modrm_end - 4'd1, 1'b1)
                      : displacement_bytes == 4'd4 ? dword_at(window, modrm_end - 4'd4) : 32'd0;
        unknown = mod == 2'd3 || operand16;
      end
      8'h90: uop.kind = KIND_NOP;
      8'h98, 8'h99: begin                 // CBW / CWDE (98), CWD / CDQ (99)
        uop.kind = KIND_EXTEND;
        uop.function_code = {2'd0, opcode[0], !operand16};
        uop.size = full_size;
        uop.destination = gpr(opcode[0] ? 3'd2 : 3'd0, full_size);
        uop.source_a = gpr(opcode[0] ? 3'd2 : 3'd0, 2'd2);        // the merge base (CBW, CWD) or EAX
        uop.source_b = gpr(3'd0, 2'd2);                            // EAX: what is extended
      end
      8'b1011????: begin                  // MOV r, immediate (B0-B7 bytes, B8-BF full)
        uop.kind = KIND_MOVE;
        uop.size = opcode[3] ? full_size : 2'd0;
        uop.destination = gpr(opcode[2:0], uop.size);
        if (uop.size != 2'd2) uop.source_a = uop.destination;
        uop.use_immediate = 1'b1;
        immediate_bytes = !opcode[3] ? 4'd1 : operand16 ? 4'd2 : 4'd4;
      end
      8'hC0, 8'hC1, 8'hD0, 8'hD1, 8'hD2, 8'hD3: begin             // shifts by imm8, by 1, by CL
        has_modrm = 1'b1;
        uop.kind = KIND_SHIFT;
        uop.function_code = {1'b0, reg_field};
        uop.size = group_size;
        uop.source_a = gpr(rm, group_size);
        uop.destination = uop.source_a;
        uop.reads_flags = 1'b1;           // (a count of 0 keeps them; RCL and RCR rotate CF in)
        if (opcode[7:4] == 4'hD && opcode[1]) uop.source_b = gpr(3'd1, 2'd2);   // CL
        else begin
          uop.use_immediate = 1'b1;
          if (opcode[7:4] == 4'hC) immediate_bytes = 4'd1;
          else uop.immediate = 32'd1;
        end
        unknown = mod != 2'd3;
      end
      8'hF5, 8'hF8, 8'hF9: begin          // CMC, CLC, STC
        uop.kind = KIND_FLAGS;
        uop.function_code = opcode == 8'hF8 ? 4'd0 : opcode == 8'hF9 ? 4'd1 : 4'd2;
      end
      8'hF6, 8'hF7: begin                 // TEST r/m, imm; NOT; NEG
        has_modrm = 1'b1;
        uop.size = group_size;
        uop.source_a = gpr(rm, group_size);
        case (reg_field)
          3'd0: begin
            uop.kind = KIND_ALU;
            uop.function_code = 4'd4;
            uop.use_immediate = 1'b1;
            immediate_bytes = group_size == 2'd0 ? 4'd1 : group_size == 2'd1 ? 4'd2 : 4'd4;
          end
          3'd2: begin uop.kind = KIND_NOT; uop.destination = uop.source_a; end
          3'd3: begin uop.kind = KIND_NEG; uop.destination = uop.source_a; end
          default: unknown = 1'b1;
        endcase
        unknown = unknown || mod != 2'd3;
      end
      8'hFE, 8'hFF: begin                 // INC / DEC r/m
        has_modrm = 1'b1;
        uop.kind = KIND_INC_DEC;
        uop.function_code = {3'd0, reg_field[0]};
        uop.size = group_size;
        uop.source_a = gpr(rm, group_size);
        uop.destination = uop.source_a;
        unknown = mod != 2'd3 || reg_field[2:1] != 2'd0;
      end
      default: unknown = 1'b1;
    endcase

    // what every kind reads and writes of the flags
    case (uop.kind)
      KIND_ALU:     begin uop.writes_flags = 1'b1; uop.reads_flags = uop.function_code[2:1] == 2'd1; end   // ADC SBB
      KIND_INC_DEC: begin uop.writes_flags = 1'b1; uop.reads_flags = 1'b1; end    // (CF kept)
      KIND_NEG:     uop.writes_flags = 1'b1;
      KIND_SHIFT:   uop.writes_flags = 1'b1;
      KIND_FLAGS:   begin uop.writes_flags = 1'b1; uop.reads_flags = 1'b1; end
      KIND_BRANCH:  uop.reads_flags = uop.conditional;
      default: ;
    endcase

    // the length, the immediate, a branch's target
    length = (has_modrm ? modrm_end : at + (two_byte ? 4'd2 : 4'd1)) + immediate_bytes;
    if (uop.kind == KIND_BRANCH)
      uop.immediate = eip + 32'(length) + (immediate_bytes == 4'd1 ? byte_at(window, length - 4'd1, 1'b1)
                                                                   : dword_at(window, length - 4'd4));
    else if (uop.use_immediate && immediate_bytes != 4'd0) begin
      // (83h's byte widens with its sign; the others' bytes are byte operands or shift counts)
      uop.immediate = immediate_bytes == 4'd1 ? byte_at(window, length - 4'd1, opcode == 8'h83)
                    : immediate_bytes == 4'd2 ? word_at(window, length - 4'd2) : dword_at(window, length - 4'd4);
    end
    uop.next_eip = eip + 32'(length);
  end

  assign valid = available != 5'd0 && 5'(length) <= available;
endmodule
