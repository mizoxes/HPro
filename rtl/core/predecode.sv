`include "predecode.svh"
// predecode: what one instruction byte would mean in each place of an
// instruction (D23, D35; layout in predecode_pkg): as a one-byte-map opcode,
// as a 0Fh-map opcode, as a ModRM and as a SIB. Every bit is a function of
// the byte alone, so a line is predecoded as it enters the prefetch queue,
// and D1's length logic combines stored counts instead of decoding bytes.
// Combinational.
module predecode (
  input  logic [7:0]      b,
  output logic [`PD_BITS-1:0] bits
);
  `PREDECODE_FIELDS
  logic [7:0] imm32, imm16, x_imm32, x_imm16;   // byte counts (binary, to one-hot below)
  logic [2:0] lo;
  logic [4:0] hi;
  assign lo = b[2:0];
  assign hi = b[7:3];
  logic prefix, escape, modrm, x_modrm, x_register_only;
  always_comb begin
    prefix = b == 8'h26 || b == 8'h2E || b == 8'h36 || b == 8'h3E || b == 8'h64 || b == 8'h65
          || b == 8'h66 || b == 8'hF0 || b == 8'hF2 || b == 8'hF3;
    escape = b == 8'h0F;
    modrm  = (b < 8'h40 && lo < 3'd4) || b == 8'h62 || b == 8'h63 || b == 8'h69 || b == 8'h6B
          || hi == 5'b10000 || hi == 5'b10001                         // 80-8F
          || b == 8'hC0 || b == 8'hC1 || (b >= 8'hC4 && b <= 8'hC7)
          || (b >= 8'hD0 && b <= 8'hD3) || hi == 5'b11011              // D8-DF
          || b == 8'hF6 || b == 8'hF7 || b == 8'hFE || b == 8'hFF;
    // the one-byte map's immediate: 8-bit, 16-bit, ENTER's 3, the operand size, a far pointer, moffs
    imm32 = 8'd0; imm16 = 8'd0;
    if ((b < 8'h40 && lo == 3'd4) || b == 8'h6A || b == 8'h6B || b == 8'h80 || b == 8'h82 || b == 8'h83
        || b == 8'hA8 || hi == 5'b10110 || b == 8'hC0 || b == 8'hC1 || b == 8'hC6 || b == 8'hCD
        || b == 8'hD4 || b == 8'hD5 || (b >= 8'hE4 && b <= 8'hE7)
        || hi == 5'b01110 || hi == 5'b01111 || (b >= 8'hE0 && b <= 8'hE3) || b == 8'hEB)
      begin imm32 = 8'd1; imm16 = 8'd1; end                              // imm8, rel8
    if (b == 8'hC2 || b == 8'hCA) begin imm32 = 8'd2; imm16 = 8'd2; end  // imm16
    if (b == 8'hC8)               begin imm32 = 8'd3; imm16 = 8'd3; end  // ENTER imm16, imm8
    if ((b < 8'h40 && lo == 3'd5) || b == 8'h68 || b == 8'h69 || b == 8'h81 || b == 8'hA9
        || hi == 5'b10111 || b == 8'hC7 || b == 8'hE8 || b == 8'hE9)
      begin imm32 = 8'd4; imm16 = 8'd2; end                              // the operand size
    if (b == 8'h9A || b == 8'hEA) begin imm32 = 8'd6; imm16 = 8'd4; end  // a far pointer
    if (b >= 8'hA0 && b <= 8'hA3) begin imm32 = 8'd4; imm16 = 8'd4; end  // moffs: a 4-byte address
    if (b == 8'hF6)               begin imm32 = 8'd1; imm16 = 8'd1; end  // TEST r/m8, imm8 (when reg < 2: GROUP3)
    if (b == 8'hF7)               begin imm32 = 8'd4; imm16 = 8'd2; end  // TEST r/m, imm (when reg < 2)
    // the 0Fh map
    x_modrm = b <= 8'h03 || (b >= 8'h20 && b <= 8'h23) || b == 8'h24 || b == 8'h26 || b[7:4] == 4'h9 || b == 8'hA3 || b == 8'hA4
           || b == 8'hA5 || (b >= 8'hAB && b <= 8'hAD) || (b >= 8'hAF && b <= 8'hB7)
           || (b >= 8'hBA && b <= 8'hC1);
    x_register_only = (b >= 8'h20 && b <= 8'h23) || b == 8'h24 || b == 8'h26;   // MOV CRn, DRn, TRn
    x_imm32 = 8'd0; x_imm16 = 8'd0;
    if (b == 8'hA4 || b == 8'hAC || b == 8'hBA) begin x_imm32 = 8'd1; x_imm16 = 8'd1; end
    if (b[7:4] == 4'h8)                          begin x_imm32 = 8'd4; x_imm16 = 8'd2; end   // Jcc rel
  end
  // as a ModRM: its bytes with a SIB and a displacement (a SIB of base 5 with
  // mod 0 adds a disp32, known only from the SIB: SIB_MOD0)
  logic sib, d8, d32;
  assign sib = b[7:6] != 2'd3 && b[2:0] == 3'd4;
  assign d8  = b[7:6] == 2'd1;
  assign d32 = b[7:6] == 2'd2 || (b[7:6] == 2'd0 && b[2:0] == 3'd5);
  logic [7:0] ms;
  assign ms = 8'd1 + (sib ? 8'd1 : 8'd0) + (d8 ? 8'd1 : 8'd0) + (d32 ? 8'd4 : 8'd0);

  always_comb begin
    bits = '0;
    bits[PREFIX] = prefix;
    bits[ESCAPE] = escape;
    bits[MODRM] = modrm;
    bits[GROUP3] = b == 8'hF6 || b == 8'hF7;
    bits[IMM32 + 0] = imm32 == 8'd0; bits[IMM32 + 1] = imm32 == 8'd1; bits[IMM32 + 2] = imm32 == 8'd2;
    bits[IMM32 + 3] = imm32 == 8'd3; bits[IMM32 + 4] = imm32 == 8'd4; bits[IMM32 + 5] = imm32 == 8'd6;
    bits[IMM16 + 0] = imm16 == 8'd0; bits[IMM16 + 1] = imm16 == 8'd1; bits[IMM16 + 2] = imm16 == 8'd2;
    bits[IMM16 + 3] = imm16 == 8'd3; bits[IMM16 + 4] = imm16 == 8'd4; bits[IMM16 + 5] = imm16 == 8'd6;
    bits[X_MODRM] = x_modrm;
    bits[X_REGISTER_ONLY] = x_register_only;
    bits[XIMM32 + 0] = x_imm32 == 8'd0; bits[XIMM32 + 1] = x_imm32 == 8'd1; bits[XIMM32 + 2] = x_imm32 == 8'd4;
    bits[XIMM16 + 0] = x_imm16 == 8'd0; bits[XIMM16 + 1] = x_imm16 == 8'd1; bits[XIMM16 + 2] = x_imm16 == 8'd2;
    bits[MS + 0] = ms == 8'd1; bits[MS + 1] = ms == 8'd2; bits[MS + 2] = ms == 8'd3;
    bits[MS + 3] = ms == 8'd5; bits[MS + 4] = ms == 8'd6;
    bits[SIB_MOD0] = sib && b[7:6] == 2'd0;
    bits[M_REG_BELOW_2] = b[5:4] == 2'd0;
    bits[S_BASE5] = b[2:0] == 3'd5;
  end
endmodule
