// x87_port: the x87 port after its grant (spec §4, step4_plan.md M5), a
// clock each:
//   read    the operands: a and b, x87 words, from the ROB by tag (its x87
//           results), else the x87 file by name, or the write stage or the
//           load's when their producer is there; c, the control word, as an
//           integer port reads a register (the integer and load write stages
//           among the bypasses); cancelled, when granted speculatively, by
//           the load's failure;
//   execute the operation (x87_function_t), its operands taken from the
//           write stage when their producer was there at read (x87's, or
//           an integer port's: the control word): a one-clock one, or a
//           long one's: the adder's (x87_adder.sv: this clock and two
//           more), the exponent unit's (x87_exponent.sv: as the adder's),
//           the microcoded x87's fixed-point unit's (x87_flow.sv: MULX's
//           and FLOATX's as the adder's; a one-clock one's too, a table's
//           word read in the write stage), the multiplier's
//           (x87_multiplier.sv: this and four), or an
//           iterative unit's, the divider's (x87_divider.sv: its clocks by
//           its operands and PC), the BCD unit's (x87_bcd.sv) or the
//           transcendental unit's (x87_transcendental.sv): one micro-op at
//           a time in the three, its write claimed seven clocks ahead;
//   write   the result into its ROB entry, and to its consumers' read and
//           execute stages, and the flags it raised (the adder's, the
//           exponent unit's, the multiplier's, the divider's, the BCD
//           unit's or the transcendental unit's; a compare's or FXAM's, with its
//           condition codes: x87_compare.sv; a stack fault's: IE, SF and
//           its condition codes, with the indefinite); and a branching
//           TRIG_CLASS's class to the front end (`classed`: the
//           sequencer's branch, x87_flows.sv).
// A one-clock micro-op wakes its consumers as it is granted (the x87
// queue's), a long one three clocks before it writes (its first execute
// stage the adder's, its third the multiplier's, an iterative unit's count; its
// read not cancelled),
// so a dependent one executes as its producer writes; a load's consumer is
// granted on the load's early wakeup, to read as the load writes and take
// its value as it executes, from the load's result (x87_queue.sv). The queue grants none whose write would meet
// another's, so at most one micro-op writes, and one wakes, a clock.
module x87_port
  import hpro_pkg::*;
(
  input  logic                           clk,
  input  logic                           reset,
  input  logic                           flush,
  // the micro-op granted last clock, and its sources {c, b, a}
  input  logic                           issue_valid,
  input  uop_t                           issue_uop,
  input  tag_t                           issue_tag,
  input  logic [2:0]                     issue_in_rob,
  input  tag_t [2:0]                     issue_source,
  input  logic                           issue_speculative, // granted on a ready bit of age 1
  // the ROB's answers for a and b (x87) and c (integer), the files
  input  logic [1:0]                     x87_read_hit,
  input  x87_word_t [1:0]                x87_read_value,
  input  x87_word_t [X87_WORDS-1:0]      x87_file,         // the value names', the temporary's, the flows'
  input  logic                           read_hit,
  input  logic [31:0]                    read_value,
  input  logic [REGISTERS-1:0][31:0]     architectural,
  // the producers' finishing and write stages (the control word's); the load's write stage (an x87 value's
  // finishing stage, its failure dropping a consumer granted on its early wakeup) and its result (its write stage)
  input  logic [PRODUCERS-1:0]           all_finishing_valid,
  input  tag_t [PRODUCERS-1:0]           all_finishing_tag,
  input  logic [PRODUCERS-1:0]           all_w_valid,
  input  tag_t [PRODUCERS-1:0]           all_w_tag,
  input  logic [PRODUCERS-1:0][31:0]     all_w_result,
  input  logic                           load_valid,
  input  tag_t                           load_tag,
  input  logic                           load_failed,
  input  logic                           load_result_valid,
  input  tag_t                           load_result_tag,
  input  x87_value_t                     load_result_x87_value,
  // the iterative units: taken (an iterative micro-op granted now would start, two clocks on, before all are
  // free), one claiming its write seven clocks on
  output logic                           iterative_busy,
  output logic                           iterative_claim,
  // the long micro-op three clocks from writing (its consumers woken); the stage that writes next clock
  // (FST's store data takes its result then: store_data_port.sv); the write stage
  output logic                           long_wake,
  output tag_t                           long_wake_tag,
  output logic                           finishing_valid,
  output tag_t                           finishing_tag,
  output logic                           w_valid,
  output tag_t                           w_tag,
  output x87_word_t                      w_result,
  output x87_raised_t                    w_raised,
  output logic                           classed,          // a branching TRIG_CLASS wrote: its operand special
  output logic                           classed_special
);
  // ---- read ----
  function automatic x87_word_t x87_operand(input register_t r, input logic in_rob, input logic hit,
                                            input x87_word_t rob_word, input tag_t source);
    x87_operand = in_rob && hit ? rob_word : x87_file[5'(r.number - register_number_t'(X87_NAME))];
    if (in_rob && w_valid && w_tag == source) x87_operand = w_result;
    if (in_rob && load_result_valid && load_result_tag == source) x87_operand = x87_word(load_result_x87_value);
  endfunction
  logic                     e_valid;
  uop_t                     e_uop;
  tag_t                     e_tag;
  x87_word_t [1:0]          e_operand;
  logic [1:0]               e_from_w, e_from_load;   // [operand]: its producer finishing as it read: this port, or
                                                     // the load (its value in the write stage, or the result, now)
  logic [31:0]              e_control;
  logic [PRODUCERS-1:0]     e_control_bypass;
  // the micro-op's class, decoded as it issues (the iterative units' claims and the long wake come from them
  // early in the clock: the x87 queue's grant reads the claims)
  logic                     e_long, e_multiplies, e_iterative, e_divides, e_converts, e_evaluates, e_exponent;
  logic                     e_flows;                 // a KIND_X87_FLOW micro-op (x87_flow.sv's: its codes its own)
  always_ff @(posedge clk) begin
    e_valid <= !reset && !flush && issue_valid && !(issue_speculative && load_failed);
    e_uop <= issue_uop;
    e_long <= x87_long(issue_uop);
    e_multiplies <= issue_uop.kind == KIND_X87 && issue_uop.function_code == 4'(X87_MULTIPLY);
    e_exponent <= issue_uop.kind == KIND_X87 && issue_uop.function_code == 4'(X87_EXPONENT);
    e_flows <= issue_uop.kind == KIND_X87_FLOW;
    e_iterative <= x87_iterative(issue_uop);
    e_divides <= issue_uop.function_code == 4'(X87_DIVIDER);
    e_converts <= issue_uop.function_code == 4'(X87_BCD);
    e_evaluates <= issue_uop.function_code == 4'(X87_TRANSCENDENTAL);
    e_tag <= issue_tag;
    e_operand[0] <= x87_operand(issue_uop.source_a, issue_in_rob[0], x87_read_hit[0], x87_read_value[0],
                                issue_source[0]);
    e_operand[1] <= x87_operand(issue_uop.source_b, issue_in_rob[1], x87_read_hit[1], x87_read_value[1],
                                issue_source[1]);
    for (int k = 0; k < 2; k++) begin
      e_from_w[k] <= issue_in_rob[k] && finishing_valid && finishing_tag == issue_source[k];
      e_from_load[k] <= issue_in_rob[k] && load_valid && load_tag == issue_source[k];
    end
    e_control <= register_value(full_register(CONTROL), issue_in_rob[2], read_hit,
                                read_value, architectural[CONTROL],
                                producer_in(issue_in_rob[2], issue_source[2], all_w_valid, all_w_tag), all_w_result);
    e_control_bypass <= producer_in(issue_in_rob[2], issue_source[2], all_finishing_valid, all_finishing_tag);
  end

  // ---- execute ----
  // (a producer granted the clock before its consumer writes as the consumer executes)
  x87_word_t [1:0]  operand_word;
  x87_value_t [1:0] operand;                 // (the words' values: every unit's but x87_flow.sv's)
  logic [31:0]      control;
  always_comb begin
    for (int k = 0; k < 2; k++) begin
      operand_word[k] = e_from_w[k] ? w_result : e_from_load[k] ? x87_word(load_result_x87_value) : e_operand[k];
      operand[k] = operand_word[k].value;
    end
    control = bypassed(e_control, e_control_bypass, 1'b0, all_w_result);
  end

  // the constants (D9 E8 to EE): each truncated to 64 bits, whether more bits follow, and whether to nearest
  // it rounds up (HSoC's table, ucode/fpu.uc); a positive constant rounds up when RC is up and it is inexact,
  // or to nearest and its next bits say so
  typedef struct packed {
    logic [14:0] exponent;
    logic [63:0] truncated;
    logic        inexact;
    logic        nearest_up;
  } constant_t;
  function automatic constant_t constant_of(input logic [2:0] which);
    case (which)
      3'(CONSTANT_ONE): constant_of = '{15'h3FFF, 64'h8000000000000000, 1'b0, 1'b0};
      3'(CONSTANT_L2T): constant_of = '{15'h4000, 64'hD49A784BCD1B8AFE, 1'b1, 1'b0};
      3'(CONSTANT_L2E): constant_of = '{15'h3FFF, 64'hB8AA3B295C17F0BB, 1'b1, 1'b1};
      3'(CONSTANT_PI):  constant_of = '{15'h4000, 64'hC90FDAA22168C234, 1'b1, 1'b1};
      3'(CONSTANT_LG2): constant_of = '{15'h3FFD, 64'h9A209A84FBCFF798, 1'b1, 1'b1};
      3'(CONSTANT_LN2): constant_of = '{15'h3FFE, 64'hB17217F7D1CF79AB, 1'b1, 1'b1};
      default:          constant_of = '0;   // CONSTANT_ZERO
    endcase
  endfunction
  constant_t  constant;
  logic [1:0] rounding;                      // RC
  logic       rounds_up;
  assign constant = constant_of(e_uop.immediate[2:0]);
  assign rounding = control[11:10];
  assign rounds_up = constant.inexact && (rounding == 2'd2 || rounding == 2'd0 && constant.nearest_up);

  // FPTAN's pushed value (CONSTANT_TANGENT_ONE, by ST(0)): 1.0; a NaN its quiet form (an SNaN's IE), an infinity
  // or an unsupported value the indefinite (IE); and it raises what keeps the instruction as its tangent does, a
  // denormal's DE, |x| >= 2^63 `unchanged` and C2 (the ROB keeps a raising micro-op and those after it, not those
  // before: the register is written only as the host writes it)
  logic        pushes_one;
  x87_value_t  tangent_one;
  x87_raised_t tangent_one_raised;
  assign pushes_one = e_uop.function_code == 4'(X87_CONSTANT) && e_uop.immediate[2:0] == 3'(CONSTANT_TANGENT_ONE);
  always_comb begin
    tangent_one = '{1'b0, 15'h3FFF, 64'h8000_0000_0000_0000};
    tangent_one_raised = '0;
    if (operand[1].exponent == 15'h7FFF && operand[1].significand[63] && operand[1].significand[62:0] != '0) begin
      tangent_one = operand[1];
      tangent_one.significand[62] = 1'b1;
      tangent_one_raised.exceptions[X87_IE] = !operand[1].significand[62];
    end else if (operand[1].exponent == 15'h7FFF || operand[1].exponent != '0 && !operand[1].significand[63]) begin
      tangent_one = X87_INDEFINITE;
      tangent_one_raised.exceptions[X87_IE] = 1'b1;
    end else if (operand[1].exponent == '0) tangent_one_raised.exceptions[X87_DE] = operand[1].significand != '0;
    else if (operand[1].exponent >= 15'd16446) begin   // (2^63)
      tangent_one_raised.unchanged = 1'b1;
      tangent_one_raised.condition[2] = 1'b1;          // C2 ({C3, C2, C1, C0})
    end
  end

  logic [127:0] windows;                 // a splice's (X87_JOIN): b's significand above a's, from its byte
  assign windows = {operand[1].significand, operand[0].significand} >> {e_uop.immediate[2:1], 4'd0};
  logic [159:0] cut;                     // a cut's (X87_JOIN): b above a, from its byte
  assign cut = {operand[1], operand[0]} >> {e_uop.immediate[7:5], 4'd0};
  x87_value_t result;
  always_comb begin
    result = operand[1];
    case (e_uop.function_code)
      4'(X87_SIGN):        result.sign = !e_uop.immediate[0] && !operand[1].sign;
      4'(X87_CONSTANT):    result = pushes_one ? tangent_one : '{1'b0, constant.exponent, constant.truncated + 64'(rounds_up)};
      4'(X87_JOIN):        if (e_uop.immediate[JOIN_CUTS]) result = '{significand: cut[63:0], default: '0};
                           else if (e_uop.immediate[JOIN_SPLICES]) result = windows[79:0];
                           else result.significand = operand[0].significand;
      4'(X87_STACK_FAULT): result = X87_INDEFINITE;
      default: ;                             // X87_MOVE; the compares (no value)
    endcase
  end
  // a memory operand (FADD m32 and the like: the x87 temporary) a denormal in its format, a single's or a
  // double's (converted, it is normal: its exponent says): the unit raises DE (its load did not)
  x87_value_t memory_operand;
  logic       denormal_operand;
  assign memory_operand = e_uop.source_a.number == register_number_t'(X87_TEMPORARY) ? operand[0] : operand[1];
  assign denormal_operand = memory_operand.exponent != '0
                         && (e_uop.x87_format == X87_FORMAT_SINGLE_OPERAND && memory_operand.exponent < 15'h3F81
                          || e_uop.x87_format == X87_FORMAT_DOUBLE_OPERAND && memory_operand.exponent < 15'h3C01);

  // the compares and FXAM: their condition codes and flags
  x87_raised_t compared;
  x87_compare u_compare (.a(operand[0]), .b(e_uop.function_code == 4'(X87_TEST) ? '0 : operand[1]), .denormal_operand,
                         .unordered_quiet(e_uop.function_code == 4'(X87_COMPARE_UNORDERED)),
                         .examine(e_uop.function_code == 4'(X87_EXAMINE)), .empty(e_uop.immediate[0]),
                         .raised(compared));
  // a stack fault's flags: IE and SF; C1 an overflow's, C3 C2 C0 111 for a compare (unordered), else C2 0 and
  // C3 and C0 kept (the host's)
  x87_raised_t faulted;
  always_comb begin
    faulted = '0;
    faulted.exceptions[X87_IE] = 1'b1;
    faulted.stack_fault = 1'b1;
    faulted.condition = {{2{e_uop.immediate[1]}}, e_uop.immediate[0], e_uop.immediate[1]};   // ({C3, C2, C1, C0})
    faulted.codes_kept = !e_uop.immediate[1];
  end
  logic compares;
  assign compares = e_uop.function_code == 4'(X87_COMPARE) || e_uop.function_code == 4'(X87_COMPARE_UNORDERED)
                 || e_uop.function_code == 4'(X87_TEST) || e_uop.function_code == 4'(X87_EXAMINE);

  // the adder, the exponent unit, the flows' unit (MULX, FLOATX) and the multiplier: their operands now, their
  // results two, two, two and four clocks later; a long micro-op's later stages (e2 to e5), all but the
  // multiplier's leaving after e3
  logic [5:2]  stage_valid, stage_multiplies, stage_exponent, stage_flows;
  tag_t [5:2]  stage_tag;
  x87_value_t  sum, product, adjusted;
  x87_raised_t sum_raised, product_raised, adjusted_raised;
  x87_adder u_adder (.clk, .a(operand[0]), .b(operand[1]), .denormal_operand,
                     .subtract(e_uop.function_code == 4'(X87_SUBTRACT)),
                     .precision(control[9:8]), .rounding, .overflow_masked(control[3]), .underflow_masked(control[4]),
                     .result(sum), .raised(sum_raised));
  x87_exponent u_exponent (.clk, .a(operand[0]), .b(operand[1]),
                           .operation(x87_exponent_operation_t'(e_uop.immediate[1:0])), .rounding,
                           .overflow_masked(control[3]), .underflow_masked(control[4]), .result(adjusted),
                           .raised(adjusted_raised));
  x87_multiplier u_multiplier (.clk, .a(operand[0]), .b(operand[1]), .denormal_operand, .precision(control[9:8]),
                               .rounding, .overflow_masked(control[3]), .underflow_masked(control[4]),
                               .result(product), .raised(product_raised));
  always_ff @(posedge clk) begin
    stage_valid[2] <= !reset && !flush && e_valid && e_long && !e_iterative;
    stage_valid[3] <= !reset && !flush && stage_valid[2];
    stage_valid[4] <= !reset && !flush && stage_valid[3] && stage_multiplies[3];
    stage_valid[5] <= !reset && !flush && stage_valid[4];
    stage_tag <= {stage_tag[4:2], e_tag};
    stage_multiplies <= {stage_multiplies[4:2], e_multiplies};
    stage_exponent <= {stage_exponent[4:2], e_exponent};
    stage_flows <= {stage_flows[4:2], e_flows};
  end
  // the iterative units, the divider, the BCD unit and the transcendental unit: one micro-op at a time in the
  // three, its tag kept from its start
  logic        divider_busy, divider_claim, divider_waking, quotient_finishing;
  logic        bcd_busy, bcd_claim, bcd_waking, converted_finishing;
  logic        function_busy, function_claim, function_waking, evaluated_finishing;
  tag_t        iterative_tag;
  x87_value_t  quotient, converted, evaluated;
  x87_to_normalize_t quotient_to_normalize, function_to_normalize;
  x87_normalized_t   normalized;
  logic              function_normalizing;
  x87_raised_t quotient_raised, converted_raised, evaluated_raised;
  x87_divider u_divider (.clk, .reset, .flush, .start(e_valid && e_iterative && e_divides), .a(operand[0]),
                         .b(operand[1]), .operation(x87_divider_operation_t'(e_uop.immediate[1:0])), .denormal_operand,
                         .precision(control[9:8]), .rounding, .overflow_masked(control[3]),
                         .underflow_masked(control[4]), .busy(divider_busy), .claim(divider_claim),
                         .waking(divider_waking), .finishing(quotient_finishing), .result(quotient),
                         .raised(quotient_raised), .to_normalize(quotient_to_normalize), .normalized);
  x87_bcd u_bcd (.clk, .reset, .flush, .start(e_valid && e_iterative && e_converts), .a(operand[0]), .b(operand[1]),
                 .operation(x87_bcd_operation_t'(e_uop.immediate[0])), .rounding, .busy(bcd_busy), .claim(bcd_claim),
                 .waking(bcd_waking), .finishing(converted_finishing), .result(converted), .raised(converted_raised));
  x87_transcendental u_transcendental (.clk, .reset, .flush, .start(e_valid && e_iterative && e_evaluates),
    .x(operand[1]), .y(operand[0]), .operation(x87_transcendental_operation_t'(e_uop.immediate[2:0])), .rounding,
    .overflow_masked(control[3]), .underflow_masked(control[4]),
    .busy(function_busy), .claim(function_claim), .waking(function_waking), .finishing(evaluated_finishing),
    .result(evaluated), .raised(evaluated_raised), .normalizing(function_normalizing),
    .to_normalize(function_to_normalize), .normalized);
  // the divider's and the transcendental unit's normalize (one runs at a time; the divider's taken each clock)
  x87_to_normalize_t to_normalize;
  assign to_normalize = function_normalizing ? function_to_normalize : quotient_to_normalize;
  x87_normalize u_normalize (.value(to_normalize.value), .top_exponent(to_normalize.top_exponent),
                             .bounded(to_normalize.bounded), .normalized(normalized.normalized),
                             .exponent(normalized.exponent), .unbounded(normalized.unbounded));
  always_ff @(posedge clk) if (e_valid && e_iterative) iterative_tag <= e_tag;
  // the microcoded x87's fixed-point micro-ops: a one-clock one's result now, a table's word the clock after (in
  // the write stage, a block RAM's), MULX's and FLOATX's two clocks after
  x87_word_t   flow_quick, flow_table_word, flow_long;
  x87_raised_t flow_quick_raised, flow_raised;
  logic        flow_special;
  always_ff @(posedge clk) begin
    classed <= !reset && !flush && e_valid && e_flows && e_uop.function_code == 4'(FLOW_STEP)
            && e_uop.immediate[4:0] == 5'(STEP_TRIG_CLASS) && e_uop.immediate[FLOW_BRANCHES];
    classed_special <= flow_special;
  end
  x87_flow u_flow (.clk, .operation(x87_flow_t'(e_uop.function_code)), .immediate(e_uop.immediate),
                   .a(operand_word[0]), .b(operand_word[1]), .rounding, .overflow_masked(control[3]),
                   .underflow_masked(control[4]), .quick(flow_quick), .quick_raised(flow_quick_raised),
                   .special(flow_special), .table_word(flow_table_word),
                   .long_result(flow_long), .long_raised(flow_raised));
  assign iterative_busy = issue_valid && x87_iterative(issue_uop) || e_valid && e_iterative || divider_busy || bcd_busy
                       || function_busy;
  assign iterative_claim = divider_claim || bcd_claim || function_claim;

  logic sum_finishing, adjusted_finishing, flow_finishing, product_finishing;
  assign sum_finishing = stage_valid[3] && !stage_multiplies[3] && !stage_exponent[3] && !stage_flows[3];
  assign flow_finishing = stage_valid[3] && stage_flows[3];
  assign adjusted_finishing = stage_valid[3] && stage_exponent[3];
  assign product_finishing = stage_valid[5];
  assign long_wake = e_valid && e_long && !e_multiplies && !e_iterative || stage_valid[3] && stage_multiplies[3]
                  || divider_waking || bcd_waking || function_waking;
  assign long_wake_tag = divider_waking || bcd_waking || function_waking ? iterative_tag
                       : stage_valid[3] && stage_multiplies[3] ? stage_tag[3] : e_tag;
  assign finishing_valid = e_valid && !e_long || sum_finishing || adjusted_finishing || flow_finishing
                        || product_finishing || quotient_finishing || converted_finishing || evaluated_finishing;
  assign finishing_tag = sum_finishing || adjusted_finishing || flow_finishing ? stage_tag[3]
                       : product_finishing ? stage_tag[5]
                       : quotient_finishing || converted_finishing || evaluated_finishing ? iterative_tag : e_tag;

  // ---- write ----
  // (a TABLEX's word is its block RAM's, read here: w_result that word or the stage's own)
  logic      long_finishing, w_table;
  x87_word_t w_word;
  assign long_finishing = sum_finishing || adjusted_finishing || flow_finishing || product_finishing
                       || quotient_finishing || converted_finishing || evaluated_finishing;
  always_ff @(posedge clk) begin
    w_valid <= !reset && !flush && finishing_valid;
    w_tag <= finishing_tag;
    w_table <= !long_finishing && e_flows && e_uop.function_code == 4'(FLOW_TABLEX);
    w_word <= sum_finishing ? x87_word(sum) : adjusted_finishing ? x87_word(adjusted) : flow_finishing ? flow_long
            : product_finishing ? x87_word(product) : quotient_finishing ? x87_word(quotient)
            : converted_finishing ? x87_word(converted) : evaluated_finishing ? x87_word(evaluated)
            : e_flows ? flow_quick : x87_word(result);
    w_raised <= sum_finishing ? sum_raised : adjusted_finishing ? adjusted_raised : flow_finishing ? flow_raised
              : product_finishing ? product_raised : quotient_finishing ? quotient_raised
              : converted_finishing ? converted_raised : evaluated_finishing ? evaluated_raised
              : e_flows ? flow_quick_raised : compares ? compared
              : e_uop.function_code == 4'(X87_STACK_FAULT) ? faulted : pushes_one ? tangent_one_raised : '0;
  end
  assign w_result = w_table ? flow_table_word : w_word;
endmodule
