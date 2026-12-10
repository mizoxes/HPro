// core: milestone M1's out-of-order core (step4_plan.md, spec §4). Its
// pipeline, a clock each:
//   fetch  the fetch queue asks memory for 16-byte blocks in order;
//   align  up to two instructions found at the ring's head, each lined up;
//   decode each into a micro-op;
//   queue  the micro-ops into the micro-op queue;
//   rename up to three micro-ops: their sources looked up in the map (or
//          an older one of the same clock), a ROB entry and a queue slot each;
//   select the integer queue grants each port's oldest ready micro-op;
//   read   its operands: the ROB by tag, else the architectural file;
//   execute the result, registered;
//   write  the result into its ROB entry. Until the ROB has it, a consumer
//          takes it from the write stage's register: at execute when
//          granted the clock after its producer, at read when the clock
//          after that;
//   retire up to three of the oldest, once done;
//   commit their results into the architectural file.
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
  output logic [2:0]       retired,          // in order: retired[k] only with retired[k - 1]
  output logic [2:0][31:0] retired_eip,
  output logic [7:0][31:0] registers,
  output flags_t           flags,
  output logic             decode_unknown    // rename is held at an instruction outside M1's subset
);
  localparam int PORTS = INTEGER_PORTS;
  localparam int WIDTH = 3;                  // micro-ops renamed a clock, and retired

  // ---- commit: the clock after retirement, its results go into the architectural file and the map ----
  logic [WIDTH-1:0]       committing, commit_writes_flags, commit_redirect;
  tag_t [WIDTH-1:0]       commit_tag;
  register_t [WIDTH-1:0]  commit_destination;
  logic [WIDTH-1:0][31:0] commit_value, commit_eip, commit_target;
  flags_t [WIDTH-1:0]     commit_flags;
  // a taken branch committing: everything after it is dropped, and fetch starts again at its target
  logic                   flush;
  logic [31:0]            flush_target;
  always_comb begin
    flush = |(committing & commit_redirect);
    flush_target = commit_target[0];
    for (int k = 1; k < WIDTH; k++) if (committing[k] && commit_redirect[k]) flush_target = commit_target[k];
  end

  // ---- fetch and align: up to two instructions a clock ----
  logic [31:0][7:0] ring_bytes;
  logic [31:0][3:0] ring_lengths;
  logic [31:0][4:0] ring_ends;
  logic [31:0]      ring_wraps;
  logic [1:0][31:4] half_block;
  logic [5:0]       ring_head, next_head, available;
  fetch_queue u_fetch (.clk, .reset, .fetch_request, .fetch_block, .fetch_bytes, .bytes(ring_bytes),
                       .lengths(ring_lengths), .ends(ring_ends), .wraps(ring_wraps), .half_block,
                       .head(ring_head), .available, .next_head, .redirect(flush), .redirect_target(flush_target));

  // the aligned instructions move on when the micro-op queue has room for two
  logic                  room, advance;
  logic [1:0]            found;
  logic [1:0][15:0][7:0] found_window;
  logic [1:0][3:0]       found_length;
  logic [1:0][31:0]      found_address;
  assign advance = room && !flush;
  align u_align (.bytes(ring_bytes), .lengths(ring_lengths), .ends(ring_ends), .wraps(ring_wraps), .half_block,
                 .head(ring_head), .available, .take(advance), .valid(found), .window(found_window), .length(found_length),
                 .address(found_address), .next_head);

  logic [1:0]            aligned;
  logic [1:0][15:0][7:0] aligned_window;
  logic [1:0][3:0]       aligned_length;
  logic [1:0][31:0]      aligned_eip;
  always_ff @(posedge clk) begin
    if (reset || flush) aligned <= '0;
    else if (advance) begin
      aligned <= found;
      aligned_window <= found_window;
      aligned_length <= found_length;
      aligned_eip <= found_address;
    end
  end

  // ---- decode, registered, then into the micro-op queue (the stages move together) ----
  uop_t [1:0] decoding, decoded;
  logic [1:0] decoded_valid;
  genvar d;
  generate
  for (d = 0; d < 2; d++) begin : g_decoder
    decoder u_decoder (.window(aligned_window[d]), .length(aligned_length[d]), .eip(aligned_eip[d]),
                       .uop(decoding[d]));
  end
  endgenerate
  always_ff @(posedge clk) begin
    if (reset || flush) decoded_valid <= '0;
    else if (advance) begin
      decoded_valid <= aligned;
      decoded <= decoding;
    end
  end
  logic [WIDTH-1:0] uop_valid;                 // the micro-op queue's head, renamed this clock when it can be
  uop_t [WIDTH-1:0] renamed;
  logic [WIDTH-1:0] dispatch;
  logic [1:0]       dispatched;
  uop_queue #(.READS(WIDTH)) u_uops (.clk, .reset, .flush, .write(advance ? decoded_valid : 2'b00), .write_uop(decoded),
                                     .room, .head_valid(uop_valid), .head_uop(renamed), .read_count(dispatched));
  assign decode_unknown = uop_valid[0] && renamed[0].unknown;

  // ---- rename and dispatch: in order, while there is room for three in the ROB and the queue ----
  logic                     rob_room, queue_room;
  tag_t [WIDTH-1:0]         new_tag;
  logic [WIDTH-1:0][2:0]    in_rob;
  tag_t [WIDTH-1:0][2:0]    source_tag;
  logic [WIDTH-1:0][2:0]    issued;
  always_comb begin
    logic going;
    going = rob_room && queue_room && !flush;
    dispatched = '0;
    for (int k = 0; k < WIDTH; k++) begin
      going = going && uop_valid[k] && !renamed[k].unknown;
      dispatch[k] = going;
      dispatched = dispatched + 2'(going);
    end
  end

  logic [PORTS-1:0]      granted;
  tag_t [PORTS-1:0]      granted_tag;
  rename #(.WIDTH(WIDTH), .RETIRES(WIDTH), .PORTS(PORTS)) u_rename (
    .clk, .reset, .flush, .allocate(dispatch), .uop(renamed), .new_tag, .in_rob, .source_tag, .issued,
    .granted, .granted_tag,
    .retire(committing), .retire_tag(commit_tag), .retire_destination(commit_destination),
    .retire_writes_flags(commit_writes_flags));

  // ---- the integer queue: select ----
  logic [PORTS-1:0]      issue_valid;
  tag_t [PORTS-1:0]      issue_tag;
  uop_t [PORTS-1:0]      issue_uop;
  logic [PORTS-1:0][2:0] issue_in_rob;
  tag_t [PORTS-1:0][2:0] issue_source;
  logic [WIDTH-1:0][2:0] waiting;                // the producer is in the ROB and hasn't issued
  assign waiting = in_rob & ~issued;
  integer_queue #(.WIDTH(WIDTH)) u_queue (
    .clk, .reset, .flush, .write(dispatch), .write_uop(renamed), .write_tag(new_tag), .write_in_rob(in_rob),
    .write_waiting(waiting), .write_source(source_tag), .room(queue_room), .granted, .granted_tag,
    .issue_valid, .issue_uop, .issue_tag, .issue_in_rob, .issue_source);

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
  logic [PORTS-1:0][31:0]     x_a, x_b, x_base;     // operands at the size (b may be the immediate); a's register
  logic [PORTS-1:0][4:0]      x_count;              // a shift's count
  flags_t [PORTS-1:0]         x_flags;
  logic [PORTS-1:0][2:0][PORTS-1:0] x_bypass;    // [port][source][from port]
  // its results; the write stage: last clock's, written to the ROB now and bypassed meanwhile
  logic [PORTS-1:0][31:0]     result, target, w_result, w_target;
  flags_t [PORTS-1:0]         result_flags, w_flags;
  logic [PORTS-1:0]           redirect, w_valid, w_redirect;
  tag_t [PORTS-1:0]           w_tag;
  genvar p, s;
  generate
  for (p = 0; p < PORTS; p++) begin : g_port
    // read: the write stage when the producer is there, else the ROB when it is still there, else the
    // architectural file
    for (s = 0; s < 3; s++) begin : g_read
      assign read_tag[p * 3 + s] = issue_source[p][s];
    end
    logic [2:0][PORTS-1:0] writing;            // [source][port]: the producer is in that port's write stage
    always_comb
      for (int j = 0; j < 3; j++)
        for (int f = 0; f < PORTS; f++) writing[j][f] = issue_in_rob[p][j] && w_valid[f] && w_tag[f] == issue_source[p][j];
    logic [31:0] a_register, b_register;
    flags_t      flags_in;
    always_comb begin
      a_register = !issue_uop[p].source_a.valid ? 32'd0
                 : issue_in_rob[p][0] && read_hit[p * 3] ? read_value[p * 3]
                 : architectural[issue_uop[p].source_a.number];
      b_register = !issue_uop[p].source_b.valid ? 32'd0
                 : issue_in_rob[p][1] && read_hit[p * 3 + 1] ? read_value[p * 3 + 1]
                 : architectural[issue_uop[p].source_b.number];
      flags_in = issue_in_rob[p][2] && read_hit[p * 3 + 2] ? read_flags[p * 3 + 2] : architectural_flags;
      for (int f = 0; f < PORTS; f++) begin
        if (writing[0][f]) a_register = w_result[f];
        if (writing[1][f]) b_register = w_result[f];
        if (writing[2][f]) flags_in = w_flags[f];
      end
    end
    always_ff @(posedge clk) begin
      x_valid[p] <= !reset && !flush && issue_valid[p];
      x_uop[p] <= issue_uop[p];
      x_tag[p] <= issue_tag[p];
      // the operands as execute takes them: a high byte moved down, the immediate in b
      x_a[p] <= issue_uop[p].source_a.high_byte ? {24'd0, a_register[15:8]} : a_register;
      x_base[p] <= a_register;
      x_b[p] <= issue_uop[p].use_immediate ? issue_uop[p].immediate
              : issue_uop[p].source_b.high_byte ? {24'd0, b_register[15:8]} : b_register;
      x_count[p] <= issue_uop[p].use_immediate ? issue_uop[p].immediate[4:0] : b_register[4:0];
      x_flags[p] <= flags_in;
      // (a producer executing now: its result is in the write stage when this micro-op executes)
      for (int j = 0; j < 3; j++)
        for (int f = 0; f < PORTS; f++)
          x_bypass[p][j][f] <= issue_in_rob[p][j] && x_valid[f] && x_tag[f] == issue_source[p][j];
      w_valid[p] <= !reset && !flush && x_valid[p];
      w_tag[p] <= x_tag[p];
      w_result[p] <= result[p];
      w_flags[p] <= result_flags[p];
      w_redirect[p] <= redirect[p];
      w_target[p] <= target[p];
    end

    // execute: a result from the write stage replaces what was read (a high byte moved down)
    logic [31:0] a, b, base;
    flags_t      flags_operand;
    always_comb begin
      a = x_a[p];
      b = x_b[p];
      base = x_base[p];
      flags_operand = x_flags[p];
      for (int f = 0; f < PORTS; f++) begin
        if (x_bypass[p][0][f]) begin
          a = x_uop[p].source_a.high_byte ? {24'd0, w_result[f][15:8]} : w_result[f];
          base = w_result[f];
        end
        if (x_bypass[p][1][f]) b = x_uop[p].source_b.high_byte ? {24'd0, w_result[f][15:8]} : w_result[f];
        if (x_bypass[p][2][f]) flags_operand = w_flags[f];
      end
    end
    integer_unit #(.SHIFTER(p == 0)) u_unit (.uop(x_uop[p]), .a, .b, .base, .count(x_count[p]),
                                            .flags_in(flags_operand), .value(result[p]),
                                            .flags(result_flags[p]), .redirect(redirect[p]), .target(target[p]));
  end
  endgenerate

  // ---- the ROB and retirement ----
  logic [WIDTH-1:0]       retire, retire_writes_flags, retire_redirect;
  tag_t [WIDTH-1:0]       retire_tag;
  register_t [WIDTH-1:0]  retire_destination;
  logic [WIDTH-1:0][31:0] retire_target;
  register_t [WIDTH-1:0]  allocate_destination;
  logic [WIDTH-1:0]       allocate_writes_flags;
  logic [WIDTH-1:0][31:0] allocate_eip, retire_value, retire_eip;
  flags_t [WIDTH-1:0]     retire_flags;
  always_comb
    for (int k = 0; k < WIDTH; k++) begin
      allocate_destination[k] = renamed[k].destination;
      allocate_writes_flags[k] = renamed[k].writes_flags;
      allocate_eip[k] = renamed[k].eip;
    end
  rob #(.WIDTH(WIDTH), .RETIRES(WIDTH), .PORTS(PORTS), .READS(PORTS * 3)) u_rob (
    .clk, .reset, .flush, .hold(flush),
    .allocate(dispatch), .allocate_destination, .allocate_writes_flags, .allocate_eip, .new_tag, .room(rob_room),
    .complete(w_valid), .complete_tag(w_tag), .complete_value(w_result), .complete_flags(w_flags),
    .complete_redirect(w_redirect), .complete_target(w_target),
    .read_tag, .read_hit, .read_value, .read_flags,
    .retire, .retire_tag, .retire_destination, .retire_writes_flags, .retire_value, .retire_flags,
    .retire_eip, .retire_redirect, .retire_target);

  // commit (in order: a younger retirement's write to the same register lands last)
  always_ff @(posedge clk) begin
    committing <= reset ? '0 : retire;           // (none while a flush holds retirement)
    commit_tag <= retire_tag;
    commit_redirect <= retire_redirect;
    commit_target <= retire_target;
    commit_destination <= retire_destination;
    commit_writes_flags <= retire_writes_flags;
    commit_value <= retire_value;
    commit_eip <= retire_eip;
    commit_flags <= retire_flags;
    if (reset) begin
      for (int r = 0; r < 8; r++) architectural[r] <= '0;
      architectural_flags <= '0;
    end else
      for (int k = 0; k < WIDTH; k++) begin
        if (committing[k] && commit_destination[k].valid) architectural[commit_destination[k].number] <= commit_value[k];
        if (committing[k] && commit_writes_flags[k]) architectural_flags <= commit_flags[k];
      end
  end

  assign retired = committing;
  assign retired_eip = commit_eip;
  always_comb for (int r = 0; r < 8; r++) registers[r] = architectural[r];
  assign flags = architectural_flags;
endmodule
