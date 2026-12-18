// front_end: the in-order front of the core (spec §4), a clock each:
//   fetch  the fetch queue asks memory for 16-byte blocks in order;
//   align  up to two instructions found at the ring's head, each lined up
//          (two only when they make four micro-ops at most, and not after a
//          prefix alone: align.sv);
//   D1     decode each into its micro-ops, registered as each decoder's (an
//          instruction past four micro-ops stays, alone, for as many clocks
//          as it takes: the sequencer's, decoder.sv; a string instruction's
//          are string_sequencer.sv's, and the second, if any, goes in its
//          last clock);
//   D2     each one's branch predicted (decode_prediction.sv), and given in
//          program order, registered (the Pentium Pro's DEC1 and DEC2);
//   queue  placed in order (the first instruction's micro-ops, then the
//          second's) into the micro-op queue, whose head rename reads.
// The stages move together, when the queue has room for four. A restart
// empties them all and fetch starts again at its target: a flush (a
// redirect at retirement, from commit's state; or an assist's, whose
// instruction is decoded in its long form: align.sv; or an event's, whose
// delivery is put into the first decoder at once, a pseudo instruction (INT
// n's bytes) needing no fetch, at the event's instruction's address: again,
// in its long form, at an assist's flush while it is the oldest, step4_plan.md
// M6c1) or a resteer (a branch
// that went where fetch didn't, as it executes, from the state it carries).
// That state is the front end's in program order (hpro_pkg's
// front_state_t): the history and the return stack's top as the
// instructions decoded leave them (their branches as predicted), and the decoded flags;
// each micro-op is given it from before its instruction. Fetch turns at the branches the BTB (btb.sv) predicts taken
// (fetch_queue.sv), and the aligner follows. A branch the decoder predicts
// taken where fetch went on, or a turn fetch made that the decoder finds
// stale (or an instruction crossing a turn: align.sv), turns fetch the
// clock after D2 (a decode redirect, registered): the stages before D2 are
// emptied, the second instruction in D2 dropped after it, and a stale
// entry cleared. The BTB is trained at commit
// (core.sv), a clear from here first. A conditional's direction is gshare's
// (gshare.sv, step4_plan.md M4b): its row read with the block asked for and
// the history (a bit for each conditional fetch knows, taken or not), which
// fetch moves at each block's arrival; trained at commit. The return stack
// (8 entries, circular): a call fetch turns at pushes its return address, a
// return pops it, and the decoders push and pop for the others. A decode
// redirect sets fetch's history and top to the program order's after the
// instructions decoded (the turning one's push written again), a restart to
// its state (a flush's return stack the copy commit keeps: core.sv). A
// resteer keeps the entries, but fetch's path past the branch may have
// popped and pushed over the one at its top: when commit's copy stands at
// the same top, its entry there is the one (pushed by a committed call: the
// return address of the function the branch is in, most often). The decoded flags (DF, IF, IOPL, ID:
// hpro_pkg) are decode's: the decoders pass them from one instruction to the next as their instructions move
// on (CLD, STD, CLI and STI change them; a POPF that would redirects). So are the prefixes alone (decoder.sv); a
// restart drops them. And the x87 stack (x87_decode.sv), which a flush sets
// from commit's, and a resteer leaves stale: below.
module front_end
  import hpro_pkg::*;
#(
  parameter int READS = 3                     // micro-ops rename may take a clock
) (
  input  logic                           clk,
  input  logic                           reset,
  input  logic                           flush,
  input  logic [31:0]                    flush_target,
  input  logic [31:0]                    fetch_base,        // the frame of fetch's linear addresses (core.sv): an
                                                            // instruction's EIP is its address less it
  input  logic                           flush_assist,      // ... an assist's: its instruction long (align.sv)
  input  transfer_form_t                 flush_form,        // ... a far transfer's form (step4_plan.md M6c4)
  input  logic [1:0]                     cpl,               // the committed CS selector's RPL (the decoders')
  input  logic                           paging,            // CR0.PG, committed (the string sequencer's)
  input  logic                           general_detect,    // DR7.GD, committed (the decoders': M6f)
  input  logic                           escape_unavailable, // CR0's EM or TS, committed (the decoders' #NM: M6g)
  input  logic                           wait_unavailable,  // ... TS and MP (WAIT's)
  input  logic                           breaking,          // DR7 enables a breakpoint, committed (M6f: a REP
                                                            // string then goes one element a batch, as with TF)
  input  logic                           flush_event,       // ... an event's: its delivery (flush_target its
  input  delivery_t                      flush_delivery,    // instruction's address)
  input  decoded_flags_t                 flush_flags,       // the committed decoded flags
  input  logic [RETURNS-1:0][31:0]       flush_returns,          // ... and the return stack
  input  logic [$clog2(RETURNS)-1:0]     flush_return_top,
  input  history_t                       flush_history,          // ... and gshare's history
  input  x87_stack_t                     flush_stack,            // ... and the x87 stack (also at stack_settles)
  input  logic                           classed,                // an x87 flow's branching TRIG_CLASS wrote, its x
  input  logic                           classed_special,        // ... special or not (x87_port.sv: FSIN, FCOS)
  input  logic                           stack_settles,          // the back end's flush, a resteered branch's;
                                                                  // an image's tag word committed
  input  logic                           resteer,
  input  logic [31:0]                    resteer_target,
  input  front_state_t                   resteer_state,
  // the BTB's training (core.sv): a write, and a set's way to replace
  input  logic                           train,
  input  logic [$clog2(BTB_SETS)-1:0]    train_set,
  input  btb_way_t                       train_way,
  input  btb_entry_t                     train_entry,
  input  logic                           train_install,
  output btb_way_t                       victim_way,       // (train_set's)
  // gshare's training (core.sv): a counter written
  input  logic                           gshare_write,
  input  logic [GSHARE_ROW-1:0]          gshare_write_row,
  input  logic [3:0]                     gshare_write_column,
  input  logic [1:0]                     gshare_write_counter,
  // the code cache: a block asked for in one clock is answered in the next; a miss of a block wanted
  output logic                           fetch_request,
  output logic [31:4]                    fetch_block,
  input  logic [127:0]                   fetch_bytes,
  input  logic                           fetch_hit,
  input  logic                           fetch_faulted,     // ... faulted: its page has no mapping (M6e)
  input  logic [31:12]                   fetch_frame,       // ... its frame (the code lines are physical)
  output logic                           fetch_miss,
  output logic [31:4]                    fetch_miss_block,
  // the code lines in flight (code_lines.sv, M4d2): the youngest instruction retiring's tail there, and a store's
  // lines (its first byte's, its last's) compared with them
  input  logic                           retiring,
  input  code_position_t                 retiring_tail,
  input  logic [1:0][31:4]               store_lines,
  output logic                           store_writes_code,
  // a REP string's batch, as an integer port writes its setup, and a predicted batch found wrong
  // (string_sequencer.sv)
  input  logic                           string_setup,
  input  string_batch_t                  string_batch,
  input  logic                           string_miss,
  input  logic [31:0]                    string_miss_eip,
  // the micro-op queue's head
  output logic [READS-1:0]               head_valid,
  output uop_t [READS-1:0]               head_uop,
  input  logic [$clog2(READS + 1)-1:0]   read_count      // the first read_count leave this clock
);
  // fetch and align: up to two instructions a clock
  logic [63:0][7:0] ring_bytes;          // (a ring of four blocks: fetch_queue.sv)
  logic [1:0][63:0][3:0] ring_lengths;   // [66h passed on][byte]
  logic [1:0][63:0][5:0] ring_ends;
  logic [1:0][63:0]      ring_wraps;
  shape_t [1:0][63:0]    ring_shapes;
  logic [3:0][31:4] ring_blocks;
  logic [3:0]       ring_faulted;
  logic [6:0]       ring_head, next_head, available;
  logic             decode_redirect;     // a branch decoded last clock turns fetch (below)
  logic [31:0]      decode_target;
  logic             restart;             // a flush or a resteer
  logic             refetch;             // fetch starts again: a restart or a decode redirect
  assign restart = flush || resteer;
  assign refetch = restart || decode_redirect;
  // the BTB: read with the block asked for; written by a clear (a stale entry, from decode) or else training
  btb_entry_t [BTB_WAYS-1:0] btb_ways;
  logic             clearing;            // the decode redirect clears the entry that turned fetch
  logic [$clog2(BTB_SETS)-1:0] clear_set;
  btb_way_t         clear_way;
  btb u_btb (.clk, .reset, .read_block(fetch_block), .ways(btb_ways), .write(decode_redirect && clearing || train),
             .write_set(decode_redirect && clearing ? clear_set : train_set),
             .write_way(decode_redirect && clearing ? clear_way : train_way),
             .write_entry(decode_redirect && clearing ? '0 : train_entry),
             .install(!(decode_redirect && clearing) && train_install), .victim_set(train_set), .victim_way);
  // gshare: read with the block asked for and the history (core.sv trains it)
  history_t         history;
  logic [15:0][1:0] gshare_counters;   // the arriving block's row
  gshare u_gshare (.clk, .read_row(fetch_block[GSHARE_HISTORY-1:4] ^ history[GSHARE_HISTORY-1:4]),
                   .counters(gshare_counters), .write(gshare_write), .write_row(gshare_write_row),
                   .write_column(gshare_write_column), .write_counter(gshare_write_counter));
  // each quarter's prediction (fetch_queue.sv)
  logic [3:0]        ring_jumps;
  logic [3:0][3:0]   ring_starts;
  logic [3:0][5:0]   ring_jump_from;
  logic [3:0][31:0]  ring_jump_target;
  btb_way_t [3:0]    ring_jump_way;
  branch_t [3:0]     ring_jump_kind;
  logic [3:0]        ring_jump_crosses;
  logic [3:0][BTB_WAYS-1:0] ring_entry_hit;
  logic [3:0][BTB_WAYS-1:0][3:0] ring_entry_last;
  logic [3:0][BTB_WAYS-1:0] ring_entry_crosses;
  logic [3:0][15:0][1:0] ring_rows;
  history_t [3:0]    ring_histories;
  logic [3:0]        history_shift;
  logic              history_taken;
  logic [6:0]        ring_tail;
  logic              arriving, turn_call, turn_return;
  logic [1:0]        arriving_quarter;
  logic [31:0]       turn_return_address;
  logic [RETURNS-1:0][31:0] returns;        // the return stack: return_top its newest
  logic [$clog2(RETURNS)-1:0] return_top;
  // the lines of the blocks fetch writes into the ring, until retirement passes them (fetch waits while they
  // are full); each quarter's place there. A resteer or a decode redirect cuts them back to just after its
  // instruction's last block (a decode redirect at an instruction crossing a turn: just after its first block,
  // fetched again)
  logic                     code_lines_full;
  logic [31:4]              arriving_block;
  code_position_t           code_place, decode_cut_tail;
  code_position_t [3:0]     ring_places;
  code_lines u_code_lines (
    .clk, .reset, .flush, .cut(resteer || decode_redirect),
    .cut_tail(resteer ? resteer_state.code_tail : decode_cut_tail), .write(arriving),
    .write_line({fetch_frame, arriving_block[11:4]}), .place(code_place), .full(code_lines_full), .retiring, .retiring_tail,
    .store_lines, .written(store_writes_code));
  always_ff @(posedge clk) if (arriving) ring_places[arriving_quarter] <= code_place;
  fetch_queue u_fetch (.clk, .reset, .fetch_request, .fetch_block, .fetch_bytes, .fetch_hit, .fetch_faulted, .fetch_miss,
                       .fetch_miss_block, .hold(code_lines_full), .bytes(ring_bytes),
                       .lengths(ring_lengths), .ends(ring_ends), .wraps(ring_wraps), .shapes(ring_shapes),
                       .blocks(ring_blocks), .faulted(ring_faulted), .head(ring_head), .available, .tail(ring_tail), .next_head,
                       .redirect(refetch),
                       .redirect_target(flush ? flush_target : resteer ? resteer_target : decode_target),
                       .ways(btb_ways), .counters(gshare_counters), .history, .return_address(returns[return_top]),
                       .jumps(ring_jumps),
                       .jump_from(ring_jump_from), .jump_target(ring_jump_target), .jump_way(ring_jump_way),
                       .jump_kind(ring_jump_kind), .jump_crosses(ring_jump_crosses), .starts(ring_starts),
                       .entry_hit(ring_entry_hit), .entry_last(ring_entry_last), .entry_crosses(ring_entry_crosses),
                       .rows(ring_rows), .histories(ring_histories),
                       .writing(arriving), .writing_quarter(arriving_quarter), .writing_block(arriving_block), .history_shift, .history_taken, .turn_call,
                       .turn_return, .turn_return_address);

  // D2 moves on when the micro-op queue has room for four micro-ops (drains); D1 with it unless an x87
  // instruction waits there (advance: D2 then gives nothing); the aligned instructions with D1, unless the first
  // has more clocks (moves)
  logic                  room, drains, advance, hold, moves;
  logic [1:0]            decoder_flow_waits;   // the first's micro-ops this clock wait for its flow's class answer
  logic [1:0]            found;
  logic [1:0][15:0][7:0] found_window;
  logic [1:0][3:0]       found_length;
  shape_t [1:0]          found_shape;
  logic [1:0][31:0]      found_address;
  logic [1:0][5:0]       found_at, found_last;
  logic [1:0]            found_jumped;
  logic                  crossing;
  // (a decode redirect's clock: the instructions decoded are dropped; an x87 instruction waits while the stack is
  // stale, and an x87 flow for its class, below)
  logic x87_waits, class_waits;
  assign drains = room && !restart;
  assign advance = drains && !x87_waits && !class_waits;
  assign moves = advance && !hold;
  // a 66h alone passed on to the next instruction (ahead66): kept by a prefix alone, dropped by any other
  logic             ahead66;
  // an event's delivery: from its flush until the next flush not its own assist's (while it is under way it is
  // the oldest instruction, so an assist is its own)
  logic                  delivering, injects, aligned_delivers;
  delivery_t             delivery;
  assign injects = flush && (flush_event || flush_assist && delivering);
  always_ff @(posedge clk) begin
    if (reset) delivering <= 1'b0;
    else if (flush) delivering <= injects;
    if (flush && flush_event) delivery <= flush_delivery;
  end
  // an assist's flush: its instruction, the first found but a prefix alone, is given alone in its long form
  // (align.sv) until it moves on
  // (in a ring change's form, the long form is CS's descriptor's: transfer_form_t)
  logic             long_form;
  transfer_form_t   form;
  // a delivery above CPL 0 is decoded inward at once (its handler's level is almost always inner): until one
  // keeps the level, then again from the next ring change (the decoders' `inward_expected`, step4_plan.md M6c4)
  logic             inward_expected;
  always_ff @(posedge clk)
    if (reset) inward_expected <= 1'b1;
    else if (flush && flush_assist && (flush_form.level_kept || flush_form.ring_change))
      inward_expected <= !flush_form.level_kept;
  always_ff @(posedge clk)
    if (reset || restart) begin
      long_form <= flush && flush_assist && !delivering && long_transfer(flush_form);
      form <= flush && flush_assist && !delivering ? flush_form : '0;
    end else if (moves && found[0] && found_shape[0].opcode.form != FORM_PREFIX) {long_form, form} <= '0;
  align u_align (.bytes(ring_bytes), .lengths(ring_lengths), .ends(ring_ends), .wraps(ring_wraps),
                 .shapes(ring_shapes), .blocks(ring_blocks), .head(ring_head), .available, .take(moves), .ahead66, .long_form,
                 .tail(ring_tail), .jumps(ring_jumps), .jump_from(ring_jump_from), .starts(ring_starts),
                 .valid(found), .window(found_window), .length(found_length), .shape(found_shape),
                 .address(found_address), .at(found_at), .last(found_last), .jumped(found_jumped), .crossing, .next_head);
  // what fetch predicted for each instruction found: its turn (the quarter of its last byte's) and its entry (in
  // the quarter of its first byte, ending at its last byte), that quarter's gshare history and the counter at its
  // last byte; the entry's set and way (to clear it)
  fetched_t [1:0]                  found_fetched;
  logic [1:0][$clog2(BTB_SETS)-1:0] found_set;
  btb_way_t [1:0]                  found_way;
  always_comb
    for (int i = 0; i < 2; i++) begin
      automatic logic [1:0] q = found_last[i][5:4], first = found_at[i][5:4];
      found_fetched[i] = '0;
      found_fetched[i].jumped = found_jumped[i];
      found_fetched[i].target = ring_jump_target[q];
      found_fetched[i].kind = ring_jump_kind[q];
      found_fetched[i].note.history = ring_histories[first];
      found_fetched[i].note.counter = ring_rows[first][found_last[i][3:0] ^ ring_histories[first][3:0]];
      for (int w = BTB_WAYS - 1; w >= 0; w--)
        if (ring_entry_hit[first][w] && ring_entry_last[first][w] == found_last[i][3:0]
            && ring_entry_crosses[first][w] == (q != first)) begin
          found_fetched[i].note.hit = 1'b1;
          found_fetched[i].note.way = btb_way_t'(w);
        end
      found_set[i] = ring_blocks[first][$clog2(BTB_SETS)+3:4];
      found_way[i] = ring_jump_way[q];
    end
  function automatic logic passes66(input logic passed, input shape_t shape, input logic [7:0] first_byte);
    passes66 = shape.opcode.form == FORM_PREFIX && (passed || first_byte == 8'h66);
  endfunction
  always_ff @(posedge clk) begin
    if (reset || refetch) ahead66 <= 1'b0;
    else if (moves && found[1]) ahead66 <= passes66(1'b0, found_shape[1], found_window[1][0]);
    else if (moves && found[0]) ahead66 <= passes66(ahead66, found_shape[0], found_window[0][0]);
  end

  // an instruction crossing a turn, as the aligner found it: fetched again from it, past D1
  typedef struct packed {
    logic             valid;
    logic [31:0]      target;
    code_position_t   cut_tail;
    logic [$clog2(BTB_SETS)-1:0] btb_set;   // the entry that turned fetch (to clear it)
    btb_way_t         btb_way;
  } crossing_t;
  crossing_t        aligned_crossing, given_crossing;
  decoded_flags_t   crossing_flags;         // ... the program order's before it, given (D1's then)
  x87_stack_t       crossing_stack;
  logic             crossing_stack_known;
  logic [1:0]            aligned;
  logic [1:0][15:0][7:0] aligned_window;
  logic [1:0][3:0]       aligned_length;
  shape_t [1:0]          aligned_shape;
  logic [1:0][31:0]      aligned_eip;
  fetched_t [1:0]        aligned_fetched;
  logic [1:0][$clog2(BTB_SETS)-1:0] aligned_set;
  btb_way_t [1:0]        aligned_way;
  code_position_t [1:0]  aligned_code_tail;   // just after its last block's place in the code lines
  logic                  aligned_long_form;   // the first is an assist's, in its long form
  transfer_form_t        aligned_form;        // ... a far transfer's form
  logic [1:0]            aligned_missed;      // its bytes reach a faulted block (M6e: decoded as its page miss)
  logic [1:0]            aligned_missed_first;   // ... its first byte's
  always_ff @(posedge clk) begin
    if (reset || refetch) begin
      aligned <= {1'b0, injects};
      aligned_crossing.valid <= 1'b0;
      aligned_delivers <= injects;
      aligned_long_form <= flush_assist && long_transfer(flush_form);
      aligned_form <= flush_assist ? flush_form : '0;
      aligned_window[0] <= {112'd0, flush_event ? flush_delivery.vector_number : delivery.vector_number,
                            8'hCD};
      aligned_length[0] <= 4'd2;
      aligned_shape[0] <= '{prefixed: 1'b0, two_byte: 1'b0,
                            opcode: '{known: 1'b1, known_opcode: 1'b1, form: FORM_ROUTINE, count: 3'd4}};
      aligned_eip[0] <= flush_target;
      aligned_fetched[0] <= '0;
      aligned_missed <= '0;
    end else if (moves) begin
      aligned_delivers <= 1'b0;
      aligned <= found;
      aligned_window <= found_window;
      aligned_length <= found_length;
      aligned_shape <= found_shape;
      aligned_long_form <= long_form && found_shape[0].opcode.form != FORM_PREFIX;
      aligned_form <= found_shape[0].opcode.form != FORM_PREFIX ? form : '0;
      aligned_eip <= found_address;
      aligned_fetched <= found_fetched;
      for (int i = 0; i < 2; i++) begin
        aligned_missed[i] <= ring_faulted[found_at[i][5:4]] || ring_faulted[found_last[i][5:4]];
        aligned_missed_first[i] <= ring_faulted[found_at[i][5:4]];
      end
      aligned_set <= found_set;
      aligned_way <= found_way;
      for (int i = 0; i < 2; i++) aligned_code_tail[i] <= ring_places[found_last[i][5:4]] + 1'b1;
      aligned_crossing.valid <= crossing;
      aligned_crossing.target <= found_address[0];
      aligned_crossing.cut_tail <= ring_places[found_at[0][5:4]] + 1'b1;
      aligned_crossing.btb_set <= ring_blocks[ring_head[5:4]][$clog2(BTB_SETS)+3:4]
                              - $clog2(BTB_SETS)'(ring_jump_crosses[ring_head[5:4]]);
      aligned_crossing.btb_way <= ring_jump_way[ring_head[5:4]];
    end
  end

  // decode, in two clocks. The first (D1) decodes the aligned instructions into their micro-ops (a string's are
  // the string sequencer's), each decoder passing the decoded flags, the x87 stack and the prefixes on to the
  // next as if both were given; registered. The second (D2) predicts each one's branch (decode_prediction.sv),
  // gives them in program order (not the second after a first that turns fetch), moves the return stack and
  // the program order's state, and decides a decode redirect (a turn, or an instruction crossing a turn);
  // registered; then placed in order into the queue. A decode redirect restores D1's state to the program
  // order's after the turning instruction (or before the crossing one); in the clock after it D1 and D2 give
  // nothing (their instructions are younger), and it empties them with the stages before.
  localparam int SLOTS = UOPS_PER_INSTRUCTION;
  // ---- D1 ----
  uop_t [1:0][SLOTS-1:0] decoder_uops, decoding;   // the decoders'; what each gives (a string: the sequencer's)
  decoded_flags_t        flags;             // the decoded flags before the aligned instructions
  decoded_flags_t [1:0]  flags_after;       // ... after each
  x87_stack_t            x87_stack;         // the x87 stack before them
  x87_stack_t [1:0]      x87_stack_after;   // ... after each
  logic [1:0]            stack_unknown;     // ... unknown after each (FLDENV, FRSTOR: their image's)
  logic                  stack_stale;       // ... stale (below)
  logic                  stack_known;       // ... neither stale nor about to be (an image's first clock in D2)
  x87_stack_t            settled_stack;     // commit's, as it last settled
  logic [1:0]            x87;               // each is an x87 instruction
  prefixes_t             prefixes;          // the prefixes alone before the first (the aligner pairs no
                                            // instruction after a prefix alone: the second has its own)
  prefixes_t [1:0]       prefixes_after;    // ... after each
  string_t [1:0]         string_instruction;   // a string instruction's description (the first's)
  logic [1:0][2:0]       decoder_count, count;   // each one's micro-ops this clock
  logic [1:0]            decoder_more, more;     // ... and another clock follows (the first's: the sequencer's)
  logic [4:0]            step;              // the first's clock within it
  branch_t [1:0]         branch;            // each one's branch
  logic [1:0][31:0]      direct_target, next_eip;
  logic [1:0]            backward;
  logic [1:0]            immediate_move;    // each is MOV r32, imm32 ...
  logic [1:0][31:0]      immediate32;       // ... of this
  genvar d;
  generate
  for (d = 0; d < 2; d++) begin : g_decoder
    decoder #(.SEQUENCER(d == 0)) u_decoder (
      .window(aligned_window[d]), .length(aligned_length[d]), .eip(aligned_eip[d]), .shape(aligned_shape[d]),
      .long_form(d == 0 && aligned_long_form), .transfer_form(d == 0 ? aligned_form : '0),
      .inward_expected(d == 0 && inward_expected), .delivers(d == 0 && aligned_delivers), .delivery,
      .flags(d == 0 ? flags : flags_after[0]), .cpl, .general_detect, .escape_unavailable, .wait_unavailable,
      .x87_stack(d == 0 ? x87_stack : x87_stack_after[0]), .x87_stack_after(x87_stack_after[d]), .x87(x87[d]),
      .x87_stack_unknown(stack_unknown[d]),
      .prefixes(d == 0 ? prefixes : '0),
      .step(d == 0 ? step : 5'd0), .flow_special(d == 0 && class_special), .fetch_base,
      .missed(aligned_missed[d]), .missed_first(aligned_missed_first[d]),
      .uops(decoder_uops[d]), .count(decoder_count[d]), .more(decoder_more[d]), .flow_waits(decoder_flow_waits[d]),
      .branch(branch[d]),
      .direct_target(direct_target[d]), .backward(backward[d]), .next_eip(next_eip[d]),
      .immediate_move(immediate_move[d]), .immediate32(immediate32[d]), .flags_after(flags_after[d]), .prefixes_after(prefixes_after[d]),
      .string_instruction(string_instruction[d]));
  end
  endgenerate
  // a string instruction's micro-ops are the string sequencer's (the aligner pairs none with it)
  string_t               string_first;
  uop_t [SLOTS-1:0]      string_uops;
  logic [2:0]            string_count;
  logic                  string_more;
  assign string_first = aligned[0] ? string_instruction[0] : '0;
  // ECX, ESI and EDI as the instructions decoded leave them, while the last to write each is MOV r, imm32 (a
  // REP's batch is predicted from them: the sequencer's check catches a wrong one, as on a path a restart or a
  // decode redirect discards). The value is the instruction's last dword, as the decoder finds it (not its
  // micro-op's immediate, which the branch targets' adders feed). The registers take D2's instructions as D2
  // drains, and the sequencer has them with D2's applied (`known_now`: from flops, so a MOV just before a REP
  // counts, and no decode is in the path)
  localparam register_number_t [2:0] KNOWN = {register_number_t'(7), register_number_t'(6),
                                              register_number_t'(1)};   // (string_sequencer's order)
  logic [2:0]       known, known_now;
  logic [2:0][31:0] known_value, known_value_now;
  logic [1:0]       decode_giving;          // each decoder gives its micro-ops this clock (the second in the
                                            // first's last; none in a decode redirect's clock)
  always_comb begin
    known_now = known;
    known_value_now = known_value;
    for (int i = 0; i < 2; i++)
      for (int k = 0; k < SLOTS; k++)
        for (int r = 0; r < 3; r++)
          if (given[i].valid && 3'(k) < given[i].count && given[i].uops[k].destination.valid
              && given[i].uops[k].destination.number == KNOWN[r]) begin
            known_now[r] = given[i].immediate_move;
            known_value_now[r] = given[i].immediate32;
          end
  end
  always_ff @(posedge clk)
    if (reset || restart) known <= '0;
    else if (drains) {known, known_value} <= {known_now, known_value_now};
  string_sequencer u_strings (.clk, .reset, .flush(refetch), .instruction(string_first), .advance, .setup(string_setup),
                              .batch(string_batch), .miss(string_miss), .miss_eip(string_miss_eip), .known(known_now),
                              .known_value(known_value_now), .followed(aligned[1]), .paging,
                              .single(flags.trap || breaking),
                              .uops(string_uops), .count(string_count), .more(string_more));
  always_comb begin
    decoding = decoder_uops;
    count = decoder_count;
    more = decoder_more;
    if (string_first.valid) begin
      decoding[0] = string_uops;
      count[0] = string_count;
      more[0] = string_more;
    end
  end
  assign hold = aligned[0] && more[0];
  assign decode_giving = decode_redirect ? 2'b00 : {aligned[1] && !hold, aligned[0]};

  // ---- D1 to D2 ----
  typedef struct packed {
    logic             valid;
    uop_t [SLOTS-1:0] uops;
    logic [2:0]       count;
    logic             first, last;          // its first clock, its last
    logic             string_instruction;   // a string's (its micro-ops the sequencer's: no branch)
    branch_t          branch;
    logic [31:0]      direct_target, next_eip;
    logic             backward;
    fetched_t         fetched;
    logic [$clog2(BTB_SETS)-1:0] btb_set;   // its BTB entry's set and way (to clear it)
    btb_way_t         btb_way;
    code_position_t   code_tail;
    decoded_flags_t   flags_before, flags_after;
    x87_stack_t       stack_before, stack_after;
    logic             stack_known;          // ... decoded while the stack was known (not stale: below)
    logic             stack_unknown;        // FLDENV's or FRSTOR's first clock
    logic             immediate_move;       // MOV r32, imm32 ...
    logic [31:0]      immediate32;          // ... of this (the known registers': below)
  } given_t;
  given_t [1:0] given;
  always_ff @(posedge clk)
    if (reset || refetch) begin           // (a decode redirect's clock: D2's instructions are younger)
      given[0].valid <= 1'b0;
      given[1].valid <= 1'b0;
      given_crossing.valid <= 1'b0;
    end else if (drains && !advance) begin
      given[0].valid <= 1'b0;
      given[1].valid <= 1'b0;
      given_crossing.valid <= 1'b0;
    end else if (advance) begin
      given_crossing <= aligned_crossing;
      crossing_flags <= flags;
      crossing_stack <= x87_stack;
      crossing_stack_known <= stack_known;
      for (int i = 0; i < 2; i++) begin
        given[i].valid <= decode_giving[i];
        given[i].uops <= decoding[i];
        given[i].count <= count[i];
        given[i].first <= i == 1 || step == 5'd0;
        given[i].last <= !more[i];
        given[i].string_instruction <= i == 0 && string_first.valid;
        given[i].branch <= i == 0 && string_first.valid ? BRANCH_NONE : branch[i];
        given[i].direct_target <= direct_target[i];
        given[i].next_eip <= next_eip[i];
        given[i].backward <= backward[i];
        given[i].fetched <= aligned_fetched[i];
        given[i].btb_set <= aligned_set[i];
        given[i].btb_way <= aligned_way[i];
        given[i].code_tail <= aligned_code_tail[i];
        given[i].flags_before <= i == 0 ? flags : flags_after[0];
        given[i].flags_after <= flags_after[i];
        given[i].stack_before <= i == 0 ? x87_stack : x87_stack_after[0];
        given[i].stack_after <= x87_stack_after[i];
        given[i].stack_known <= stack_known;
        given[i].stack_unknown <= stack_unknown[i] && (i == 1 || step == 5'd0);
        given[i].immediate_move <= immediate_move[i] && !(i == 0 && string_first.valid);
        given[i].immediate32 <= immediate32[i];
      end
    end

  // ---- D2 ----
  uop_t [1:0][SLOTS-1:0] predicted;         // each one's micro-ops, its branch predicted
  logic [1:0]            turns, stale;      // each one turns fetch (its prediction stale or not fetch's)
  logic [1:0][31:0]      turn_target;
  for (genvar i = 0; i < 2; i++) begin : g_prediction
    decode_prediction u_prediction (.uops(given[i].uops), .last(given[i].last), .branch(given[i].branch),
      .direct_target(given[i].direct_target), .backward(given[i].backward), .next_eip(given[i].next_eip),
      .return_address(returns[return_top]), .fetched(given[i].fetched),
      .predicted(predicted[i]), .turns(turns[i]), .stale(stale[i]), .turn_target(turn_target[i]));
  end
  // the first turns fetch: its prediction says so, or it is a string fetch turned at (stale: no branch), in its
  // last clock (to the next instruction)
  logic       first_turns;
  assign first_turns = given[0].string_instruction ? given[0].fetched.jumped && given[0].last : turns[0];
  logic [1:0] giving;                       // each is given this clock (the second, not after a first that
  assign giving = decode_redirect ? 2'b00   // turns; none in a decode redirect's clock)
                : {given[1].valid && !first_turns, given[0].valid};
  logic [1:0] turning;                      // ... and turns fetch
  assign turning = giving & {turns[1], first_turns};
  // the decode redirect, next clock: the first turning instruction's, else an instruction crossing a turn (the
  // aligner's: fetched again from it); with the entry to clear
  logic redirecting;
  assign redirecting = drains && !decode_redirect && (|turning || given_crossing.valid);
  always_ff @(posedge clk)
    if (reset || restart || !drains || decode_redirect) decode_redirect <= 1'b0;
    else begin
      decode_redirect <= redirecting;
      decode_target <= turning[0] ? (given[0].string_instruction ? given[0].next_eip : turn_target[0])
                     : turning[1] ? turn_target[1] : given_crossing.target;
      decode_cut_tail <= turning[0] ? given[0].code_tail : turning[1] ? given[1].code_tail
                       : given_crossing.cut_tail;
      clearing <= turning[0] ? given[0].string_instruction || stale[0] : turning[1] ? stale[1] : 1'b1;
      clear_set <= turning[0] ? given[0].btb_set : turning[1] ? given[1].btb_set : given_crossing.btb_set;
      clear_way <= turning[0] ? given[0].btb_way : turning[1] ? given[1].btb_way : given_crossing.btb_way;
    end
  // D1's state at a decode redirect: the program order's after the turning instruction, or before the crossing one
  decoded_flags_t redirect_flags;
  x87_stack_t     redirect_stack;
  assign redirect_flags = turning[0] ? given[0].flags_after : turning[1] ? given[1].flags_after
                        : crossing_flags;
  // (the stack after an instruction decoded while it was stale is the one settled since, if any: the stack is
  // stale still otherwise, and settles later)
  assign redirect_stack = turning[0] ? (given[0].stack_known ? given[0].stack_after : settled_stack)
                        : turning[1] ? (given[1].stack_known ? given[1].stack_after : settled_stack)
                        : crossing_stack_known ? crossing_stack : settled_stack;
  // the program order's state before each instruction given (its micro-ops are given it), and after them (an
  // instruction's branch is its only micro-op that moves it); the code lines' tail is the instruction's own
  history_t                   order_history;
  logic [$clog2(RETURNS)-1:0] order_top;
  front_state_t               order_after;
  front_state_t [1:0]         front_before;
  always_comb begin
    order_after.history = order_history;
    order_after.return_top = order_top;
    order_after.flags = given[0].flags_before;
    order_after.code_tail = '0;
    for (int i = 0; i < 2; i++) begin
      front_before[i] = order_after;
      front_before[i].flags = given[i].flags_before;
      front_before[i].code_tail = given[i].code_tail;
      for (int k = 0; k < SLOTS; k++)
        if (giving[i] && 3'(k) < given[i].count)
          order_after = front_after(order_after, predicted[i][k], predicted[i][k].predicted_taken);
    end
  end
  always_ff @(posedge clk)
    if (reset) {order_history, order_top} <= '0;
    else if (flush) {order_history, order_top} <= {flush_history, flush_return_top};
    else if (resteer) {order_history, order_top} <= {resteer_state.history, resteer_state.return_top};
    else if (drains) {order_history, order_top} <= {order_after.history, order_after.return_top};
  uop_t [1:0][SLOTS-1:0] decoded;
  logic [1:0]            decoded_valid;
  logic [1:0][2:0]       decoded_count;
  always_ff @(posedge clk) begin
    if (reset || restart) decoded_valid <= '0;
    else if (drains) begin
      decoded_valid <= giving;
      decoded <= predicted;
      for (int i = 0; i < 2; i++)
        for (int k = 0; k < SLOTS; k++) decoded[i][k].front <= front_before[i];
      decoded_count <= {given[1].count, given[0].count};
    end
  end
  // D1's state: moved by the instructions it gives, restored at a decode redirect
  always_ff @(posedge clk) begin
    if (advance && decode_giving[0] && !hold) begin
      flags <= decode_giving[1] ? flags_after[1] : flags_after[0];
      x87_stack <= decode_giving[1] ? x87_stack_after[1] : x87_stack_after[0];
      prefixes <= decode_giving[1] ? prefixes_after[1] : prefixes_after[0];
    end
    if (redirecting) {flags, x87_stack} <= {redirect_flags, redirect_stack};
    if (reset || refetch) step <= 5'd0;
    else if (advance) step <= hold ? step + 5'd1 : 5'd0;
    if (reset) flags <= '0;
    else if (flush) flags <= flush_flags;
    else if (resteer) flags <= resteer_state.flags;
    if (reset || refetch) prefixes <= '0;
    if (reset) x87_stack <= X87_STACK_RESET;
    else if (flush || stack_settles && stack_stale) x87_stack <= flush_stack;
  end
  // The x87 stack after a resteer: a branch carries no stack (35 bits in every micro-op), so the decoders' is stale
  // until the branch retires; meanwhile no x87 instruction is decoded (rename waits for that retirement anyway),
  // and the back end's flush gives them commit's, the branch's own (step4_plan.md M5). So from FLDENV's or
  // FRSTOR's first clock given in D2, its stack its image's, until its tag word commits (`stack_settles`, which
  // gives them commit's: M5d4); which may come before its last clock (it waits for none of them; none is paired
  // with it, a routine counting four: align.sv). Commit's stack is taken only while stale: a later settle (a
  // second resteered branch's, the stack settled at the first) would drop the x87 instructions decoded since
  always_ff @(posedge clk) begin
    if (reset || flush) stack_stale <= 1'b0;
    else if (resteer || drains && giving[0] && given[0].stack_unknown) stack_stale <= 1'b1;
    else if (stack_settles) stack_stale <= 1'b0;
    if (stack_settles) settled_stack <= flush_stack;
  end
  assign stack_known = !(stack_stale || given[0].valid && given[0].stack_unknown);
  assign x87_waits = !stack_known && |(aligned & x87 & {1'b1, step == 5'd0});
  // An x87 flow's class (FSIN's, FCOS's: x87_flows.sv): its first clock gives the branching TRIG_CLASS, and the
  // next waits in D1 (D2 given nothing, so the TRIG_CLASS goes on to the x87 port) until the port answers; the
  // answer is kept until the instruction moves on, or a refetch drops it. One flow is decoded at a time, so the
  // answer is its TRIG_CLASS's (after a refetch, only a new one's can come: the port drops the flushed)
  logic class_known, class_special;
  always_ff @(posedge clk)
    if (reset || refetch || moves) class_known <= 1'b0;
    else if (classed) {class_known, class_special} <= {1'b1, classed_special};
  assign class_waits = aligned[0] && decoder_flow_waits[0] && !class_known;
  // the return stack: the calls and returns given that fetch didn't turn at (in order: a redirect's, all of them,
  // at their places in program order), then the arriving block's turn (younger), unless a redirect drops it.
  // An instruction has one branch at most (a string none), so the stack moves once an instruction, by its kind
  // (D1's, off the micro-op slots); a redirect's places are the program order's (front_before[i].return_top,
  // from order_top and the first's move)
  logic [1:0] pushes, pops;
  always_comb
    for (int i = 0; i < 2; i++) begin
      pushes[i] = giving[i] && calls_kind(given[i].branch);
      pops[i] = giving[i] && given[i].branch == BRANCH_RETURN;
    end
  // a decoded call's push is written the clock after (`pending`: its place and address, from flops: D2 is a long
  // path), before that clock's own writes (younger). Nothing on the right path reads the entry meanwhile: after a
  // redirect that clock refetches (nothing decodes or arrives), and without one the push is an indirect call's
  // that fetch went on past (the instructions after it are the wrong path until it executes). A restart drops it
  // (a flush's stack is commit's; a resteer's branch is older than anything decoding)
  logic [1:0]                       pending;
  logic [1:0][$clog2(RETURNS)-1:0]  pending_at;
  logic [1:0][31:0]                 pending_address;
  always_ff @(posedge clk) begin
    pending <= '0;
    if (reset) return_top <= '0;
    else if (flush) begin
      returns <= flush_returns;
      return_top <= flush_return_top;
    end
    else if (resteer) begin
      return_top <= resteer_state.return_top;
      if (resteer_state.return_top == flush_return_top)
        returns[flush_return_top] <= flush_returns[flush_return_top];
    end
    else begin
      automatic logic [$clog2(RETURNS)-1:0] top = return_top;
      for (int i = 0; i < 2; i++) if (pending[i]) returns[pending_at[i]] <= pending_address[i];
      if (drains)
        for (int i = 0; i < 2; i++)
          if (redirecting || !(given[i].fetched.jumped && !stale[i])) begin
            automatic logic [$clog2(RETURNS)-1:0] at = !redirecting ? top
                                                     : i == 0 ? order_top
                                                     : order_top + $clog2(RETURNS)'(pushes[0]) - $clog2(RETURNS)'(pops[0]);
            if (pushes[i]) begin
              top = at + 1'b1;
              pending[i] <= 1'b1;
              pending_at[i] <= top;
              pending_address[i] <= given[i].next_eip;   // (the byte after it)
            end else if (pops[i]) top = at - 1'b1;
          end
      if (redirecting) top = order_after.return_top;
      else if (arriving && turn_call) begin
        top = top + 1'b1;
        returns[top] <= turn_return_address;
      end else if (arriving && turn_return) top = top - 1'b1;
      return_top <= top;
    end
  end
  // the history: an arriving block shifts in its conditionals
  always_ff @(posedge clk)
    if (reset) history <= '0;
    else if (flush) history <= flush_history;
    else if (resteer) history <= resteer_state.history;
    else if (redirecting) history <= order_after.history;
    else if (arriving) history <= history << history_shift | history_t'(history_taken);
  // the two instructions' micro-ops side by side (the aligner pairs instructions of four micro-ops at most):
  // slot i the first's micro-op i, or past its count the second's micro-op i - that count. (Unsigned: a size
  // cast keeps its operand's signedness, so 2'(i - int'(count)) indexed micro-ops 2 and 3 as -2 and -1, out of
  // range, and synthesis dropped them: the board's first-light hang, a push's ESP update lost)
  uop_t [SLOTS-1:0]      placed;
  logic [SLOTS-1:0]      placed_valid;
  logic [SLOTS-1:0][2:0] second_at;   // slot i's micro-op of the second instruction
  always_comb
    for (int i = 0; i < SLOTS; i++) begin
      second_at[i] = 3'(i) - decoded_count[0];
      if (3'(i) < decoded_count[0]) begin
        placed_valid[i] = decoded_valid[0];
        placed[i] = decoded[0][i];
      end else begin
        placed_valid[i] = decoded_valid[1] && second_at[i] < decoded_count[1];
        placed[i] = decoded[1][second_at[i][1:0]];
      end
    end
  uop_queue #(.WRITES(SLOTS), .READS(READS)) u_uops (
    .clk, .reset, .flush(restart), .write(drains ? placed_valid : '0), .write_uop(placed),
    .room, .head_valid, .head_uop, .read_count);

endmodule
