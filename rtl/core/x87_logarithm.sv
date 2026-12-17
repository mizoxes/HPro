// x87_logarithm: FYL2X's y log2 x and FYL2XP1's y log2(1 + x)
// (step4_plan.md M5d3d) for the transcendental unit (x87_transcendental.sv
// runs it, its bank multiplies, and rounds), as a magnitude in fixed point
// (its lsb 2^-82) times 2^scale, and its sign, registered at DONE. The
// argument a (x, or 1 + x: exact in fixed point; from 2^64 on x, as the
// host's, the 1 below x's last bit) is 2^E
// m', m' in [0.75, 1.5) (m from 1.5 on halved, so log2 x for x just below
// 1 or 2 is not E less a near E); c = 1 + k/512 nearest m', R_k its
// reciprocal to 14 bits (LOG_RECIPROCAL_TABLE, x87_tables.svh), so z = m'
// R_k - 1 is exact (|z| < 2^-9.4); with T_k = -log2 R_k (LOG_TABLE, held
// as 1 + T_k) and c_n = 1/(n ln 2) (LOG_SERIES),
//   log2 a = E + T_k + z (c1 - c2 z) + z^3 (c3 - c4 z) + z^5 (c5 - c6 z)
//            + c7 z^7
// (its next term, c8 z^8, below 2^-81.5: under 2^-9 ulp of a log not in
// z's place, at least 2^-9.5; in its place, of a log z c1, below 2^-73). Where E and k are 0 (R 1, T 0) z's
// significand leads in z's place, its exponent the scale, as the sine's,
// so a log near 0 keeps its relative accuracy; FYL2XP1's x below 2^-10 is
// z itself (1 + x not formed), its significand leading. The log, normalized,
// times y's significand is the value, y's exponent and the log's the
// scale; exact where a is a power of two (z 0: E times y). Its specials,
// as the host's: an unsupported encoding raises IE (the indefinite), a NaN
// is the arithmetic's; the log of a negative number (FYL2X's x below -0,
// FYL2XP1's x -infinity) and 0 times infinity (y 0 or infinite where the
// log is infinite or 0) raise IE; FYL2X's log2 0 raises ZE (y infinite:
// no ZE), the result infinite with y's sign flipped; FYL2XP1's x from -1
// down is x itself with PE (y 0 or infinite: 0 or infinity); a log 0 or
// infinite, or y 0 or infinite, is their product (DE beside a denormal).
// Its steps, by the unit's clock count since the start (`elapsed`; the
// operands taken at the start; the unit's shifter and normalizer give back
// the next clock what they are given):
//   1         |x| to the shifter; FYL2XP1's small x's lead; y's significand
//   2         a (1 + x from |x| shifted), to the normalizer; x to the shifter
//   3         a normalized: m in [1, 2), E; the small x's z
//   4         m' (halved from 1.5)
//   5         k
//   6         R_k, T_k
//   7         m' R_k                                       (Z0 = 7)
//   Z0+M      z
//   L1        z^2, c2 z, c4 z, c6 z; |z| to the normalizer (L1 = Z0+M+1)
//   L1+1      the lead
//   L2        z^3, z^4, A = z (c1 - c2 z)                  (L2 = L1+M+1)
//   L3        z^3 (c3 - c4 z), z^5, z^7                    (L3 = L2+M+1)
//   L4        z^5 (c5 - c6 z), c7 z^7                      (L4 = L3+M+1)
//   L4+M      the log: E + T_k + the series
//   L4+M+1    its magnitude to the normalizer
//   L4+M+2    the log normalized
//   P0        y times the log                              (P0 = L4+M+3)
//   P0+M      DONE (14 + 6M)
module x87_logarithm
  import hpro_pkg::*;
#(
  parameter int MULTIPLY_STAGES = 3
) (
  input  logic               clk,
  input  logic               start,        // the operands now
  input  logic [5:0]         elapsed,      // the unit's clocks since the start
  input  x87_value_t         y, x,
  input  x87_normal_t        y_normal, x_normal,   // their normal forms (x87_normal_of), from clock 1 (the unit's)
  input  logic               plus_one,     // FYL2XP1's: log2(1 + x)
  output logic [1:0][99:0]   to_normalize, // magnitudes for the unit's two normalizers, as it runs ...
  input  x87_fixed_t [1:0]   normalized,   // ... each moved so its top bit is at bit 82 (2^0), the next clock
  input  logic [1:0][6:0]    normalized_top,   // ... the bit its top was at (one of the two used here)
  output x87_shift_t         to_shift,     // a value for the unit's shifter, as it runs ...
  output logic signed [17:0] shift_count,  // ... moved left by this (right, arithmetic, below 0)
  input  x87_shift_t         shifted,      // ... the next clock
  output logic               special,      // at the start: special operands, their result and flags
  output x87_value_t         special_result,
  output x87_raised_t        special_raised,
  output logic [5:0]         done,         // ... the clock its value is ready by
  input  x87_fixed_t [3:0]   product,      // the bank's products, M clocks after its factors
  output x87_fixed_t [3:0]   factor_a, factor_b,
  output logic [83:0]        magnitude,    // from DONE on: the value's, fixed point (its lsb 2^-82) ...
  output logic signed [17:0] scale,        // ... times 2^scale
  output logic               negative,
  output logic               exact         // ... with nothing below it
);
  `include "x87_tables.svh"
  localparam int M = MULTIPLY_STAGES;
  localparam int UNPACKED = 1, ARGUED = 2, NORMED = 3, HALVED = 4, POINTED = 5, LOOKED_UP = 6, Z0 = 7;
  localparam int L1 = Z0 + M + 1, LEAD = L1 + 1, L2 = L1 + M + 1, L3 = L2 + M + 1, L4 = L3 + M + 1;
  localparam int SERIES = L4 + M, LOG_SIZED = SERIES + 1, LOG_NORMED = LOG_SIZED + 1, P0 = LOG_NORMED + 1, DONE = P0 + M;
  typedef x87_fixed_t fixed_t;                   // a fixed-point value, its lsb 2^-82 (to +-2: the products')
  typedef logic signed [85:0] wide_t;            // ... to +-8 (a)
  typedef logic signed [99:0] log_t;             // ... to +-2^17 (the log: E to +-16446)
  localparam fixed_t ONE = fixed_t'(1) <<< 82;
  // v's top bit (v > 0): 2^(top - 82)

  // ---- the start: the specials ----
  x87_class_t x_class, y_class;
  logic       log_negative, log_infinite, log_zero;    // (x's log: below 0; infinite; 0)
  logic       infinite;                                // (y times the log infinite)
  assign x_class = x87_class_of(x);
  assign y_class = x87_class_of(y);
  assign log_negative = plus_one ? x.sign : x.exponent < 15'h3FFF;
  assign log_infinite = x_class.infinity || !plus_one && x_class.zero;
  assign log_zero = plus_one ? x_class.zero : x == X87_ONE;
  assign infinite = log_infinite || y_class.infinity;
  assign done = 6'(DONE);
  always_comb begin
    special = 1'b1;
    special_raised = '0;
    special_result = X87_INDEFINITE;
    if (x_class.unsupported || y_class.unsupported) special_raised.exceptions[X87_IE] = 1'b1;
    else if (x_class.nan || y_class.nan) begin
      special_raised.exceptions[X87_IE] = x_class.signaling || y_class.signaling;
      special_result = x87_nan_result(y, x);
    end else if (x.sign && (plus_one ? x_class.infinity : !x_class.zero)        // the log of a negative number
                 || log_infinite && y_class.zero || log_zero && y_class.infinity)   // 0 times infinity
      special_raised.exceptions[X87_IE] = 1'b1;
    else if (plus_one && x.sign && x.exponent >= 15'h3FFF) begin           // FYL2XP1's x from -1 down
      if (y_class.zero || y_class.infinity) special_result = '{!y.sign, y.exponent, y.significand};
      else begin
        special_result = x;
        special_raised.exceptions[X87_PE] = 1'b1;
        special_raised.exceptions[X87_DE] = y_class.denormal;
      end
    end else if (log_infinite || log_zero || y_class.zero || y_class.infinity) begin
      special_result = '{y.sign ^ log_negative, infinite ? 15'h7FFF : 15'd0,
                         infinite ? 64'h8000_0000_0000_0000 : 64'd0};
      special_raised.exceptions[X87_ZE] = !plus_one && x_class.zero && !y_class.infinity;   // (log2 0)
      special_raised.exceptions[X87_DE] = !special_raised.exceptions[X87_ZE]
                                          && (x_class.denormal || y_class.denormal);
    end else special = 1'b0;
  end

  // ---- a, normalized; k ----
  x87_value_t         y_q, x_q;
  logic               plus_one_q, small_x;
  wide_t              argument;                         // (ARGUED: to the normalizer)
  logic signed [17:0] argument_exponent, argument_exponent_next, e, y_exponent, small_scale;
  fixed_t             y_lead, small_z, small_lead, m, reciprocal, table_log;
  logic [13:0]        reciprocal_entry;   // (block RAMs' words: each read alone, as a block RAM reads)
  logic [83:0]        log_entry;
  assign reciprocal = fixed_t'(reciprocal_entry) <<< 69;
  assign table_log = fixed_t'(log_entry) - ONE;
  logic signed [9:0]  k;                                 // (-128 to 256)
  logic [8:0]         entry;                             // the tables' entry, k + 128 (unsigned: an index
  assign entry = 9'(k + 10'sd128);                       // cast from a signed value is signed, so negative)
  // the unit's shifter: |x| 2^e (from UNPACKED), x 2^e (from ARGUED: truncated)
  wide_t x_lead;
  assign x_lead = wide_t'(x_normal.significand) <<< 19;               // (in [1, 2))
  assign to_shift = elapsed == 6'(UNPACKED) || !x_q.sign ? x87_shift_t'(x_lead) : -x87_shift_t'(x_lead);
  assign shift_count = x_normal.exponent;
  // a (ARGUED: to the normalizer), its exponent
  always_comb begin
    automatic wide_t x_shifted = wide_t'(shifted);                           // (|x| below 1)
    if (!plus_one_q) {argument, argument_exponent_next} = {x_lead, x_normal.exponent};
    else if (x_normal.exponent >= 0)                       // (from 2^64 on: x)
      {argument, argument_exponent_next} = {x_lead + (x_normal.exponent < 18'sd64 ? wide_t'(ONE) >>> x_normal.exponent
                                                                                  : '0), x_normal.exponent};
    else {argument, argument_exponent_next} = {x_q.sign ? wide_t'(ONE) - x_shifted : wide_t'(ONE) + x_shifted, 18'sd0};
  end
  always_ff @(posedge clk) begin
    if (start) {y_q, x_q, plus_one_q} <= {y, x, plus_one};
    if (elapsed == 6'(UNPACKED)) begin
      y_lead <= fixed_t'(y_normal.significand) <<< 19;
      y_exponent <= y_normal.exponent;
      small_x <= plus_one_q && x_normal.exponent < -18'sd10;
      small_lead <= fixed_t'(x_q.sign ? -(x_lead >>> 1) : x_lead >>> 1);   // (in [0.5, 1))
      small_scale <= x_normal.exponent + 18'sd1;
    end
    if (elapsed == 6'(ARGUED)) argument_exponent <= argument_exponent_next;
    if (elapsed == 6'(NORMED)) small_z <= fixed_t'(shifted);                 // (truncated: floor)
    if (elapsed == 6'(NORMED)) begin
      m <= normalized[0];
      e <= argument_exponent + 18'(normalized_top[0]) - 18'sd82;
    end
    if (elapsed == 6'(HALVED) && m[81]) begin              // (m from 1.5 on: m/2, E + 1)
      m <= m >>> 1;
      e <= e + 18'sd1;
    end
    if (elapsed == 6'(POINTED)) k <= 10'((m - ONE + (fixed_t'(1) <<< 72)) >>> 73);
    if (elapsed == 6'(LOOKED_UP)) begin
      reciprocal_entry <= LOG_RECIPROCAL_TABLE[entry];
      log_entry <= LOG_TABLE[entry];
    end
  end

  // ---- the multiplies: four of the bank's, their inputs by the step ----
  fixed_t             z, lead, z2, c2z, c4z, c6z, z3, z4, a, b, z5, z7;
  logic signed [17:0] lead_scale;
  logic               lead_kept;                         // (the lead in z's place: E and k 0, or the small_x x)
  log_t               log_value;
  // the normalizer's: the argument (from ARGUED), |z| (from L1), the log's magnitude (from LOG_SIZED; the second
  // unused)
  fixed_t z_size;
  log_t   log_size;
  assign z_size = z < 0 ? -z : z;
  assign log_size = log_value < 0 ? -log_value : log_value;
  assign to_normalize[0] = elapsed == 6'(ARGUED) ? 100'(argument) : elapsed == 6'(L1) ? 100'(z_size) : log_size;
  assign to_normalize[1] = '0;
  logic signed [17:0] log_scale;
  fixed_t             log_lead;
  always_comb begin
    factor_a = '0;
    factor_b = '0;
    if (elapsed == 6'(Z0)) begin
      {factor_a[0], factor_b[0]} = {m, reciprocal};
    end else if (elapsed == 6'(L1)) begin
      {factor_a[0], factor_b[0]} = {z, z};
      {factor_a[1], factor_b[1]} = {z, fixed_t'(LOG_SERIES[2])};
      {factor_a[2], factor_b[2]} = {z, fixed_t'(LOG_SERIES[4])};
      {factor_a[3], factor_b[3]} = {z, fixed_t'(LOG_SERIES[6])};
    end else if (elapsed == 6'(L2)) begin
      {factor_a[0], factor_b[0]} = {lead, z2};
      {factor_a[1], factor_b[1]} = {z2, z2};
      {factor_a[2], factor_b[2]} = {lead, fixed_t'(LOG_SERIES[1]) - c2z};
    end else if (elapsed == 6'(L3)) begin
      {factor_a[0], factor_b[0]} = {z3, fixed_t'(LOG_SERIES[3]) - c4z};
      {factor_a[1], factor_b[1]} = {lead, z4};
      {factor_a[2], factor_b[2]} = {z3, z4};
    end else if (elapsed == 6'(L4)) begin
      {factor_a[0], factor_b[0]} = {z5, fixed_t'(LOG_SERIES[5]) - c6z};
      {factor_a[1], factor_b[1]} = {z7, fixed_t'(LOG_SERIES[7])};
    end else if (elapsed == 6'(P0)) begin
      {factor_a[0], factor_b[0]} = {y_lead, log_lead};
    end
  end

  // ---- z, the lead, the series, the log ----
  always_ff @(posedge clk) begin
    if (elapsed == 6'(Z0 + M)) z <= small_x ? small_z : product[0] - ONE;
    if (elapsed == 6'(LEAD)) begin
      lead_kept <= small_x || k == '0 && e == '0;
      if (small_x) {lead, lead_scale} <= {small_lead, small_scale};
      else if (k == '0 && e == '0) begin                 // (|z| below 2^-10: its significand to [0.5, 1))
        automatic fixed_t normed = normalized[0] >>> 1;
        {lead, lead_scale} <= {z < 0 ? -normed : normed, 18'(normalized_top[0]) - 18'sd81};
      end else {lead, lead_scale} <= {z, 18'sd0};
    end
    if (elapsed == 6'(L1 + M)) {z2, c2z, c4z, c6z} <= {product[0], product[1], product[2], product[3]};
    if (elapsed == 6'(L2 + M)) {z3, z4, a} <= {product[0], product[1], product[2]};
    if (elapsed == 6'(L3 + M)) {b, z5, z7} <= {product[0], product[1], product[2]};
    if (elapsed == 6'(SERIES)) begin
      automatic log_t series = log_t'(a) + log_t'(b) + log_t'(product[0]) + log_t'(product[1]);
      log_value <= lead_kept ? series : (log_t'(e) <<< 82) + log_t'(table_log) + series;
      log_scale <= lead_kept ? lead_scale : 18'sd0;
      exact <= z == '0 && !small_x;                       // (a a power of two: the log E)
    end
    if (elapsed == 6'(LOG_NORMED)) begin                  // (to [0.5, 1))
      log_lead <= normalized[0] >>> 1;
      log_scale <= log_scale + 18'(normalized_top[0]) - 18'sd81;
      negative <= y_q.sign ^ (log_value < 0);
    end
    if (elapsed == 6'(DONE)) {magnitude, scale} <= {84'(product[0]), y_exponent + log_scale};
  end
endmodule
