// instruction_shape: which micro-ops an instruction is split into (spec §4,
// the P6's split), from its first bytes: a load, the operation, a store (its
// address and its data: two), and ESP's adjustment (PUSH, POP), in that
// order. The fetch queue keeps the count for every byte position, so the
// aligner knows how many micro-ops two instructions make; the decoder builds
// the micro-ops from the same shape. Milestone M2a's subset (decoder.sv);
// anything else is one micro-op (the decoder marks it unknown).
// Combinational.
module instruction_shape (
  input  logic [2:0][7:0] bytes,         // the instruction's first three bytes
  output logic            loads,         // a load first
  output logic            operates,      // the operation
  output logic            stores,        // a store's address and data
  output logic            adjusts_stack, // ESP's adjustment last
  output logic [2:0]      count          // the micro-ops, 1 to 4
);
  logic       operand16;                 // a 66h prefix
  logic [7:0] opcode, modrm;
  logic       memory;                    // the ModRM names memory
  assign operand16 = bytes[0] == 8'h66;
  assign opcode = operand16 ? bytes[1] : bytes[0];
  assign modrm = operand16 ? bytes[2] : bytes[1];
  assign memory = modrm[7:6] != 2'd3;

  always_comb begin
    loads = 1'b0;
    operates = 1'b1;
    stores = 1'b0;
    adjusts_stack = 1'b0;
    casez (opcode)
      8'b00???0??: begin                 // the ALU group with ModRM: CMP and the r, r/m forms store nothing
        loads = memory;
        stores = memory && !opcode[1] && opcode[5:3] != 3'd7;
      end
      8'h80, 8'h81, 8'h83, 8'hF6, 8'hF7: begin   // the ALU group or TEST, NOT, NEG with an immediate or none
        loads = memory;
        stores = memory && (opcode[7:4] == 4'h8 ? modrm[5:3] != 3'd7 : modrm[5:4] == 2'd1);
      end
      8'h84, 8'h85: loads = memory;      // TEST r/m, r
      8'h88, 8'h89, 8'hC6, 8'hC7: begin  // MOV r/m, r and MOV r/m, immediate
        operates = !memory;
        stores = memory;
      end
      8'h8A, 8'h8B: begin                // MOV r, r/m: a narrow load merges into the register
        loads = memory;
        operates = !memory || opcode == 8'h8A || operand16;
      end
      8'hC0, 8'hC1, 8'hD0, 8'hD1, 8'hD2, 8'hD3, 8'hFE, 8'hFF: begin   // the shifts; INC, DEC
        loads = memory;
        stores = memory;
      end
      8'b01010???, 8'h68, 8'h6A: begin   // PUSH r32, PUSH immediate
        operates = 1'b0;
        stores = 1'b1;
        adjusts_stack = 1'b1;
      end
      8'hE4, 8'hE5, 8'hEC, 8'hED: begin  // IN AL/eAX, imm8 or DX: the load (a narrow one merges into EAX)
        loads = 1'b1;
        operates = !opcode[0] || operand16;
      end
      8'hE6, 8'hE7, 8'hEE, 8'hEF: begin  // OUT imm8 or DX, AL/eAX: the load alone
        loads = 1'b1;
        operates = 1'b0;
      end
      8'b01011???: begin                 // POP r32 (POP ESP: the load alone)
        operates = 1'b0;
        loads = 1'b1;
        adjusts_stack = opcode != 8'h5C;
      end
      default: ;
    endcase
  end
  assign count = 3'(loads) + 3'(operates) + {1'b0, stores, 1'b0} + 3'(adjusts_stack);
endmodule
