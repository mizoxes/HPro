// x87_exponential: F2XM1's 2^x - 1 (step4_plan.md M5d3d) for the
// transcendental unit (x87_transcendental.sv runs it, its bank multiplies,
// and rounds), of x in [-1, 1], as a magnitude in fixed point (its lsb
// 2^-82) times 2^scale, and its sign, registered at DONE. x = k/512 + t, k
// x to nearest 2^-9 (-512 to 512), |t| <= 2^-10; with u = t ln 2 and H the
// half of 2^(k/512) (EXPONENTIAL_TABLE, x87_tables.svh: halved, to 1, as
// the bank's signed factors),
//   2^x - 1 = 2H - 1 + G V,   G = 2H u,   V = 1 + u Q,
//   u Q = u (1/2 + u/6) + u^3 (1/24 + u/120 + u^2/720)
// (e^u's series, its next term below 2^-89; exact at x = +-1: 1 and -1/2).
// At k = 0 (2H - 1 is 0, G is
// u: |x| below 2^-10) x's significand times ln 2 is G, x's exponent the
// scale, so a tiny result keeps its relative accuracy (a denormal x's: the
// unit's rounding makes it denormal). Its specials: an unsupported
// encoding raises IE (the indefinite), an SNaN IE (quieted), a QNaN is the
// result; a zero or +infinity is itself, -infinity is -1; |x| past 1 is x
// with PE, as the host's. Its steps, by the unit's clock count since the
// start (`elapsed`; x taken at the start):
//   1         x to the shifter; its significand normalized (the lead)
//   2         x's fixed point
//   3         k, t
//   4         u = t ln 2, the lead times ln 2; H               (U0 = 4)
//   L1        u u, u/6, u/120, G = H 2u                        (L1 = U0+M+1)
//   L2        u^3, u^2/720, A = u (1/2 + u/6)                  (L2 = L1+M+1)
//   L3        B = u^3 (1/24 + u/120 + u^2/720)                 (L3 = L2+M+1)
//   L3+M      V = 1 + A + B
//   L4        G V                                              (L4 = L3+M+1)
//   L4+M      2H - 1 + G V: DONE (8 + 5M)
module x87_exponential
  import hpro_pkg::*;
#(
  parameter int MULTIPLY_STAGES = 3
) (
  input  logic               clk,
  input  logic               start,        // the operand now
  input  logic [5:0]         elapsed,      // the unit's clocks since the start
  input  x87_value_t         x,
  input  x87_normal_t        x_normal,     // x's normal form (x87_normal_of), from clock 1 (the unit's)
  output x87_shift_t         to_shift,     // a value for the unit's shifter, as it runs ...
  output logic signed [17:0] shift_count,  // ... moved left by this (right, arithmetic, below 0)
  input  x87_shift_t         shifted,      // ... the next clock
  output logic               special,      // at the start: a special operand, its result and flags
  output x87_value_t         special_result,
  output x87_raised_t        special_raised,
  output logic [5:0]         done,         // ... the clock its value is ready by
  input  x87_fixed_t [3:0]   product,      // the bank's products, M clocks after its factors
  output x87_fixed_t [3:0]   factor_a, factor_b,
  output logic [83:0]        magnitude,    // from DONE on: 2^x - 1's, fixed point (its lsb 2^-82) ...
  output logic signed [17:0] scale,        // ... times 2^scale
  output logic               negative,
  output logic               exact         // ... with nothing below it
);
  `include "x87_tables.svh"
  localparam int M = MULTIPLY_STAGES;
  localparam int UNPACKED = 1, FIXED = 2, POINTED = 3, U0 = 4;
  localparam int L1 = U0 + M + 1, L2 = L1 + M + 1, L3 = L2 + M + 1, L4 = L3 + M + 1, DONE = L4 + M;
  typedef x87_fixed_t fixed_t;                   // a fixed-point value, its lsb 2^-82 (to +-2: the products')
  typedef logic signed [85:0] wide_t;            // ... to +-8 (2H)
  localparam fixed_t ONE = fixed_t'(1) <<< 82;

  // ---- the start: the specials ----
  x87_class_t x_class;
  assign x_class = x87_class_of(x);
  assign done = 6'(DONE);
  always_comb begin
    special = 1'b1;
    special_raised = '0;
    special_result = x;
    if (x_class.unsupported) begin
      special_raised.exceptions[X87_IE] = 1'b1;
      special_result = X87_INDEFINITE;
    end else if (x_class.nan) begin
      special_raised.exceptions[X87_IE] = x_class.signaling;
      special_result.significand[62] = 1'b1;
    end else if (x_class.infinity) begin
      if (x.sign) special_result = '{1'b1, 15'h3FFF, 64'h8000_0000_0000_0000};
    end else if (x.exponent >= 15'h3FFF && !(x.exponent == 15'h3FFF && x.significand == 64'h8000_0000_0000_0000))
      special_raised.exceptions[X87_PE] = 1'b1;     // |x| past 1
    else if (!x_class.zero) special = 1'b0;
  end

  // ---- x's fixed point (by the unit's shifter), k and t ----
  x87_value_t         x_q;
  fixed_t             signed_lead, lead, x_fixed, t, half_power;
  assign signed_lead = fixed_t'(x_normal.significand) <<< 19;   // (to 2^1)
  assign to_shift = x_q.sign ? -x87_shift_t'(signed_lead) : x87_shift_t'(signed_lead);
  assign shift_count = x_normal.exponent;
  logic signed [17:0] lead_exponent;
  logic signed [10:0] k;                                 // (-512 to 512)
  always_ff @(posedge clk) begin
    if (start) x_q <= x;
    if (elapsed == 6'(UNPACKED)) begin
      lead <= signed_lead;
      lead_exponent <= x_normal.exponent;
    end
    if (elapsed == 6'(FIXED)) x_fixed <= fixed_t'(shifted);   // (truncated: floor; |x| <= 1)
    if (elapsed == 6'(POINTED)) begin
      automatic fixed_t rounded = (x_fixed + (fixed_t'(1) <<< 72)) >>> 73;
      k <= 11'(rounded);
      t <= x_fixed - (rounded <<< 73);
    end
    if (elapsed == 6'(U0)) half_power <= fixed_t'(EXPONENTIAL_TABLE[11'(k) + 11'd512]);
  end

  // ---- the multiplies: four of the bank's, their inputs by the step ----
  fixed_t u, lead_u, u2, u_sixth, u_120th, g, u3, u2_720th, a, v;
  always_comb begin
    factor_a = '0;
    factor_b = '0;
    if (elapsed == 6'(U0)) begin
      {factor_a[0], factor_b[0]} = {t, fixed_t'(LN2)};
      {factor_a[1], factor_b[1]} = {lead, fixed_t'(LN2)};
    end else if (elapsed == 6'(L1)) begin
      {factor_a[0], factor_b[0]} = {u, u};
      {factor_a[1], factor_b[1]} = {u, fixed_t'(ONE_SIXTH)};
      {factor_a[2], factor_b[2]} = {u, fixed_t'(ONE_120TH)};
      {factor_a[3], factor_b[3]} = {half_power, u <<< 1};
    end else if (elapsed == 6'(L2)) begin
      {factor_a[0], factor_b[0]} = {u2, u};
      {factor_a[1], factor_b[1]} = {u2, fixed_t'(ONE_720TH)};
      {factor_a[2], factor_b[2]} = {u, fixed_t'(ONE_HALF) + u_sixth};
    end else if (elapsed == 6'(L3)) begin
      {factor_a[0], factor_b[0]} = {u3, fixed_t'(ONE_24TH) + u_120th + u2_720th};
    end else if (elapsed == 6'(L4)) begin
      {factor_a[0], factor_b[0]} = {g, v};
    end
  end

  // ---- the sum ----
  always_ff @(posedge clk) begin
    if (elapsed == 6'(UNPACKED)) negative <= x_q.sign;   // (k 0's sign: x's)
    if (elapsed == 6'(U0 + M)) {u, lead_u} <= {product[0], product[1]};
    if (elapsed == 6'(L1 + M)) begin
      {u2, u_sixth, u_120th} <= {product[0], product[1], product[2]};
      g <= k == '0 ? lead_u : product[3];                // (k 0: |x| ln 2's significand)
    end
    if (elapsed == 6'(L2 + M)) {u3, u2_720th, a} <= {product[0], product[1], product[2]};
    if (elapsed == 6'(L3 + M)) v <= ONE + a + product[0];
    if (elapsed == 6'(DONE)) begin
      automatic wide_t sum = (wide_t'(half_power) <<< 1) - wide_t'(ONE) + wide_t'(product[0]);
      exact <= t == '0 && (k == 11'sd512 || k == -11'sd512);
      if (k == '0) {magnitude, scale} <= {84'(product[0]), lead_exponent};
      else begin
        {magnitude, scale} <= {84'(sum < 0 ? -sum : sum), 18'sd0};
        negative <= sum < 0;
      end
    end
  end
endmodule
