// integer_port: one integer port after its grant (spec §4), a clock each:
//   read    the operands: a register from an integer write stage or the
//           load's when its producer is there, else the ROB (by tag), else
//           the architectural file; a high byte moved down, the immediate in
//           b, a shift's count. A micro-op granted on a speculative ready bit
//           is cancelled here by its load's failure;
//   execute the integer unit; a source whose producer was in an integer
//           execute stage at read takes that result from its write stage now;
//   write   the result into its ROB entry (the core's ROB port), and
//           meanwhile bypassed to consumers.
module integer_port
  import hpro_pkg::*;
#(
  parameter bit SHIFTER = 1'b0               // this port has the shifter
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
  input  logic [REGISTERS-1:0][31:0]          architectural,
  input  flags_t                              architectural_flags,
  // every integer port's execute and write stages (this one's among them)
  input  logic [INTEGER_PORTS-1:0]            all_x_valid,
  input  tag_t [INTEGER_PORTS-1:0]            all_x_tag,
  input  logic [INTEGER_PORTS-1:0]            all_w_valid,
  input  tag_t [INTEGER_PORTS-1:0]            all_w_tag,
  input  logic [INTEGER_PORTS-1:0][31:0]      all_w_result,
  input  flags_t [INTEGER_PORTS-1:0]          all_w_flags,
  // the load's write stage: its value (read by a consumer granted on its early wakeup), or its failure
  input  logic                                load_valid,
  input  tag_t                                load_tag,
  input  logic [31:0]                         load_value,
  input  logic                                load_failed,
  // this port's execute stage, and its write stage
  output logic                                x_valid,
  output tag_t                                x_tag,
  output logic                                w_valid,
  output tag_t                                w_tag,
  output logic [31:0]                         w_result,
  output flags_t                              w_flags,
  output logic                                w_redirect,       // a redirect: a jump taken, a POPF changing DF
  output logic [31:0]                         w_target
);
  // read
  logic [2:0][INTEGER_PORTS-1:0] writing;      // [source][port]: the producer is in that port's write stage
  logic [1:0]                    loaded;       // [source]: the producer is the load in its write stage
  logic [31:0]                   a_register, b_register;
  flags_t                        flags_in;
  always_comb begin
    for (int j = 0; j < 3; j++) writing[j] = producer_in(issue_in_rob[j], issue_source[j], all_w_valid, all_w_tag);
    for (int j = 0; j < 2; j++) loaded[j] = load_producer(issue_in_rob[j], issue_source[j], load_valid, load_tag);
    a_register = register_value(issue_uop.source_a, issue_in_rob[0], read_hit[0], read_value[0],
                                architectural[issue_uop.source_a.number], writing[0], all_w_result,
                                loaded[0], load_value);
    b_register = register_value(issue_uop.source_b, issue_in_rob[1], read_hit[1], read_value[1],
                                architectural[issue_uop.source_b.number], writing[1], all_w_result,
                                loaded[1], load_value);
    flags_in = issue_in_rob[2] && read_hit[2] ? read_flags : architectural_flags;
    for (int f = 0; f < INTEGER_PORTS; f++) if (writing[2][f]) flags_in = all_w_flags[f];
  end

  // the execute stage: the operands as execute takes them, and each source's bypass
  uop_t                          x_uop;
  logic [31:0]                   x_a, x_b, x_base;      // operands at the size (b may be the immediate); a's register
  logic [4:0]                    x_count;               // a shift's count
  flags_t                        x_flags;
  logic [2:0][INTEGER_PORTS-1:0] x_bypass;              // [source][from port]
  logic [31:0]                   result, target;
  flags_t                        result_flags;
  logic                          redirect;
  always_ff @(posedge clk) begin
    x_valid <= !reset && !flush && issue_valid && !(issue_speculative && load_failed);
    x_uop <= issue_uop;
    x_tag <= issue_tag;
    x_a <= issue_uop.source_a.high_byte ? {24'd0, a_register[15:8]} : a_register;
    x_base <= a_register;
    x_b <= issue_uop.use_immediate ? issue_uop.immediate
         : issue_uop.source_b.high_byte ? {24'd0, b_register[15:8]} : b_register;
    x_count <= issue_uop.use_immediate ? issue_uop.immediate[4:0] : b_register[4:0];
    x_flags <= flags_in;
    // (a producer executing now: its result is in the write stage when this micro-op executes)
    for (int j = 0; j < 3; j++) x_bypass[j] <= producer_in(issue_in_rob[j], issue_source[j], all_x_valid, all_x_tag);
    w_valid <= !reset && !flush && x_valid;
    w_tag <= x_tag;
    w_result <= result;
    w_flags <= result_flags;
    w_redirect <= redirect;
    w_target <= target;
  end

  // execute
  logic [31:0] a, b, base;
  flags_t      flags_operand;
  always_comb begin
    a = bypassed(x_a, x_bypass[0], x_uop.source_a.high_byte, all_w_result);
    base = bypassed(x_base, x_bypass[0], 1'b0, all_w_result);
    b = bypassed(x_b, x_bypass[1], x_uop.source_b.high_byte, all_w_result);
    flags_operand = x_flags;
    for (int f = 0; f < INTEGER_PORTS; f++) if (x_bypass[2][f]) flags_operand = all_w_flags[f];
  end
  integer_unit #(.SHIFTER(SHIFTER)) u_unit (.uop(x_uop), .a, .b, .base, .count(x_count), .flags_in(flags_operand),
                                           .value(result), .flags(result_flags), .redirect, .target);
endmodule
