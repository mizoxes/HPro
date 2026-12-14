// integer_port: one integer port after its grant (spec §4), a clock each:
//   read    the operands: a register from an integer write stage or the
//           load's when its producer is there, else the ROB (by tag), else
//           the architectural file; a high byte moved down, the immediate in
//           b, the third source's register (hpro_pkg's reads_destination). A micro-op granted on a speculative ready
//           bit is cancelled here by its load's failure;
//   execute the integer unit; a source whose producer was in an integer
//           port's finishing stage at read takes that result from its write
//           stage now (a shift's count too: the shifter's amount decoded from
//           each place it may come from, the bypass choosing). A multiply's operands go to the multiplier, a
//           divide's to the divider (port 1's);
//   multiply three clocks: the multiplier's two (the product), then its
//           half, merged, and the flags (a multiply's write stage is its
//           grant's sixth clock: it wakes its consumers from the first);
//   check   a check's three clocks (integer_check.sv: KIND_SYSTEM's and
//           KIND_PROTECTION's micro-ops), with a multiply's timing;
//   write   the result into its ROB entry (the core's ROB port), and
//           meanwhile bypassed to consumers; a branch that went where fetch
//           didn't gives where it went and the front end's state after it
//           (fetch starts again from them: core.sv).
// The finishing stage is whichever is in the write stage next clock: a
// one-clock micro-op's execute, the multiply's or the check's last clock, the divider's
// final one (the queue lets only one write a clock: its grants are blocked
// by a long wakeup three clocks before, and by the divider's write six).
module integer_port
  import hpro_pkg::*;
#(
  parameter bit SHIFTER = 1'b0,              // this port has the shifter
  parameter bit DIVIDER = 1'b0               // ... the divider
) (
  input  logic                                clk,
  input  logic                                reset,
  input  logic                                flush,
  // the micro-op granted last clock, and its sources {flags, b, a}
  input  logic                                issue_valid,
  input  uop_t                                issue_uop,
  input  tag_t                                issue_tag,
  input  logic [2:0]                          issue_in_rob,
  input  tag_t [2:0]                          issue_source,
  input  logic                                issue_speculative,  // granted on a ready bit of age 1
  // the ROB's answers for its sources, the architectural file
  input  logic [2:0]                          read_hit,
  input  logic [2:0][31:0]                    read_value,
  input  flags_t                              read_flags,       // (source 2's)
  input  logic [63:0]                         tsc,              // the time-stamp counter
  input  logic [31:0]                         fetch_base,       // the frame of the addresses in flight (core.sv)
  input  descriptor_t [SEGMENTS-1:0]          descriptors,      // the committed hidden parts (core.sv)
  input  descriptor_t                         task_part,        // ... TR's
  input  logic [REGISTERS-1:0][31:0]          architectural,
  input  flags_t                              architectural_flags,
  // every integer port's finishing and write stages (this one's among them)
  input  logic [INTEGER_PORTS-1:0]            all_finishing_valid,
  input  tag_t [INTEGER_PORTS-1:0]            all_finishing_tag,
  input  logic [INTEGER_PORTS-1:0]            all_w_valid,
  input  tag_t [INTEGER_PORTS-1:0]            all_w_tag,
  input  logic [INTEGER_PORTS-1:0][31:0]      all_w_result,
  input  flags_t [INTEGER_PORTS-1:0]          all_w_flags,
  // the load's write stage: its value (read by a consumer granted on its early wakeup), or its failure
  input  logic                                load_valid,
  input  tag_t                                load_tag,
  input  logic [31:0]                         load_value,
  input  logic                                load_failed,
  // this port's long micro-op three clocks from its write stage; the divider's state, for the queue
  output logic                                long_wake,
  output tag_t                                long_tag,
  output logic                                divider_busy,     // a divide under way, or its remainder not taken
  output logic                                divider_writes_in_6,
  // this port's finishing stage, and its write stage
  output logic                                finishing_valid,
  output tag_t                                finishing_tag,
  output logic                                w_valid,
  output tag_t                                w_tag,
  output logic [31:0]                         w_result,
  output flags_t                              w_flags,
  output logic                                w_redirect,       // a redirect (integer_unit.sv)
  output logic                                w_raises,         // an event (its value the event_t: integer_unit.sv;
                                                                // the divider's #DE, 0)
  output logic [31:0]                         w_target,
  output logic                                w_fell_through,
  output logic                                w_resteer,        // ... a branch's: fetch may start again after it
  output logic [31:0]                         w_resteer_target, // ... where it went
  output front_state_t                        w_resteer_state,  // ... the front end's state after it
  output logic                                w_string_setup,   // a REP string's setup: its batch (for the
  output string_batch_t                       w_string_batch,   // string sequencer)
  output logic                                w_string_miss,    // a REP string's predicted batch was wrong
  output logic [31:0]                         w_string_eip      // ... the instruction's
);
  // read
  logic [2:0][INTEGER_PORTS-1:0] writing;      // [source][port]: the producer is in that port's write stage
  logic [2:0]                    loaded;       // [source]: the producer is the load in its write stage
  logic [31:0]                   a_register, b_register, c_register;
  flags_t                        flags_in;
  always_comb begin
    for (int j = 0; j < 3; j++) writing[j] = producer_in(issue_in_rob[j], issue_source[j], all_w_valid, all_w_tag);
    for (int j = 0; j < 3; j++) loaded[j] = load_producer(issue_in_rob[j], issue_source[j], load_valid, load_tag);
    a_register = register_value(issue_uop.source_a, issue_in_rob[0], read_hit[0], read_value[0],
                                architectural[issue_uop.source_a.number], writing[0], all_w_result,
                                loaded[0], load_value);
    b_register = register_value(issue_uop.source_b, issue_in_rob[1], read_hit[1], read_value[1],
                                architectural[issue_uop.source_b.number], writing[1], all_w_result,
                                loaded[1], load_value);
    c_register = register_value(issue_uop.destination, issue_in_rob[2], read_hit[2], read_value[2],
                                architectural[issue_uop.destination.number], writing[2], all_w_result,
                                loaded[2], load_value);
    flags_in = issue_in_rob[2] && read_hit[2] ? read_flags : architectural_flags;
    for (int f = 0; f < INTEGER_PORTS; f++) if (writing[2][f]) flags_in = all_w_flags[f];
  end

  // the execute stage: the operands as execute takes them, and each source's bypass
  logic                          x_valid;
  uop_t                          x_uop;
  tag_t                          x_tag;
  logic [31:0]                   x_a, x_b, x_base;      // operands at the size (b may be the immediate); a's register
  logic [31:0]                   x_c;                   // the third source's register
  logic [4:0]                    x_count;               // a shift's count
  flags_t                        x_flags;
  logic [2:0][INTEGER_PORTS-1:0] x_bypass;              // [source][from port]
  descriptor_t                   x_source_part, x_destination_part;   // (integer_unit.sv's)
  logic                          issue_image;           // an x87 image's check (PROTECTION_IMAGE)
  string_setup_t                 issue_setup;           // a REP string's setup (its immediate)
  assign issue_image = issue_uop.kind == KIND_PROTECTION && issue_uop.function_code == 4'(PROTECTION_IMAGE);
  assign issue_setup = string_setup_t'(issue_uop.immediate[$bits(string_setup_t)-1:0]);
  logic [31:0]                   result, target;
  flags_t                        result_flags;
  logic                          redirect, fell_through, raises;
  always_ff @(posedge clk) begin
    x_valid <= !reset && !flush && issue_valid && !(issue_speculative && load_failed);
    x_uop <= issue_uop;
    x_tag <= issue_tag;
    x_a <= issue_uop.source_a.high_byte ? {24'd0, a_register[15:8]} : a_register;
    x_base <= a_register;
    x_c <= c_register;
    x_b <= issue_uop.use_immediate ? issue_uop.immediate
         : issue_uop.source_b.high_byte ? {24'd0, b_register[15:8]} : b_register;
    x_count <= issue_uop.use_immediate ? issue_uop.immediate[4:0] : b_register[4:0];
    x_flags <= flags_in;
    // the hidden parts chosen a clock ahead of the checks: none changes while the micro-op is in flight (it
    // waits at dispatch for a segment load: core.sv's segment_waits)
    x_source_part <= descriptors[issue_image ? issue_uop.segment : issue_setup.source_segment];
    x_destination_part <= descriptors[issue_image ? issue_uop.segment : SEGMENT_ES];
    // (a producer executing now: its result is in the write stage when this micro-op executes)
    for (int j = 0; j < 3; j++) x_bypass[j] <= producer_in(issue_in_rob[j], issue_source[j], all_finishing_valid, all_finishing_tag);
    w_valid <= !reset && !flush && finishing_valid;
    w_tag <= finishing_tag;
    w_result <= m3_valid ? m3_value : c3_valid ? check_value
              : divider_finishing ? (divider_overflows ? 32'd0 : quotient) : taking_remainder ? remainder : result;
    w_raises <= x_one_clock && raises || c3_valid && check_raises || divider_finishing && divider_overflows;
    w_flags <= m3_valid ? m3_flags : c3_valid ? check_flags : result_flags;
    w_redirect <= x_one_clock && redirect || c3_valid && check_redirect;
    w_string_setup <= !reset && !flush && c3_valid && c3_setup;
    w_string_miss <= !reset && !flush && c3_valid && c3_check && check_redirect;
    w_string_eip <= check_target;
    w_string_batch <= check_batch;
    w_target <= c3_valid ? check_target : target;
    w_fell_through <= x_one_clock && fell_through;
    // (a far transfer's never resteers: the instructions after it may be in another frame, step4_plan.md M6b3)
    w_resteer <= !reset && !flush && x_one_clock && redirect && x_uop.branch != BRANCH_NONE
              && !(x_uop.kind == KIND_JUMP && x_uop.function_code[JUMP_FAR]);
    w_resteer_target <= fell_through ? x_uop.eip + 32'(x_uop.length) : target;
    w_resteer_state <= front_after(x_uop.front, x_uop, !fell_through);
  end

  // execute
  logic [31:0] a, b, base, c;
  flags_t      flags_operand;
  logic        x_one_clock, taking_remainder;
  always_comb begin
    a = bypassed(x_a, x_bypass[0], x_uop.source_a.high_byte, all_w_result);
    base = bypassed(x_base, x_bypass[0], 1'b0, all_w_result);
    b = bypassed(x_b, x_bypass[1], x_uop.source_b.high_byte, all_w_result);
    c = bypassed(x_c, x_bypass[2], 1'b0, all_w_result);
    flags_operand = x_flags;
    for (int f = 0; f < INTEGER_PORTS; f++) if (x_bypass[2][f]) flags_operand = all_w_flags[f];
    x_one_clock = x_valid && !long_latency(x_uop);
    taking_remainder = x_valid && x_uop.kind == KIND_DIVIDE && x_uop.function_code[DIVIDE_REMAINDER];
  end
  integer_unit #(.SHIFTER(SHIFTER)) u_unit (.uop(x_uop), .a, .b, .base, .c, .shift_amount(shifter_amount),
    .shift_nothing(shifter_nothing), .flags_in(flags_operand), .cpl(architectural[SELECTOR + int'(SEGMENT_CS)][1:0]),
    .fetch_base, .value(result), .flags(result_flags), .redirect, .target, .fell_through, .raises);

  // check: its operands into integer_check, its outcome three clocks later (c3), as a multiply's
  logic          c1_valid, c2_valid, c3_valid;
  tag_t          c1_tag, c2_tag, c3_tag;
  logic          c1_setup, c2_setup, c3_setup, c1_check, c2_check, c3_check;   // a string's setup; its check
  logic [31:0]   check_value, check_target;
  flags_t        check_flags;
  logic          check_redirect, check_raises;
  string_batch_t check_batch;
  integer_check u_check (.clk, .uop(x_uop), .a, .b, .base, .c, .flags_in(flags_operand), .tsc,
    .cpl(architectural[SELECTOR + int'(SEGMENT_CS)][1:0]), .source_part(x_source_part),
    .destination_part(x_destination_part), .task_part, .value(check_value), .flags(check_flags),
    .redirect(check_redirect), .target(check_target), .string_batch(check_batch), .raises(check_raises));
  always_ff @(posedge clk) begin
    c1_valid <= !reset && !flush && x_valid && checks_late(x_uop);
    c2_valid <= !reset && !flush && c1_valid;
    c3_valid <= !reset && !flush && c2_valid;
    {c1_tag, c1_setup, c1_check} <= {x_tag, x_uop.kind == KIND_SYSTEM && x_uop.function_code == 4'(SYSTEM_STRING_SETUP),
                                     x_uop.kind == KIND_SYSTEM && x_uop.function_code == 4'(SYSTEM_STRING_CHECK)};
    {c2_tag, c2_setup, c2_check} <= {c1_tag, c1_setup, c1_check};
    {c3_tag, c3_setup, c3_check} <= {c2_tag, c2_setup, c2_check};
  end

  // a shift's count: as read (or the immediate), else from the write stage the bypass names, each decoded
  logic [INTEGER_PORTS:0][6:0] amounts;
  logic [INTEGER_PORTS:0]      nothings;
  logic [6:0]                  shifter_amount;
  logic                        shifter_nothing;
  genvar                       from;             // (Quartus Lite: genvars declared apart)
  generate
    if (SHIFTER) begin : g_count
      shift_amount u_read (.count(x_count), .op(x_uop.function_code), .size(x_uop.size), .amount(amounts[0]),
                           .nothing(nothings[0]));
      for (from = 0; from < INTEGER_PORTS; from++) begin : g_bypassed
        shift_amount u_bypassed (.count(all_w_result[from][4:0]), .op(x_uop.function_code), .size(x_uop.size),
                                 .amount(amounts[from + 1]), .nothing(nothings[from + 1]));
      end
    end else begin : g_no_count
      assign {amounts, nothings} = '0;
    end
  endgenerate
  always_comb begin
    shifter_amount = amounts[0];
    shifter_nothing = nothings[0];
    for (int f = 0; f < INTEGER_PORTS; f++)
      if (!x_uop.use_immediate && x_bypass[1][f]) begin
        shifter_amount = amounts[f + 1];
        shifter_nothing = nothings[f + 1];
      end
  end

  // multiply: the operands at the size, signed (IMUL) or not, into the multiplier; its stages carry what the
  // last one needs (the product's half, the merge base, the size)
  logic               x_multiply;
  logic signed [32:0] multiplicand, multiplier_operand;
  logic [63:0]        product;
  logic               m1_valid, m2_valid, m3_valid;
  tag_t               m1_tag, m2_tag, m3_tag;
  logic [1:0]         m1_size, m2_size, m3_size;
  logic               m1_signed, m2_signed, m3_signed, m1_high, m2_high, m3_high;
  logic [31:0]        m1_base, m2_base, m3_base;
  function automatic logic signed [32:0] extended(input logic [31:0] v, input logic [1:0] size, input logic signs);
    case (size)
      2'd0:    extended = {{25{signs && v[7]}}, v[7:0]};
      2'd1:    extended = {{17{signs && v[15]}}, v[15:0]};
      default: extended = {signs && v[31], v};
    endcase
  endfunction
  assign x_multiply = x_valid && x_uop.kind == KIND_MULTIPLY;
  assign multiplicand = extended(a, x_uop.size, x_uop.function_code[MULTIPLY_SIGNED]);
  assign multiplier_operand = extended(b, x_uop.size, x_uop.function_code[MULTIPLY_SIGNED]);
  multiplier u_multiplier (.clk, .a(multiplicand), .b(multiplier_operand), .product);
  always_ff @(posedge clk) begin
    m1_valid <= !reset && !flush && x_multiply;
    m2_valid <= !reset && !flush && m1_valid;
    m3_valid <= !reset && !flush && m2_valid;
    {m1_tag, m1_size, m1_signed, m1_high, m1_base} <= {x_tag, x_uop.size, x_uop.function_code[MULTIPLY_SIGNED],
                                                      x_uop.function_code[MULTIPLY_HIGH], c};
    {m2_tag, m2_size, m2_signed, m2_high, m2_base} <= {m1_tag, m1_size, m1_signed, m1_high, m1_base};
    {m3_tag, m3_size, m3_signed, m3_high, m3_base} <= {m2_tag, m2_size, m2_signed, m2_high, m2_base};
  end
  // the last stage: the half (a byte multiply's whole product is AX), merged; CF = OF when the product
  // overflows the size (its bits above the size's not the extension of those below), SF and PF from the
  // result, ZF and AF clear (the model's mul_flags)
  logic [31:0] m3_value, upper;
  flags_t      m3_flags;
  logic        overflow;
  always_comb begin
    case (m3_size)
      2'd0:    m3_value = {m3_base[31:16], product[15:0]};
      2'd1:    m3_value = {m3_base[31:16], m3_high ? product[31:16] : product[15:0]};
      default: m3_value = m3_high ? product[63:32] : product[31:0];
    endcase
    case (m3_size)                             // the product's bits from the size's top bit (signed) or above it
      2'd0:    upper = m3_signed ? product[38:7] : product[39:8];
      2'd1:    upper = m3_signed ? product[46:15] : product[47:16];
      default: upper = m3_signed ? product[62:31] : product[63:32];
    endcase
    overflow = m3_signed ? !(&upper || !(|upper)) : |upper;
    m3_flags = '0;
    m3_flags[CF] = overflow;
    m3_flags[OF] = overflow;
    m3_flags[PF] = ~^product[7:0];
    m3_flags[SF] = m3_size == 2'd0 ? product[7] : m3_size == 2'd1 ? product[15] : product[31];
  end

  // divide (port 1's)
  logic        divider_finishing, divider_wake, divider_overflows;
  tag_t        divider_tag;
  logic [31:0] quotient, remainder;
  generate
    if (DIVIDER) begin : g_divider
      divider u_divider (.clk, .reset, .flush,
        .start(x_valid && x_uop.kind == KIND_DIVIDE && !x_uop.function_code[DIVIDE_REMAINDER]), .start_tag(x_tag),
        .start_signed(x_uop.function_code[DIVIDE_SIGNED]), .start_size(x_uop.size), .dividend_high(a),
        .dividend_low(c), .divisor(b), .take_remainder(taking_remainder), .busy(divider_busy), .wake(divider_wake),
        .writes_in_6(divider_writes_in_6), .tag(divider_tag), .finishing(divider_finishing), .quotient,
        .overflows(divider_overflows), .remainder);
    end else begin : g_no_divider
      assign {divider_busy, divider_wake, divider_writes_in_6, divider_tag, divider_finishing, quotient,
              divider_overflows, remainder} = '0;
    end
  endgenerate

  assign finishing_valid = x_one_clock || m3_valid || c3_valid || divider_finishing;
  assign finishing_tag = m3_valid ? m3_tag : c3_valid ? c3_tag : divider_finishing ? divider_tag : x_tag;
  assign long_wake = m1_valid || c1_valid || divider_wake;
  assign long_tag = m1_valid ? m1_tag : c1_valid ? c1_tag : divider_tag;
endmodule
