// opcode_form: an instruction's form (hpro_pkg's form_t: its micro-ops'
// roles, in order) from its opcode and ModRM byte, given its map, without
// a 66h prefix and with one (three forms differ: a 16-bit MOVZX from memory,
// POP SP and POP SP's r/m form merge their value), and whether it is in the
// decoders' set (M3d, step4_plan.md). The fetch queue works out every
// byte's forms as its block arrives, at each byte for both maps, and
// chooses by the prefix and 0Fh last (the choice off the decode's path);
// the decoder builds the micro-ops from it, so the count and the micro-ops
// agree. An instruction outside the set is FORM_OPERATION (one micro-op,
// which stops rename). Combinational.
module opcode_form
  import hpro_pkg::*;
(
  input  logic [7:0] opcode,
  input  logic [7:0] modrm,              // the byte after the opcode
  input  logic       two_byte,           // the two-byte map's (0Fh before the opcode)
  output form_t      form,               // without 66h
  output form_t      form16,             // with 66h before
  output logic       known,              // in the set
  output logic       known_opcode        // the opcode in it, for some ModRM (else the model's #UD comes before
);                                       // its ModRM)
  logic [2:0] reg_field;
  logic       memory;
  assign reg_field = modrm[5:3];
  assign memory = modrm[7:6] != 2'd3;

  // the form, and the set: a form by opcode (with ModRM's mod and reg where they choose)
  always_comb begin
    form = FORM_OPERATION;
    known = 1'b1;
    known_opcode = 1'b1;
    if (two_byte)
      casez (opcode)
        8'b1000????: ;                                                 // Jcc rel32
        8'b1001????: if (memory) form = FORM_OPERATION_STORE;          // SETcc
        8'hB6, 8'hB7, 8'hBE, 8'hBF:                                    // MOVZX, MOVSX (a 32-bit MOVZX loads straight in)
          if (memory) form = !opcode[3] ? FORM_LOAD : FORM_LOAD_OPERATION;
        8'b11001???: ;                                                 // BSWAP (66h: the low word cleared, the model's)
        8'hAF: if (memory) form = FORM_LOAD_OPERATION;                 // IMUL r, r/m
        8'hA3, 8'hAB, 8'hB3, 8'hBB: if (memory) form = FORM_ROUTINE;   // BT, BTS, BTR, BTC r/m, r
        8'h31, 8'hA2: form = FORM_ROUTINE;                             // RDTSC, CPUID
        8'h00:                                                         // STR, LTR, VERR, VERW (SLDT, LLDT: #UD)
          case (reg_field)
            3'd1: if (memory) form = FORM_STORE;
            3'd3, 3'd4, 3'd5: form = FORM_ROUTINE;
            default: known = 1'b0;
          endcase
        8'h02, 8'h03: form = FORM_ROUTINE;                             // LAR, LSL
        8'h01: if (!memory || reg_field[2] && reg_field != 3'd7) known = 1'b0;   // SGDT, SIDT, LGDT, LIDT, INVLPG
               else form = FORM_ROUTINE;                               // (LMSW, SMSW, a register form: #UD)
        8'h06, 8'h08, 8'h09: ;                                         // CLTS, INVD, WBINVD
        8'hA0, 8'hA8: form = FORM_PUSH;                                // PUSH FS, PUSH GS
        8'hA1, 8'hA9: form = FORM_ROUTINE;                             // POP FS, POP GS (routine.sv)
        8'hB2, 8'hB4, 8'hB5: if (memory) form = FORM_ROUTINE; else known = 1'b0;   // LSS, LFS, LGS
        8'h20, 8'h22: known = reg_field == 3'd0 || reg_field == 3'd2 || reg_field == 3'd3;   // MOV r, CRn and
                                                                       // MOV CRn, r (a register form at any mod)
        8'h21, 8'h23: ;                                                // MOV r, DRn and MOV DRn, r (any mod)
        8'h24, 8'h26: known = reg_field >= 3'd3;                       // MOV r, TRn and MOV TRn, r: TR3-TR7
        8'hBA:                                                         // BT, BTS, BTR, BTC r/m, imm8
          if (!reg_field[2]) known = 1'b0;
          else if (memory) form = reg_field == 3'd4 ? FORM_LOAD_OPERATION : FORM_READ_MODIFY_WRITE;
        8'hBC, 8'hBD: if (memory) form = FORM_LOAD_OPERATION;          // BSF, BSR r, r/m
        8'hA4, 8'hAC: if (memory) form = FORM_READ_MODIFY_WRITE;       // SHLD, SHRD r/m, r, imm8
        8'hA5, 8'hAD:                                                  // SHLD, SHRD r/m, r, CL
          form = memory ? FORM_LOAD_PRE_OPERATION_STORE : FORM_PRE_OPERATION;
        8'hB0, 8'hB1:                                                  // CMPXCHG r/m, r
          form = memory ? FORM_LOAD_PRE_OPERATION_POST_STORE : FORM_PRE_OPERATION_POST;
        8'hC0, 8'hC1:                                                  // XADD r/m, r (r8, r8 in one register: three)
          form = memory ? FORM_LOAD_PRE_OPERATION_STORE
               : byte_halves(opcode, modrm) ? FORM_PRE_OPERATION_POST : FORM_PRE_OPERATION;
        default: {known, known_opcode} = 2'b00;
      endcase
    else
      casez (opcode)
        8'b00???0??:                                                   // the ALU group with ModRM (not 0Fh: above)
          if (memory) form = opcode[1] || opcode[5:3] == 3'd7 ? FORM_LOAD_OPERATION : FORM_READ_MODIFY_WRITE;
        8'b00???10?: ;                                                 // AL / eAX, immediate
        8'b0100????, 8'b0111????, 8'b1011????: ;                       // INC/DEC r; Jcc rel8; MOV r, imm
        8'b01010???, 8'h68, 8'h6A: form = FORM_PUSH;                   // PUSH r, imm
        8'b01011???:                                                   // POP r (ESP: loaded straight in; SP
          form = opcode != 8'h5C ? FORM_POP : FORM_LOAD;            // merges into ESP moved)
        8'h69, 8'h6B: if (memory) form = FORM_LOAD_OPERATION;          // IMUL r, r/m, imm
        8'h80, 8'h81, 8'h82, 8'h83:                                    // the ALU group, r/m, imm (82h: 80h's alias)
          if (memory) form = reg_field == 3'd7 ? FORM_LOAD_OPERATION : FORM_READ_MODIFY_WRITE;
        8'h84, 8'h85: if (memory) form = FORM_LOAD_OPERATION;          // TEST r/m, r
        8'h86, 8'h87: form = memory ? FORM_EXCHANGE : FORM_PRE_OPERATION_POST;      // XCHG r/m, r (memory: locked)
        8'h88, 8'h89: if (memory) form = FORM_STORE;                   // MOV r/m, r
        8'h8C: begin if (memory) form = FORM_STORE; known = reg_field < 3'd6; end   // MOV r/m, Sreg
        8'h8E: begin form = FORM_ROUTINE; known = reg_field < 3'd6 && reg_field != 3'd1; end   // MOV Sreg, r/m
                                                                       // (not CS: #UD)
        8'h06, 8'h0E, 8'h16, 8'h1E: form = FORM_PUSH;                  // PUSH ES, CS, SS, DS
        8'h07, 8'h17, 8'h1F: form = FORM_ROUTINE;                      // POP ES, SS, DS
        8'hC4, 8'hC5: if (memory) form = FORM_ROUTINE; else known = 1'b0;   // LES, LDS
        8'h8A, 8'h8B: if (memory) form = FORM_LOAD;                    // MOV r, r/m (a narrow load merges)
        8'h8D: known = memory;                                         // LEA
        8'h8F:                                                         // POP r/m (any reg field: the model's)
          form = memory ? FORM_POP_STORE : modrm[2:0] != 3'd4 ? FORM_POP : FORM_LOAD;
        8'h90, 8'h98, 8'h99, 8'h9B, 8'h9E, 8'h9F, 8'hA8, 8'hA9: ;     // NOP, CBW.., WAIT, SAHF, LAHF, TEST eAX, imm
        8'h91, 8'h92, 8'h93, 8'h94, 8'h95, 8'h96, 8'h97: form = FORM_PRE_OPERATION_POST;   // XCHG eAX, r
        8'h9C: form = FORM_OPERATION_PUSH;                             // PUSHF
        8'h9D: form = FORM_POP_OPERATION;                              // POPF
        8'hA0, 8'hA1: form = FORM_LOAD;                                // MOV AL / eAX, moffs
        8'hA2, 8'hA3: form = FORM_STORE;                               // MOV moffs, eAX
        8'hC0, 8'hC1, 8'hD0, 8'hD1, 8'hD2, 8'hD3: if (memory) form = FORM_READ_MODIFY_WRITE;   // shifts, rotates
        8'hC2, 8'hC3: form = FORM_RETURN;                              // RET imm16, RET
        8'h63: if (memory) form = FORM_READ_MODIFY_WRITE;              // ARPL
        8'hEA, 8'h9A, 8'hCA, 8'hCB: form = FORM_ROUTINE;               // far JMP, CALL ptr16:32; RETF imm16, RETF
        8'hCC, 8'hCD, 8'hCF: form = FORM_ROUTINE;                      // INT 3, INT n, IRET (routine.sv)
        8'hCE, 8'hF4: ;                                                // INTO, HLT
        8'hC6, 8'hC7: if (memory) form = FORM_STORE;                   // MOV r/m, imm (any reg field: the model's)
        8'hC9: form = FORM_LEAVE;
        8'h60, 8'h61, 8'hC8: form = FORM_ROUTINE;                      // PUSHA, POPA, ENTER
        8'hD7: form = FORM_TABLE;                                      // XLAT
        8'hE0, 8'hE1, 8'hE2: form = FORM_LOOP;                         // LOOPNE, LOOPE, LOOP
        8'hE3, 8'hE9, 8'hEB: ;                                         // JECXZ, JMP rel32 (66h: rel16), JMP rel8
        8'hE4, 8'hE5, 8'hEC, 8'hED: form = FORM_LOAD;                  // IN
        8'hE6, 8'hE7, 8'hEE, 8'hEF: form = FORM_OUT;                   // OUT
        8'h6C, 8'h6D, 8'h6E, 8'h6F, 8'hA4, 8'hA5, 8'hA6, 8'hA7,
        8'hAA, 8'hAB, 8'hAC, 8'hAD, 8'hAE, 8'hAF: form = FORM_STRING;  // INS, OUTS, MOVS, CMPS, STOS, LODS, SCAS
        8'hE8: form = FORM_CALL;                                       // CALL rel32 (66h: rel16)
        8'hF5, 8'hF8, 8'hF9, 8'hFA, 8'hFB, 8'hFC, 8'hFD: ;             // CMC, CLC, STC, CLI, STI, CLD, STD
        8'b11011???:                                                   // the x87's escapes (x87_decode.sv)
          if (memory)
            casez ({opcode[2:0], reg_field})       // (D8, DC, DA, DE: m32, m64, m32 and m16 integers; D9 ...)
              {3'b??0, 3'd0}, {3'b??0, 3'd1}, {3'b??0, 3'd4},             // FADD, FMUL, FSUB, FSUBR,
              {3'b??0, 3'd5}, {3'b??0, 3'd6}, {3'b??0, 3'd7},             // FDIV, FDIVR; FIADD ...
              {3'b??0, 3'd2}, {3'b??0, 3'd3}: form = FORM_LOAD_OPERATION; // FCOM, FCOMP; FICOM, FICOMP
              {3'b??1, 3'd0}, {3'd7, 3'd5}, {3'd1, 3'd5}: form = FORM_LOAD;   // FLD, FILD; FILD m64; FLDCW
              {3'b??1, 3'd2}, {3'b??1, 3'd3}, {3'd7, 3'd7},               // FST(P), FIST(P); FISTP m64;
              {3'd1, 3'd7}: form = FORM_STORE;                             // FNSTCW
              {3'd5, 3'd7}: form = FORM_OPERATION_STORE;                   // FNSTSW m16
              {3'd1, 3'd4}, {3'd1, 3'd6}, {3'd5, 3'd4},                   // FLDENV, FNSTENV, FRSTOR,
              {3'd5, 3'd6}: form = FORM_ROUTINE;                           // FNSAVE (x87_image.sv)
              {3'd3, 3'd5}, {3'd7, 3'd4}: form = FORM_LOAD_PRE_OPERATION;  // FLD m80, FBLD
              {3'd3, 3'd7}: form = FORM_TWO_STORES;                        // FSTP m80
              {3'd7, 3'd6}: form = FORM_OPERATION_TWO_STORES;              // FBSTP
              default: known = 1'b0;
            endcase                                  // the x87's register forms (M5a1: the set
                                                                       // within them is x87_decode's)
          else if (opcode == 8'hD9 && modrm == 8'hF4)                // FXTRACT's two
            form = FORM_OPERATION_POST;
          else if (opcode == 8'hD9 && (modrm == 8'hF0 || modrm == 8'hF1 || modrm == 8'hF2 || modrm == 8'hF3
                                       || modrm == 8'hF9 || modrm == 8'hFB || modrm == 8'hFE || modrm == 8'hFF))
            form = FORM_ROUTINE;                     // the transcendentals (x87_flows.sv)
        8'hF6, 8'hF7:                                                  // TEST r/m, imm; NOT; NEG; MUL, IMUL, DIV,
          case (reg_field)                                             // IDIV (r16, r32: into eAX and eDX)
            3'd0, 3'd1: if (memory) form = FORM_LOAD_OPERATION;        // (/1: TEST's alias, the model's)
            3'd2, 3'd3: if (memory) form = FORM_READ_MODIFY_WRITE;
            default: form = opcode[0] ? (memory ? FORM_LOAD_OPERATION_POST : FORM_OPERATION_POST)
                                      : (memory ? FORM_LOAD_OPERATION : FORM_OPERATION);
          endcase
        8'hFE, 8'hFF:
          case (reg_field)
            3'd0, 3'd1: if (memory) form = FORM_READ_MODIFY_WRITE;    // INC, DEC r/m
            3'd2: begin                                                // CALL r/m (ESP: its jump would read the moved
              form = memory ? FORM_LOAD_CALL : modrm[2:0] == 3'd4 ? FORM_PRE_CALL : FORM_CALL;   // ESP: a copy first)
              known = opcode[0];
            end
            3'd4: begin if (memory) form = FORM_LOAD_BRANCH; known = opcode[0]; end   // JMP r/m
            3'd3, 3'd5: begin form = FORM_ROUTINE; known = opcode[0] && memory; end   // CALL, JMP m16:32 (#UD in
                                                                                       // a register form)
            3'd6: begin form = memory ? FORM_LOAD_PUSH : FORM_PUSH; known = opcode[0]; end   // PUSH r/m
            default: known = 1'b0;
          endcase
        default: {known, known_opcode} = 2'b00;
      endcase
    if (!known) form = FORM_OPERATION;
  end
  // with 66h: the loads above that merge
  always_comb begin
    form16 = form;
    if (two_byte ? (opcode == 8'hB6 || opcode == 8'hB7) && memory
                 : opcode == 8'h5C || opcode == 8'h8F && !memory && modrm[2:0] == 3'd4)
      form16 = two_byte ? FORM_LOAD_OPERATION : FORM_POP_OPERATION;
  end
endmodule
