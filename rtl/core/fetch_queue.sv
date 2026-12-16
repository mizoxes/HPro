`include "predecode.svh"
// fetch_queue: fetch (step4_plan.md). Asks the code cache for one
// aligned 16-byte block at a time (the answer comes the next clock: a block
// that missed is asked for again, M4d1, nothing else asked for in the
// clock it misses; its line is read over the bus meanwhile) and
// keeps the bytes in a ring of four blocks (so it runs up to three ahead of
// the head's: two let the aligner run dry on long instructions, as a block
// asked for when the head leaves its quarter is aligned two clocks later),
// between `head` (the next
// instruction's first byte) and `tail` (past the newest byte); both carry a
// wrap bit, so the bytes there are tail - head, and nothing moves as the
// head advances. With each byte the ring keeps what an instruction starting
// there would be: its length and where it ends (the next one's start, and
// whether that wraps the ring), and its shape (hpro_pkg: its form, from
// opcode_form, and its micro-ops' count), worked out once as its block arrives (HSoC's
// predecode and instruction_length, D20), each twice: as it is, and with a
// 66h passed on from a prefix alone before it ([1]: 66h changes an
// immediate's size and some shapes). A length needs the bytes up
// to four after its start, so the last five of the newest block get theirs
// when the next block comes (until then their length is 0, unknown). A
// prefix directly before the opcode is counted with its instruction; one
// before another prefix is an instruction of its own, length 1, whose prefix
// the decoders pass on (instruction_shape.sv). A redirect empties the ring
// and starts again at the target, from its offset in its block.
// A block on a page fetch can't map (M6e) arrives faulted: its bytes NOPs
// (core.sv), its quarter marked, so the instructions before it get their
// lengths; one that uses a faulted byte is decoded as its page miss.
// Prediction (step4_plan.md M4a3, M4b): the BTB's ways for a block come
// with it (an entry is kept in the block of its branch's first byte), and
// its gshare row, read with the history as the block was asked for; of the
// ways at or after the stream's start in it, the first predicted taken (any
// kind but a conditional; a conditional by its counter from 2, at its last
// byte's offset xor the history; one crossing into the next block last)
// turns fetch, and the history takes a zero for each conditional before
// the turn (predicted not taken) and a one for a conditional turn: its target (a return's: the return stack's
// top) is asked for the clock after, and the block asked for meanwhile is
// dropped. A branch crossing into the next block carries its turn there
// (`carry`): that block is still asked for, then the target, and it takes
// the jump. Each quarter keeps its jump (where it goes on after the
// branch, the target, the way, the kind, and whether the branch crossed
// into it), its start, its ways' hits (with each one's last byte), its
// gshare row and the history it was read with, and a block always fills a
// quarter from its start (the bytes before a target's offset, and after a
// jump, are no instruction's).
module fetch_queue (
  input  logic          clk,
  input  logic          reset,
  // the code cache: a block asked for in one clock is answered in the next; a miss of a block wanted (its line
  // to be read: the block in flight's)
  output logic          fetch_request,
  output logic [31:4]   fetch_block,
  input  logic [127:0]  fetch_bytes,          // the block asked for in the previous clock, byte 0 lowest
  input  logic          fetch_hit,            // ... there
  input  logic          fetch_faulted,        // ... faulted (with fetch_hit): its page has no mapping
  output logic          fetch_miss,
  output logic [31:4]   fetch_miss_block,
  input  logic          hold,                 // ask for none (the code lines in flight are full, M4d2)
  // the aligner
  output logic [63:0][7:0]  bytes,            // the ring
  // [66h passed on][byte]:
  output logic [1:0][63:0][3:0]  lengths,     // an instruction's length from each byte (0: not known yet)
  output logic [1:0][63:0][5:0]  ends,        // where it ends: the next instruction's start
  output logic [1:0][63:0]       wraps,       // the end is past the ring's last byte
  output hpro_pkg::shape_t [1:0][63:0] shapes,   // its shape
  output logic [3:0][31:4]  blocks,           // the block in each quarter of the ring
  output logic [3:0]        faulted,          // ... arrived faulted
  output logic [6:0]        head,             // with its wrap bit
  output logic [6:0]        available,        // bytes from the head, 0 to 64
  output logic [6:0]        tail,             // past the newest byte, with its wrap bit
  input  logic [6:0]        next_head,        // where the aligner leaves the head
  // a redirect: everything in the ring and in flight is dropped
  input  logic          redirect,
  input  logic [31:0]   redirect_target,
  // the BTB's ways and the gshare row for the arriving block (read with the block asked for, the row with the
  // history), and the return stack's top
  input  hpro_pkg::btb_entry_t [hpro_pkg::BTB_WAYS-1:0] ways,
  input  logic [15:0][1:0]  counters,
  input  hpro_pkg::history_t history,
  input  logic [31:0]       return_address,
  // each quarter's prediction
  output logic [3:0]        jumps,            // fetch turned after a branch in it
  output logic [3:0][5:0]   jump_from,        // ... the ring position after it
  output logic [3:0][31:0]  jump_target,
  output hpro_pkg::btb_way_t [3:0] jump_way,
  output hpro_pkg::branch_t [3:0] jump_kind,
  output logic [3:0]        jump_crosses,     // ... the branch began in the block before (its entry is there)
  output logic [3:0][3:0]   starts,           // the stream's first byte in it
  output logic [3:0][hpro_pkg::BTB_WAYS-1:0] entry_hit,   // [quarter][way]: an entry of its block at or after
  output logic [3:0][hpro_pkg::BTB_WAYS-1:0][3:0] entry_last,   // its start; the entry's branch's last byte
  output logic [3:0][hpro_pkg::BTB_WAYS-1:0]      entry_crosses,   // ... in the next block
  output logic [3:0][15:0][1:0] rows,         // its gshare row
  output hpro_pkg::history_t [3:0] histories, // ... read with this history
  // a block written into the ring this clock (its quarter), the history's shift for its conditionals (a zero for
  // each one predicted not taken, then a one for a conditional turn), and its turn's call or return (the return
  // stack's)
  output logic              writing,
  output logic [1:0]        writing_quarter,
  output logic [31:4]       writing_block,
  output logic [3:0]        history_shift,
  output logic              history_taken,
  output logic              turn_call,
  output logic              turn_return,
  output logic [31:0]       turn_return_address   // a call's: the byte after it
);
  localparam int PD = `PD_BITS;
  localparam int LOOKAHEAD = 5;               // bytes after a start a length may read (the prefix, then four)
  logic [1:0]       quarter, newest;          // the ring quarter the next block goes into; the newest block's
  logic [31:4]      next_block;               // the block to ask for next
  logic             in_flight;                // a block was asked for last clock: it arrives now
  logic [31:4]      in_flight_block;
  logic [3:0]       skip, in_flight_skip;     // bytes before the stream in the next block (a target's offset)
  hpro_pkg::history_t in_flight_history;      // the history its gshare row was read with
  logic             dropping;                 // the block in flight was asked for as fetch turned: dropped
  // a turn carried into the next block (the branch crosses into it): the block is asked for (then the target),
  // and it takes the jump
  struct packed {
    logic valid, asked;
    logic [3:0] last;
    logic [31:0] target;
    hpro_pkg::btb_way_t way;
    hpro_pkg::branch_t kind;
  } carry;
  logic [LOOKAHEAD-1:0][PD-1:0] tail_predecoded;   // the newest block's last bytes, predecoded

  assign quarter = tail[5:4];
  assign writing = in_flight && fetch_hit && !dropping && !redirect && !reset;
  assign fetch_miss = in_flight && !fetch_hit && !dropping && !redirect && !reset;
  assign fetch_miss_block = in_flight_block;
  assign writing_quarter = quarter;
  assign writing_block = in_flight_block;

  // the arriving block's prediction: its ways that hit at or after the stream's start (one crossing out: any
  // start), and the first of them predicted taken; none in a block a turn was carried into. Each way's place
  // (its branch's last byte, one crossing out after all) is compared with every other's side by side
  // (`earlier`; `ahead` puts the lower way first among equals), so the first taken is an AND, not a chain
  // through the ways
  localparam int WAYS = hpro_pkg::BTB_WAYS;
  logic [WAYS-1:0] hit, taken, conditional;
  logic [WAYS-1:0][WAYS-1:0] earlier, ahead;  // [e][f]: way e's branch comes before way f's
  logic [WAYS-1:0] first_taken;               // one-hot: the turn's way
  logic        turn;
  hpro_pkg::btb_way_t turn_way;
  logic [31:0] turn_target;
  always_comb begin
    for (int e = 0; e < WAYS; e++) begin
      hit[e] = !carry.valid && ways[e].kind != hpro_pkg::BRANCH_NONE
               && ways[e].tag == in_flight_block[31:hpro_pkg::BTB_TAG] && (ways[e].crosses || ways[e].last >= in_flight_skip);
      conditional[e] = hit[e] && ways[e].kind == hpro_pkg::BRANCH_CONDITIONAL;
      taken[e] = hit[e] && (!conditional[e] || counters[ways[e].last ^ in_flight_history[3:0]][1]);
      for (int f = 0; f < WAYS; f++) begin
        earlier[e][f] = {ways[e].crosses, ways[e].last} < {ways[f].crosses, ways[f].last};
        ahead[e][f] = earlier[e][f] || e < f && {ways[e].crosses, ways[e].last} == {ways[f].crosses, ways[f].last};
      end
    end
    turn_way = '0;
    for (int e = 0; e < WAYS; e++) begin
      first_taken[e] = taken[e];
      for (int f = 0; f < WAYS; f++) if (f != e && taken[f] && !ahead[e][f]) first_taken[e] = 1'b0;
      if (first_taken[e]) turn_way = hpro_pkg::btb_way_t'(e);
    end
    turn = |first_taken && writing;
    turn_target = ways[turn_way].kind == hpro_pkg::BRANCH_RETURN ? return_address : ways[turn_way].target;
    // the history: a zero for each conditional before the turn (all of them without one), a one for its own
    history_taken = turn && |(first_taken & conditional);
    history_shift = 4'(history_taken);
    for (int e = 0; e < WAYS; e++)
      if (conditional[e] && (!turn || |(first_taken & earlier[e]))) history_shift = history_shift + 4'd1;
  end
  assign turn_call = turn && hpro_pkg::calls_kind(ways[turn_way].kind);
  assign turn_return = turn && ways[turn_way].kind == hpro_pkg::BRANCH_RETURN;
  assign turn_return_address = {in_flight_block + 28'(ways[turn_way].crosses), ways[turn_way].last} + 32'd1;
  assign newest = quarter - 2'd1;
  assign available = tail - head;
  // a block is asked for when it will fit with the one in flight (unless that is dropped); none as a block
  // misses (it would be dropped: the block that missed is asked for next)
  assign fetch_request = !reset && !redirect && !hold && !fetch_miss
                      && (available + (in_flight && !dropping ? 7'd16 : 7'd0) <= 7'd48);
  assign fetch_block = next_block;

  // the arriving block, predecoded; the instructions from the newest block's last five bytes and the
  // arriving block's first eleven (span position i is ring byte `at`)
  logic [15:0][PD-1:0]               arriving;
  logic [LOOKAHEAD+15:0][PD-1:0]     span;
  logic [LOOKAHEAD+15:0][7:0]        span_bytes;
  hpro_pkg::shape_t [1:0][15:0]      span_shape;    // [66h passed on][position]
  logic [1:0][15:0][3:0]             span_length;
  logic [1:0][15:0][6:0]             span_end;
  logic [15:0][5:0]                  span_at;
  genvar i;
  generate
  for (i = 0; i < 16; i++) begin : g_byte
    predecode u_predecode (.b(fetch_bytes[8 * i +: 8]), .bits(arriving[i]));
  end
  endgenerate
  assign span = {arriving, tail_predecoded};
  generate
  for (i = 0; i < LOOKAHEAD + 16; i++) begin : g_span_byte
    if (i < LOOKAHEAD) begin : g_old
      assign span_bytes[i] = bytes[{newest, 4'(16 - LOOKAHEAD + i)}];
    end else begin : g_new
      assign span_bytes[i] = fetch_bytes[8 * (i - LOOKAHEAD) +: 8];
    end
  end
  endgenerate
  // each byte read as an opcode (the byte after it its ModRM) in both maps, its forms without and with 66h: a
  // position then chooses among them by its prefix and 0Fh, the choice after the decode
  localparam int OPCODES = 18;                // (a position's opcode is at most two bytes after it)
  hpro_pkg::opcode_shape_t [OPCODES-1:0][1:0][1:0] opcode_shape;   // [byte][two-byte map][66h]
  genvar m, w;
  generate
  for (i = 0; i < OPCODES; i++) begin : g_opcode
    for (m = 0; m < 2; m++) begin : g_map
      hpro_pkg::form_t [1:0] form;                  // [66h]
      logic                  known, known_opcode;
      opcode_form u_form (.opcode(span_bytes[i]), .modrm(span_bytes[i + 1]), .two_byte(1'(m)), .form(form[0]),
                          .form16(form[1]), .known, .known_opcode);
      for (w = 0; w < 2; w++) begin : g_size
        hpro_pkg::sequence_t roles;
        assign roles = hpro_pkg::form_sequence(form[w]);
        assign opcode_shape[i][m][w] = '{known: known, known_opcode: known_opcode, form: form[w], count: roles.count};
      end
    end
  end
  endgenerate
  generate
  for (i = 0; i < 16; i++) begin : g_length
    logic [5:0] at;
    assign at = i < LOOKAHEAD ? {newest, 4'(16 - LOOKAHEAD + i)} : {quarter, 4'(i - LOOKAHEAD)};
    assign span_at[i] = at;
    for (w = 0; w < 2; w++) begin : g_passed
      instruction_shape u_shape (.predecoded(span[i +: 5]), .bytes(span_bytes[i +: 3]),
                                 .opcode_shape(opcode_shape[i +: 3]), .operand16_ahead(1'(w)),
                                 .length(span_length[w][i]), .shape(span_shape[w][i]));
      assign span_end[w][i] = 7'(at) + 7'(span_length[w][i]);
    end
  end
  endgenerate

  always_ff @(posedge clk) begin
    if (reset || redirect) begin
      in_flight <= 1'b0;
      dropping <= 1'b0;
      carry.valid <= 1'b0;
      jumps <= '0;
      next_block <= reset ? '0 : redirect_target[31:4];
      skip <= reset ? 4'd0 : redirect_target[3:0];
      head <= reset ? 7'd0 : {1'b0, quarter, redirect_target[3:0]};
      tail <= reset ? 7'd0 : {1'b0, quarter, redirect_target[3:0]};
    end else begin
      in_flight <= fetch_request;
      in_flight_block <= next_block;
      in_flight_skip <= skip;
      in_flight_history <= history;
      dropping <= turn && !ways[turn_way].crosses && fetch_request;
      // the next block asked for: a missed block's again (a carried turn's block that missed is asked for again,
      // then the target); a turn's target; when a turn is carried, the block it crosses into, then the target;
      // else the block after
      if (turn && ways[turn_way].crosses)
        carry <= '{valid: 1'b1, asked: fetch_request, last: ways[turn_way].last, target: turn_target,
                   way: turn_way, kind: ways[turn_way].kind};
      else if (carry.valid && fetch_miss) carry.asked <= 1'b0;
      else if (carry.valid && !carry.asked && fetch_request) carry.asked <= 1'b1;
      else if (carry.valid && writing) carry.valid <= 1'b0;
      if (fetch_miss) begin
        next_block <= in_flight_block;
        skip <= in_flight_skip;
      end else if (turn && !ways[turn_way].crosses || fetch_request && (turn || carry.valid && !carry.asked)) begin
        next_block <= (turn ? turn_target[31:4] : carry.target[31:4]);
        skip <= turn ? turn_target[3:0] : carry.target[3:0];
      end else if (fetch_request) begin
        next_block <= next_block + 28'd1;
        skip <= 4'd0;
      end
      head <= next_head;
      if (writing) begin
        tail <= {tail[6:4] + 3'd1, 4'd0};
        blocks[quarter] <= in_flight_block;
        faulted[quarter] <= fetch_faulted;
        starts[quarter] <= in_flight_skip;
        jumps[quarter] <= turn && !ways[turn_way].crosses || carry.valid;
        jump_from[quarter] <= {quarter, carry.valid ? carry.last : ways[turn_way].last} + 6'd1;
        jump_target[quarter] <= carry.valid ? carry.target : turn_target;
        jump_way[quarter] <= carry.valid ? carry.way : turn_way;
        jump_kind[quarter] <= carry.valid ? carry.kind : ways[turn_way].kind;
        jump_crosses[quarter] <= carry.valid;
        entry_hit[quarter] <= hit;
        for (int e = 0; e < hpro_pkg::BTB_WAYS; e++) begin
          entry_last[quarter][e] <= ways[e].last;
          entry_crosses[quarter][e] <= ways[e].crosses;
        end
        rows[quarter] <= counters;
        histories[quarter] <= in_flight_history;
        tail_predecoded <= arriving[15:16-LOOKAHEAD];
        for (int b = 0; b < 16; b++) bytes[{quarter, 4'(b)}] <= fetch_bytes[8 * b +: 8];
        for (int k = 0; k < 16; k++) begin
          for (int p = 0; p < 2; p++) begin
            lengths[p][span_at[k]] <= span_length[p][k];
            ends[p][span_at[k]] <= span_end[p][k][5:0];
            wraps[p][span_at[k]] <= span_end[p][k][6];
            shapes[p][span_at[k]] <= span_shape[p][k];
          end
        end
        for (int b = 16 - LOOKAHEAD; b < 16; b++) for (int p = 0; p < 2; p++) lengths[p][{quarter, 4'(b)}] <= 4'd0;
      end
    end
  end
endmodule
