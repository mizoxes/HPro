// divider: DIV and IDIV (port 1's, spec §4), radix 2: one quotient bit a
// clock, as HSoC's muldiv, from registers. A divide starts from port 1's
// execute stage:
//   setup    the dividend's and the divisor's magnitudes, at the size;
//   iterate  n clocks for n quotient bits (8, 16, 32): the partial
//            remainder, with the dividend's next bit, less the divisor;
//   final    the signs: the quotient negative when the operands' differ,
//            the remainder the dividend's; each merged into its register's
//            old value. The quotient goes to the write stage next clock.
// So a divide takes n + 3 clocks to its write stage (11, 19, 35: the
// Pentium Pro's 19, 23, 39). It wakes the quotient's consumers three clocks
// before (wake), and tells the queue its write stage six clocks ahead, when
// a multiply granted would want it (writes_in_6). The remainder (DIV r16,
// r32: eDX) stays here until the remainder micro-op takes it, in its own
// execute stage; until then the divider is busy. A divisor of 0, or a
// quotient that overflows its size (the model's: IDIV's in its signed
// range), is #DE (`overflows`, with the quotient): the dividend's high half
// no smaller than the divisor, found at setup, or IDIV's quotient past its
// sign, found at the end.
module divider
  import hpro_pkg::*;
(
  input  logic        clk,
  input  logic        reset,
  input  logic        flush,
  // a divide in port 1's execute stage: its operands at the size; EDX:EAX's old values, the merge bases
  input  logic        start,
  input  tag_t        start_tag,
  input  logic        start_signed,
  input  logic [1:0]  start_size,
  input  logic [31:0] dividend_high,           // EDX (DIV r16, r32)
  input  logic [31:0] dividend_low,            // EAX
  input  logic [31:0] divisor,
  input  logic        take_remainder,          // the remainder micro-op is in port 1's execute stage
  output logic        busy,                    // a divide is under way, or its remainder not taken
  output logic        wake,                    // the quotient three clocks from its write stage
  output logic        writes_in_6,             // ... six clocks
  output tag_t        tag,
  output logic        finishing,               // the quotient is in the write stage next clock
  output logic [31:0] quotient,                // (while finishing) merged into eAX
  output logic        overflows,               // ... #DE instead
  output logic [31:0] remainder                // merged into eDX (r16, r32), held until taken
);
  typedef enum logic [2:0] {IDLE, SETUP, ITERATE, FINAL, HOLD} phase_t;
  phase_t      phase;
  logic        is_signed;
  logic [1:0]  size;
  logic [31:0] high, low, divisor_q;           // the operands as captured
  logic [31:0] partial, bits, magnitude, quotient_bits;   // the partial remainder; the dividend's bits to come
                                                          // (from bit 31); the divisor's magnitude
  logic        negative_quotient, negative_remainder;
  logic [5:0]  steps;                          // the iterations left, this one included
  logic        too_high;                       // the dividend's high half no smaller than the divisor (or it 0)

  // setup: the operands' magnitudes at the size
  logic [63:0] dividend, dividend_magnitude;
  logic [31:0] divisor_sized;
  logic        dividend_negative, divisor_negative;
  always_comb begin
    case (size)
      2'd0:    dividend = is_signed ? 64'($signed(low[15:0])) : {48'd0, low[15:0]};
      2'd1:    dividend = is_signed ? 64'($signed({high[15:0], low[15:0]})) : {32'd0, high[15:0], low[15:0]};
      default: dividend = {high, low};
    endcase
    case (size)
      2'd0:    divisor_sized = is_signed ? 32'($signed(divisor_q[7:0])) : {24'd0, divisor_q[7:0]};
      2'd1:    divisor_sized = is_signed ? 32'($signed(divisor_q[15:0])) : {16'd0, divisor_q[15:0]};
      default: divisor_sized = divisor_q;
    endcase
    dividend_negative = is_signed && dividend[63];
    divisor_negative = is_signed && divisor_sized[31];
    dividend_magnitude = dividend_negative ? -dividend : dividend;
  end
  logic [31:0] divisor_magnitude, dividend_high_half;
  assign divisor_magnitude = divisor_negative ? -divisor_sized : divisor_sized;
  assign dividend_high_half = size == 2'd0 ? {24'd0, dividend_magnitude[15:8]}
                            : size == 2'd1 ? {16'd0, dividend_magnitude[31:16]} : dividend_magnitude[63:32];

  // an iteration: the partial remainder and the next bit, less the divisor when it is no smaller
  logic [32:0] trial;
  logic [33:0] difference;
  logic        take;
  assign trial = {partial, bits[31]};
  assign difference = {1'b0, trial} - {2'b0, magnitude};
  assign take = !difference[33];

  // final: the signs, the merges
  logic [31:0] quotient_signed, remainder_signed, remainder_merged;
  always_comb begin
    quotient_signed = negative_quotient ? -quotient_bits : quotient_bits;
    remainder_signed = negative_remainder ? -partial : partial;
    case (size)
      2'd0:    quotient = {low[31:16], remainder_signed[7:0], quotient_signed[7:0]};   // AX: AH the remainder
      2'd1:    quotient = {low[31:16], quotient_signed[15:0]};
      default: quotient = quotient_signed;
    endcase
    remainder_merged = size == 2'd1 ? {high[31:16], remainder_signed[15:0]} : remainder_signed;
  end
  // IDIV's quotient past its sign: above 2^(n-1) - 1, or (negative) above 2^(n-1) in magnitude
  logic past_sign;
  always_comb
    case (size)
      2'd0:    past_sign = quotient_bits[7] && (!negative_quotient || quotient_bits[6:0] != '0);
      2'd1:    past_sign = quotient_bits[15] && (!negative_quotient || quotient_bits[14:0] != '0);
      default: past_sign = quotient_bits[31] && (!negative_quotient || quotient_bits[30:0] != '0);
    endcase
  assign overflows = too_high || is_signed && past_sign;

  always_ff @(posedge clk) begin
    case (phase)
      SETUP: begin
        case (size)
          2'd0:    begin partial <= {24'd0, dividend_magnitude[15:8]}; bits <= {dividend_magnitude[7:0], 24'd0};
                         steps <= 6'd8; end
          2'd1:    begin partial <= {16'd0, dividend_magnitude[31:16]}; bits <= {dividend_magnitude[15:0], 16'd0};
                         steps <= 6'd16; end
          default: begin partial <= dividend_magnitude[63:32]; bits <= dividend_magnitude[31:0]; steps <= 6'd32; end
        endcase
        magnitude <= divisor_magnitude;
        too_high <= dividend_high_half >= divisor_magnitude;
        negative_quotient <= dividend_negative != divisor_negative;
        negative_remainder <= dividend_negative;
        phase <= ITERATE;
      end
      ITERATE: begin
        partial <= take ? difference[31:0] : trial[31:0];
        bits <= bits << 1;
        quotient_bits <= {quotient_bits[30:0], take};
        steps <= steps - 6'd1;
        if (steps == 6'd1) phase <= FINAL;
      end
      FINAL: begin
        remainder <= remainder_merged;
        phase <= size == 2'd0 ? IDLE : HOLD;
      end
      HOLD: if (take_remainder) phase <= IDLE;
      default: ;
    endcase
    if (start) begin
      phase <= SETUP;
      tag <= start_tag;
      is_signed <= start_signed;
      size <= start_size;
      high <= dividend_high;
      low <= dividend_low;
      divisor_q <= divisor;
    end
    wake <= phase == ITERATE && steps == 6'd3;
    writes_in_6 <= phase == ITERATE && steps == 6'd6;
    if (reset || flush) begin
      phase <= IDLE;
      wake <= 1'b0;
      writes_in_6 <= 1'b0;
    end
  end
  assign busy = phase != IDLE;
  assign finishing = phase == FINAL;
endmodule
