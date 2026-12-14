// x87_arctangent: FPATAN's arctangent (step4_plan.md M5d3c) for the
// transcendental unit (x87_transcendental.sv runs it, its bank multiplies,
// and rounds): of y and x (a denormal normalized here), atan(y / x) of the
// quadrant as a magnitude in fixed point (its lsb 2^-82) times 2^scale, and
// its sign, registered at DONE. p and q are the smaller and the larger of
// |y| and |x| (z = p / q in [0, 1]); c = k/4096 near z, k from p's top bits
// times a seed of 1/q (RECIPROCAL_TABLE, x87_tables.svh); w = (p - c q) /
// (q + c p), num exact and den to 2^-82, normalized, divided by
// Goldschmidt's steps (N and D times F = 2 - D from D's seed); atan z = A_k
// + w (1 + v P), A_k = atan(k/4096) (ARCTANGENT_TABLE), P = -1/3 + v/5, v =
// w^2 taken from N2 beside N3's step (its error times v below 2^-78). The
// octant by a base: A_k (|y| <= |x|, x positive), pi/2 - A_k (|y| > |x|),
// pi - A_k (x negative), pi/2 + A_k (both), w (1 + v P) added to it or
// taken from it; the sign y's. Infinities and zeros take the same path: z =
// 1 (both infinite: pi/4 or 3pi/4) or z = 0 (p 0, so w 0: the base alone,
// pi/2 or pi). Its specials: an unsupported encoding raises IE (the
// indefinite), a NaN is the arithmetic's; y 0 over x +0 or above, or y
// finite over +infinity, is 0 (y's sign; DE beside a denormal), as the
// host's. At k = 0 with the base 0 (z below 2^-12: atan z = w (1
// + v P) alone), w's significand leads and its exponent is the scale, so a
// tiny result keeps its relative accuracy (the unit's rounding may make it
// denormal). Two of the bank's multiplies serve its seven steps, by the
// unit's clock count since the start (`elapsed`; the operands taken at the
// start); the unit's shifter and normalizers give back the next clock what
// they are given:
//   1         p and q normalized and ordered; d = p's exponent - q's; p to
//             the shifter
//   2         q's seed; p 2^d (0 below 2^-18: k is 0 then)
//   3         k: p 2^d's top bits times the seed, truncated to 2^-12
//   4         c q, c p                                     (C1 = 4)
//   5         the base, by A_k
//   C1+M      num = p 2^d - c q, den = q + c p (k = 0: p and q, the scale d),
//             to the normalizers
//   C1+M+1    num and den normalized; w's exponent
//   C1+M+2    den's seed
//   G0        N R, D R                                     (G0 = C1+M+3)
//   G1, G2    N F, D F                                     (each M+1 on)
//   G3        N3 = N2 F, v = N2 N2 (as N2/2 N2/2)
//   G3+M      N3; N2 N2 to the shifter
//   G3+M+1    v = w^2
//   L1        v/5, N3 v                                    (L1 = G3+M+2)
//   L2        N3 v P                                       (L2 = L1+M+1)
//   L2+M      w (1 + v P) to the shifter
//   L2+M+1    the base and w (1 + v P): DONE (14 + 7M)
module x87_arctangent
  import hpro_pkg::*;
#(
  parameter int MULTIPLY_STAGES = 3
) (
  input  logic               clk,
  input  logic               start,        // the operands now
  input  logic [5:0]         elapsed,      // the unit's clocks since the start
  input  x87_value_t         y, x,
  input  x87_normal_t        y_normal, x_normal,   // their normal forms (x87_normal_of), from clock 1 (the unit's)
  output x87_shift_t         to_shift,     // a value for the unit's shifter, as it runs ...
  output logic signed [17:0] shift_count,  // ... moved left by this (right, arithmetic, below 0)
  input  x87_shift_t         shifted,      // ... the next clock
  output logic               special,      // at the start: special operands, their result and flags
  output x87_value_t         special_result,
  output x87_raised_t        special_raised,
  output logic [5:0]         done,         // ... the clock its value is ready by
  input  x87_fixed_t [3:0]   product,      // the bank's products, M clocks after its factors
  output logic [1:0][99:0]   to_normalize, // magnitudes for the unit's two normalizers, as it runs ...
  input  x87_fixed_t [1:0]   normalized,   // ... each moved so its top bit is at bit 82 (2^0), the next clock
  input  logic [1:0][6:0]    normalized_top,   // ... the bit its top was at
  output x87_fixed_t [3:0]   factor_a, factor_b,
  output logic [83:0]        magnitude,    // from DONE on: atan(y / x)'s, fixed point (its lsb 2^-82) ...
  output logic signed [17:0] scale,        // ... times 2^scale
  output logic               negative
);
  `include "x87_tables.svh"
  localparam int M = MULTIPLY_STAGES;
  localparam int ORDERED = 1, SEEDED = 2, POINTED = 3, C1 = 4, BASED = 5;
  localparam int SPLIT = C1 + M, NORMED = SPLIT + 1, DENOMINATOR_SEEDED = NORMED + 1;
  localparam int G0 = DENOMINATOR_SEEDED + 1, G1 = G0 + M + 1, G2 = G1 + M + 1, G3 = G2 + M + 1;
  localparam int SQUARED = G3 + M + 1, L1 = SQUARED + 1, L2 = L1 + M + 1, SUMMED = L2 + M, DONE = SUMMED + 1;
  typedef x87_fixed_t fixed_t;                   // a fixed-point value, its lsb 2^-82 (to +-2: the products')
  typedef logic signed [85:0] wide_t;            // ... to +-8 (den, the bases and the sum)
  localparam fixed_t ONE = fixed_t'(1) <<< 82;


  // ---- the start: the specials (the others take the general path: w 0, the octant's base alone) ----
  x87_class_t x_class, y_class;
  assign x_class = x87_class_of(x);
  assign y_class = x87_class_of(y);
  assign done = 6'(DONE);
  always_comb begin
    special = 1'b1;
    special_raised = '0;
    special_result = X87_INDEFINITE;
    if (x_class.unsupported || y_class.unsupported) special_raised.exceptions[X87_IE] = 1'b1;
    else if (x_class.nan || y_class.nan) begin
      special_raised.exceptions[X87_IE] = x_class.signaling || y_class.signaling;
      special_result = x87_nan_result(y, x);
    end else if (y_class.zero && !x.sign || x_class.infinity && !x.sign && !y_class.infinity) begin
      special_result = '{y.sign, 15'd0, 64'd0};      // y 0 over x +0 or above; y finite over +infinity
      special_raised.exceptions[X87_DE] = x_class.denormal || y_class.denormal;
    end else special = 1'b0;
  end

  // ---- p and q ordered; k ----
  x87_value_t         y_q, x_q;
  fixed_t             p, q, scaled_p;                    // (scaled_p: p 2^d)
  logic signed [17:0] d;
  logic               swapped, x_negative;
  logic [13:0]        q_seed;
  logic [12:0]        k;                                 // (to 4096)
  logic [30:0]        estimate;                          // z to 2^-30: p 2^d's top 17 bits times q's seed
  assign estimate = 31'(scaled_p[82:66]) * 31'(q_seed);
  // |y| above |x| (an infinity above a finite value, a finite value above 0; two infinities equal: z 1); z 0
  // (a zero, one infinity)
  x87_class_t         y_q_class, x_q_class;
  logic               above, z_zero;
  x87_normal_t        smaller, larger;
  fixed_t             ordered_p;
  logic signed [17:0] ordered_d;
  assign y_q_class = x87_class_of(y_q);
  assign x_q_class = x87_class_of(x_q);
  assign above = y_q_class.infinity ? !x_q_class.infinity
               : x_q_class.infinity || y_q_class.zero ? 1'b0
               : x_q_class.zero || y_normal.exponent > x_normal.exponent
                 || y_normal.exponent == x_normal.exponent && y_normal.significand > x_normal.significand;
  assign z_zero = y_q_class.zero || x_q_class.zero || y_q_class.infinity != x_q_class.infinity;
  assign smaller = above ? x_normal : y_normal;
  assign larger = above ? y_normal : x_normal;
  assign ordered_p = z_zero ? '0 : fixed_t'(84'(smaller.significand) << 19);
  assign ordered_d = z_zero ? '0 : smaller.exponent - larger.exponent;
  always_ff @(posedge clk) begin
    if (start) {y_q, x_q} <= {y, x};
    if (elapsed == 6'(ORDERED)) begin
      swapped <= above;
      p <= ordered_p;
      q <= fixed_t'(84'(larger.significand) << 19);
      d <= ordered_d;
      x_negative <= x_q.sign;
      negative <= y_q.sign;
    end
    if (elapsed == 6'(SEEDED)) begin
      q_seed <= RECIPROCAL_TABLE[q[81:69]];
      scaled_p <= d >= -18'sd18 ? fixed_t'(shifted) : '0;
    end
    if (elapsed == 6'(POINTED)) k <= estimate[30:18] > 13'd4096 ? 13'd4096 : estimate[30:18];   // (z's estimate past 1)
  end

  // ---- the multiplies: two of the bank's, their inputs by the step ----
  fixed_t       numerator, denominator, denominator_seed, n_step, d_step, n3, v, polynomial, wv;
  logic [13:0]  denominator_seed_entry;   // (a block RAM's word: read alone, as a block RAM reads)
  assign denominator_seed = fixed_t'(denominator_seed_entry) <<< 68;
  always_comb begin
    factor_a = '0;
    factor_b = '0;
    if (elapsed == 6'(C1)) begin
      {factor_a[0], factor_b[0]} = {fixed_t'(k) <<< 70, q};
      {factor_a[1], factor_b[1]} = {fixed_t'(k) <<< 70, scaled_p};
    end else if (elapsed == 6'(G0)) begin
      {factor_a[0], factor_b[0]} = {numerator, denominator_seed};
      {factor_a[1], factor_b[1]} = {denominator, denominator_seed};
    end else if (elapsed == 6'(G3)) begin
      {factor_a[0], factor_b[0]} = {n_step, ONE - d_step + ONE};
      {factor_a[1], factor_b[1]} = {n_step >>> 1, n_step >>> 1};   // (N2 to 2: its square in range)
    end else if (elapsed == 6'(L1)) begin
      {factor_a[0], factor_b[0]} = {v, fixed_t'(ONE_FIFTH)};
      {factor_a[1], factor_b[1]} = {n3, v};
    end else if (elapsed == 6'(L2)) begin
      {factor_a[0], factor_b[0]} = {wv, polynomial};
    end else begin                                       // (G1, G2)
      {factor_a[0], factor_b[0]} = {n_step, ONE - d_step + ONE};
      {factor_a[1], factor_b[1]} = {d_step, ONE - d_step + ONE};
    end
  end

  // ---- the base; num and den; w (1 + v P); the sum ----
  wide_t              base;
  wide_t              split_numerator, split_denominator;   // (at SPLIT: to the normalizers)
  logic [83:0]        arctangent_entry;  // A_k, read the clock before (alone, as a block RAM reads) ...
  logic               at_one;            // ... but for k = 4096, A_k = atan 1 (the table's 4096 rows)
  logic               w_negative;
  logic signed [17:0] w_exponent;                        // w = N3 2^w_exponent
  fixed_t             lead;                              // (SUMMED) w (1 + v P), in 2^w_exponent
  logic               alone;                             // ... the value itself: k 0, the base 0
  assign lead = n3 + product[0];
  assign alone = k == '0 && !swapped && !x_negative;
  // the unit's shifter: p 2^d (from ORDERED), w^2 (from G3+M, N2 N2: 2^(2 w_exponent + 2)), w (1 + v P) in
  // fixed point (from SUMMED; a w_exponent from 0 up leaves the sign alone), or alone as it is
  always_comb begin
    to_shift = alone || !w_negative ? x87_shift_t'(lead) : -x87_shift_t'(lead);
    shift_count = alone ? '0 : w_exponent > 0 ? -18'sd131 : w_exponent;
    if (elapsed == 6'(ORDERED)) {to_shift, shift_count} = {x87_shift_t'(ordered_p), ordered_d};
    else if (elapsed == 6'(G3 + M))
      {to_shift, shift_count} = {x87_shift_t'(product[1]), w_exponent >= 0 ? -18'sd131 : 18'sd2 * w_exponent + 18'sd2};
  end
  // the normalizers' (from SPLIT): num's magnitude, den
  assign split_numerator = k == '0 ? wide_t'(p) : wide_t'(scaled_p) - wide_t'(product[0]);
  assign split_denominator = k == '0 ? wide_t'(q) : wide_t'(q) + wide_t'(product[1]);
  wide_t numerator_size;
  assign numerator_size = split_numerator < 0 ? -split_numerator : split_numerator;
  assign to_normalize[0] = 100'(numerator_size);
  assign to_normalize[1] = 100'(split_denominator);
  always_ff @(posedge clk) begin
    if (elapsed == 6'(C1)) begin
      arctangent_entry <= ARCTANGENT_TABLE[{1'b0, k[11:0]}];
      at_one <= k[12];
    end
    if (elapsed == 6'(BASED)) begin
      automatic wide_t a = at_one ? wide_t'(ARCTANGENT_TABLE[4096]) : wide_t'(arctangent_entry);
      automatic wide_t half_pi = wide_t'(HALF_PI_FIXED);
      base <= !swapped && !x_negative ? a : swapped && !x_negative ? half_pi - a
            : !swapped ? half_pi + half_pi - a : half_pi + a;
    end
    if (elapsed == 6'(SPLIT)) w_negative <= split_numerator < 0;
    if (elapsed == 6'(NORMED)) begin                     // (num's magnitude and den, by the normalizers)
      numerator <= normalized[0];
      denominator <= normalized[1];
      w_exponent <= 18'(normalized_top[0]) - 18'(normalized_top[1]) + (k == '0 ? d : '0);
    end
    if (elapsed == 6'(DENOMINATOR_SEEDED)) denominator_seed_entry <= RECIPROCAL_TABLE[denominator[81:69]];
    if (elapsed == 6'(G0 + M) || elapsed == 6'(G1 + M) || elapsed == 6'(G2 + M)) {n_step, d_step} <= {product[0], product[1]};
    if (elapsed == 6'(G3 + M)) n3 <= product[0];
    if (elapsed == 6'(SQUARED)) v <= -w_exponent > 18'sd41 ? '0 : fixed_t'(shifted);   // (w^2 below 2^-82: none)
    if (elapsed == 6'(L1 + M)) begin
      polynomial <= product[0] - fixed_t'(ONE_THIRD);
      wv <= product[1];
    end
    if (elapsed == 6'(DONE)) begin
      automatic wide_t lead_fixed = wide_t'(shifted);
      if (alone) {magnitude, scale} <= {84'(lead_fixed), w_exponent};
      else {magnitude, scale} <= {84'(swapped == x_negative ? base + lead_fixed : base - lead_fixed), 18'sd0};
    end
  end
endmodule
