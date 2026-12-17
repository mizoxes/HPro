// x87_trigonometric: the transcendental unit's sine, cosine and tangent
// (step4_plan.md M5d3a, M5d3b; x87_transcendental.sv runs it, its bank
// multiplies, and rounds), of x:
//   sine, cosine   x = q P + r, P the x87's pi/2 truncated to 66 bits, q to
//                  nearest (exactly: q from x times 1/P truncated is x/P's
//                  floor or one less, r = x - q P and one step down corrects
//                  it; |x| below P/2 is r itself); then sin r or cos r by q's
//                  quadrant and r's sign: of a = |r|, k = a rounded to
//                  2^-9, t = a - k/512, u = t^2,
//                    sin a = S + X + X u q_s + S u q_c
//                    cos a = C + C u q_c - Y - Y u q_s
//                  (S, C: sin and cos of k/512, x87_tables.svh; X = C t,
//                  Y = S t, q_s = -1/6 + u/120, q_c = -1/2 + u/24), in fixed
//                  point with its lsb 2^-82; at k = 0 t's significand in
//                  t's place (S 0, C 1), sin a scaled by t's exponent.
//   tangent        reduced as they are: N / D, N and D sin a and cos a (q
//                  odd: cos a and sin a), each normalized to [1, 2); 1/D's
//                  seed from the table (RECIPROCAL_TABLE, by D's 13 bits
//                  after its top), then Goldschmidt's steps, N and D times 2
//                  - D (D to 1, N to N / D), the seed's error 2^-13.4
//                  squared three times.
// Its specials: an unsupported encoding or an infinity raises IE (the
// indefinite), an SNaN IE (quieted), a QNaN is the result; zero is its own
// sine and tangent, its cosine 1; a denormal raises DE, its sine and tangent
// itself with UE and PE (UE unmasked: normalized, its exponent moved by
// 24576, as the units' wrapped results; a pseudo-denormal at exponent 1, PE
// alone), its cosine 1 with PE; below 2^-68 (the host's) the sine and
// tangent are x itself, the cosine 1, with PE; |x| at or past 2^63 is
// `unchanged` with C2 (the instruction keeps its registers). Its steps, by
// the unit's clock count since the start (`elapsed`; the unit's shifter
// and normalizers give back the next clock what they are given):
//   0         unpack; x times 1/P begun
//   1         |x| to the shifter
//   2         |x| in fixed point
//   M         x times 1/P to the shifter                  (M from 2)
//   M+1       q, x times 1/P truncated
//   M+2       q P begun
//   2M+2      r = x - q P, corrected, |r| to the normalizer; the quadrant;
//             |x|'s fixed point at a's
//   2M+3      a's fixed point and its significand
//   2M+4      k, t, S, C
//   E1        u = t t, X = C lead, Y = S lead              (E1 = 2M+5)
//   E2        X u, Y u, u/120, u/24                       (E2 = E1+M+1)
//   E2+1      S u, C u (the bank's four: the next clock's)
//   E2+M      q_s, q_c
//   E3        X u q_s, Y u q_s, S u q_c, C u q_c          (E3 = E2+M+1:
//             S u and C u its products)
//   E3+M      the sums: sin a, cos a (the sine's and cosine's DONE); the
//             tangent's N and D to the normalizers
//   E3+M+1    the tangent's N and D normalized
//   E3+M+2    its 1/D seeded
//   G0        N R, D R                                    (G0 = E3+M+3)
//   G1 to G3  N F, D F, F = 2 - D (G3: N's alone)         (each M+1 on)
//   G3+M      the quotient (the tangent's DONE)
module x87_trigonometric
  import hpro_pkg::*;
#(
  parameter int MULTIPLY_STAGES = 3
) (
  input  logic                          clk,
  input  logic                          start,             // the operand now
  input  logic [5:0]                    elapsed,           // the unit's clocks since the start
  input  x87_value_t                    x,
  input  x87_transcendental_operation_t operation,         // the sine, the cosine (SINCOS_SINE: the sine), the tangent
  input  logic                          underflow_masked,  // UM (a denormal's sine wrapped)
  output logic                          special,           // at the start: a special operand, its result and flags
  output x87_value_t                    special_result,
  output x87_raised_t                   special_raised,
  output logic [5:0]                    done,              // ... the clock its value is ready by
  input  x87_fixed_t [3:0]              product,           // the bank's products, M clocks after its factors
  output x87_shift_t                    to_shift,          // a value for the unit's shifter, as it runs ...
  output logic signed [17:0]            shift_count,       // ... moved left by this (right, arithmetic, below 0)
  input  x87_shift_t                    shifted,           // ... the next clock
  output logic [1:0][99:0]              to_normalize,      // magnitudes for the unit's two normalizers ...
  input  x87_fixed_t [1:0]              normalized,        // ... each moved so its top bit is at bit 82, the next
  input  logic [1:0][6:0]               normalized_top,    // ... the bit its top was at
  output x87_fixed_t [3:0]              factor_a, factor_b,
  output logic [83:0]                   magnitude,         // from DONE on: the value, fixed point (its lsb 2^-82) ...
  output logic signed [17:0]            scale,             // ... times 2^scale
  output logic                          negative
);
  `include "x87_tables.svh"
  localparam int M = MULTIPLY_STAGES;
  localparam int FIXED = 2, TRUNCATED = M + 1, REDUCED = 2 * M + 2, ALIGNED = 2 * M + 3, POINTED = 2 * M + 4;
  localparam int E1 = 2 * M + 5, E2 = E1 + M + 1, E3 = E2 + M + 1;
  localparam int SUMMED = E3 + M, NORMALIZED = SUMMED + 1;
  localparam int SEEDED = NORMALIZED + 1, G0 = SEEDED + 1, G1 = G0 + M + 1, G2 = G1 + M + 1, G3 = G2 + M + 1;
  typedef x87_fixed_t fixed_t;
  localparam fixed_t ONE = fixed_t'(1) <<< 82;

  // ---- the start: the specials ----
  x87_class_t         x_class;
  logic signed [17:0] exponent;                      // x's, unbiased
  logic               sine, tangent;                 // the sine or the tangent (else the cosine); the tangent
  logic               out_of_range, tiny_argument;
  assign x_class = x87_class_of(x);
  assign exponent = 18'(x.exponent) - 18'sd16383;
  assign sine = operation != TRANSCENDENTAL_COSINE;     // (its specials the tangent's too)
  assign tangent = operation == TRANSCENDENTAL_TANGENT;
  assign out_of_range = x.exponent != 15'h7FFF && !x_class.denormal && !x_class.zero && exponent >= 18'sd63;
  assign tiny_argument = x.exponent != '0 && exponent < -18'sd68;   // (the host's: its sine and tangent x, its cosine 1)
  assign done = tangent ? 6'(G3 + M) : 6'(SUMMED);
  logic [5:0] zeros;                                 // a denormal's leading zeros
  always_comb begin
    zeros = '0;
    for (int b = 0; b < 64; b++) if (x.significand[b]) zeros = 6'(63 - b);
  end
  always_comb begin
    special = 1'b1;
    special_raised = '0;
    special_result = x;
    if (x_class.unsupported || x_class.infinity) begin
      special_raised.exceptions[X87_IE] = 1'b1;
      special_result = X87_INDEFINITE;
    end else if (x_class.nan) begin
      special_raised.exceptions[X87_IE] = x_class.signaling;
      special_result.significand[62] = 1'b1;
    end else if (x_class.zero) begin
      if (!sine) special_result = X87_ONE;
    end else if (x_class.denormal || tiny_argument) begin
      special_raised.exceptions[X87_DE] = x_class.denormal;
      special_raised.exceptions[X87_PE] = 1'b1;
      if (!sine) special_result = X87_ONE;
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
  typedef struct packed {
    logic               sine, tangent, sign;
    logic [63:0]        significand;
    logic signed [17:0] exponent;
  } started_t;
  started_t s;
  always_ff @(posedge clk) if (start) s <= '{sine, tangent, x.sign, x.significand, exponent};

  // x times 1/P (the reduction's, below)
  logic [135:0] x_by_reciprocal;
  // ---- the unit's shifter: |x| in the reduction's fixed point (from 1: m 2^(e-63), its lsb 2^-65; e from -1),
  // q (from M: x times 1/P's bits from 2^72, by 2^(e-63)), |x| in a's (given every other clock: from REDUCED-1)
  // ----
  always_comb begin
    to_shift = x87_shift_t'(s.significand);
    shift_count = s.exponent + 18'sd19;
    if (elapsed == 6'd1) shift_count = s.exponent + 18'sd2;
    else if (elapsed == 6'(M)) {to_shift, shift_count} = {x87_shift_t'(x_by_reciprocal[135:72]), s.exponent - 18'sd63};
  end

  // ---- the reduction: |x| = q P + r ----
  // q from |x| times 1/P (its 72 bits, truncated: x m 2^(e-63), the product's lsb 2^(e-135)), truncated: below
  // 2^63 the product is short of x/P by under 2^-9, so q is x/P's floor or one less; then r = |x| - q P in fixed
  // point (its lsb 2^-65: |x| from P/2 on has none below it, nor P), in [0, P (1 + 2^-9)), and one step down to
  // |r| <= P/2 (x_by_reciprocal declared above)
  x87_fixed_multiply #(.A_BITS(64), .B_BITS(72), .STAGES(M)) u_quotient (.clk, .a(x.significand),
    .b(HALF_PI_RECIPROCAL), .product(x_by_reciprocal));
  logic [63:0] q_estimate;                           // (the product's bits below the binary point: 135 - e)
  assign q_estimate = s.exponent < -18'sd1 ? '0 : 64'(shifted);
  logic [63:0]  q;
  logic [129:0] q_by_half_pi;
  always_ff @(posedge clk) if (elapsed == 6'(TRUNCATED)) q <= q_estimate;
  x87_fixed_multiply #(.A_BITS(64), .B_BITS(66), .STAGES(M)) u_product (.clk, .a(q), .b(HALF_PI),
    .product(q_by_half_pi));
  localparam logic signed [130:0] P = 131'(HALF_PI);
  logic signed [130:0] x_fixed, remainder, corrected;
  always_ff @(posedge clk) if (elapsed == 6'(FIXED)) x_fixed <= shifted;
  logic [1:0]          corrected_quadrant, quadrant;   // q's low bits, corrected; kept
  logic                reduced;                      // q not 0: a is r (else |x| itself)
  always_comb begin
    remainder = x_fixed - 131'(q_by_half_pi);
    corrected = remainder;
    corrected_quadrant = q[1:0];
    if (2 * remainder > P) begin
      corrected = remainder - P;
      corrected_quadrant = q[1:0] + 2'd1;
    end
  end
  logic        r_negative;
  logic [65:0] r_size, r_magnitude;                  // |r|, its lsb 2^-65 (REDUCED: to the normalizer)
  assign r_size = 66'(corrected < 0 ? -corrected : corrected);
  fixed_t      x_at_a;                               // |x| in a's fixed point (truncated)
  always_ff @(posedge clk)
    if (elapsed == 6'(REDUCED)) begin
      x_at_a <= fixed_t'(shifted);
      reduced <= s.exponent >= -18'sd1 && (q != '0 || corrected != remainder);
      r_negative <= corrected < 0;
      r_magnitude <= r_size;
      quadrant <= s.exponent >= -18'sd1 ? corrected_quadrant : 2'd0;
    end

  // ---- a: its fixed point (|r|'s, exact; |x|'s truncated), its significand normalized in [1, 2), its exponent
  fixed_t             a_fixed, a_lead;
  logic signed [17:0] a_exponent;
  always_ff @(posedge clk)
    if (elapsed == 6'(ALIGNED)) begin
      if (reduced) begin                             // (r's top bit, 2^(top - 65): the normalizer's)
        a_fixed <= fixed_t'(r_magnitude) <<< 17;
        a_lead <= normalized[0];
        a_exponent <= 18'(normalized_top[0]) - 18'sd65;
      end else begin
        a_fixed <= x_at_a;
        a_lead <= fixed_t'(s.significand) <<< 19;
        a_exponent <= s.exponent;
      end
    end

  // ---- the table point: k = a to 2^-9, t = a - k/512; at k = 0 the significand leads and the sine is scaled
  logic [8:0]         k;                             // (to 402: a <= P/2)
  fixed_t             t, lead, table_sine, table_cosine;
  logic signed [17:0] lead_scale;
  assign k = 9'((a_fixed + (fixed_t'(1) <<< 72)) >>> 73);
  always_ff @(posedge clk)
    if (elapsed == 6'(POINTED)) begin
      t <= a_fixed - (fixed_t'(k) <<< 73);
      lead <= k == '0 ? a_lead : a_fixed - (fixed_t'(k) <<< 73);
      lead_scale <= k == '0 ? a_exponent : '0;
      table_sine <= fixed_t'(SINE_TABLE[k]);       // (sin 0 and cos 0 at k = 0)
      table_cosine <= fixed_t'(COSINE_TABLE[k]);
    end

  // the tangent's N and D, 1/D's seed and their steps (its iteration below)
  fixed_t             numerator, denominator, seed, n_step, d_step, quotient;
  logic [13:0]        seed_entry;            // (a block RAM's word: read alone, as a block RAM reads)
  assign seed = fixed_t'(seed_entry) <<< 68;
  // ---- the series: the bank's four multiplies, their inputs by the step ----
  fixed_t       u, x_lead, y_lead, xu, yu, q_sine, q_cosine, sine_value, cosine_value;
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
      {factor_a[2], factor_b[2]} = {u, fixed_t'(ONE_120TH)};
      {factor_a[3], factor_b[3]} = {u, fixed_t'(ONE_24TH)};
    end else if (elapsed == 6'(E2 + 1)) begin
      {factor_a[0], factor_b[0]} = {table_sine, u};
      {factor_a[1], factor_b[1]} = {table_cosine, u};
    end else if (elapsed == 6'(E3)) begin              // (S u and C u: E2+1's products, now)
      {factor_a[0], factor_b[0]} = {xu, q_sine};
      {factor_a[1], factor_b[1]} = {yu, q_sine};
      {factor_a[2], factor_b[2]} = {product[0], q_cosine};
      {factor_a[3], factor_b[3]} = {product[1], q_cosine};
    end else if (elapsed == 6'(G0)) begin
      {factor_a[0], factor_b[0]} = {numerator, seed};
      {factor_a[1], factor_b[1]} = {denominator, seed};
    end else begin                                   // (G1, G2, G3)
      {factor_a[0], factor_b[0]} = {n_step, ONE - d_step + ONE};
      {factor_a[1], factor_b[1]} = {d_step, ONE - d_step + ONE};
    end
  end
  fixed_t       sine_sum, cosine_sum;                // (SUMMED: the tangent's to the normalizers)
  assign sine_sum = table_sine + x_lead + product[0] + product[2];
  assign cosine_sum = table_cosine + product[3] - y_lead - product[1];
  always_ff @(posedge clk) begin
    if (elapsed == 6'(E1 + M)) {u, x_lead, y_lead} <= {product[0], product[1], product[2]};
    if (elapsed == 6'(E2 + M)) begin
      {xu, yu} <= {product[0], product[1]};
      q_sine <= product[2] - fixed_t'(ONE_SIXTH);
      q_cosine <= product[3] - fixed_t'(ONE_HALF);
    end
    if (elapsed == 6'(SUMMED)) {sine_value, cosine_value} <= {sine_sum, cosine_sum};
  end

  // ---- the function by the quadrant (|x|'s; r's sign): sine's quadrants 0 to 3 are sin r, cos r, -sin r,
  // -cos r, cosine's cos r, -sin r, -cos r, sin r, the tangent's tan r, -cot r; sin(-x) = -sin x, tan(-x) = -tan x
  logic               uses_cosine;
  fixed_t             function_value;                  // in (0, 2)
  logic signed [17:0] function_scale;
  assign uses_cosine = s.sine ? quadrant[0] : !quadrant[0];
  assign function_value = uses_cosine ? cosine_value : sine_value;
  assign function_scale = uses_cosine ? '0 : lead_scale;
  assign negative = s.tangent ? s.sign ^ quadrant[0] ^ r_negative
                  : s.sine ? s.sign ^ quadrant[1] ^ (!quadrant[0] && r_negative)
                  : quadrant[1] ^ quadrant[0] ^ (quadrant[0] && r_negative);
  // the normalizers': r's magnitude (from REDUCED), the tangent's N and D (from SUMMED: tan r, -cot r)
  assign to_normalize[0] = elapsed == 6'(REDUCED) ? 100'(r_size) : 100'(quadrant[0] ? cosine_sum : sine_sum);
  assign to_normalize[1] = 100'(quadrant[0] ? sine_sum : cosine_sum);

  // ---- the tangent: N and D normalized to [1, 2) (the quotient's exponent their difference), 1/D seeded, then
  // N and D times F = 2 - D: D goes to 1, N to N / D (N, D, the seed and the steps declared above) ----
  logic signed [17:0] quotient_scale;
  always_ff @(posedge clk) begin
    if (elapsed == 6'(NORMALIZED)) begin
      numerator <= normalized[0];
      denominator <= normalized[1];
      quotient_scale <= 18'(normalized_top[0]) - 18'(normalized_top[1])
                      + (quadrant[0] ? -lead_scale : lead_scale);   // (the sine's lead_scale)
    end
    if (elapsed == 6'(SEEDED)) seed_entry <= RECIPROCAL_TABLE[denominator[81:69]];
    if (elapsed == 6'(G0 + M) || elapsed == 6'(G1 + M) || elapsed == 6'(G2 + M)) {n_step, d_step} <= {product[0], product[1]};
    if (elapsed == 6'(G3 + M)) quotient <= product[0];
  end
  assign magnitude = 84'(s.tangent ? quotient : function_value);
  assign scale = s.tangent ? quotient_scale : function_scale;
endmodule
