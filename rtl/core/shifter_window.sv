// shifter_window: the shifter's first clock (the shifts take 2 EX clocks;
// the book allows 2 for a shift by an immediate, 3 by 1 or CL). From the
// operands (behind EX's bypass): the window the funnel shifts right, its
// amount, and what the second clock needs: where the carry is, OF (from
// the original operand), whether nothing changes. Combinational.
//
// The window: a left shift by n is {a, 0} shifted right by 32 - n; a rotate
// is the operand repeated; RCL and RCR rotate width + 1 bits, {CF, a}, by
// the count modulo width + 1; SHLD and SHRD shift {a, b} (16-bit: a:b:a).
module shifter_window (
  input  logic [31:0] a, b,
  input  logic [4:0]  count,       // masked to 5 bits
  input  logic [3:0]  op,          // 0 ROL 1 ROR 2 RCL 3 RCR 4 SHL 5 SHR 6 SAL 7 SAR 8 SHLD 9 SHRD
  input  logic [1:0]  size,        // 0 byte, 1 word, 2 dword
  input  logic        carry_in,    // CF
  output logic [65:0] window,
  output logic [6:0]  amount,
  output logic [1:0]  carry_from,  // 0 below the result, 1 above it (at the width), 2 ROL's low bit, 3 ROR's top bit
  output logic        overflow,
  output logic        nothing,     // a count of 0, or RCL / RCR by a multiple of width + 1
  output logic        rotate       // a rotate: SF ZF AF PF stay
);
  logic [31:0] a8, a16, a_sized, b_sized;
  logic        sign, next_bit;
  always_comb begin
    case (size)
      2'd0:    begin a_sized = {24'd0, a[7:0]};  b_sized = {24'd0, b[7:0]};  sign = a[7];  next_bit = a[6];  end
      2'd1:    begin a_sized = {16'd0, a[15:0]}; b_sized = {16'd0, b[15:0]}; sign = a[15]; next_bit = a[14]; end
      default: begin a_sized = a;                b_sized = b;                sign = a[31]; next_bit = a[30]; end
    endcase
  end
  assign a8  = {4{a[7:0]}};
  assign a16 = {2{a[15:0]}};

  // RCL / RCR's count modulo width + 1 (a table: 5 bits in)
  logic [4:0] rc_count;
  always_comb
    case (size)
      2'd0:    rc_count = count >= 5'd27 ? count - 5'd27 : count >= 5'd18 ? count - 5'd18 : count >= 5'd9 ? count - 5'd9 : count;
      2'd1:    rc_count = count >= 5'd17 ? count - 5'd17 : count;
      default: rc_count = count;
    endcase

  logic [6:0] from_left;           // 32 - count (the left forms' right shift)
  assign from_left = 7'd32 - {2'd0, count};
  always_comb begin
    window = '0; amount = {2'd0, count}; carry_from = 2'd0;
    case (op)
      4'd0, 4'd1: begin
        window = size == 2'd0 ? {2'b0, a8, a8} : size == 2'd1 ? {2'b0, a16, a16} : {2'b0, a, a};
        if (op == 4'd0) begin amount = from_left; carry_from = 2'd2; end
        else carry_from = 2'd3;
      end
      4'd2, 4'd3: begin                    // {CF, a} twice, width + 1 bits each
        case (size)
          2'd0:    window = {48'd0, carry_in, a[7:0], carry_in, a[7:0]};
          2'd1:    window = {32'd0, carry_in, a[15:0], carry_in, a[15:0]};
          default: window = {carry_in, a, carry_in, a};
        endcase
        if (op == 4'd3) amount = {2'd0, rc_count};
        else amount = (size == 2'd0 ? 7'd9 : size == 2'd1 ? 7'd17 : 7'd33) - {2'd0, rc_count};
        carry_from = 2'd1;
      end
      4'd4, 4'd6: begin window = {2'b0, a_sized, 32'd0}; amount = from_left; carry_from = 2'd1; end
      4'd5:       window = {34'd0, a_sized};
      4'd7:       window = {{34{sign}}, sign ? (a | ~(size == 2'd0 ? 32'hFF : size == 2'd1 ? 32'hFFFF : 32'hFFFF_FFFF)) : a_sized};
      4'd8: begin
        window = size == 2'd1 ? {18'd0, a[15:0], b[15:0], a[15:0]} : {2'b0, a_sized, b_sized};
        amount = from_left; carry_from = 2'd1;
      end
      default:
        window = size == 2'd1 ? {18'd0, a[15:0], b[15:0], a[15:0]} : {2'b0, b_sized, a_sized};
    endcase
  end
  always_comb
    case (op)
      4'd0, 4'd2, 4'd4, 4'd6, 4'd8: overflow = sign ^ next_bit;
      4'd1:    overflow = a[0] ^ sign;
      4'd3:    overflow = carry_in ^ sign;
      4'd5:    overflow = sign;
      4'd9:    overflow = b[0] ^ sign;
      default: overflow = 1'b0;            // SAR
    endcase
  assign rotate  = op <= 4'd3;
  assign nothing = count == 5'd0 || ((op == 4'd2 || op == 4'd3) && rc_count == 5'd0);
endmodule
