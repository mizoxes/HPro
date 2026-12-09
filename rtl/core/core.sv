// core: milestone M1's out-of-order core (step4_plan.md, spec §4). Its
// pipeline, a clock each:
//   fetch  the fetch queue asks memory for 16-byte blocks in order;
//   decode one instruction from the queue's head into one micro-op;
//   rename its sources looked up in the map; a ROB entry and a queue slot;
//   select the integer queue grants each port's oldest ready micro-op;
//   read   its operands: the ROB by tag, else the architectural file;
//   execute the result, written to its ROB entry; a micro-op granted the
//          clock after its producer takes the producer's result from the
//          bypass (the ROB has it only from the next clock);
//   retire the ROB's head, once done, into the architectural file.
// No prediction yet: fetch runs on in order, and a taken branch redirects
// the clock after it retires, dropping everything younger (M4 adds the
// predictor).
module core
  import hpro_pkg::*;
(
  input  logic             clk,
  input  logic             reset,
  // instruction memory: a block asked for in one clock is answered in the next
  output logic             fetch_request,
  output logic [31:4]      fetch_block,
  input  logic [127:0]     fetch_bytes,
  // retirement and the architectural state, for the testbench
  output logic             retired,
  output logic [31:0]      retired_eip,
  output logic [7:0][31:0] registers,
  output flags_t           flags,
  output logic             decode_unknown    // the decoder is held at an instruction outside M1's subset
);
  localparam int PORTS = 2;

  // ---- retirement's redirect: the clock after a taken branch retires, everything is dropped ----
  logic        retire, retire_redirect, flush;
  logic [31:0] retire_target, flush_target;
  always_ff @(posedge clk) begin
    flush <= !reset && retire && retire_redirect;
    flush_target <= retire_target;
  end

  // ---- fetch and decode ----
  logic [15:0][7:0] window;
  logic [4:0]       available;
  logic [3:0]       taken;
  fetch_queue u_fetch (.clk, .reset, .fetch_request, .fetch_block, .fetch_bytes, .window, .available, .taken,
                       .redirect(flush), .redirect_target(flush_target));

  logic [31:0] decode_eip;                   // the window's first byte's address
  logic        decode_valid, unknown;
  logic [3:0]  length;
  uop_t        decode_uop;
  decoder u_decoder (.window, .available, .eip(decode_eip), .valid(decode_valid), .length, .unknown,
                     .uop(decode_uop));
  assign decode_unknown = decode_valid && unknown;

  // the decoded micro-op, waiting for rename
  logic        decoded_valid, dispatch, take;
  uop_t        decoded_uop;
  logic [31:0] decoded_eip;
  assign take = decode_valid && !unknown && (!decoded_valid || dispatch) && !flush;
  assign taken = take ? length : 4'd0;

  always_ff @(posedge clk) begin
    if (reset) decode_eip <= '0;
    else if (flush) decode_eip <= flush_target;
    else if (take) decode_eip <= decode_eip + 32'(length);
    if (reset || flush) decoded_valid <= 1'b0;
    else if (take) begin
      decoded_valid <= 1'b1;
      decoded_uop <= decode_uop;
      decoded_eip <= decode_eip;
    end else if (dispatch) decoded_valid <= 1'b0;
  end

  // ---- rename and dispatch ----
  logic       rob_full, queue_full;
  tag_t       new_tag;
  logic [2:0] in_rob, issued;
  tag_t [2:0] source_tag;
  assign dispatch = decoded_valid && !rob_full && !queue_full && !flush;

  tag_t      retire_tag;
  register_t retire_destination;
  logic      retire_writes_flags;
  rename u_rename (.clk, .reset, .flush, .allocate(dispatch), .uop(decoded_uop), .new_tag,
                   .a_in_rob(in_rob[0]), .b_in_rob(in_rob[1]), .flags_in_rob(in_rob[2]),
                   .a_tag(source_tag[0]), .b_tag(source_tag[1]), .flags_tag(source_tag[2]),
                   .retire, .retire_tag, .retire_destination, .retire_writes_flags);

  // ---- the integer queue: select ----
  logic [PORTS-1:0]      granted, issue_valid;
  tag_t [PORTS-1:0]      granted_tag, issue_tag;
  uop_t [PORTS-1:0]      issue_uop;
  logic [PORTS-1:0][2:0] issue_in_rob;
  tag_t [PORTS-1:0][2:0] issue_source;
  integer_queue u_queue (.clk, .reset, .flush, .write(dispatch), .write_uop(decoded_uop), .write_tag(new_tag),
                         .write_in_rob(in_rob), .write_waiting(in_rob & ~issued), .write_source(source_tag),
                         .full(queue_full), .granted, .granted_tag, .issue_valid, .issue_uop, .issue_tag,
                         .issue_in_rob, .issue_source);

  // ---- read and execute ----
  logic [31:0]              architectural [8];
  flags_t                   architectural_flags;
  tag_t [PORTS*3-1:0]       read_tag;
  logic [PORTS*3-1:0]       read_hit;
  logic [PORTS*3-1:0][31:0] read_value;
  flags_t [PORTS*3-1:0]     read_flags;
  // the execute stage: its micro-ops, their operands as read, and which port's last result replaces each
  logic [PORTS-1:0]           x_valid;
  uop_t [PORTS-1:0]           x_uop;
  tag_t [PORTS-1:0]           x_tag;
  logic [PORTS-1:0][31:0]     x_a, x_b;
  flags_t [PORTS-1:0]         x_flags;
  logic [PORTS-1:0][2:0][PORTS-1:0] x_bypass;    // [port][source][from port]
  // its results (to the ROB) and the same, registered (the bypass)
  logic [PORTS-1:0][31:0]     result, target, last_result;
  flags_t [PORTS-1:0]         result_flags, last_flags;
  logic [PORTS-1:0]           redirect;
  genvar p, k;
  generate
  for (p = 0; p < PORTS; p++) begin : g_port
    // read: the ROB when the producer is still there, else the architectural file
    for (k = 0; k < 3; k++) begin : g_read
      assign read_tag[p * 3 + k] = issue_source[p][k];
    end
    logic [31:0] a_register, b_register;
    flags_t      flags_in;
    assign a_register = !issue_uop[p].source_a.valid ? 32'd0
                      : issue_in_rob[p][0] && read_hit[p * 3] ? read_value[p * 3]
                      : architectural[issue_uop[p].source_a.number];
    assign b_register = !issue_uop[p].source_b.valid ? 32'd0
                      : issue_in_rob[p][1] && read_hit[p * 3 + 1] ? read_value[p * 3 + 1]
                      : architectural[issue_uop[p].source_b.number];
    assign flags_in = issue_in_rob[p][2] && read_hit[p * 3 + 2] ? read_flags[p * 3 + 2] : architectural_flags;
    always_ff @(posedge clk) begin
      x_valid[p] <= !reset && !flush && issue_valid[p];
      x_uop[p] <= issue_uop[p];
      x_tag[p] <= issue_tag[p];
      x_a[p] <= a_register;
      x_b[p] <= b_register;
      x_flags[p] <= flags_in;
      // (a producer executing now: its result reaches the ROB only at this clock's end)
      for (int j = 0; j < 3; j++)
        for (int f = 0; f < PORTS; f++)
          x_bypass[p][j][f] <= issue_in_rob[p][j] && x_valid[f] && x_tag[f] == issue_source[p][j];
      last_result[p] <= result[p];
      last_flags[p] <= result_flags[p];
    end

    // execute
    logic [31:0] a, b;
    flags_t      flags_operand;
    always_comb begin
      a = x_a[p];
      b = x_b[p];
      flags_operand = x_flags[p];
      for (int f = 0; f < PORTS; f++) begin
        if (x_bypass[p][0][f]) a = last_result[f];
        if (x_bypass[p][1][f]) b = last_result[f];
        if (x_bypass[p][2][f]) flags_operand = last_flags[f];
      end
    end
    integer_unit #(.SHIFTER(p == 0)) u_unit (.uop(x_uop[p]), .a_register(a), .b_register(b),
                                            .flags_in(flags_operand), .value(result[p]),
                                            .flags(result_flags[p]), .redirect(redirect[p]), .target(target[p]));
  end
  endgenerate

  // ---- the ROB and retirement ----
  logic [31:0] retire_value, retire_eip;
  flags_t      retire_flags;
  rob #(.PORTS(PORTS), .READS(PORTS * 3)) u_rob (
    .clk, .reset, .flush, .hold(flush),
    .allocate(dispatch), .allocate_destination(decoded_uop.destination),
    .allocate_writes_flags(decoded_uop.writes_flags), .allocate_eip(decoded_eip),
    .tail_tag(new_tag), .full(rob_full),
    .issued(granted), .issued_tag(granted_tag),
    .complete(x_valid), .complete_tag(x_tag), .complete_value(result), .complete_flags(result_flags),
    .complete_redirect(redirect), .complete_target(target),
    .query_tag(source_tag), .query_issued(issued),
    .read_tag, .read_hit, .read_value, .read_flags,
    .retire, .retire_tag, .retire_destination, .retire_writes_flags, .retire_value, .retire_flags,
    .retire_eip, .retire_redirect, .retire_target);

  always_ff @(posedge clk) begin
    if (reset) begin
      for (int r = 0; r < 8; r++) architectural[r] <= '0;
      architectural_flags <= '0;
    end else if (retire) begin
      if (retire_destination.valid) architectural[retire_destination.number] <= retire_value;
      if (retire_writes_flags) architectural_flags <= retire_flags;
    end
  end

  assign retired = retire;
  assign retired_eip = retire_eip;
  always_comb for (int r = 0; r < 8; r++) registers[r] = architectural[r];
  assign flags = architectural_flags;
endmodule
