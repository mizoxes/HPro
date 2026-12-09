`include "predecode.svh"
// instruction_length (HSoC's, D20): an instruction's length from the predecode bits of
// the four bytes at the queue's head (D1; D32, D35). Two readings in
// parallel, the one-byte map's (opcode at byte 0, ModRM at 1, SIB at 2) and
// the 0Fh map's (at 1, 2, 3), each one convolution of two one-hot counts
// stored by predecode: the ModRM part's bytes x the immediate's bytes (its
// count chosen by 66h), plus the opcode's 1 or 2. The escape bit chooses
// between the finished lengths last. A prefix is length 1 (its own D1
// clock, as on the i486). Combinational; the length is one-hot, [12:1].
module instruction_length (
  input  logic [`PD_BITS-1:0] byte0, byte1, byte2, byte3,
  input  logic            opsize16,    // a 66h prefix ahead (D1's prefix flop)
  output logic            prefix,      // byte 0 is a prefix: length 1
  output logic [12:1]     length       // one-hot
);
  `PREDECODE_FIELDS
  assign prefix = byte0[PREFIX];
  // the counts' values: immediate index j is j bytes but 5 is 6; ModRM index
  // i is i bytes but 4 and 5 are 5 and 6 (0: no ModRM)

  logic [12:1] reading [2];
  genvar r;                                // (Quartus Standard: genvars declared apart, inside generate)
  generate
  for (r = 0; r < 2; r++) begin : g_reading
    logic [BITS-1:0] op, modrm, sib;
    if (r == 0) begin : g_one
      assign op = byte0; assign modrm = byte1; assign sib = byte2;
    end else begin : g_two
      assign op = byte1; assign modrm = byte2; assign sib = byte3;
    end
    // the immediate's bytes, one-hot over IMM_VALUES
    logic [5:0] immediate;
    if (r == 0) begin : g_imm_one
      logic [5:0] count;
      assign count = opsize16 ? op[IMM16 +: 6] : op[IMM32 +: 6];
      // F6 / F7: the immediate only for TEST (ModRM.reg < 2)
      assign immediate = (op[GROUP3] && !modrm[M_REG_BELOW_2]) ? 6'b000001 : count;
    end else begin : g_imm_two
      // {0, 1, 4} for 32-bit operands, {0, 1, 2} for 16-bit
      assign immediate = opsize16 ? {3'b000, op[XIMM16 +: 3]} : {1'b0, op[XIMM32 + 2], 2'b00, op[XIMM32 +: 2]};
    end
    // the ModRM part's bytes, one-hot over MS_VALUES: a SIB of base 5 with mod 0 makes 2 into 6
    logic has_modrm, register_only, base5;
    assign has_modrm     = r == 0 ? op[MODRM] : op[X_MODRM];
    assign register_only = r == 1 && op[X_REGISTER_ONLY];
    assign base5         = modrm[SIB_MOD0] && sib[S_BASE5];
    logic [5:0] ms;
    assign ms[0] = !has_modrm;
    assign ms[1] = has_modrm && (register_only || modrm[MS + 0]);
    assign ms[2] = has_modrm && !register_only && modrm[MS + 1] && !base5;
    assign ms[3] = has_modrm && !register_only && modrm[MS + 2];
    assign ms[4] = has_modrm && !register_only && modrm[MS + 3];
    assign ms[5] = has_modrm && !register_only && (modrm[MS + 4] || base5);
    // the convolution
    always_comb begin
      reading[r] = '0;
      for (int i = 0; i < 6; i++)
        for (int j = 0; j < 6; j++)
          if ((r + 1) + (i < 4 ? i : i + 1) + (j < 5 ? j : 6) <= 12)
            reading[r][(r + 1) + (i < 4 ? i : i + 1) + (j < 5 ? j : 6)] =
              reading[r][(r + 1) + (i < 4 ? i : i + 1) + (j < 5 ? j : 6)] | (ms[i] && immediate[j]);
    end
  end
  endgenerate
  assign length = prefix ? 12'd1 : byte0[ESCAPE] ? reading[1] : reading[0];
endmodule
