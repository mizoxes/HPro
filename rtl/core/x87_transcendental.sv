// x87_transcendental: the x87's transcendental functions (step4_plan.md
// M5d3), within an ulp of the host's x87 (D78; x87_transcendental.cpp checks
// it against the host): the result rounded once at 64 bits by RC whatever
// PC, its bits below taken as never all 0 (PE; C1 its round-up, but for
// FSINCOS's sine: the host's C1 is its cosine's). The operation
// (x87_transcendental_operation_t):
//   sine, cosine   of x: x = q P + r, P the x87's pi/2 truncated to 66
//                  bits, q to nearest (exactly: q from x times 1/P
//                  truncated is x/P's floor or one less, r = x - q P and
//                  one step down corrects it; |x| below P/2 is r
//                  itself); then sin r or cos r by q's
//                  quadrant and r's sign: of a = |r|, k = a rounded to
//                  2^-9, t = a - k/512, u = t^2,
//                    sin a = S + X + X u q_s + S u q_c
//                    cos a = C + C u q_c - Y - Y u q_s
//                  (S, C: sin and cos of k/512, x87_tables.svh; X = C t,
//                  Y = S t, q_s = -1/6 + u/120, q_c = -1/2 + u/24), in fixed
//                  point with its lsb 2^-82; at k = 0 t's significand in
//                  t's place (S 0, C 1), sin a scaled by t's exponent.
//                  |x| >= 2^63: `unchanged`, C2 (the instruction keeps its
//                  registers).
//   tangent        of x (FPTAN's), reduced as they are: N / D, N and D
//                  sin a and cos a (q odd: cos a and sin a), each
//                  normalized to [1, 2); 1/D's seed from the table
//                  (RECIPROCAL_TABLE, by D's 11 bits after its top), then
//                  Goldschmidt's steps, N and D times 2 - D (D to 1, N to
//                  N / D), the seed's error 2^-11.4 squared three times.
// Its specials: an unsupported encoding or an infinity raises IE (the
// indefinite), an SNaN IE (quieted), a QNaN is the result; zero is its own
// sine and tangent, its cosine 1; a denormal raises DE, its sine and tangent
// itself with UE and PE
// (UE unmasked: normalized, its exponent moved by 24576, as the units'
// wrapped results; a pseudo-denormal at exponent 1, PE alone), its cosine 1
// with PE.
// One micro-op at a time, as the divider (the x87 port's iterative slot):
// started in the port's first execute stage, the result after a fixed 23
// clocks (a tangent's 41, a special's 7), its write claimed seven clocks ahead
// (`claim`), its consumers woken three ahead (`waking`). Each multiply is
// pipelined (MULTIPLY_STAGES registers after the product, for the DSPs);
// one bank of six serves the series' three steps and the tangent's four:
//   0         unpack; the specials; x times 1/P begun
//   M         q, x times 1/P truncated
//   M+1       q P begun
//   2M+1      r = x - q P, corrected; the quadrant
//   2M+2      a's fixed point and its significand
//   2M+3      k, t, S, C
//   E1        u = t t, X = C lead, Y = S lead              (E1 = 2M+4)
//   E2        X u, Y u, S u, C u, u/120, u/24             (E2 = E1+M+1)
//   E2+M      q_s, q_c
//   E3        X u q_s, Y u q_s, S u q_c, C u q_c          (E3 = E2+M+1)
//   E3+M      the sums: sin a, cos a
//   E3+M+1    the function's by the quadrant, normalized (the tangent's
//             N and D)
//   E3+M+2    rounded: finishing (the tangent's 1/D seeded)
//   G0        N R, D R                                    (G0 = E3+M+3)
//   G1 to G3  N F, D F, F = 2 - D (G3: N's alone)         (each M+1 on)
//   G3+M+1    the quotient normalized
//   G3+M+2    rounded: the tangent's finishing
module x87_transcendental
  import hpro_pkg::*;
#(
  parameter int MULTIPLY_STAGES = 3
) (
  input  logic                          clk,
  input  logic                          reset,
  input  logic                          flush,      // the micro-op dropped
  input  logic                          start,      // its operand now
  input  x87_value_t                    a,
  input  x87_transcendental_operation_t operation,
  input  logic [1:0]                    rounding,   // the control word's RC
  input  logic                          underflow_masked,   // ... UM
  output logic                          busy,       // a micro-op started now would come before this one finished
  output logic                          claim,      // it writes seven clocks from now
  output logic                          waking,     // ... three
  output logic                          finishing,  // its result now (the write next clock)
  output x87_value_t                    result,
  output x87_raised_t                   raised
);
  `include "x87_tables.svh"
  localparam int M = MULTIPLY_STAGES;
  localparam int REDUCED = 2 * M + 1, ALIGNED = 2 * M + 2, POINTED = 2 * M + 3;
  localparam int E1 = 2 * M + 4, E2 = E1 + M + 1, E3 = E2 + M + 1;
  localparam int SUMMED = E3 + M, NORMALIZED = SUMMED + 1, FINISHING = NORMALIZED + 1;
  localparam int SEEDED = NORMALIZED + 1, G0 = SEEDED + 1, G1 = G0 + M + 1, G2 = G1 + M + 1, G3 = G2 + M + 1;
  localparam int QUOTIENT_NORMALIZED = G3 + M + 1, TANGENT_FINISHING = QUOTIENT_NORMALIZED + 1;
  localparam int LEAST = 7;                          // a special's clocks to finishing
  typedef logic signed [83:0] fixed_t;               // a fixed-point value, its lsb 2^-82
  localparam fixed_t ONE = fixed_t'(1) <<< 82;

  // ---- the start: the operand's class, the specials ----
  logic integer_bit, top, ones, zero, denormal, infinity, nan, unsupported;
  assign integer_bit = a.significand[63];
  assign top = a.exponent == 15'h7FFF;
  assign ones = a.significand[62:0] != '0;
  assign zero = a.exponent == '0 && a.significand == '0;
  assign denormal = a.exponent == '0 && a.significand != '0;   // (a pseudo-denormal too: its integer bit 1)
  assign infinity = top && integer_bit && !ones;
  assign nan = top && integer_bit && ones;
  assign unsupported = !integer_bit && a.exponent != '0;
  logic signed [17:0] exponent;                      // a's, unbiased
  assign exponent = 18'(a.exponent) - 18'sd16383;
  logic        sine, tangent;                        // the sine or the tangent (else the cosine); the tangent
  logic        special, out_of_range;
  x87_value_t  special_result;
  x87_raised_t special_raised;
  assign sine = operation != TRANSCENDENTAL_COSINE;     // (its specials the tangent's too)
  assign tangent = operation == TRANSCENDENTAL_TANGENT;
  assign out_of_range = !top && !denormal && !zero && exponent >= 18'sd63;
  logic [5:0] zeros;                                 // a denormal's leading zeros
  always_comb begin
    zeros = '0;
    for (int b = 0; b < 64; b++) if (a.significand[b]) zeros = 6'(63 - b);
  end
  always_comb begin
    special = 1'b1;
    special_raised = '0;
    special_result = a;
    if (unsupported || infinity) begin
      special_raised.exceptions[X87_IE] = 1'b1;
      special_result = X87_INDEFINITE;
    end else if (nan) begin
      special_raised.exceptions[X87_IE] = !a.significand[62];
      special_result.significand[62] = 1'b1;
    end else if (zero) begin
      if (!sine) special_result = '{1'b0, 15'h3FFF, 64'h8000_0000_0000_0000};
    end else if (denormal) begin
      special_raised.exceptions[X87_DE] = 1'b1;
      special_raised.exceptions[X87_PE] = 1'b1;
      if (!sine) special_result = '{1'b0, 15'h3FFF, 64'h8000_0000_0000_0000};
      else if (integer_bit) special_result.exponent = 15'd1;
      else begin
        special_raised.exceptions[X87_UE] = 1'b1;
        if (!underflow_masked) special_result = '{a.sign, 15'd24577 - 15'(zeros), a.significand << zeros};
      end
    end else if (out_of_range) begin
      special_raised.unchanged = 1'b1;
      special_raised.condition[2] = 1'b1;                       // C2 ({C3, C2, C1, C0})
    end else special = 1'b0;
  end

  // ---- the state ----
  logic       running;
  logic [5:0] elapsed;                               // clocks since the start
  logic [5:0] to_write;                              // clocks to the write
  assign busy = running && to_write > 6'd2;          // (its grant two clocks before its start)
  assign claim = running && to_write == 6'd7;
  assign waking = running && to_write == 6'd3;
  assign finishing = running && to_write == 6'd1;
  typedef struct packed {
    logic        sine, tangent, sign, special;
    logic        reports;                            // its round-up raised (C1)
    x87_value_t  special_result;
    x87_raised_t special_raised;
    logic [1:0]  rounding;
    logic [63:0] significand;
    logic signed [17:0] exponent;
  } started_t;
  started_t s;
  always_ff @(posedge clk) begin
    if (reset || flush) running <= 1'b0;
    else if (start) begin
      running <= 1'b1;
      elapsed <= 6'd1;
      to_write <= special ? 6'(LEAST) : tangent ? 6'(TANGENT_FINISHING) : 6'(FINISHING);
      s <= '{sine, tangent, a.sign, special, operation != TRANSCENDENTAL_SINCOS_SINE, special_result, special_raised,
             rounding, a.significand, exponent};
    end else if (running) begin
      elapsed <= elapsed + 6'd1;
      to_write <= to_write - 6'd1;
      if (finishing) running <= 1'b0;
    end
  end

  // ---- the reduction: |x| = q P + r ----
  // q from |x| times 1/P (its 72 bits, truncated: x m 2^(e-63), the product's lsb 2^(e-135)), truncated: below
  // 2^63 the product is short of x/P by under 2^-9, so q is x/P's floor or one less; then r = |x| - q P in fixed
  // point (its lsb 2^-65: |x| from P/2 on has none below it, nor P), in [0, P (1 + 2^-9)), and one step down to
  // |r| <= P/2
  logic [135:0] x_by_reciprocal;
  x87_fixed_multiply #(.A_BITS(64), .B_BITS(72), .STAGES(M)) u_quotient (.clk, .a(a.significand),
    .b(HALF_PI_RECIPROCAL), .product(x_by_reciprocal));
  logic [63:0] q_estimate;
  logic [7:0]  quotient_shift;                       // 135 - e: the product's bits below the binary point
  assign quotient_shift = 8'(18'sd135 - s.exponent);
  assign q_estimate = s.exponent < -18'sd1 ? '0 : 64'(x_by_reciprocal >> quotient_shift);
  logic [63:0]  q;
  logic [129:0] q_by_half_pi;
  always_ff @(posedge clk) if (elapsed == 6'(M)) q <= q_estimate;
  x87_fixed_multiply #(.A_BITS(64), .B_BITS(66), .STAGES(M)) u_product (.clk, .a(q), .b(HALF_PI),
    .product(q_by_half_pi));
  localparam logic signed [130:0] P = 131'(HALF_PI);
  logic signed [130:0] x_fixed, remainder, corrected;
  logic [1:0]          corrected_quadrant, quadrant;   // q's low bits, corrected; kept
  logic                reduced;                      // q not 0: a is r (else |x| itself)
  always_comb begin
    x_fixed = 131'(s.significand) <<< (s.exponent + 18'sd2);   // (|x| m 2^(e-63), its lsb 2^-65; e from -1)
    remainder = x_fixed - 131'(q_by_half_pi);
    corrected = remainder;
    corrected_quadrant = q[1:0];
    if (2 * remainder > P) begin
      corrected = remainder - P;
      corrected_quadrant = q[1:0] + 2'd1;
    end
  end
  logic        r_negative;
  logic [65:0] r_magnitude;                          // |r|, its lsb 2^-65
  always_ff @(posedge clk)
    if (elapsed == 6'(REDUCED)) begin
      reduced <= s.exponent >= -18'sd1 && (q != '0 || corrected != remainder);
      r_negative <= corrected < 0;
      r_magnitude <= 66'(corrected < 0 ? -corrected : corrected);
      quadrant <= s.exponent >= -18'sd1 ? corrected_quadrant : 2'd0;
    end

  // ---- a: its fixed point (|r|'s, exact; |x|'s truncated), its significand normalized in [1, 2), its exponent
  fixed_t             a_fixed, a_lead;
  logic signed [17:0] a_exponent;
  always_ff @(posedge clk)
    if (elapsed == 6'(ALIGNED)) begin
      if (reduced) begin
        automatic int point = 0;
        for (int i = 0; i < 66; i++) if (r_magnitude[i]) point = i;   // r's top bit, 2^(point - 65)
        a_fixed <= fixed_t'(r_magnitude) <<< 17;
        a_lead <= fixed_t'(r_magnitude) <<< (82 - point);
        a_exponent <= 18'(point) - 18'sd65;
      end else begin
        a_fixed <= s.exponent + 18'sd19 >= 18'sd0 ? fixed_t'(s.significand) <<< (s.exponent + 18'sd19)
                                                  : fixed_t'(s.significand) >>> (-18'sd19 - s.exponent);
        a_lead <= fixed_t'(s.significand) <<< 19;
        a_exponent <= s.exponent;
      end
    end

  // ---- the table point: k = a to 2^-9, t = a - k/512; at k = 0 the significand leads and the sine is scaled
  logic [8:0]         k;                             // (to 402: a <= P/2)
  fixed_t             t, lead, table_sine, table_cosine;
  logic signed [17:0] scale;
  assign k = 9'((a_fixed + (fixed_t'(1) <<< 72)) >>> 73);
  always_ff @(posedge clk)
    if (elapsed == 6'(POINTED)) begin
      t <= a_fixed - (fixed_t'(k) <<< 73);
      lead <= k == '0 ? a_lead : a_fixed - (fixed_t'(k) <<< 73);
      scale <= k == '0 ? a_exponent : '0;
      table_sine <= k == '0 ? '0 : fixed_t'(SINE_TABLE[k]);
      table_cosine <= k == '0 ? ONE : fixed_t'(COSINE_TABLE[k]);
    end

  // ---- the series: a bank of six multiplies, its inputs by the step ----
  fixed_t [5:0] factor_a, factor_b, product;
  fixed_t       u, x_lead, y_lead, xu, yu, su, cu, q_sine, q_cosine, sine_value, cosine_value;
  always_comb begin
    factor_a = '0;
    factor_b = '0;
    if (elapsed == 6'(E1)) begin
      {factor_a[0], factor_b[0]} = {t, t};
      {factor_a[1], factor_b[1]} = {table_cosine, lead};
      {factor_a[2], factor_b[2]} = {table_sine, lead};
    end else if (elapsed == 6'(E2)) begin
      {factor_a[0], factor_b[0]} = {x_lead, u};
      {factor_a[1], factor_b[1]} = {y_lead, u};
      {factor_a[2], factor_b[2]} = {table_sine, u};
      {factor_a[3], factor_b[3]} = {table_cosine, u};
      {factor_a[4], factor_b[4]} = {u, fixed_t'(ONE_120TH)};
      {factor_a[5], factor_b[5]} = {u, fixed_t'(ONE_24TH)};
    end else if (elapsed == 6'(E3)) begin
      {factor_a[0], factor_b[0]} = {xu, q_sine};
      {factor_a[1], factor_b[1]} = {yu, q_sine};
      {factor_a[2], factor_b[2]} = {su, q_cosine};
      {factor_a[3], factor_b[3]} = {cu, q_cosine};
    end else if (elapsed == 6'(G0)) begin
      {factor_a[0], factor_b[0]} = {numerator, seed};
      {factor_a[1], factor_b[1]} = {denominator, seed};
    end else begin                                   // (G1, G2, G3)
      {factor_a[0], factor_b[0]} = {n_step, ONE - d_step + ONE};
      {factor_a[1], factor_b[1]} = {d_step, ONE - d_step + ONE};
    end
  end
  for (genvar i = 0; i < 6; i++) begin : g_bank
    logic signed [167:0] full;
    x87_fixed_multiply #(.A_BITS(84), .B_BITS(84), .STAGES(M), .SIGNED(1)) u_multiply (.clk, .a(factor_a[i]),
      .b(factor_b[i]), .product(full));
    assign product[i] = fixed_t'(full >>> 82);
  end
  always_ff @(posedge clk) begin
    if (elapsed == 6'(E1 + M)) {u, x_lead, y_lead} <= {product[0], product[1], product[2]};
    if (elapsed == 6'(E2 + M)) begin
      {xu, yu, su, cu} <= {product[0], product[1], product[2], product[3]};
      q_sine <= product[4] - fixed_t'(ONE_SIXTH);
      q_cosine <= product[5] - fixed_t'(ONE_HALF);
    end
    if (elapsed == 6'(SUMMED)) begin
      sine_value <= table_sine + x_lead + product[0] + product[2];
      cosine_value <= table_cosine + product[3] - y_lead - product[1];
    end
  end

  // ---- the function by the quadrant (|x|'s; r's sign): sine's quadrants 0 to 3 are sin r, cos r, -sin r,
  // -cos r, cosine's cos r, -sin r, -cos r, sin r, the tangent's tan r, -cot r; sin(-x) = -sin x, tan(-x) = -tan x
  logic               uses_cosine, negative;
  fixed_t             magnitude, tangent_numerator, tangent_denominator;   // in (0, 2)
  logic signed [17:0] magnitude_scale;
  assign uses_cosine = s.sine ? quadrant[0] : !quadrant[0];
  assign magnitude = uses_cosine ? cosine_value : sine_value;
  assign magnitude_scale = uses_cosine ? '0 : scale;
  assign {tangent_numerator, tangent_denominator} = quadrant[0] ? {cosine_value, sine_value}
                                                                : {sine_value, cosine_value};
  assign negative = s.tangent ? s.sign ^ quadrant[0] ^ r_negative
                  : s.sine ? s.sign ^ quadrant[1] ^ (!quadrant[0] && r_negative)
                  : quadrant[1] ^ quadrant[0] ^ (quadrant[0] && r_negative);
  // v's top bit (v > 0): 2^(top - 82)
  function automatic logic [6:0] top_of(input fixed_t v);
    top_of = '0;
    for (int i = 0; i < 84; i++) if (v[i]) top_of = 7'(i);
  endfunction

  // ---- the tangent: N and D normalized to [1, 2) (the quotient's exponent their difference), 1/D seeded, then
  // N and D times F = 2 - D: D goes to 1, N to N / D ----
  fixed_t             numerator, denominator, seed, n_step, d_step, quotient;
  logic signed [17:0] quotient_scale;
  always_ff @(posedge clk) begin
    if (elapsed == 6'(NORMALIZED)) begin
      automatic logic [6:0] n_top = top_of(tangent_numerator), d_top = top_of(tangent_denominator);
      numerator <= tangent_numerator <<< (7'd82 - n_top);
      denominator <= tangent_denominator <<< (7'd82 - d_top);
      quotient_scale <= 18'(n_top) - 18'(d_top) + (quadrant[0] ? -scale : scale);   // (the sine's scale)
    end
    if (elapsed == 6'(SEEDED)) seed <= fixed_t'(RECIPROCAL_TABLE[denominator[81:71]]) <<< 70;
    if (elapsed == 6'(G0 + M) || elapsed == 6'(G1 + M) || elapsed == 6'(G2 + M)) {n_step, d_step} <= {product[0], product[1]};
    if (elapsed == 6'(G3 + M)) quotient <= product[0];
  end

  // ---- normalized: the top 64 bits and the guard bit below ----
  fixed_t             value;
  logic signed [17:0] value_scale;
  assign value = s.tangent ? quotient : magnitude;
  assign value_scale = s.tangent ? quotient_scale : magnitude_scale;
  logic [64:0]        normalized;
  logic signed [17:0] normalized_exponent;
  logic               normalized_sign;
  always_ff @(posedge clk)
    if (elapsed == (s.tangent ? 6'(QUOTIENT_NORMALIZED) : 6'(NORMALIZED))) begin
      automatic logic [6:0] point = top_of(value);
      normalized <= 65'((84'(value) << (7'd83 - point)) >> 19);
      normalized_exponent <= 18'(point) - 18'sd82 + value_scale;
      normalized_sign <= negative;
    end

  // ---- rounded at 64 bits by RC, the bits below never all 0 ----
  logic        up;
  logic [64:0] rounded;
  assign up = x87_round_up(s.rounding, normalized_sign, normalized[1], normalized[0], 1'b1);
  assign rounded = {1'b0, normalized[64:1]} + 65'(up);
  always_comb begin
    result = s.special_result;
    raised = s.special_raised;
    if (!s.special) begin
      result = '{normalized_sign, 15'(normalized_exponent + 18'sd16383 + 18'(rounded[64])),
                 rounded[64] ? 64'h8000_0000_0000_0000 : rounded[63:0]};
      raised = '0;
      raised.exceptions[X87_PE] = 1'b1;
      raised.round_up = up && s.reports;
    end
  end
endmodule
