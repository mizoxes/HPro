// x87_flows: the microcoded x87's flows (step4_plan.md M8c; docs/notes/m8_flows.md) for the decoder's
// sequencer, four micro-ops a clock, the clock's `step` choosing them (KIND_X87_FLOW: x87_flow.sv's), their
// values in the flows' temporaries (X87_FLOW + n, each name reused once its value is dead). Combinational.
//   FPATAN (y ST(1), x ST(0)): the 29 micro-ops of the arctangent's method (m8_flows.md), in the order its schedule found
//          best (build/m8/flow_schedule.py's model, with the long steps: the specials' CLASS, num's normalization
//          and the base late; den's seed in a sixth temporary, so that den lives until num is normalized); the
//          result FLOATX's into ST(1) (the pop is the instruction's effect, x87_decode's).
//   FSIN, FCOS (x ST(0)): the sine's and cosine's method, branching on x's class. The first clock gives the
//          branching TRIG_CLASS (into a temporary: ST(0) stays x) and the general flow's first three (|x|, x/P,
//          q: temporaries alone, raising nothing, so harmless for a special x); the next waits for the class
//          (`waits`: the front end holds it until the x87 port answers). A special x ends with TRIG_CLASS again,
//          into ST(0): the special's result, its flags (the same again) and C2 on the instruction's last
//          micro-op, as commit takes them. A general x's flow goes on, 21 micro-ops in all, FLOATX's result into
//          ST(0).
//   FSINCOS (x ST(0); the cosine pushed, its name the one below the top, x87_decode's): FSIN's branch; a special
//          ends with TRIG_CLASS of the cosine into the pushed name, then of the sine into ST(0). A general x's
//          flow shares |x|, q, t, u, q_s and q_c, and runs the rest twice, each function's (REDUCEX's notes
//          differ): 34 micro-ops, the sine's FLOATX quiet (C1 the cosine's).
//   FPTAN (x ST(0); 1.0 pushed, as FSINCOS's cosine): FSIN's branch; a special ends with the pushed value
//          (x87_decode's X87_CONSTANT CONSTANT_TANGENT_ONE: 1.0, or the special's NaN), then TRIG_CLASS of the
//          sine into ST(0) (the tangent's specials are the sine's). A general x's flow is FSINCOS's up to its two
//          sums, N and D (tan x = N / D, its sign their notes' together), then FPATAN's division: D normalized,
//          N by TAN_NORM, D's seed, Goldschmidt's three steps; the pushed value (x read before ST(0)'s register is
//          written), then FLOATX of the quotient into ST(0), last (C1 its rounding's): 44 micro-ops.
//   F2XM1 (x ST(0)): the method of 2^x - 1 = 2H - 1 + G V, in 23 micro-ops, no branch (a special
//          x's value EXP_CLASS's, FLOATX's choice); at k = 0 G is x's significand times ln 2 (SELECTX by H's
//          note), so a tiny result keeps its precision.
//   FYL2X, FYL2XP1 (y ST(1), x ST(0); the result into ST(1), popped as FPATAN's): the logarithms' method in 29
//          micro-ops, no branch: the argument 2^E m' (m' in [0.75, 1.5)), z = m' R_k - 1 exact, log2 = E + T_k +
//          log2 e lead Q, Q = 1 - z/2 + z^2 (1/3 - z/4) + z^4 (1/5 - z/6 + z^2/7), the lead z, or where k and E
//          are 0 z normalized (FYL2XP1's x below 2^-10: x's own), so a log near 0 keeps its precision; then times
//          y, exact where the argument is a power of two (LOG_SUM's note).
module x87_flows
  import hpro_pkg::*;
(
  input  logic [4:0]  step,
  input  x87_stack_t  stack,          // the stack before (ST(0)'s and ST(1)'s names)
  input  x87_flows_t  instruction,
  input  logic        special,        // FSIN's, FCOS's: x special (its TRIG_CLASS's answer, from the second clock)
  output uop_t [UOPS_PER_INSTRUCTION-1:0] uops,
  output logic [2:0]  count,
  output logic        more,
  output logic        waits           // this clock's micro-ops wait for the class
);
  localparam int FPATAN_UOPS = 29, TRIG_UOPS = 21, SINCOS_UOPS = 34, TANGENT_UOPS = 44, EXPONENTIAL_UOPS = 23,
                 LOGARITHM_UOPS = 29;
  localparam register_t NO_REGISTER = '0;
  // MULX's forms (its immediate): Goldschmidt's 2 - b, both factors halved, P = v/5 - 1/3; times 2/P (x/P); the
  // sine's q_s = u/120 - 1/6 and q_c = u/24 - 1/2
  localparam logic [31:0] COMPLEMENT = 32'(1) << FLOW_COMPLEMENT;
  localparam logic [31:0] HALVED = 32'(1) << FLOW_HALVED;
  localparam logic [31:0] POLYNOMIAL = 32'(1) << FLOW_CONSTANT_B | 32'(FLOW_ONE_FIFTH) << FLOW_B_WHICH
                                     | 32'(1) << FLOW_CONSTANT_ADDEND | 32'(FLOW_ONE_THIRD) << FLOW_ADDEND_WHICH
                                     | 32'(1) << FLOW_ADDEND_NEGATED;
  localparam logic [31:0] BY_TWO_OVER_PI = 32'(1) << FLOW_CONSTANT_B | 32'(FLOW_TWO_OVER_PI) << FLOW_B_WHICH;
  localparam logic [31:0] SINE_SERIES = 32'(1) << FLOW_CONSTANT_B | 32'(FLOW_ONE_120TH) << FLOW_B_WHICH
                                      | 32'(1) << FLOW_CONSTANT_ADDEND | 32'(FLOW_ONE_SIXTH) << FLOW_ADDEND_WHICH
                                      | 32'(1) << FLOW_ADDEND_NEGATED;
  localparam logic [31:0] COSINE_SERIES = 32'(1) << FLOW_CONSTANT_B | 32'(FLOW_ONE_24TH) << FLOW_B_WHICH
                                        | 32'(1) << FLOW_CONSTANT_ADDEND | 32'(FLOW_ONE_HALF) << FLOW_ADDEND_WHICH
                                        | 32'(1) << FLOW_ADDEND_NEGATED;
  // the exponential's: times ln 2; e^u's u/6 + 1/2, u/120 + 1/24, u^2/720, and u w + 1
  localparam logic [31:0] BY_LN2 = 32'(1) << FLOW_CONSTANT_B | 32'(FLOW_LN2) << FLOW_B_WHICH;
  localparam logic [31:0] FIRST_TERMS = 32'(1) << FLOW_CONSTANT_B | 32'(FLOW_ONE_SIXTH) << FLOW_B_WHICH
                                      | 32'(1) << FLOW_CONSTANT_ADDEND | 32'(FLOW_ONE_HALF) << FLOW_ADDEND_WHICH;
  localparam logic [31:0] NEXT_TERMS = 32'(1) << FLOW_CONSTANT_B | 32'(FLOW_ONE_120TH) << FLOW_B_WHICH
                                     | 32'(1) << FLOW_CONSTANT_ADDEND | 32'(FLOW_ONE_24TH) << FLOW_ADDEND_WHICH;
  localparam logic [31:0] BY_720TH = 32'(1) << FLOW_CONSTANT_B | 32'(FLOW_ONE_720TH) << FLOW_B_WHICH;
  localparam logic [31:0] PLUS_ONE = 32'(1) << FLOW_CONSTANT_ADDEND | 32'(FLOW_ONE) << FLOW_ADDEND_WHICH;
  // the logarithms': less 1 (z); log2(1 + z)'s 1 - z/2, 1/3 - z/4, 1/5 - z/6; times 1/7; times log2 e, halved (the
  // lead to 2 by log2 e past MULX's factors)
  localparam logic [31:0] LESS_ONE = PLUS_ONE | 32'(1) << FLOW_ADDEND_NEGATED;
  localparam logic [31:0] FIRST_PAIR = 32'(1) << FLOW_CONSTANT_B | 32'(FLOW_ONE_HALF) << FLOW_B_WHICH
                                     | 32'(1) << FLOW_B_NEGATED | PLUS_ONE;
  localparam logic [31:0] SECOND_PAIR = 32'(1) << FLOW_CONSTANT_B | 32'(FLOW_ONE_FOURTH) << FLOW_B_WHICH
                                      | 32'(1) << FLOW_B_NEGATED
                                      | 32'(1) << FLOW_CONSTANT_ADDEND | 32'(FLOW_ONE_THIRD) << FLOW_ADDEND_WHICH;
  localparam logic [31:0] THIRD_PAIR = 32'(1) << FLOW_CONSTANT_B | 32'(FLOW_ONE_SIXTH) << FLOW_B_WHICH
                                     | 32'(1) << FLOW_B_NEGATED
                                     | 32'(1) << FLOW_CONSTANT_ADDEND | 32'(FLOW_ONE_FIFTH) << FLOW_ADDEND_WHICH;
  localparam logic [31:0] BY_SEVENTH = 32'(1) << FLOW_CONSTANT_B | 32'(FLOW_ONE_SEVENTH) << FLOW_B_WHICH;
  localparam logic [31:0] BY_LOG2_E = 32'(1) << FLOW_CONSTANT_B | 32'(FLOW_LOG2_E) << FLOW_B_WHICH
                                    | 32'(1) << FLOW_HALVED;
  function automatic register_t temporary(input int n);
    temporary = full_register(X87_FLOW + n);
  endfunction
  function automatic uop_t micro(input x87_flow_t operation, input logic [31:0] immediate, input register_t destination,
                                 input register_t a, input register_t b);
    micro = '0;
    micro.kind = KIND_X87_FLOW;
    micro.size = 2'd2;
    micro.function_code = 4'(operation);
    micro.immediate = immediate;
    micro.destination = destination;
    micro.source_a = a;
    micro.source_b = b;
  endfunction
  // FPATAN's micro-op n (its value's name in the comment), of y and x into result (the functions below read
  // only their arguments: Yosys, which counts FO4, cannot fold a call that reaches one reading the module's
  // signals)
  function automatic uop_t fpatan(input int n, input register_t y, input register_t x, input register_t result);
    case (n)
      0:  fpatan = micro(FLOW_STEP, 32'(STEP_ATAN_P), temporary(0), y, x);                    // p
      1:  fpatan = micro(FLOW_STEP, 32'(STEP_ATAN_Q), temporary(1), y, x);                    // q
      2:  fpatan = micro(FLOW_TABLEX, 32'(FLOW_RECIPROCAL), temporary(2), temporary(1), NO_REGISTER);   // q's seed
      3:  fpatan = micro(FLOW_STEP, 32'(STEP_ATAN_K), temporary(2), temporary(0), temporary(2));       // c
      4:  fpatan = micro(FLOW_MULX, '0, temporary(3), temporary(2), temporary(0));             // c p
      5:  fpatan = micro(FLOW_ADDX, '0, temporary(3), temporary(1), temporary(3));             // den
      6:  fpatan = micro(FLOW_MULX, '0, temporary(1), temporary(2), temporary(1));             // c q
      7:  fpatan = micro(FLOW_STEP, 32'(STEP_ATAN_NUM), temporary(0), temporary(0), temporary(1));     // num
      8:  fpatan = micro(FLOW_STEP, 32'(STEP_ATAN_DEN), temporary(1), temporary(3), NO_REGISTER);      // den normalized
      9:  fpatan = micro(FLOW_TABLEX, 32'(FLOW_RECIPROCAL), temporary(5), temporary(1), NO_REGISTER);   // den's seed
      10: fpatan = micro(FLOW_STEP, 32'(STEP_ATAN_NORM), temporary(0), temporary(0), temporary(3));    // num normalized
      11: fpatan = micro(FLOW_MULX, '0, temporary(1), temporary(1), temporary(5));             // D0
      12: fpatan = micro(FLOW_MULX, '0, temporary(0), temporary(0), temporary(5));             // N0
      13: fpatan = micro(FLOW_STEP, 32'(STEP_ATAN_CLASS), temporary(4), y, x);                // the special's
      14: fpatan = micro(FLOW_MULX, COMPLEMENT, temporary(3), temporary(1), temporary(1));     // D1
      15: fpatan = micro(FLOW_MULX, COMPLEMENT, temporary(0), temporary(0), temporary(1));     // N1
      16: fpatan = micro(FLOW_MULX, COMPLEMENT, temporary(1), temporary(3), temporary(3));     // D2
      17: fpatan = micro(FLOW_MULX, COMPLEMENT, temporary(0), temporary(0), temporary(3));     // N2
      18: fpatan = micro(FLOW_MULX, HALVED, temporary(3), temporary(0), temporary(0));         // w^2's
      19: fpatan = micro(FLOW_TABLEX, 32'(FLOW_ARCTANGENT), temporary(2), temporary(2), NO_REGISTER);  // A_k
      20: fpatan = micro(FLOW_MULX, COMPLEMENT, temporary(0), temporary(0), temporary(1));     // N3
      21: fpatan = micro(FLOW_SHIFTX, '0, temporary(1), temporary(3), NO_REGISTER);           // v (at scale 0)
      22: fpatan = micro(FLOW_MULX, POLYNOMIAL, temporary(3), temporary(1), NO_REGISTER);     // P
      23: fpatan = micro(FLOW_MULX, '0, temporary(1), temporary(0), temporary(1));             // N3 v
      24: fpatan = micro(FLOW_MULX, '0, temporary(1), temporary(1), temporary(3));             // N3 v P
      25: fpatan = micro(FLOW_STEP, 32'(STEP_ATAN_BASE), temporary(2), temporary(2), NO_REGISTER);     // the base
      26: fpatan = micro(FLOW_ADDX, '0, temporary(0), temporary(0), temporary(1));             // the lead
      27: fpatan = micro(FLOW_STEP, 32'(STEP_ATAN_DONE), temporary(0), temporary(2), temporary(0));    // atan(y / x)
      default: fpatan = micro(FLOW_FLOATX, 32'(1) << FLOW_INEXACT, result, temporary(0), temporary(4));   // rounded
    endcase
  endfunction
  // F2XM1's micro-op n (its value's name in the comment), of x into result
  function automatic uop_t exponential(input int n, input register_t x, input register_t result);
    case (n)
      0:  exponential = micro(FLOW_STEP, 32'(STEP_EXP_CLASS), temporary(7), x, NO_REGISTER);            // the special's
      1:  exponential = micro(FLOW_STEP, 32'(STEP_EXP_FIX), temporary(0), x, NO_REGISTER);              // x fixed
      2:  exponential = micro(FLOW_STEP, 32'(STEP_LEAD), temporary(1), x, NO_REGISTER);                 // the lead
      3:  exponential = micro(FLOW_STEP, 32'(STEP_EXP_T), temporary(2), temporary(0), NO_REGISTER);     // t
      4:  exponential = micro(FLOW_TABLEX, 32'(FLOW_EXPONENTIAL), temporary(0), temporary(0), NO_REGISTER);   // H
      5:  exponential = micro(FLOW_MULX, BY_LN2, temporary(3), temporary(2), NO_REGISTER);              // u
      6:  exponential = micro(FLOW_ADDX, '0, temporary(2), temporary(2), temporary(2));                 // 2t
      7:  exponential = micro(FLOW_MULX, BY_LN2, temporary(1), temporary(1), NO_REGISTER);              // the lead's u
      8:  exponential = micro(FLOW_MULX, BY_LN2, temporary(2), temporary(2), NO_REGISTER);              // 2u
      9:  exponential = micro(FLOW_MULX, FIRST_TERMS, temporary(4), temporary(3), NO_REGISTER);         // w1
      10: exponential = micro(FLOW_MULX, '0, temporary(5), temporary(3), temporary(3));                 // u^2
      11: exponential = micro(FLOW_MULX, NEXT_TERMS, temporary(6), temporary(3), NO_REGISTER);          // w2
      12: exponential = micro(FLOW_MULX, '0, temporary(2), temporary(0), temporary(2));                 // G
      13: exponential = micro(FLOW_MULX, PLUS_ONE, temporary(4), temporary(3), temporary(4));           // 1 + A
      14: exponential = micro(FLOW_MULX, '0, temporary(3), temporary(5), temporary(3));                 // u^3
      15: exponential = micro(FLOW_MULX, BY_720TH, temporary(5), temporary(5), NO_REGISTER);            // u^2/720
      16: exponential = micro(FLOW_SELECTX, 32'(FLOW_K_ZERO), temporary(2), temporary(2), temporary(1));  // k 0's G
      17: exponential = micro(FLOW_ADDX, '0, temporary(6), temporary(6), temporary(5));                 // Q's tail
      18: exponential = micro(FLOW_MULX, '0, temporary(3), temporary(3), temporary(6));                 // B
      19: exponential = micro(FLOW_ADDX, '0, temporary(4), temporary(4), temporary(3));                 // V
      20: exponential = micro(FLOW_MULX, '0, temporary(2), temporary(2), temporary(4));                 // G V
      21: exponential = micro(FLOW_STEP, 32'(STEP_EXP_SUM), temporary(0), temporary(0), temporary(2)); // 2^x - 1
      default: exponential = micro(FLOW_FLOATX, 32'(1) << FLOW_INEXACT, result, temporary(0), temporary(7));   // rounded
    endcase
  endfunction
  // FYL2X's or FYL2XP1's micro-op n (its value's name in the comment), of y and x into result; `function_bit`
  // FYL2XP1's FLOW_PLUS_ONE
  function automatic uop_t logarithm(input int n, input register_t y, input register_t x, input register_t result,
                                     input logic [31:0] function_bit);
    case (n)
      0:  logarithm = micro(FLOW_STEP, 32'(STEP_LOG_CLASS) | function_bit, temporary(7), y, x);          // the special's
      1:  logarithm = micro(FLOW_STEP, 32'(STEP_LOG_ARGUMENT) | function_bit, temporary(0), x, NO_REGISTER);   // a
      2:  logarithm = micro(FLOW_STEP, 32'(STEP_LEAD), temporary(1), x, NO_REGISTER);                     // x's lead
      3:  logarithm = micro(FLOW_STEP, 32'(STEP_LEAD), temporary(2), y, NO_REGISTER);                     // y's
      4:  logarithm = micro(FLOW_NORMX, '0, temporary(0), temporary(0), NO_REGISTER);                     // m at E
      5:  logarithm = micro(FLOW_STEP, 32'(STEP_LOG_HALVE), temporary(4), temporary(0), NO_REGISTER);     // m' at E
      6:  logarithm = micro(FLOW_STEP, 32'(STEP_LOG_HALVE) | 32'(1) << FLOW_STEP_AT_ZERO, temporary(0), temporary(0),
                            NO_REGISTER);                                                                  // m' at 0
      7:  logarithm = micro(FLOW_TABLEX, 32'(FLOW_LOG_RECIPROCAL), temporary(3), temporary(0), NO_REGISTER);   // R_k
      8:  logarithm = micro(FLOW_TABLEX, 32'(FLOW_LOG), temporary(4), temporary(4), NO_REGISTER);         // 1 + T_k
      9:  logarithm = micro(FLOW_MULX, LESS_ONE, temporary(3), temporary(0), temporary(3));               // z
      10: logarithm = micro(FLOW_NORMX, '0, temporary(5), temporary(3), NO_REGISTER);                     // z normalized
      11: logarithm = micro(FLOW_MULX, '0, temporary(6), temporary(3), temporary(3));                     // z^2
      12: logarithm = micro(FLOW_MULX, FIRST_PAIR, temporary(0), temporary(3), NO_REGISTER);              // 1 - z/2
      13: logarithm = micro(FLOW_MULX, SECOND_PAIR, temporary(8), temporary(3), NO_REGISTER);             // 1/3 - z/4
      14: logarithm = micro(FLOW_MULX, THIRD_PAIR, temporary(9), temporary(3), NO_REGISTER);              // 1/5 - z/6
      15: logarithm = micro(FLOW_SELECTX, 32'(FLOW_SMALL), temporary(5), temporary(5), temporary(1));     // kept's lead
      16: logarithm = micro(FLOW_SELECTX, 32'(FLOW_KEPT), temporary(3), temporary(3), temporary(5));      // the lead
      17: logarithm = micro(FLOW_MULX, BY_LOG2_E, temporary(3), temporary(3), NO_REGISTER);               // log2 e lead
      18: logarithm = micro(FLOW_MULX, BY_SEVENTH, temporary(1), temporary(6), NO_REGISTER);              // z^2/7
      19: logarithm = micro(FLOW_MULX, '0, temporary(5), temporary(6), temporary(6));                     // z^4
      20: logarithm = micro(FLOW_MULX, '0, temporary(6), temporary(6), temporary(8));                     // its z^2 term
      21: logarithm = micro(FLOW_ADDX, '0, temporary(9), temporary(9), temporary(1));                     // 1/5 - z/6 + z^2/7
      22: logarithm = micro(FLOW_MULX, '0, temporary(5), temporary(5), temporary(9));                     // its z^4 term
      23: logarithm = micro(FLOW_ADDX, '0, temporary(0), temporary(0), temporary(6));
      24: logarithm = micro(FLOW_ADDX, '0, temporary(0), temporary(0), temporary(5));                     // Q
      25: logarithm = micro(FLOW_MULX, '0, temporary(0), temporary(3), temporary(0));                     // the series
      26: logarithm = micro(FLOW_STEP, 32'(STEP_LOG_SUM), temporary(0), temporary(4), temporary(0));      // the log
      27: logarithm = micro(FLOW_MULX, '0, temporary(0), temporary(0), temporary(2));                     // y log
      default: logarithm = micro(FLOW_FLOATX, 32'(1) << FLOW_INEXACT | 32'(1) << FLOW_NOTED_EXACT, result,
                                 temporary(0), temporary(7));                                              // rounded
    endcase
  endfunction
  // FSIN's or FCOS's general micro-op n (its value's name in the comment), of x into result; `function_bit` the
  // cosine's FLOW_COSINE (TRIG_CLASS's, REDUCEX's)
  function automatic uop_t trig(input int n, input register_t x, input register_t result, input logic [31:0] function_bit);
    case (n)
      0:  trig = micro(FLOW_STEP, 32'(STEP_TRIG_CLASS) | function_bit | 32'(1) << FLOW_BRANCHES, temporary(7), x,
                       NO_REGISTER);                                                               // the class
      1:  trig = micro(FLOW_STEP, 32'(STEP_TRIG_X), temporary(0), x, NO_REGISTER);                // |x|
      2:  trig = micro(FLOW_MULX, BY_TWO_OVER_PI, temporary(1), temporary(0), NO_REGISTER);       // x/P
      3:  trig = micro(FLOW_SHIFTX, 32'd82, temporary(1), temporary(1), NO_REGISTER);             // q
      4:  trig = micro(FLOW_REDUCEX, function_bit, temporary(2), x, temporary(1));                // a
      5:  trig = micro(FLOW_STEP, 32'(STEP_TRIG_T), temporary(3), temporary(2), NO_REGISTER);     // t
      6:  trig = micro(FLOW_STEP, 32'(STEP_TRIG_LEAD), temporary(4), temporary(2), temporary(0)); // the lead
      7:  trig = micro(FLOW_TABLEX, 32'(FLOW_TRIG_FIRST), temporary(5), temporary(2), NO_REGISTER);    // S'
      8:  trig = micro(FLOW_TABLEX, 32'(FLOW_TRIG_SECOND), temporary(6), temporary(2), NO_REGISTER);   // C'
      9:  trig = micro(FLOW_MULX, '0, temporary(3), temporary(3), temporary(3));                  // u
      10: trig = micro(FLOW_MULX, '0, temporary(4), temporary(6), temporary(4));                  // X
      11: trig = micro(FLOW_MULX, SINE_SERIES, temporary(6), temporary(3), NO_REGISTER);          // q_s
      12: trig = micro(FLOW_MULX, COSINE_SERIES, temporary(1), temporary(3), NO_REGISTER);        // q_c
      13: trig = micro(FLOW_MULX, '0, temporary(0), temporary(5), temporary(3));                  // S' u
      14: trig = micro(FLOW_MULX, '0, temporary(2), temporary(4), temporary(3));                  // X u
      15: trig = micro(FLOW_ADDX, '0, temporary(5), temporary(5), temporary(4));                  // S' + X
      16: trig = micro(FLOW_MULX, '0, temporary(4), temporary(2), temporary(6));                  // X u q_s
      17: trig = micro(FLOW_MULX, '0, temporary(0), temporary(0), temporary(1));                  // S' u q_c
      18: trig = micro(FLOW_ADDX, '0, temporary(0), temporary(0), temporary(4));                  // their sum
      19: trig = micro(FLOW_ADDX, '0, temporary(0), temporary(5), temporary(0));                  // sin a or cos a
      default: trig = micro(FLOW_FLOATX, 32'(1) << FLOW_INEXACT | 32'(1) << FLOW_NOTED_SIGN, result, temporary(0),
                            temporary(7));                                                         // rounded
    endcase
  endfunction
  // FSINCOS's general micro-op n, of x into sine (ST(0)) and cosine (the pushed name): the shared ones, then
  // each function's, the sine's in T2 to T6 and T10, the cosine's in T8 and T11 to T14
  function automatic uop_t sincos(input int n, input register_t x, input register_t sine, input register_t cosine);
    localparam logic [31:0] COSINE_BIT = 32'(1) << FLOW_COSINE;
    case (n)
      0:  sincos = micro(FLOW_STEP, 32'(STEP_TRIG_CLASS) | 32'(1) << FLOW_BRANCHES, temporary(7), x, NO_REGISTER);   // the class
      1:  sincos = micro(FLOW_STEP, 32'(STEP_TRIG_X), temporary(0), x, NO_REGISTER);              // |x|
      2:  sincos = micro(FLOW_MULX, BY_TWO_OVER_PI, temporary(1), temporary(0), NO_REGISTER);     // x/P
      3:  sincos = micro(FLOW_SHIFTX, 32'd82, temporary(1), temporary(1), NO_REGISTER);           // q
      4:  sincos = micro(FLOW_REDUCEX, '0, temporary(2), x, temporary(1));                        // the sine's a
      5:  sincos = micro(FLOW_REDUCEX, COSINE_BIT, temporary(8), x, temporary(1));                // the cosine's a
      6:  sincos = micro(FLOW_STEP, 32'(STEP_TRIG_T), temporary(3), temporary(2), NO_REGISTER);   // t
      7:  sincos = micro(FLOW_STEP, 32'(STEP_TRIG_LEAD), temporary(4), temporary(2), temporary(0));     // the sine's lead
      8:  sincos = micro(FLOW_TABLEX, 32'(FLOW_TRIG_FIRST), temporary(5), temporary(2), NO_REGISTER);   // its S'
      9:  sincos = micro(FLOW_TABLEX, 32'(FLOW_TRIG_SECOND), temporary(6), temporary(2), NO_REGISTER);  // its C'
      10: sincos = micro(FLOW_STEP, 32'(STEP_TRIG_LEAD), temporary(11), temporary(8), temporary(0));    // the cosine's lead
      11: sincos = micro(FLOW_TABLEX, 32'(FLOW_TRIG_FIRST), temporary(12), temporary(8), NO_REGISTER);  // its S'
      12: sincos = micro(FLOW_TABLEX, 32'(FLOW_TRIG_SECOND), temporary(13), temporary(8), NO_REGISTER); // its C'
      13: sincos = micro(FLOW_MULX, '0, temporary(3), temporary(3), temporary(3));                // u
      14: sincos = micro(FLOW_MULX, '0, temporary(4), temporary(6), temporary(4));                // the sine's X
      15: sincos = micro(FLOW_MULX, '0, temporary(11), temporary(13), temporary(11));             // the cosine's X
      16: sincos = micro(FLOW_MULX, SINE_SERIES, temporary(9), temporary(3), NO_REGISTER);        // q_s
      17: sincos = micro(FLOW_MULX, COSINE_SERIES, temporary(1), temporary(3), NO_REGISTER);      // q_c
      18: sincos = micro(FLOW_MULX, '0, temporary(10), temporary(5), temporary(3));               // the sine's S' u
      19: sincos = micro(FLOW_MULX, '0, temporary(14), temporary(12), temporary(3));              // the cosine's
      20: sincos = micro(FLOW_MULX, '0, temporary(6), temporary(4), temporary(3));                // the sine's X u
      21: sincos = micro(FLOW_MULX, '0, temporary(13), temporary(11), temporary(3));              // the cosine's
      22: sincos = micro(FLOW_ADDX, '0, temporary(5), temporary(5), temporary(4));                // the sine's S' + X
      23: sincos = micro(FLOW_ADDX, '0, temporary(12), temporary(12), temporary(11));             // the cosine's
      24: sincos = micro(FLOW_MULX, '0, temporary(4), temporary(6), temporary(9));                // the sine's X u q_s
      25: sincos = micro(FLOW_MULX, '0, temporary(11), temporary(13), temporary(9));              // the cosine's
      26: sincos = micro(FLOW_MULX, '0, temporary(10), temporary(10), temporary(1));              // the sine's S' u q_c
      27: sincos = micro(FLOW_MULX, '0, temporary(14), temporary(14), temporary(1));              // the cosine's
      28: sincos = micro(FLOW_ADDX, '0, temporary(10), temporary(10), temporary(4));              // the sine's two
      29: sincos = micro(FLOW_ADDX, '0, temporary(14), temporary(14), temporary(11));             // the cosine's
      30: sincos = micro(FLOW_ADDX, '0, temporary(10), temporary(5), temporary(10));              // sin a or cos a
      31: sincos = micro(FLOW_ADDX, '0, temporary(14), temporary(12), temporary(14));             // the cosine's
      32: sincos = micro(FLOW_FLOATX, 32'(1) << FLOW_INEXACT | 32'(1) << FLOW_NOTED_SIGN, cosine, temporary(14),
                         temporary(7));                                                            // the cosine
      default: sincos = micro(FLOW_FLOATX, 32'(1) << FLOW_INEXACT | 32'(1) << FLOW_NOTED_SIGN
                                           | 32'(1) << FLOW_QUIET_C1, sine, temporary(10), temporary(7));   // the sine
    endcase
  endfunction
  // FPTAN's pushed value, by x (x87_decode's micro-op)
  function automatic uop_t tangent_one(input register_t x, input register_t pushed);
    tangent_one = '0;
    tangent_one.kind = KIND_X87;
    tangent_one.size = 2'd2;
    tangent_one.function_code = 4'(X87_CONSTANT);
    tangent_one.immediate = 32'(CONSTANT_TANGENT_ONE);
    tangent_one.destination = pushed;
    tangent_one.source_b = x;
  endfunction
  // FPTAN's general micro-op n, of x into the tangent (ST(0)) and the pushed value: FSINCOS's to its sums (the
  // sine's N in T10, the cosine's D in T14), then the division
  function automatic uop_t tangent(input int n, input register_t x, input register_t result, input register_t pushed);
    case (n)
      32: tangent = micro(FLOW_NORMX, 32'(1) << FLOW_AT_ZERO, temporary(1), temporary(14), NO_REGISTER);  // D normalized
      33: tangent = micro(FLOW_STEP, 32'(STEP_TAN_NORM), temporary(0), temporary(10), temporary(14));     // N normalized
      34: tangent = micro(FLOW_TABLEX, 32'(FLOW_RECIPROCAL), temporary(3), temporary(1), NO_REGISTER);    // D's seed
      35: tangent = micro(FLOW_MULX, '0, temporary(1), temporary(1), temporary(3));             // D0
      36: tangent = micro(FLOW_MULX, '0, temporary(0), temporary(0), temporary(3));             // N0
      37: tangent = micro(FLOW_MULX, COMPLEMENT, temporary(3), temporary(1), temporary(1));     // D1
      38: tangent = micro(FLOW_MULX, COMPLEMENT, temporary(0), temporary(0), temporary(1));     // N1
      39: tangent = micro(FLOW_MULX, COMPLEMENT, temporary(1), temporary(3), temporary(3));     // D2
      40: tangent = micro(FLOW_MULX, COMPLEMENT, temporary(0), temporary(0), temporary(3));     // N2
      41: tangent = micro(FLOW_MULX, COMPLEMENT, temporary(0), temporary(0), temporary(1));     // N3
      42: tangent = tangent_one(x, pushed);                                                    // the pushed 1.0
      43: tangent = micro(FLOW_FLOATX, 32'(1) << FLOW_INEXACT | 32'(1) << FLOW_NOTED_SIGN, result, temporary(0),
                          temporary(7));                                                       // tan x
      default: tangent = sincos(n, x, NO_REGISTER, NO_REGISTER);
    endcase
  endfunction
  function automatic register_t st(input logic [2:0] k, input x87_stack_t s);
    st = full_register(X87_NAME + int'(s.names[s.top + k]));
  endfunction

  // a special x's end (FSIN's, FCOS's, FSINCOS's, FPTAN's): TRIG_CLASS of the function into its register
  // (FSINCOS's cosine first, into the pushed name; FPTAN's pushed value first, then the sine's)
  function automatic uop_t special_end(input logic cosine, input register_t x, input register_t result);
    special_end = micro(FLOW_STEP, 32'(STEP_TRIG_CLASS) | 32'(cosine) << FLOW_COSINE, result, x, NO_REGISTER);
  endfunction

  logic ends;                         // a special x, its last micro-ops now
  int   total, left;                  // the flow's micro-ops (a general x's); those from this clock's on
  assign waits = (instruction == FLOWS_FSIN || instruction == FLOWS_FCOS || instruction == FLOWS_FSINCOS
                  || instruction == FLOWS_FPTAN) && step != '0;
  assign ends = waits && special;
  assign total = instruction == FLOWS_FPATAN ? FPATAN_UOPS : instruction == FLOWS_FSINCOS ? SINCOS_UOPS
               : instruction == FLOWS_FPTAN ? TANGENT_UOPS : instruction == FLOWS_F2XM1 ? EXPONENTIAL_UOPS
               : instruction == FLOWS_FYL2X || instruction == FLOWS_FYL2XP1 ? LOGARITHM_UOPS : TRIG_UOPS;
  assign left = total - 4 * int'(step);
  always_comb begin
    count = ends ? (instruction == FLOWS_FSINCOS || instruction == FLOWS_FPTAN ? 3'd2 : 3'd1)
          : left >= 4 ? 3'd4 : 3'(left);
    more = !ends && left > 4;
    for (int k = 0; k < UOPS_PER_INSTRUCTION; k++)
      if (3'(k) >= count) uops[k] = '0;
      else case (instruction)
        FLOWS_FPATAN:  uops[k] = fpatan(4 * int'(step) + k, st(3'd1, stack), st(3'd0, stack), st(3'd1, stack));
        FLOWS_F2XM1:   uops[k] = exponential(4 * int'(step) + k, st(3'd0, stack), st(3'd0, stack));
        FLOWS_FYL2X, FLOWS_FYL2XP1:
                       uops[k] = logarithm(4 * int'(step) + k, st(3'd1, stack), st(3'd0, stack), st(3'd1, stack),
                                           32'(instruction == FLOWS_FYL2XP1) << FLOW_PLUS_ONE);
        FLOWS_FSINCOS: uops[k] = ends ? special_end(k == 0, st(3'd0, stack), k == 0 ? st(3'd7, stack) : st(3'd0, stack))
                                      : sincos(4 * int'(step) + k, st(3'd0, stack), st(3'd0, stack), st(3'd7, stack));
        FLOWS_FPTAN:   uops[k] = ends ? (k == 0 ? tangent_one(st(3'd0, stack), st(3'd7, stack))
                                                : special_end(1'b0, st(3'd0, stack), st(3'd0, stack)))
                                      : tangent(4 * int'(step) + k, st(3'd0, stack), st(3'd0, stack), st(3'd7, stack));
        default:       uops[k] = ends ? special_end(instruction == FLOWS_FCOS, st(3'd0, stack), st(3'd0, stack))
                                      : trig(4 * int'(step) + k, st(3'd0, stack), st(3'd0, stack),
                                             32'(instruction == FLOWS_FCOS) << FLOW_COSINE);
      endcase
  end
endmodule
