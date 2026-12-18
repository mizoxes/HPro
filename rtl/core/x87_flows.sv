// x87_flows: the microcoded x87's flows (step4_plan.md M8c; docs/notes/m8_flows.md) for the decoder's
// sequencer, four micro-ops a clock, the clock's `step` choosing them. FPATAN (y ST(1), x ST(0)): the 29
// micro-ops of x87_arctangent.sv's method (KIND_X87_FLOW: x87_flow.sv's), in the order its schedule found best
// (build/m8/atan29_schedule.py), the specials' CLASS and the base late; their values in the flows' temporaries
// (X87_FLOW + n: build/m8/atan_names.py's, each name reused once its value is dead, at most five live), the
// result FLOATX's into ST(1) (the pop is the instruction's effect, x87_decode's). Combinational.
module x87_flows
  import hpro_pkg::*;
(
  input  logic [4:0]  step,
  input  x87_stack_t  stack,          // the stack before (ST(0)'s and ST(1)'s names)
  output uop_t [UOPS_PER_INSTRUCTION-1:0] uops,
  output logic [2:0]  count,
  output logic        more
);
  localparam int FPATAN_UOPS = 29;
  localparam register_t NO_REGISTER = '0;
  // MULX's forms (its immediate): Goldschmidt's 2 - b, both factors halved, P = v/5 - 1/3
  localparam logic [31:0] COMPLEMENT = 32'(1) << FLOW_COMPLEMENT;
  localparam logic [31:0] HALVED = 32'(1) << FLOW_HALVED;
  localparam logic [31:0] POLYNOMIAL = 32'(1) << FLOW_CONSTANT_B | 32'(FLOW_ONE_FIFTH) << FLOW_B_WHICH
                                     | 32'(1) << FLOW_CONSTANT_ADDEND | 32'(FLOW_ONE_THIRD) << FLOW_ADDEND_WHICH
                                     | 32'(1) << FLOW_ADDEND_NEGATED;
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
      5:  fpatan = micro(FLOW_STEP, 32'(STEP_ATAN_CLASS), temporary(4), y, x);                // the special's
      6:  fpatan = micro(FLOW_ADDX, '0, temporary(3), temporary(1), temporary(3));             // den
      7:  fpatan = micro(FLOW_MULX, '0, temporary(1), temporary(2), temporary(1));             // c q
      8:  fpatan = micro(FLOW_STEP, 32'(STEP_ATAN_NUM), temporary(0), temporary(0), temporary(1));     // num
      9:  fpatan = micro(FLOW_NORMX, 32'(1) << FLOW_AT_ZERO, temporary(1), temporary(3), NO_REGISTER);  // den normalized
      10: fpatan = micro(FLOW_STEP, 32'(STEP_ATAN_NORM), temporary(0), temporary(0), temporary(3));    // num normalized
      11: fpatan = micro(FLOW_TABLEX, 32'(FLOW_RECIPROCAL), temporary(3), temporary(1), NO_REGISTER);   // den's seed
      12: fpatan = micro(FLOW_MULX, '0, temporary(1), temporary(1), temporary(3));             // D0
      13: fpatan = micro(FLOW_MULX, '0, temporary(0), temporary(0), temporary(3));             // N0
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
  function automatic register_t st(input logic [2:0] k, input x87_stack_t s);
    st = full_register(X87_NAME + int'(s.names[s.top + k]));
  endfunction

  assign count = step == 5'(FPATAN_UOPS / 4) ? 3'(FPATAN_UOPS % 4) : 3'd4;
  assign more = step < 5'(FPATAN_UOPS / 4);
  always_comb
    for (int k = 0; k < UOPS_PER_INSTRUCTION; k++)
      uops[k] = 3'(k) < count ? fpatan(4 * int'(step) + k, st(3'd1, stack), st(3'd0, stack), st(3'd1, stack)) : '0;
endmodule
