// x87_transcendental: the x87's transcendental functions (step4_plan.md
// M5d3), within an ulp of the host's x87 (D78; x87_transcendental.cpp checks
// it against the host): the result rounded once at 64 bits by RC whatever
// PC (x87_normalize.sv, x87_round.sv: a tiny one denormal with UE, or with
// UE unmasked wrapped), its bits below taken as never all 0 (PE; C1 its
// round-up, but for FSINCOS's sine: the host's C1 is its cosine's). The
// operation (x87_transcendental_operation_t):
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
//                  (RECIPROCAL_TABLE, by D's 13 bits after its top), then
//                  Goldschmidt's steps, N and D times 2 - D (D to 1, N to
//                  N / D), the seed's error 2^-13.4 squared three times.
//   arctangent     of y over x (FPATAN's, y ST(1)): x87_arctangent.sv.
// Its specials: an unsupported encoding or an infinity raises IE (the
// indefinite), an SNaN IE (quieted), a QNaN is the result; zero is its own
// sine and tangent, its cosine 1; a denormal raises DE, its sine and tangent
// itself with UE and PE (UE unmasked: normalized, its exponent moved by
// 24576, as the units' wrapped results; a pseudo-denormal at exponent 1, PE
// alone), its cosine 1 with PE; below 2^-68 (the host's) the sine and
// tangent are x itself, the cosine 1, with PE. FPATAN's: an unsupported
// encoding raises IE (the indefinite), a NaN is the arithmetic's; y 0 over
// x +0 or above, or y finite over +infinity, is 0 (y's sign; DE beside a
// denormal); the other zeros and infinities take the general path.
// One micro-op at a time, as the divider (the x87 port's iterative slot):
// started in the port's first execute stage, the result after a fixed 23
// clocks (a tangent's 41, an arctangent's 35, a special's 7), its write
// claimed seven clocks ahead (`claim`), its consumers woken three ahead
// (`waking`). Each multiply is pipelined (MULTIPLY_STAGES registers after
// the product, for the DSPs); one bank of six serves the series' three steps
// and the tangent's four (the arctangent has two of its own,
// x87_arctangent.sv):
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
//   12+7M+1   the arctangent normalized (its DONE: 12+7M)
//   12+7M+2   rounded: the arctangent's finishing
module x87_transcendental
  import hpro_pkg::*;
#(
  parameter int MULTIPLY_STAGES = 3
) (
  input  logic                          clk,
  input  logic                          reset,
  input  logic                          flush,      // the micro-op dropped
  input  logic                          start,      // its operand now
  input  x87_value_t                    x,          // the operand (FPATAN's ST(0))
  input  x87_value_t                    y,          // FPATAN's ST(1)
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
  localparam int ARCTANGENT_DONE = 12 + 7 * M;       // (x87_arctangent.sv's DONE)
  localparam int ARCTANGENT_NORMALIZED = ARCTANGENT_DONE + 1, ARCTANGENT_FINISHING = ARCTANGENT_NORMALIZED + 1;
  localparam int LEAST = 7;                          // a special's clocks to finishing
  typedef logic signed [83:0] fixed_t;               // a fixed-point value, its lsb 2^-82
  localparam fixed_t ONE = fixed_t'(1) <<< 82;

  // ---- the start: the operands' classes, the specials ----
  x87_class_t         x_class, y_class;
  logic signed [17:0] exponent;                      // x's, unbiased
  logic               sine, tangent, arctangent;     // the sine or the tangent (else the cosine); the tangent; FPATAN
  logic               special, out_of_range, tiny_argument, denormal_operand;
  x87_value_t         special_result;
  x87_raised_t        special_raised;
  assign x_class = x87_class_of(x);
  assign y_class = x87_class_of(y);
  assign exponent = 18'(x.exponent) - 18'sd16383;
  assign sine = operation != TRANSCENDENTAL_COSINE;     // (its specials the tangent's too)
  assign tangent = operation == TRANSCENDENTAL_TANGENT;
  assign arctangent = operation == TRANSCENDENTAL_ARCTANGENT;
  assign out_of_range = x.exponent != 15'h7FFF && !x_class.denormal && !x_class.zero && exponent >= 18'sd63;
  assign tiny_argument = x.exponent != '0 && exponent < -18'sd68;   // (the host's: its sine and tangent x, its cosine 1)
  assign denormal_operand = x_class.denormal || arctangent && y_class.denormal;
  logic [5:0] zeros;                                 // a denormal's leading zeros
  always_comb begin
    zeros = '0;
    for (int b = 0; b < 64; b++) if (x.significand[b]) zeros = 6'(63 - b);
  end
  always_comb begin
    special = 1'b1;
    special_raised = '0;
    special_result = x;
    if (arctangent) begin                            // (its others the general path's: w 0, the octant's base alone)
      if (x_class.unsupported || y_class.unsupported) begin
        special_raised.exceptions[X87_IE] = 1'b1;
        special_result = X87_INDEFINITE;
      end else if (x_class.nan || y_class.nan) begin
        special_raised.exceptions[X87_IE] = x_class.signaling || y_class.signaling;
        special_result = x87_nan_result(y, x);
      end else if (y_class.zero && !x.sign || x_class.infinity && !x.sign && !y_class.infinity) begin
        special_result = '{y.sign, 15'd0, 64'd0};    // y 0 over x +0 or above; y finite over +infinity
        special_raised.exceptions[X87_DE] = denormal_operand;
      end else special = 1'b0;
    end else if (x_class.unsupported || x_class.infinity) begin
      special_raised.exceptions[X87_IE] = 1'b1;
      special_result = X87_INDEFINITE;
    end else if (x_class.nan) begin
      special_raised.exceptions[X87_IE] = x_class.signaling;
      special_result.significand[62] = 1'b1;
    end else if (x_class.zero) begin
      if (!sine) special_result = '{1'b0, 15'h3FFF, 64'h8000_0000_0000_0000};
    end else if (x_class.denormal || tiny_argument) begin
      special_raised.exceptions[X87_DE] = x_class.denormal;
      special_raised.exceptions[X87_PE] = 1'b1;
      if (!sine) special_result = '{1'b0, 15'h3FFF, 64'h8000_0000_0000_0000};
      else if (x_class.denormal && x.significand[63]) special_result.exponent = 15'd1;
      else if (x_class.denormal) begin
        special_raised.exceptions[X87_UE] = 1'b1;
        if (!underflow_masked) special_result = '{x.sign, 15'd24577 - 15'(zeros), x.significand << zeros};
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
    logic        sine, tangent, arctangent, sign, special;
    logic        reports;                            // its round-up raised (C1)
    logic        denormal;                           // a denormal operand (DE)
    x87_value_t  special_result;
    x87_raised_t special_raised;
    logic [1:0]  rounding;
    logic        underflow_masked;
    logic [63:0] significand;
    logic signed [17:0] exponent;
  } started_t;
  started_t s;
  always_ff @(posedge clk) begin
    if (reset || flush) running <= 1'b0;
    else if (start) begin
      running <= 1'b1;
      elapsed <= 6'd1;
      to_write <= special ? 6'(LEAST) : arctangent ? 6'(ARCTANGENT_FINISHING)
                : tangent ? 6'(TANGENT_FINISHING) : 6'(FINISHING);
      s <= '{sine, tangent, arctangent, x.sign, special, operation != TRANSCENDENTAL_SINCOS_SINE, denormal_operand,
             special_result, special_raised, rounding, underflow_masked, x.significand, exponent};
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
  x87_fixed_multiply #(.A_BITS(64), .B_BITS(72), .STAGES(M)) u_quotient (.clk, .a(x.significand),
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
    if (elapsed == 6'(SEEDED)) seed <= fixed_t'(RECIPROCAL_TABLE[denominator[81:69]]) <<< 68;
    if (elapsed == 6'(G0 + M) || elapsed == 6'(G1 + M) || elapsed == 6'(G2 + M)) {n_step, d_step} <= {product[0], product[1]};
    if (elapsed == 6'(G3 + M)) quotient <= product[0];
  end

  // ---- the arctangent (x87_arctangent.sv): its magnitude and scale from ARCTANGENT_DONE on ----
  logic [83:0]        arctangent_magnitude;
  logic signed [17:0] arctangent_scale;
  logic               arctangent_negative;
  x87_arctangent #(.MULTIPLY_STAGES(M)) u_arctangent (.clk, .start, .elapsed, .y, .x, .magnitude(arctangent_magnitude),
    .scale(arctangent_scale), .negative(arctangent_negative));

  // ---- normalized (x87_normalize.sv): the function's value, its bit 83 2^(1 + scale), the bits below it never
  // all 0 ----
  logic [83:0]        value;
  logic signed [17:0] value_scale;
  assign value = s.arctangent ? arctangent_magnitude : s.tangent ? 84'(quotient) : 84'(magnitude);
  assign value_scale = s.arctangent ? arctangent_scale : s.tangent ? quotient_scale : magnitude_scale;
  typedef struct packed {
    logic               sign;
    logic [127:0]       normalized;
    logic signed [17:0] exponent, unbounded;
  } normalized_t;
  normalized_t normalized, normalized_q;
  assign normalized.sign = s.arctangent ? arctangent_negative : negative;
  x87_normalize u_normalize (.value({value, 43'd0, 1'b1}), .top_exponent(18'sd16384 + value_scale),
                             .bounded(s.underflow_masked), .normalized(normalized.normalized),
                             .exponent(normalized.exponent), .unbounded(normalized.unbounded));
  always_ff @(posedge clk)
    if (elapsed == (s.arctangent ? 6'(ARCTANGENT_NORMALIZED) : s.tangent ? 6'(QUOTIENT_NORMALIZED) : 6'(NORMALIZED)))
      normalized_q <= normalized;

  // ---- rounded at 64 bits by RC (x87_round.sv): a tiny result denormal with UE (UE unmasked: wrapped) ----
  x87_value_t  rounded;
  x87_raised_t rounded_raised;
  x87_round u_round (.sign(normalized_q.sign), .normalized(normalized_q.normalized), .exponent(normalized_q.exponent),
                     .unbounded(normalized_q.unbounded), .precision(2'd3), .rounding(s.rounding),
                     .overflow_masked(1'b1), .underflow_masked(s.underflow_masked),
                     .result(rounded), .raised(rounded_raised));
  always_comb begin
    result = s.special ? s.special_result : rounded;
    raised = s.special ? s.special_raised : rounded_raised;
    if (!s.special) begin
      raised.round_up = rounded_raised.round_up && s.reports;
      raised.exceptions[X87_DE] = s.denormal;
    end
  end
endmodule
