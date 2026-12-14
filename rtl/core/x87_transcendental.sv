// x87_transcendental: the x87's transcendental functions (step4_plan.md
// M5d3), within an ulp of the host's x87 (D78; x87_transcendental.cpp checks
// it against the host). The unit is the frame its functions run in, each a
// module of one method that sees the unit's clock count since the start
// (`elapsed`) and the bank's products, and gives the bank its factors:
//   sine, cosine, tangent    x87_trigonometric.sv (FSIN, FCOS, FSINCOS, FPTAN)
//   arctangent               x87_arctangent.sv (FPATAN)
//   exponential              x87_exponential.sv (F2XM1)
//   logarithm                x87_logarithm.sv (FYL2X, FYL2XP1)
// At the start the function says whether its operands are special (their
// result and flags then, in LEAST clocks) and by which clock its value is
// ready (its DONE). The bank is four 84-bit multiplies, pipelined
// (MULTIPLY_STAGES registers after the product, for the DSPs), their
// factors the running function's; two normalizers and a shifter are shared
// too, a value given them in a clock back the next (their inputs
// registered: a function's step ahead of them and its step after, each a
// clock of its own). A value, a magnitude in fixed point
// times 2^scale and a sign, is normalized the clock after its DONE and
// rounded the next (the x87 port's x87_normalize.sv, shared with the
// divider; x87_round.sv) once at 64 bits by RC
// whatever PC, its bits below taken as never all 0 but where the function
// says it is exact (PE all the same, the host's; a tiny result
// denormal with UE, or with UE unmasked wrapped; a huge one, the
// logarithms', infinite with OE, or with OE unmasked wrapped; C1 its
// round-up, but for FSINCOS's sine: the host's C1 is its cosine's; DE
// beside a denormal operand). One micro-op at a time, as the divider (the x87 port's
// iterative slot): started in the port's first execute stage, the result
// after a fixed count of clocks by the function (the sine and cosine 24,
// the tangent 42, the arctangent 37, the exponential 25, the logarithms
// 34, a special 7), its write claimed seven
// clocks ahead (`claim`), its consumers woken three ahead (`waking`).
module x87_transcendental
  import hpro_pkg::*;
#(
  parameter int MULTIPLY_STAGES = 3
) (
  input  logic                          clk,
  input  logic                          reset,
  input  logic                          flush,      // the micro-op dropped
  input  logic                          start,      // its operands now
  input  x87_value_t                    x,          // the operand (FPATAN's ST(0))
  input  x87_value_t                    y,          // FPATAN's, FYL2X's and FYL2XP1's ST(1)
  input  x87_transcendental_operation_t operation,
  input  logic [1:0]                    rounding,   // the control word's RC
  input  logic                          overflow_masked,    // ... OM
  input  logic                          underflow_masked,   // ... UM
  output logic                          busy,       // a micro-op started now would come before this one finished
  output logic                          claim,      // it writes seven clocks from now
  output logic                          waking,     // ... three
  output logic                          finishing,  // its result now (the write next clock)
  output x87_value_t                    result,
  output x87_raised_t                   raised,
  output logic                          normalizing,  // its value for the port's normalize (x87_normalize.sv) now
  output x87_to_normalize_t             to_normalize,
  input  x87_normalized_t               normalized    // ... normalized, that clock
);
  localparam int M = MULTIPLY_STAGES;
  localparam int LEAST = 7;                          // a special's clocks to finishing

  // ---- the functions ----
  typedef struct packed {
    logic               special;                     // (at the start)
    x87_value_t         special_result;
    x87_raised_t        special_raised;
    logic [5:0]         done;
    x87_fixed_t [3:0]   factor_a, factor_b;          // (as it runs)
    logic [1:0][99:0]   to_normalize;                // (as it runs)
    x87_shift_t         to_shift;
    logic signed [17:0] shift_count;
    logic [83:0]        magnitude;                   // (from its DONE on)
    logic signed [17:0] scale;
    logic               negative;
    logic               exact;                       // (nothing below the magnitude)
  } function_t;
  localparam int TRIGONOMETRIC = 0, ARCTANGENT = 1, EXPONENTIAL = 2, LOGARITHM = 3;   // (the functions, by module)
  function automatic logic [1:0] function_of(input x87_transcendental_operation_t op);
    case (op)
      TRANSCENDENTAL_ARCTANGENT:                                   function_of = 2'(ARCTANGENT);
      TRANSCENDENTAL_EXPONENTIAL:                                  function_of = 2'(EXPONENTIAL);
      TRANSCENDENTAL_LOGARITHM, TRANSCENDENTAL_LOGARITHM_PLUS_ONE: function_of = 2'(LOGARITHM);
      default:                                                     function_of = 2'(TRIGONOMETRIC);
    endcase
  endfunction
  function_t [3:0]  functions;
  function_t        chosen, running_function;
  x87_fixed_t [3:0] product;
  logic [5:0]       elapsed;                         // clocks since the start
  // the operands' normal forms (x87_normal_of: a denormal's significand normalized), made once for the
  // functions, as they start (from clock 1)
  x87_normal_t      x_normal, y_normal;
  always_ff @(posedge clk) if (start) {x_normal, y_normal} <= {x87_normal_of(x), x87_normal_of(y)};
  x87_fixed_t [1:0] fixed_normalized;                // the shared normalizers' (below)
  logic [1:0][6:0]  fixed_top;
  x87_shift_t       shifted;                         // the shared shifter's (below)
  x87_trigonometric #(.MULTIPLY_STAGES(M)) u_trigonometric (.clk, .start, .elapsed, .x, .operation, .underflow_masked,
    .to_normalize(functions[TRIGONOMETRIC].to_normalize), .normalized(fixed_normalized), .normalized_top(fixed_top),
    .to_shift(functions[TRIGONOMETRIC].to_shift), .shift_count(functions[TRIGONOMETRIC].shift_count), .shifted,
    .special(functions[TRIGONOMETRIC].special), .special_result(functions[TRIGONOMETRIC].special_result),
    .special_raised(functions[TRIGONOMETRIC].special_raised), .done(functions[TRIGONOMETRIC].done), .product,
    .factor_a(functions[TRIGONOMETRIC].factor_a), .factor_b(functions[TRIGONOMETRIC].factor_b),
    .magnitude(functions[TRIGONOMETRIC].magnitude), .scale(functions[TRIGONOMETRIC].scale),
    .negative(functions[TRIGONOMETRIC].negative));
  assign functions[TRIGONOMETRIC].exact = 1'b0;
  x87_arctangent #(.MULTIPLY_STAGES(M)) u_arctangent (.clk, .start, .elapsed, .y, .x, .y_normal, .x_normal,
    .to_normalize(functions[ARCTANGENT].to_normalize), .normalized(fixed_normalized), .normalized_top(fixed_top),
    .to_shift(functions[ARCTANGENT].to_shift), .shift_count(functions[ARCTANGENT].shift_count), .shifted,
    .special(functions[ARCTANGENT].special), .special_result(functions[ARCTANGENT].special_result),
    .special_raised(functions[ARCTANGENT].special_raised), .done(functions[ARCTANGENT].done), .product,
    .factor_a(functions[ARCTANGENT].factor_a), .factor_b(functions[ARCTANGENT].factor_b),
    .magnitude(functions[ARCTANGENT].magnitude), .scale(functions[ARCTANGENT].scale),
    .negative(functions[ARCTANGENT].negative));
  assign functions[ARCTANGENT].exact = 1'b0;
  x87_exponential #(.MULTIPLY_STAGES(M)) u_exponential (.clk, .start, .elapsed, .x, .x_normal,
    .to_shift(functions[EXPONENTIAL].to_shift), .shift_count(functions[EXPONENTIAL].shift_count), .shifted,
    .special(functions[EXPONENTIAL].special), .special_result(functions[EXPONENTIAL].special_result),
    .special_raised(functions[EXPONENTIAL].special_raised), .done(functions[EXPONENTIAL].done), .product,
    .factor_a(functions[EXPONENTIAL].factor_a), .factor_b(functions[EXPONENTIAL].factor_b),
    .magnitude(functions[EXPONENTIAL].magnitude), .scale(functions[EXPONENTIAL].scale),
    .negative(functions[EXPONENTIAL].negative), .exact(functions[EXPONENTIAL].exact));
  assign functions[EXPONENTIAL].to_normalize = '0;
  x87_logarithm #(.MULTIPLY_STAGES(M)) u_logarithm (.clk, .start, .elapsed, .y, .x, .y_normal, .x_normal,
    .to_normalize(functions[LOGARITHM].to_normalize), .normalized(fixed_normalized), .normalized_top(fixed_top),
    .to_shift(functions[LOGARITHM].to_shift), .shift_count(functions[LOGARITHM].shift_count), .shifted,
    .plus_one(operation == TRANSCENDENTAL_LOGARITHM_PLUS_ONE),
    .special(functions[LOGARITHM].special), .special_result(functions[LOGARITHM].special_result),
    .special_raised(functions[LOGARITHM].special_raised), .done(functions[LOGARITHM].done), .product,
    .factor_a(functions[LOGARITHM].factor_a), .factor_b(functions[LOGARITHM].factor_b),
    .magnitude(functions[LOGARITHM].magnitude), .scale(functions[LOGARITHM].scale),
    .negative(functions[LOGARITHM].negative), .exact(functions[LOGARITHM].exact));
  assign chosen = functions[function_of(operation)];

  // ---- the state ----
  logic       running;
  logic [5:0] to_write;                              // clocks to the write
  assign busy = running && to_write > 6'd2;          // (its grant two clocks before its start)
  logic [5:0] started_to_write;                      // the count a start sets
  logic       claimed;
  assign claim = claimed;
  assign waking = running && to_write == 6'd3;
  assign finishing = running && to_write == 6'd1;
  typedef struct packed {
    x87_transcendental_operation_t operation;
    logic        special;
    x87_value_t  special_result;
    x87_raised_t special_raised;
    logic [5:0]  normalized;                         // the clock its value is normalized
    logic        reports;                            // its round-up raised (C1)
    logic        denormal;                           // a denormal operand (DE)
    logic [1:0]  rounding;
    logic        overflow_masked, underflow_masked;
  } started_t;
  started_t s;
  x87_class_t x_class, y_class;
  assign x_class = x87_class_of(x);
  assign y_class = x87_class_of(y);
  always_ff @(posedge clk) begin
    if (reset || flush) running <= 1'b0;
    else if (start) begin
      running <= 1'b1;
      elapsed <= 6'd1;
      to_write <= started_to_write;
      s <= '{operation, chosen.special, chosen.special_result, chosen.special_raised, chosen.done + 6'd1,
             operation != TRANSCENDENTAL_SINCOS_SINE,
             x_class.denormal || function_of(operation) inside {2'(ARCTANGENT), 2'(LOGARITHM)} && y_class.denormal,
             rounding, overflow_masked, underflow_masked};
    end else if (running) begin
      elapsed <= elapsed + 6'd1;
      to_write <= to_write - 6'd1;
      if (finishing) running <= 1'b0;
    end
  end
  assign started_to_write = chosen.special ? 6'(LEAST) : chosen.done + 6'd2;
  // the claim from a flop (the x87 queue's grant reads it early): to_write 7 from next clock
  always_ff @(posedge clk)
    claimed <= !(reset || flush) && (start ? started_to_write == 6'd7 : running && to_write == 6'd8);
  assign running_function = functions[function_of(s.operation)];

  // ---- the bank: four multiplies, the running function's factors ----
  for (genvar i = 0; i < 4; i++) begin : g_bank
    logic signed [167:0] full;
    x87_fixed_multiply #(.A_BITS(84), .B_BITS(84), .STAGES(M), .SIGNED(1)) u_multiply (.clk,
      .a(running_function.factor_a[i]), .b(running_function.factor_b[i]), .product(full));
    assign product[i] = x87_fixed_t'(full >>> 82);
  end

  // ---- two normalizers the running function shares (as the bank): each of its magnitudes moved so its top bit
  // is at bit 82 (2^0), the clock after it gives them (its leading zeros counted once in the unit, not in each
  // step that normalizes) ----
  for (genvar i = 0; i < 2; i++) begin : g_normalizer
    logic [99:0] value;
    logic [6:0]  top;
    always_ff @(posedge clk) value <= running_function.to_normalize[i];
    always_comb begin
      top = '0;
      for (int b = 0; b < 100; b++) if (value[b]) top = 7'(b);
    end
    assign fixed_top[i] = top;
    assign fixed_normalized[i] = x87_fixed_t'(top > 7'd82 ? value >> (top - 7'd82) : value << (7'd82 - top));
  end

  // ---- a shifter the running function shares: its value moved left by its count (right, arithmetic, below
  // 0), the clock after it gives them; one funnel, the value placed above as many zeros and shifted right ----
  localparam int SHIFT_BITS = $bits(x87_shift_t);
  x87_shift_t         to_shift;
  logic signed [17:0] count;
  always_ff @(posedge clk) {to_shift, count} <= {running_function.to_shift, running_function.shift_count};
  always_comb begin
    automatic logic [8:0] right = count > 18'(SHIFT_BITS) ? '0 : count < -18'(SHIFT_BITS) ? 9'(2 * SHIFT_BITS)
                                : 9'(18'(SHIFT_BITS) - count);
    automatic logic signed [2*SHIFT_BITS-1:0] placed = {to_shift, SHIFT_BITS'(0)};
    shifted = x87_shift_t'(placed >>> right);
  end

  // ---- normalized (the port's x87_normalize.sv): the function's value, its bit 83 2^(1 + scale), the bits below
  // it never all 0 but an exact value's ----
  logic            sign_q;
  x87_normalized_t normalized_q;
  assign normalizing = running && elapsed == s.normalized;
  assign to_normalize = '{value: {running_function.magnitude, 43'd0, !running_function.exact},
                          top_exponent: 18'sd16384 + running_function.scale, bounded: s.underflow_masked};
  always_ff @(posedge clk) if (normalizing) {sign_q, normalized_q} <= {running_function.negative, normalized};

  // ---- rounded at 64 bits by RC (x87_round.sv): a tiny result denormal with UE (UE unmasked: wrapped) ----
  x87_value_t  rounded;
  x87_raised_t rounded_raised;
  x87_round u_round (.sign(sign_q), .normalized(normalized_q.normalized), .exponent(normalized_q.exponent),
                     .unbounded(normalized_q.unbounded), .precision(2'd3), .rounding(s.rounding),
                     .overflow_masked(s.overflow_masked), .underflow_masked(s.underflow_masked),
                     .result(rounded), .raised(rounded_raised));
  always_comb begin
    result = s.special ? s.special_result : rounded;
    raised = s.special ? s.special_raised : rounded_raised;
    if (!s.special) begin
      raised.round_up = rounded_raised.round_up && s.reports;
      raised.exceptions[X87_DE] = s.denormal;
      raised.exceptions[X87_PE] = 1'b1;                // (an exact value's too: the host's, and so UE for a
      raised.exceptions[X87_UE] = rounded_raised.exceptions[X87_UE] || rounded.exponent == '0;   // denormal one)
    end
  end
endmodule
