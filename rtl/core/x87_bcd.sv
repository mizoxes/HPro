// x87_bcd: the x87's packed BCD conversions (step4_plan.md M5d2c), as the
// host's x87 does (its flags and C1; x87_bcd.cpp checks them against it).
// The m80's ten bytes travel as a register-format value's bits: digits 15
// to 0 the significand, digits 17 and 16 the exponent's low byte, the sign
// its sign. The operation (x87_bcd_operation_t):
//   load    FBLD: the digits, a's significand and b's exponent byte (FLD
//           m80's two loads), into a binary integer, three a clock (the
//           integer × 1000 and the next three's value: a digit A to F
//           counts its value, as the host's), then normalized; exact, no
//           flags; b's sign;
//   store   FBSTP: a rounded to an integer by RC (x87_store_integer.sv:
//           PE, C1), then into 18 digits by the double dabble, two bits a
//           clock (a digit of 5 or more gains 3 before each shift); the
//           BCD indefinite (the register indefinite's bits) and IE alone
//           for a NaN, an infinity, an unsupported value or an integer
//           past 10^18 - 1.
// One micro-op at a time, started in the x87 port's first execute stage, as
// the divider (one of them at a time: the port's iterative micro-op): its
// operands taken, then two setup clocks (FBSTP's integer rounded, then
// whether it fits), its steps (FBLD's 6, FBSTP's 30, an invalid FBSTP's too: the count
// is known at the start), then the result; the write claimed seven clocks
// ahead (`claim`), the consumers woken three ahead (`waking`).
module x87_bcd
  import hpro_pkg::*;
(
  input  logic               clk,
  input  logic               reset,
  input  logic               flush,               // the micro-op dropped
  input  logic               start,               // its operands now
  input  x87_value_t         a,
  input  x87_value_t         b,                   // (FBLD's sign and digits 17, 16)
  input  x87_bcd_operation_t operation,
  input  logic [1:0]         rounding,            // the control word's RC (FBSTP's)
  output logic               busy,                // a micro-op started now would come before this one finished
  output logic               claim,               // it writes seven clocks from now
  output logic               waking,              // ... three
  output logic               finishing,           // its result now (the write next clock)
  output x87_value_t         result,
  output x87_raised_t        raised
);
  localparam logic [63:0] LARGEST = 64'd999_999_999_999_999_999;   // eighteen digits' largest

  // ---- the start: the operands taken; the setup's first clock: FBSTP's integer rounded; its second: the
  // integer's magnitude, and whether it fits ----
  x87_value_t  a_q, b_q;
  logic        storing;                    // FBSTP (else FBLD)
  logic [1:0]  rounding_q;
  logic [5:0]  steps;
  logic [63:0] stored, stored_q, magnitude;
  x87_raised_t integer_raised, integer_raised_q;
  assign steps = storing ? 6'd30 : 6'd6;
  x87_store_integer u_integer (.value(a_q), .size(2'd3), .rounding(rounding_q), .stored, .raised(integer_raised));
  assign magnitude = a_q.sign ? -stored_q : stored_q;

  typedef struct packed {
    logic        sign;
    logic        invalid;                  // FBSTP's IE: the indefinite
    x87_raised_t raised;                   // ... its PE and C1
  } started_t;
  started_t started, s;
  always_comb begin
    started.sign = storing ? a_q.sign : b_q.sign;
    started.invalid = storing && (integer_raised_q.exceptions[X87_IE] || magnitude > LARGEST);
    started.raised = '0;
    if (started.invalid) started.raised.exceptions[X87_IE] = 1'b1;
    else if (storing) begin
      started.raised.exceptions[X87_PE] = integer_raised_q.exceptions[X87_PE];
      started.raised.round_up = integer_raised_q.round_up;
    end
  end

  // ---- the state: the clocks to the write; FBLD's digits still to come and its integer; FBSTP's bits still
  // to come and its digits ----
  logic        running;
  logic [1:0]  setting_up;                 // the setup's clocks to come (2 in its first)
  logic [6:0]  to_write;                   // clocks to the write (the setup's first: its steps + 4)
  logic [71:0] digits;                     // FBLD's from the top; FBSTP's so far
  logic [63:0] binary;                     // FBLD's integer so far; FBSTP's bits from the top (its 60)
  assign busy = running && to_write > 7'd2;   // (its grant two clocks before its start)
  logic       claimed;
  assign claim = claimed;
  // the claim from a flop (the x87 queue's grant reads it early): to_write 7 from next clock
  // (a start's count is past 7)
  always_ff @(posedge clk) claimed <= !(reset || flush) && !start && running && to_write == 7'd8;
  assign waking = running && to_write == 7'd3;
  assign finishing = running && to_write == 7'd1;
  logic stepping;
  assign stepping = running && setting_up == 2'd0 && to_write >= 7'd3 && to_write <= 7'(steps) + 7'd2;

  // a step: FBLD's integer × 1000 and its next three digits; FBSTP's digits dabbled and shifted, twice
  function automatic logic [71:0] dabbled(input logic [71:0] bcd, input logic bit_in);
    for (int d = 0; d < 18; d++) if (bcd[d * 4 +: 4] >= 4'd5) bcd[d * 4 +: 4] = bcd[d * 4 +: 4] + 4'd3;
    dabbled = {bcd[70:0], bit_in};
  endfunction
  logic [63:0] loaded;
  logic [71:0] converted;
  assign loaded = (binary << 10) - (binary << 4) - (binary << 3)
                + 64'(digits[71:68]) * 64'd100 + 64'(digits[67:64]) * 64'd10 + 64'(digits[63:60]);
  assign converted = dabbled(dabbled(digits, binary[59]), binary[58]);

  always_ff @(posedge clk) begin
    if (reset || flush) begin
      running <= 1'b0;
      setting_up <= 2'd0;
    end else if (start) begin
      running <= 1'b1;
      setting_up <= 2'd2;
      to_write <= 7'(operation == BCD_STORE ? 6'd30 : 6'd6) + 7'd4;
    end else if (running) begin
      if (setting_up != 2'd0) setting_up <= setting_up - 2'd1;
      to_write <= to_write - 7'd1;
      if (finishing) running <= 1'b0;
    end
    if (start) begin
      a_q <= a;
      b_q <= b;
      storing <= operation == BCD_STORE;
      rounding_q <= rounding;
    end
    if (running && setting_up == 2'd2) begin
      stored_q <= stored;
      integer_raised_q <= integer_raised;
    end
    if (running && setting_up == 2'd1) begin
      s <= started;
      digits <= storing ? '0 : {b_q.exponent[7:0], a_q.significand};
      binary <= storing ? magnitude : '0;
    end
    if (stepping)
      if (storing) begin
        digits <= converted;
        binary <= binary << 2;
      end else begin
        digits <= digits << 12;
        binary <= loaded;
      end
  end

  // ---- the result: FBLD's integer normalized; FBSTP's digits ----
  always_comb begin
    logic [5:0] zeros;
    zeros = 6'd63;
    for (int i = 0; i < 64; i++) if (binary[i]) zeros = 6'(63 - i);
    raised = s.raised;
    if (storing) result = s.invalid ? X87_INDEFINITE : '{s.sign, {7'd0, digits[71:64]}, digits[63:0]};
    else if (binary == '0) result = '{s.sign, 15'd0, 64'd0};
    else result = '{s.sign, 15'd16383 + 15'd63 - 15'(zeros), binary << zeros};
  end
endmodule
