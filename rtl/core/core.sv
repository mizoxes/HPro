// core: HPro's out-of-order core (step4_plan.md, spec §4). Its pipeline, a
// clock each:
//   front end (front_end.sv) fetch, align, decode into micro-ops, the
//          micro-op queue;
//   rename up to three micro-ops: their sources looked up in the map (or
//          an older one of the same clock), a ROB entry each, a load or
//          store queue entry for a memory micro-op, a slot in the integer
//          or the memory queue;
//   select each queue grants each port's oldest ready micro-op;
//   read   its operands: the ROB by tag, else the architectural file (or a
//          write stage: below);
//   then, by port (integer_port.sv, load_port.sv, store_address_port.sv,
//   store_data_port.sv):
//     integer       execute, registered (a multiply three clocks more, a
//                   divide on port 1's divider 10 to 34); write the result
//                   into its ROB entry. Until the ROB has it, a consumer
//                   takes it from the write stage's register: at execute (or
//                   address) when granted the clock after its producer woke
//                   it (as granted, or a long one from its port), at read
//                   when the clock after that;
//     load          address, waking its consumers early (speculatively);
//                   memory (the data cache answers the address the clock
//                   after it, and the store queue is searched): the
//                   cache's bytes or a store's, or the load is blocked (by
//                   a store, or a miss);
//                   write the value into the ROB, a consumer granted on the
//                   early wakeup reading it from here (load-to-purpose 3); or,
//                   blocked, the load into the load queue to wait and
//                   retry, its consumers' wakeups undone, those already
//                   granted cancelled at read (hpro_pkg's wakeup). An
//                   uncached read, IN, OUT and a locked read wait to be the
//                   oldest: their access is the bus's, held for their retry
//                   (data_memory.sv);
//     store address address, into the store queue;
//     store data    the data, into the store queue;
//     x87           execute (M5a1's one-clock operations: x87_port.sv);
//                   write the 80-bit result into the ROB's x87 results;
//   retire up to three of the oldest, once done;
//   commit their results into the architectural files (and DF, and the x87's
//          stack, status word and pointers); committed stores go
//          from the store queue into the data cache and the write buffer,
//          one a clock, and from there out on the bus (data_memory.sv).
// Fetch follows the predictor (front_end.sv). A redirect (a branch that went
// where fetch didn't, a POPF that changes the decoded flags, a string batch predicted
// wrong) drops everything younger the clock after it retires: a flush. A
// branch's starts fetch again sooner, when it executes (a resteer: the
// oldest such branch's, from the front end's state it carries), and rename
// waits for its retirement (M4c1); its flush leaves the front end.
// Self-modifying code (M4d2, step4_plan.md): a store's lines are compared
// with the code lines in flight (code_lines.sv) when its address is known;
// on a match its instruction refetches the next after it retires (a flush).
// Until a store is written, fetch's blocks of its lines are turned away
// (the store queue), and its write invalidates them in the code cache.
// An assist (M5a3c: an x87 instruction's eight-byte access not 4-aligned;
// M5d1: a stack fault; M6b: a segment load's descriptor whose accessed bit
// is clear, or not 4-aligned) flushes before its micro-op (an x87
// instruction's first but FBSTP's; a segment load's descriptor load, before
// any micro-op that writes the machine), and the instruction is fetched
// again and decoded in its long form (rob.sv, align.sv, decoder.sv). An x87
// instruction whose unmasked exception keeps its destination (rob.sv)
// commits its flags and condition codes alone: no value, no change of the
// stack, no store; and the next is fetched again.
module core
  import hpro_pkg::*;
(
  input  logic             clk,
  input  logic             reset,
  // the i486 bus (active-low pins as levels: 0 asserted)
  output logic [29:0]      bus_a,            // A31-A2
  output logic [3:0]       bus_be_n,
  output logic             bus_ads_n,
  output logic             bus_m_io, bus_d_c, bus_w_r,
  output logic             bus_blast_n,
  output logic             bus_lock_n,
  output logic             bus_pcd,          // the cycle won't be cached (the oldest load's head access)
  output logic [31:0]      bus_d_out,
  output logic             bus_d_drive,
  input  logic             bus_rdy_n, bus_brdy_n, bus_ken_n,
  input  logic [31:0]      bus_d_in,
  input  logic             bus_boff_n,
  input  logic             intr, nmi,        // the external events (interrupts.sv)
  output logic             stores_written,   // every committed store is in memory (none waits to be written)
  // retirement and the architectural state, for the testbench
  output logic [2:0]       retired,          // in order: retired[k] only with retired[k - 1]
  output logic [2:0]       retired_last,     // ... the last micro-op of its instruction
  output logic [2:0][31:0] retired_eip,
  output logic [7:0][31:0] registers,
  output flags_t           flags,
  output decoded_flags_t   decoded_flags,    // DF, TF, IF, IOPL, RF, ID (hpro_pkg)
  output logic             halted,           // an HLT retired: the core rests until an external event
  output logic             shutdown          // ... or a shutdown (a fault delivering #DF): until reset or NMI
);
  localparam int PORTS = INTEGER_PORTS;
  localparam int WIDTH = 3;                  // micro-ops renamed a clock, and retired
  localparam int READS = PORTS * 3 + 7;      // ROB reads: three an integer port, the load's base, index and
                                             // merged register, the store address's base and index, the store
                                             // data, the x87 port's control word
  localparam int LOAD_READ = PORTS * 3, ADDRESS_READ = PORTS * 3 + 3, DATA_READ = PORTS * 3 + 5,
                 CONTROL_READ = PORTS * 3 + 6;

  // the external events (below: interrupts.sv)
  logic                   external_taken /* verilator public_flat_rd */;   // (the testbench gives the model
  logic                   retirement_held, heads_held;                      // each event the core takes)
  logic                   inta_request, inta_accepted, inta_done /* verilator public_flat_rd */;
  logic [7:0]             external_vector, inta_vector;
  logic                   head_started;      // the head's access is on the bus (until a retirement, or a flush)
  logic                   passed, shadowing, stack_shadowing, returned;
  logic                   restarted;         // the head's instruction fetched again after its page walk, not ended
  logic                   debug_taken /* verilator public_flat_rd */;   // a #DB taken at a boundary (M6f: the
  logic                   breakpoint_taken;                             // bench), an instruction breakpoint's
  logic [31:0]            resting_eip;
  logic                   special_request, special_accepted, special_done;
  logic                   special_ending;   // a special cycle asked for, not ended: the core not yet at rest
  logic [3:0]             special_bytes;

  // the nets one section uses before the section that makes them (each made where its comment says)
  logic [REGISTERS-1:0][31:0] architectural;          // the architectural file (commit's)
  logic        page_walk, page_walk_supervisor, page_walk_write, walking, walk_faults;   // a page walk's (after
  logic        walk_done /* verilator public_flat_rd */;   // the ROB that starts it; walk_done counted by tb/quake)
  logic [31:0] page_walk_linear, page_walk_eip, walk_linear, walk_eip;
  logic        walk_supervisor, walk_write;
  logic [2:0]  walk_fault_code;
  logic        delivering, shuts_down, commit_shutdown;   // an exception's delivery in flight (the ROB's section)
  breakpoints_t breakpoints;                              // DR0-DR3 and DR7 as they commit (debug's)
  logic [WIDTH-1:0][3:0]  retire_matches;                 // retirement's (the ROB's)
  logic [WIDTH-1:0][31:0] allocate_eip, retire_value, retire_eip;
  logic [WIDTH-1:0][3:0]  allocate_code_hits;

  // ---- commit: the clock after retirement, its results go into the architectural file and the map ----
  logic [WIDTH-1:0]       committing, commit_writes_flags, commit_writes_decoded_flags, commit_last;
  after_t [WIDTH-1:0]     commit_after;
  commit_action_t [WIDTH-1:0] commit_action;
  tag_t [WIDTH-1:0]       commit_tag;
  tag_t [WIDTH-1:0]       retire_tag;          // (the ROB's: [0] is the oldest micro-op, which the load queue needs)
  register_t [WIDTH-1:0]  commit_destination /* verilator public_flat_rd */;   // (the testbench reads RDTSC's)
  logic [WIDTH-1:0][31:0] commit_value /* verilator public_flat_rd */;
  logic [WIDTH-1:0][31:0] commit_eip, commit_target;   // (the target: the next instruction's address)
  logic [WIDTH-1:0][31:0] commit_fall_through, commit_jump_target;   // eip + length; a branch's taken target
  logic [WIDTH-1:0]       commit_taken;           // a branch taken (a relative one that didn't fall through)
  logic [WIDTH-1:0]       commit_redirect, commit_refetch;
  flags_t [WIDTH-1:0]     commit_flags;
  logic [1:0]             loads_committing;   // the load queue frees
  logic [1:0]             stores_committing /* verilator public_flat_rd */;   // the store queue commits (the bench
                                                                            // keeps a faulting instruction's)
  // a redirect committing: everything after it is dropped, and fetch starts again at its target (flush_fetch)
  // unless the redirect resteered it
  logic                   flush, flush_fetch;
  logic [31:0]            flush_target;
  logic [31:0]            fetch_base;        // the frame of the linear addresses in flight (below)
  logic                   commit_assist;     // the flush is an assist's: its instruction fetched again, in its
  logic [31:0]            commit_assist_eip; // long form (rob.sv), or its ring-change form
  transfer_form_t         commit_assist_form;
  logic                   commit_event;      // ... an event's: the front end delivers it (its pseudo instruction
  logic [31:0]            commit_event_eip;  // at its instruction's address: step4_plan.md M6c1)
  logic                   commit_page_walk;  // ... a page walk's: its instruction fetched again (it waits for the
                                             // walk, rename held: step4_plan.md M6e)
  delivery_t              commit_delivery;
  // ... and the decoders start again from the decoded flags the committing micro-ops leave, and with the
  // return stack as committed calls and returns leave it
  decoded_flags_t         architectural_decoded_flags, committed_decoded_flags;
  logic                   decoded_written, committed_decoded_written;   // ... by the instruction committing
  logic                   stepping, committed_stepping;   // TF as the head instruction started (M6f: below)
  branch_t [WIDTH-1:0]    commit_branch;
  logic [WIDTH-1:0][3:0]  commit_length;
  code_position_t [WIDTH-1:0] commit_code_tail;
  btb_note_t [WIDTH-1:0]  commit_btb;
  x87_word_t [WIDTH-1:0]   commit_x87_value /* verilator public_flat_rd */;   // (the bench's: a flow's result)
  x87_effect_t [WIDTH-1:0] commit_x87;
  logic [WIDTH-1:0]        commit_state_made;
  x87_state_t [WIDTH-1:0]  commit_x87_state;
  x87_raised_t [WIDTH-1:0] commit_raised /* verilator public_flat_rd */;
  logic [WIDTH-1:0]        commit_kept /* verilator public_flat_rd */;   // an unmasked exception keeps its
                                                                          // instruction's destination (rob.sv)
  logic [WIDTH-1:0]        commit_data_pointer;
  segment_t [WIDTH-1:0]    commit_segment;     // ... its operand's segment
  logic [WIDTH-1:0][31:0]  commit_offset;
  // the x87's architectural state (the testbench reads it): the words (the names', the temporary's, then the
  // flows'), the stack, the status word's kept bits (TOP is the stack's; ES and B are derived), FIP, FOP, FDP,
  // FCS and FDS (the selectors: 0 until M6's segments, or an image's); the control word is the integer file's
  // (CONTROL). And as the committing micro-ops leave it (the decoders take the stack at a flush)
  x87_word_t [X87_WORDS-1:0] architectural_x87 /* verilator public_flat_rd */;
  x87_stack_t       architectural_stack /* verilator public_flat_rd */, committed_stack;
  logic [15:0]      architectural_status /* verilator public_flat_rd */, committed_status;
  logic [31:0]      architectural_fip /* verilator public_flat_rd */, committed_fip;
  logic [31:0]      architectural_fdp /* verilator public_flat_rd */, committed_fdp;
  logic [10:0]      architectural_fop /* verilator public_flat_rd */, committed_fop;
  logic [15:0]      architectural_fcs /* verilator public_flat_rd */, committed_fcs;
  logic [15:0]      architectural_fds /* verilator public_flat_rd */, committed_fds;
  logic             architectural_rounded_up, committed_rounded_up;   // the committing instruction's micro-ops so
                                                                        // far rounded up: its C1 (FBSTP's from its
                                                                        // first, its codes from its last)
  // ... and what they raised (SF and the exceptions) and the data pointer they gave, applied as its last commits:
  // an event in it leaves the x87's state as it was (as one after its first store does: D84)
  logic [6:0]       architectural_raised, committed_raised;
  logic             architectural_pointed, committed_pointed;
  logic [31:0]      pointed_fdp, committed_pointed_fdp;
  logic [15:0]      pointed_fds, committed_pointed_fds;
  // the architectural status word (FNSTSW's value as it commits): TOP from the stack, and ES and B set while an
  // exception flag is set whose mask bit is clear (the host's x87 derives them so: FLDCW can raise them)
  logic [15:0] status_word /* verilator public_flat_rd */;
  logic        unmasked;
  assign unmasked = |(architectural_status[5:0] & ~architectural[CONTROL][5:0]);
  assign status_word = {unmasked, architectural_status[STATUS_C3], architectural_stack.top,
                        architectural_status[10:8], unmasked, architectural_status[6:0]};
  // an image's tag word committing (FLDENV's, FRSTOR's: the last of its stack's): the decoders take the stack
  logic image_settles;
  always_comb begin
    image_settles = 1'b0;
    for (int k = 0; k < WIDTH; k++)
      if (committing[k] && !commit_state_made[k] && commit_x87_state[k] == STATE_TAG) image_settles = 1'b1;
  end
  // the tag word (an image's, hpro_pkg's x87_state_t): each slot's, empty 11, else by its value's class
  logic [15:0] tag_word;
  always_comb
    for (int slot = 0; slot < 8; slot++) begin
      automatic x87_value_t v = architectural_x87[architectural_stack.names[slot]].value;
      tag_word[2 * slot +: 2] = architectural_stack.empty[slot] ? 2'd3
                              : v.exponent == '0 && v.significand == '0 ? 2'd1
                              : v.exponent == '0 || v.exponent == 15'h7FFF || !v.significand[63] ? 2'd2 : 2'd0;
    end
  // a state word made as it commits (KIND_X87_STATE), as an image's dword: a word's upper half ones (the host's
  // image), or, into AX (FNSTSW AX's), merged
  function automatic logic [31:0] state_made(input x87_state_t word, input register_t destination);
    case (word)
      STATE_TAG:           state_made = {16'hFFFF, tag_word};
      STATE_INSTRUCTION:   state_made = architectural_fip;
      STATE_OPCODE:        state_made = {5'd0, architectural_fop, architectural_fcs};
      STATE_DATA:          state_made = architectural_fdp;
      STATE_DATA_SELECTOR: state_made = {16'hFFFF, architectural_fds};
      default:             state_made = {destination.number == register_number_t'(TEMPORARY) ? 16'hFFFF
                                         : architectural[destination.number][31:16], status_word};
    endcase
  endfunction
  logic [SEGMENTS-1:0][15:0] selectors;    // the selectors as each committing micro-op sees them (FCS's, FDS's)
  always_comb begin
    {committed_stack, committed_status} = {architectural_stack, architectural_status};
    {committed_fip, committed_fdp, committed_fop} = {architectural_fip, architectural_fdp, architectural_fop};
    {committed_fcs, committed_fds} = {architectural_fcs, architectural_fds};
    committed_rounded_up = architectural_rounded_up;
    {committed_raised, committed_pointed} = {architectural_raised, architectural_pointed};
    {committed_pointed_fdp, committed_pointed_fds} = {pointed_fdp, pointed_fds};
    for (int s = 0; s < SEGMENTS; s++) selectors[s] = architectural[SELECTOR + s][15:0];
    for (int k = 0; k < WIDTH; k++) begin
      if (committing[k] && commit_action[k].kind == COMMIT_SEGMENT)   // (a segment load's, in this clock's order)
        selectors[commit_action[k].segment] = commit_value[k][15:0];
      if (committing[k]) committed_raised = committed_raised | {commit_raised[k].stack_fault, commit_raised[k].exceptions};
      if (committing[k]) committed_rounded_up = committed_rounded_up || commit_raised[k].round_up;
      if (committing[k] && commit_data_pointer[k])
        {committed_pointed, committed_pointed_fdp, committed_pointed_fds} = {1'b1, commit_offset[k],
                                                                             selectors[commit_segment[k]]};
      if (committing[k] && commit_last[k]) begin
        committed_status[6:0] = committed_status[6:0] | committed_raised;
        if (committed_pointed) {committed_fdp, committed_fds} = {committed_pointed_fdp, committed_pointed_fds};
        {committed_raised, committed_pointed} = '0;
      end
      // an image's word, loaded (FLDENV, FRSTOR): the status word's kept bits and TOP (FRSTOR's: slot TOP + i
      // then holds name i, which its register i is loaded into), the empty slots, the pointers
      if (committing[k] && !commit_state_made[k])
        case (commit_x87_state[k])
          STATE_STATUS, STATE_STATUS_RESTORED: begin
            committed_status = commit_value[k][15:0] & 16'h477F;
            committed_stack.top = commit_value[k][13:11];
            if (commit_x87_state[k] == STATE_STATUS_RESTORED)
              for (int slot = 0; slot < 8; slot++) committed_stack.names[slot] = 3'(slot) - committed_stack.top;
          end
          STATE_TAG:
            for (int slot = 0; slot < 8; slot++) committed_stack.empty[slot] = &commit_value[k][2 * slot +: 2];
          STATE_INSTRUCTION:   committed_fip = commit_value[k];
          STATE_OPCODE:        {committed_fop, committed_fcs} = {commit_value[k][26:16], commit_value[k][15:0]};
          STATE_DATA:          committed_fdp = commit_value[k];
          STATE_DATA_SELECTOR: committed_fds = commit_value[k][15:0];
          default: ;
        endcase
      if (committing[k] && commit_x87[k].valid) begin
        if (!commit_kept[k]) committed_stack = commit_x87[k].after;
        if (commit_x87[k].action == STATUS_CLEAR) committed_status[6:0] = '0;
        for (int c = 0; c < 4; c++)
          if (commit_x87[k].condition_mask[c] && !(commit_raised[k].codes_kept && (c == 0 || c == 3)))
            committed_status[c == 3 ? STATUS_C3 : STATUS_C0 + c] = commit_x87[k].condition[c] || commit_raised[k].condition[c]
                                                                 || c == 1 && committed_rounded_up;
        committed_rounded_up = 1'b0;
        if (commit_x87[k].pointers)
          {committed_fip, committed_fop, committed_fcs} = {commit_eip[k] - fetch_base, commit_x87[k].opcode,
                                                           selectors[SEGMENT_CS]};
        if (commit_x87[k].action == STATUS_INITIALIZE) begin
          committed_status = '0;
          {committed_fip, committed_fdp, committed_fop, committed_fcs, committed_fds} = '0;
        end
      end
    end
  end
  logic [RETURNS-1:0][31:0]   architectural_returns, committed_returns;
  logic [$clog2(RETURNS)-1:0] architectural_return_top, committed_return_top;
  history_t                   architectural_history, committed_history;   // gshare's: a bit a known conditional
  always_comb begin
    flush_target = commit_target[0];
    for (int k = 1; k < WIDTH; k++) if (commit_redirect[k] || commit_refetch[k]) flush_target = commit_target[k];
    if (commit_assist) flush_target = commit_assist_eip;   // (an assist's: past every retirement in its clock)
    if (commit_page_walk) flush_target = walk_eip;         // (a page walk's: the same)
    if (commit_event || commit_shutdown) flush_target = commit_event_eip;   // (an event's: the same)
    // (RF with them; else RF clears as an instruction, or a REP's batch, ends; TF as one ends is the next's at
    // its start: M6f)
    {committed_decoded_flags, committed_decoded_written} = {architectural_decoded_flags, decoded_written};
    committed_stepping = stepping;
    for (int k = 0; k < WIDTH; k++) begin
      if (committing[k] && commit_writes_decoded_flags[k])
        {committed_decoded_flags, committed_decoded_written} = {decoded_of(commit_value[k]), 1'b1};
      if (committing[k] && (commit_last[k] || commit_after[k] == AFTER_BATCH)) begin
        if (!committed_decoded_written) committed_decoded_flags.resume = 1'b0;
        committed_decoded_written = 1'b0;
        committed_stepping = committed_decoded_flags.trap;
      end
    end
    {committed_returns, committed_return_top} = {architectural_returns, architectural_return_top};
    for (int k = 0; k < WIDTH; k++)
      if (committing[k] && calls_kind(commit_branch[k])) begin
        committed_return_top = committed_return_top + 1'b1;
        committed_returns[committed_return_top] = commit_fall_through[k];
      end else if (committing[k] && commit_branch[k] == BRANCH_RETURN)
        committed_return_top = committed_return_top - 1'b1;
    committed_history = architectural_history;
    for (int k = 0; k < WIDTH; k++)
      if (committing[k] && commit_branch[k] == BRANCH_CONDITIONAL && commit_btb[k].hit)
        committed_history = {committed_history[GSHARE_HISTORY-2:0], commit_taken[k]};
  end

  // the BTB's training (front_end.sv), from the oldest committing branch that changes its entry, as the model
  // trains (perf/predict.c): taken without an entry, one is made; an indirect jump or call that went
  // elsewhere than predicted gets its new target. The entry is the block of the branch's first byte, its target
  // the taken one. And gshare's, from the oldest committing conditional whose counter moves (the counter fetch
  // read, at the history its row was read with). One write a clock each: a dropped one only delays training
  logic                        train, train_install;
  logic [$clog2(BTB_SETS)-1:0] train_set;
  btb_way_t                    train_way, victim_way, hit_way;
  btb_entry_t                  train_entry;
  logic                        gshare_write;
  logic [GSHARE_ROW-1:0]       gshare_write_row;
  logic [3:0]                  gshare_write_column;
  logic [1:0]                  gshare_write_counter;
  always_comb begin
    train = 1'b0;
    train_install = 1'b0;
    train_set = '0;
    hit_way = '0;
    train_entry = '0;
    gshare_write = 1'b0;
    gshare_write_row = '0;
    gshare_write_column = '0;
    gshare_write_counter = '0;
    for (int k = WIDTH - 1; k >= 0; k--) begin
      automatic logic [31:0] last_byte = commit_fall_through[k] - 32'd1;
      automatic btb_note_t   note = commit_btb[k];
      automatic logic        conditional = commit_branch[k] == BRANCH_CONDITIONAL;
      automatic logic [1:0]  counter = commit_taken[k] ? note.counter + 2'(note.counter != 2'd3)
                                             : note.counter - 2'(note.counter != 2'd0);
      automatic logic        changes = !note.hit && commit_taken[k]
                                       || note.hit && commit_redirect[k] && (commit_branch[k] == BRANCH_INDIRECT
                                                                             || commit_branch[k] == BRANCH_INDIRECT_CALL);
      if (committing[k] && commit_branch[k] != BRANCH_NONE && changes) begin
        train = 1'b1;
        train_install = !note.hit;
        train_set = commit_eip[k][$clog2(BTB_SETS)+3:4];
        hit_way = note.way;
        train_entry = '{kind: commit_branch[k], crosses: last_byte[31:4] != commit_eip[k][31:4],
                        last: last_byte[3:0], tag: commit_eip[k][31:BTB_TAG], target: commit_jump_target[k]};
      end
      if (committing[k] && conditional && counter != note.counter) begin
        gshare_write = 1'b1;
        gshare_write_row = commit_eip[k][GSHARE_HISTORY-1:4] ^ note.history[GSHARE_HISTORY-1:4];
        gshare_write_column = last_byte[3:0] ^ note.history[3:0];
        gshare_write_counter = counter;
      end
    end
  end
  assign train_way = train_install ? victim_way : hit_way;

  // ---- the front end: fetch, align, decode, the micro-op queue ----
  logic [WIDTH-1:0] uop_valid;                 // the micro-op queue's head, renamed this clock when it can be
  uop_t [WIDTH-1:0] renamed;
  logic [WIDTH-1:0] dispatch;
  logic [1:0]       dispatched;
  logic [PORTS-1:0] w_string_setup;     // an integer port writes a REP string's batch (for the sequencer)
  string_batch_t [PORTS-1:0] w_string_batch;   // ... the batch
  logic [PORTS-1:0] w_string_miss;      // ... finds a predicted batch wrong
  logic [PORTS-1:0][31:0] w_string_eip; // ... the instruction's
  // a resteer (below)
  logic         resteer, steering;
  tag_t         steered;
  logic [31:0]  resteer_target;
  front_state_t resteer_state;
  // fetch's reads of the code cache, and the code lines the bus brings it (below: the code TLB)
  logic         fetch_request, fetch_hit, fetch_miss;
  logic [31:4]  fetch_block, fetch_miss_block;
  logic [127:0] fetch_bytes;
  logic [31:12] fetch_frame, arrived_frame;         // the asked block's frame; the arriving block's
  logic         fetch_mapped, arrived_faulted;      // the asked block's page is in the code TLB; the arriving faulted
  logic         code_last_valid, code_install;
  logic [31:4]  code_last_line, code_install_line;
  logic [127:0] code_last_bytes, code_install_bytes;
  logic         fetch_turned_away, fetch_stored;   // (a store in the store queue writes the asked block's line)
  logic         code_store;                         // a store written: its lines
  logic [1:0][31:4] code_store_lines;
  // the code lines in flight (the front end's): the youngest instruction committing's tail there, and a store's
  // lines (its first byte's, its last's) as its address is known, and whether it writes one
  code_position_t   committed_tail;
  logic [1:0][31:4] done_lines;
  logic             store_writes_code;
  logic         x87_classed, x87_classed_special;   // an x87 flow's class answer (x87_port to the front end)
  front_end #(.READS(WIDTH)) u_front_end (
    .clk, .reset, .flush(flush_fetch), .flush_target, .fetch_base, .flush_assist(commit_assist),
    .flush_form(commit_assist_form), .cpl(architectural[SELECTOR + int'(SEGMENT_CS)][1:0]),
    .paging(architectural[CR0][CR0_PG]), .general_detect(architectural[DR7][DR7_GD]),
    .escape_unavailable(architectural[CR0][CR0_EM] || architectural[CR0][CR0_TS]),
    .wait_unavailable(architectural[CR0][CR0_TS] && architectural[CR0][CR0_MP]),
    .breaking(breakpoints.enabled != '0), .flush_event(commit_event),
    .flush_delivery(commit_delivery), .flush_flags(committed_decoded_flags),
    .flush_returns(committed_returns),
    .flush_return_top(committed_return_top), .flush_stack(committed_stack), .classed(x87_classed),
    .classed_special(x87_classed_special), .stack_settles(flush || image_settles), .train, .train_set, .train_way,
    .train_entry, .train_install,
    .victim_way, .flush_history(committed_history), .gshare_write, .gshare_write_row, .gshare_write_column,
    .gshare_write_counter, .resteer, .resteer_target, .resteer_state,
    .fetch_request, .fetch_block, .fetch_bytes, .fetch_hit, .fetch_faulted(arrived_faulted), .fetch_frame(arrived_frame),
    .fetch_miss, .fetch_miss_block,
    .retiring(|committing), .retiring_tail(committed_tail), .store_lines(done_lines),
    .store_writes_code,
    .string_setup(|w_string_setup),
    .string_batch(w_string_setup[1] ? w_string_batch[1] : w_string_batch[0]),
    .string_miss(|w_string_miss), .string_miss_eip(w_string_miss[1] ? w_string_eip[1] : w_string_eip[0]),
    .head_valid(uop_valid), .head_uop(renamed), .read_count(dispatched));
  // HLT: rename stops after it, until a flush (an event's)
  logic halting;
  always_ff @(posedge clk)
    if (reset || flush) halting <= 1'b0;
    else for (int k = 0; k < WIDTH; k++) if (dispatch[k] && renamed[k].after == AFTER_HLT) halting <= 1'b1;

  // ---- rename and dispatch: in order, while there is room for three everywhere; a pair (hpro_pkg's paired)
  // together ----
  logic                     rob_room, integer_room, memory_room, x87_room, load_room, store_room;
  logic [WIDTH-1:0]         memory_uop, x87_uop;   // to the memory queue, the x87 queue (else the integer queue)
  logic [WIDTH-1:0]         born_done;       // to none: done as it is allocated (hpro_pkg's done_at_allocation)
  tag_t [WIDTH-1:0]         new_tag;
  logic [WIDTH-1:0][2:0]    in_rob, woken, woken_now, waiting;
  tag_t [WIDTH-1:0][2:0]    source_tag;
  logic [SEGMENTS:0]        segment_loading;   // a segment load is in flight: its selector's move (COMMIT_SEGMENT,
  tag_t [SEGMENTS:0]        loading_tag;       // the youngest's) has not committed; [SEGMENTS]: TR's (COMMIT_TASK)
  // a memory micro-op whose segment a load in flight writes, or one older in its clock, waits (the P6's rule);
  // so does a REP string's setup or check, an x87 image's check, or a delivery's TSS field, while any does (each
  // reads hidden parts: M6c3a, M6c3c, M6c4)
  function automatic logic segment_waits(input uop_t u, input logic [SEGMENTS:0] loading);
    segment_waits = is_memory(u.kind) && u.segment != SEGMENT_LINEAR && loading[u.segment]
                 || reads_hidden_parts(u) && |loading;
  endfunction
  function automatic logic loads_hidden_part(input commit_action_t action);
    loads_hidden_part = action.kind == COMMIT_SEGMENT || action.kind == COMMIT_TASK;
  endfunction
  function automatic int loaded_part(input commit_action_t action);   // (segment_loading's bit)
    loaded_part = action.kind == COMMIT_TASK ? SEGMENTS : int'(action.segment);
  endfunction
  always_comb begin
    logic going;
    logic [SEGMENTS:0] loading;
    going = rob_room && integer_room && memory_room && x87_room && load_room && store_room && !flush && !steering
         && !shutdown && !halting && !walking;
    loading = segment_loading;
    dispatched = '0;
    for (int k = 0; k < WIDTH; k++) begin
      going = going && uop_valid[k] && !segment_waits(renamed[k], loading)
           && !(paired(renamed[k]) && (k == WIDTH - 1 || !uop_valid[k + 1 < WIDTH ? k + 1 : k]));
      if (loads_hidden_part(renamed[k].commit_action)) loading[loaded_part(renamed[k].commit_action)] = 1'b1;
      dispatch[k] = going;
      dispatched = dispatched + 2'(going);
      memory_uop[k] = is_memory(renamed[k].kind);
      x87_uop[k] = renamed[k].kind == KIND_X87 || renamed[k].kind == KIND_X87_FLOW;
      born_done[k] = done_at_allocation(renamed[k]);
      going = going && renamed[k].after != AFTER_HLT;
    end
  end
  assign waiting = in_rob & ~woken;
  always_ff @(posedge clk)
    if (reset || flush) segment_loading <= '0;
    else begin
      for (int k = 0; k < WIDTH; k++)
        for (int part = 0; part <= SEGMENTS; part++)
          if (committing[k] && loads_hidden_part(commit_action[k]) && loaded_part(commit_action[k]) == part
              && commit_tag[k] == loading_tag[part])
            segment_loading[part] <= 1'b0;
      for (int k = 0; k < WIDTH; k++)
        for (int part = 0; part <= SEGMENTS; part++)
          if (dispatch[k] && loads_hidden_part(renamed[k].commit_action) && loaded_part(renamed[k].commit_action) == part)
          begin
            segment_loading[part] <= 1'b1;
            loading_tag[part] <= new_tag[k];
          end
    end

  // the load and store queue entries: a load's own and the first store younger than it; a store's own
  // (its address micro-op allocates it, its data micro-op, the next, takes the same)
  load_index_t [WIDTH-1:0]     load_entry, allocated_load;
  store_position_t             store_tail;
  store_position_t [WIDTH-1:0] store_entry;
  logic [1:0]                  loads_allocated, stores_allocated;
  always_comb begin
    loads_allocated = '0;
    stores_allocated = '0;
    for (int k = 0; k < WIDTH; k++) begin
      load_entry[k] = allocated_load[loads_allocated];
      store_entry[k] = store_tail + store_position_t'(stores_allocated)
                     - store_position_t'(renamed[k].kind == KIND_STORE_DATA);
      loads_allocated = loads_allocated + 2'(dispatch[k] && renamed[k].kind == KIND_LOAD);
      stores_allocated = stores_allocated + 2'(dispatch[k] && renamed[k].kind == KIND_STORE_ADDRESS);
    end
  end

  wakeup_t                  wakeup;
  spec_t [WIDTH-1:0][2:0]   woken_spec;
  // the load port's write stage and its result (declared here: the load is a producer every port reads)
  tag_t             load_w_tag, load_result_tag;
  logic             load_w_valid, load_w_blocked, load_w_failed, load_result_valid;
  logic [31:0]      load_result_value;
  rename #(.WIDTH(WIDTH), .RETIRES(WIDTH)) u_rename (
    .clk, .reset, .flush, .allocate(dispatch), .uop(renamed), .new_tag, .in_rob, .source_tag, .woken, .woken_now,
    .woken_spec, .wakeup, .load_failed(load_w_failed),
    .retire(committing), .retire_tag(commit_tag), .retire_destination(commit_destination),
    .retire_writes_flags(commit_writes_flags));

  // ---- the integer queue: select ----
  logic [INTEGER_ENTRIES-1:0] integer_granted, integer_granted_speculative;
  tag_t [INTEGER_ENTRIES-1:0] integer_entry_tag;
  logic [INTEGER_ENTRIES-1:0] integer_entry_one_clock;
  logic [PORTS-1:0]      issue_valid, issue_speculative;
  tag_t [PORTS-1:0]      issue_tag;
  uop_t [PORTS-1:0]      issue_uop;
  logic [PORTS-1:0][2:0] issue_in_rob;
  tag_t [PORTS-1:0][2:0] issue_source, grant_source;
  logic [PORTS-1:0]         port_long_wake;   // each port's long wakeup this clock (integer_port.sv's)
  integer_queue #(.WIDTH(WIDTH)) u_integer_queue (
    .clk, .reset, .flush, .write(dispatch & ~memory_uop & ~x87_uop & ~born_done), .write_uop(renamed),
    .write_tag(new_tag),
    .write_in_rob(in_rob), .write_waiting(waiting), .write_woken_now(woken_now), .write_woken_spec(woken_spec),
    .write_source(source_tag), .room(integer_room),
    .granted_entries(integer_granted), .granted_speculative(integer_granted_speculative),
    .entry_tag(integer_entry_tag), .entry_one_clock(integer_entry_one_clock), .wakeup, .load_failed(load_w_failed),
    .long_wake(port_long_wake), .divider_busy,
    .divider_writes_in_6, .grant_source, .issue_valid, .issue_uop, .issue_tag, .issue_in_rob, .issue_source,
    .issue_speculative);

  // ---- the memory queue: select ([0] load, [1] store address, [2] store data) ----
  store_position_t                  store_head;
  logic [2*STORE_ENTRIES-1:0]       stores_addressed_before;   // [position]: every store before it has its address
  logic                             retry_next;
  logic [2:0]                       memory_issue_valid, memory_issue_speculative;
  logic                             data_granted;         // a store data micro-op granted (memory_queue.sv)
  store_position_t                  data_granted_store;
  uop_t [2:0]                       memory_issue_uop;
  tag_t [2:0]                       memory_issue_tag;
  logic [2:0][2:0]                  memory_issue_in_rob;
  tag_t [2:0][2:0]                  memory_issue_source, memory_grant_source;
  store_position_t [2:0]            memory_issue_store;
  load_index_t [2:0]                memory_issue_load;
  memory_queue #(.ENTRIES(MEMORY_ENTRIES), .WIDTH(WIDTH)) u_memory_queue (
    .clk, .reset, .flush, .write(dispatch & memory_uop), .write_uop(renamed), .write_tag(new_tag),
    .write_in_rob(in_rob), .write_waiting(waiting), .write_woken_now(woken_now), .write_woken_spec(woken_spec),
    .write_source(source_tag),
    .write_store(store_entry), .write_load(load_entry), .room(memory_room), .wakeup,
    .load_failed(load_w_failed),
    .stores_addressed_before, .load_port_held(retry_next), .data_granted, .data_granted_store,
    .issue_valid(memory_issue_valid), .issue_uop(memory_issue_uop), .issue_tag(memory_issue_tag),
    .grant_source(memory_grant_source),
    .issue_in_rob(memory_issue_in_rob), .issue_source(memory_issue_source), .issue_store(memory_issue_store),
    .issue_load(memory_issue_load), .issue_speculative(memory_issue_speculative));

  // ---- the ports: read, then execute or address, ... (each reads the ROB by tag: [port][source]) ----
  flags_t                     architectural_flags;
  tag_t [READS-1:0]           read_tag;
  logic [READS-1:0]           read_hit;
  logic [READS-1:0][31:0]     read_value;
  flags_t [READS-1:0]         read_flags;
  // the segment registers' hidden parts, as segment loads commit them (step4_plan.md M6b), and their bases
  // (the linear space's 0, past them). A load's descriptor is staged as its load commits (or its two dwords',
  // a long form's), and taken into the hidden part as the selector's move commits, after the check: a null
  // selector's, zeros. TR's the same, by LTR (M6b4: none at reset). CS loaded for an outer level (IRET's,
  // RETF's: step4_plan.md M6c4) nulls DS, ES, FS and GS where the level may not use them (the model's
  // null_inner: present, not conforming code, DPL below it): selector and hidden part (`nulled`)
  descriptor_t [SEGMENTS-1:0] descriptors /* verilator public_flat_rd */, committed_descriptors;
  descriptor_t                task_descriptor /* verilator public_flat_rd */, committed_task;
  descriptor_t                staged_descriptor, committed_staged;
  logic [SEGMENTS-1:0]        nulled;
  function automatic logic inner_only(input descriptor_t d, input logic [1:0] level);
    inner_only = d.high[15] && !(d.high[12] && d.high[11] && d.high[10]) && d.high[14:13] < level;
  endfunction
  always_comb begin
    {committed_descriptors, committed_task, committed_staged} = {descriptors, task_descriptor, staged_descriptor};
    nulled = '0;
    for (int k = 0; k < WIDTH; k++)
      if (committing[k])
        case (commit_action[k].kind)
          COMMIT_DESCRIPTOR:      committed_staged = commit_x87_value[k].value.significand;
          COMMIT_DESCRIPTOR_LOW:  committed_staged.low = commit_value[k];
          COMMIT_DESCRIPTOR_HIGH: committed_staged.high = commit_value[k];
          COMMIT_SEGMENT: begin
            committed_descriptors[commit_action[k].segment] = commit_value[k][15:2] == '0 ? '0 : committed_staged;
            if (commit_action[k].segment == SEGMENT_CS
                && commit_value[k][1:0] > architectural[SELECTOR + int'(SEGMENT_CS)][1:0])
              for (int n = 0; n < SEGMENTS; n++)
                if (n != int'(SEGMENT_CS) && n != int'(SEGMENT_SS)
                    && inner_only(committed_descriptors[n], commit_value[k][1:0])) begin
                  committed_descriptors[n] = '0;
                  nulled[n] = 1'b1;
                end
          end
          COMMIT_TASK:            committed_task = committed_staged;
          default: ;
        endcase
  end
  logic [SEGMENTS:0][31:0]    segment_base;
  always_comb begin
    segment_base = '0;
    for (int s = 0; s < SEGMENTS; s++) segment_base[s] = base_of(descriptors[s]);
  end
  // the frame of every linear address in flight (step4_plan.md M6b3): CS's base as of the last flush, which
  // takes it as committed with the flush's own retirements (a far transfer to another base redirects as it
  // retires). An instruction's EIP is its address less it
  always_ff @(posedge clk)
    if (reset) fetch_base <= base_of(FLAT_CODE);
    else if (flush) fetch_base <= base_of(committed_descriptors[SEGMENT_CS]);
  // CS's limit, against which retirement checks the bytes each instruction's micro-ops have fetched
  // (step4_plan.md M6c2c): as committed, a clock late (retirement pauses a clock after a load of CS: rob.sv);
  // a limit of 4 G a bound past any byte (the model's EIP wraps within it)
  logic [32:0] code_bound;
  always_ff @(posedge clk)
    if (reset) code_bound <= '1;
    else code_bound <= &limit_of(committed_descriptors[SEGMENT_CS]) ? '1
                     : {1'b0, limit_of(committed_descriptors[SEGMENT_CS])};


  // the time-stamp counter: clocks since reset (RDTSC's halves, read by the integer ports)
  logic [63:0] tsc /* verilator public_flat_rw */;   // (the testbench may set it after reset)
  always_ff @(posedge clk) tsc <= reset ? 64'd0 : tsc + 64'd1;

  // the integer ports: their finishing and write stages (each bypasses to all), their long wakeups; port 1's
  // divider
  logic [PORTS-1:0]         w_fell_through, w_resteer;
  logic [PORTS-1:0][31:0]   w_resteer_target;
  front_state_t [PORTS-1:0] w_resteer_state;
  logic [PORTS-1:0]         finishing_valid, w_valid, w_redirect, w_raises, divider_busy_of,
                            writes_in_6_of;
  tag_t [PORTS-1:0]         finishing_tag, w_tag, port_long_tag;
  logic                     divider_busy, divider_writes_in_6;
  logic [PORTS-1:0][31:0]   w_result, w_target;
  flags_t [PORTS-1:0]       w_flags;
  // the producers' (hpro_pkg's PRODUCERS: the integer ports, then the load port, its write stage its finishing
  // stage and its result its write stage), each port's bypass
  logic [PRODUCERS-1:0]       producer_finishing_valid, producer_w_valid;
  tag_t [PRODUCERS-1:0]       producer_finishing_tag, producer_w_tag;
  logic [PRODUCERS-1:0][31:0] producer_w_result;
  assign producer_finishing_valid = {load_w_valid, finishing_valid};
  assign producer_finishing_tag = {load_w_tag, finishing_tag};
  assign producer_w_valid = {load_result_valid, w_valid};
  assign producer_w_tag = {load_result_tag, w_tag};
  assign producer_w_result = {load_result_value, w_result};
  genvar p, s;
  generate
  for (p = 0; p < PORTS; p++) begin : g_integer
    for (s = 0; s < 3; s++) begin : g_read
      assign read_tag[p * 3 + s] = grant_source[p][s];
    end
    integer_port #(.SHIFTER(p == 0), .DIVIDER(p == 1)) u_port (
      .clk, .reset, .flush, .issue_valid(issue_valid[p]), .issue_uop(issue_uop[p]), .issue_tag(issue_tag[p]),
      .issue_in_rob(issue_in_rob[p]), .issue_source(issue_source[p]), .issue_speculative(issue_speculative[p]),
      .read_hit(read_hit[p * 3 +: 3]), .read_value(read_value[p * 3 +: 3]), .read_flags(read_flags[p * 3 + 2]), .tsc, .fetch_base,
      .descriptors, .task_part(task_descriptor), .architectural, .architectural_flags,
      .all_finishing_valid(producer_finishing_valid), .all_finishing_tag(producer_finishing_tag), .all_w_valid(producer_w_valid),
      .all_w_tag(producer_w_tag), .all_w_result(producer_w_result), .all_w_flags(w_flags),
      .load_failed(load_w_failed),
      .long_wake(port_long_wake[p]), .long_tag(port_long_tag[p]), .divider_busy(divider_busy_of[p]),
      .divider_writes_in_6(writes_in_6_of[p]), .finishing_valid(finishing_valid[p]),
      .finishing_tag(finishing_tag[p]), .w_valid(w_valid[p]), .w_tag(w_tag[p]), .w_result(w_result[p]),
      .w_flags(w_flags[p]), .w_redirect(w_redirect[p]), .w_raises(w_raises[p]), .w_target(w_target[p]),
      .w_fell_through(w_fell_through[p]),
      .w_resteer(w_resteer[p]), .w_resteer_target(w_resteer_target[p]), .w_resteer_state(w_resteer_state[p]),
      .w_string_setup(w_string_setup[p]), .w_string_batch(w_string_batch[p]), .w_string_miss(w_string_miss[p]),
      .w_string_eip(w_string_eip[p]));
  end
  endgenerate
  assign divider_busy = divider_busy_of[1];
  assign divider_writes_in_6 = writes_in_6_of[1];

  // the load port (a retry from the load queue takes it in place of a grant)
  load_index_t      retry_load, m_load;
  tag_t             retry_tag, m_tag, load_a_tag;
  logic [31:0]      retry_address, m_address;
  logic [1:0]       retry_size, m_size;
  store_position_t  retry_store, m_store, blocked_on, load_w_store, load_w_blocked_on;
  logic             m_valid, forward, blocked, blocked_until_written, load_a_valid, load_w_until_written;
  logic             load_w_missed;
  logic [31:2]      load_w_missed_dword, data_read_dword, data_read_next_dword;
  logic             retry_at_head, data_read_at_head, data_read_held, load_w_at_head;
  load_function_t   retry_function, load_w_function;
  register_t        retry_merged, load_w_merged;
  logic             retry_merged_in_rob, load_w_merged_in_rob;
  tag_t             retry_merged_source, load_w_merged_source;
  logic [63:0]      data_read_bytes;
  logic [1:0]       data_read_hit, data_read_mapped;
  logic             data_read_supervisor, load_w_supervisor, retry_supervisor, load_result_supervisor;
  logic [31:0]      load_w_address;
  logic [1:0]       load_w_size;
  logic [63:0]      load_w_bytes;
  x87_format_t      retry_format, load_w_format;
  logic             load_w_offset_write;
  logic             load_result_x87;
  x87_value_t       load_result_x87_value;
  x87_raised_t      load_result_raised;
  logic             load_result_assists, load_result_faults, load_result_raises, load_result_page_misses;
  logic             load_result_page_writes, data_read_writes;
  logic [1:0]       data_read_readable;
  descriptor_use_t  retry_purpose, load_w_purpose;
  logic [15:0]      retry_selector, load_w_selector;
  logic             retry_outside, load_w_outside;
  logic [35:0]      load_w_offset;
  load_index_t      load_w_load;
  logic [31:2]      m_next_dword, m_previous_dword;
  logic [63:0]      forward_data;
  x87_format_t      m_format;
  logic [STORE_ENTRIES-1:0] forward_store, forwarding_store;
  logic [1:0]               forward_shift, forwarding_shift;
  // (the ROB is read a clock ahead: with the grants' tags, the retry's merged register's)
  assign read_tag[LOAD_READ +: 2] = memory_grant_source[0][1:0];
  assign read_tag[LOAD_READ + 2] = retry_next ? retry_merged_source : memory_grant_source[0][2];
  load_port u_load_port (
    .clk, .reset, .flush, .issue_valid(memory_issue_valid[0]), .issue_uop(memory_issue_uop[0]),
    .issue_tag(memory_issue_tag[0]), .issue_in_rob(memory_issue_in_rob[0]), .issue_source(memory_issue_source[0]),
    .issue_store(memory_issue_store[0]), .issue_load(memory_issue_load[0]),
    .issue_speculative(memory_issue_speculative[0]),
    .retry(retry_next), .retry_load, .retry_tag, .retry_address, .retry_size, .retry_store, .retry_at_head,
    .retry_function, .retry_format, .retry_merged, .retry_merged_in_rob, .retry_merged_source, .retry_purpose,
    .retry_selector, .retry_outside, .retry_supervisor, .w_supervisor(load_w_supervisor),
    .read_hit(read_hit[LOAD_READ +: 3]), .read_value(read_value[LOAD_READ +: 3]), .architectural,
    .all_finishing_valid(producer_finishing_valid), .all_finishing_tag(producer_finishing_tag), .all_w_valid(producer_w_valid), .all_w_tag(producer_w_tag),
    .all_w_result(producer_w_result),
    .segment_base, .descriptors, .breakpoints, .a_valid(load_a_valid), .a_tag(load_a_tag),
    .data_read_dword, .data_read_supervisor, .data_read_next_dword, .data_read_at_head, .data_read_bytes, .data_read_hit, .data_read_held,
    .m_valid, .m_tag, .m_address, .m_next_dword, .m_previous_dword, .m_size, .m_format, .m_store, .m_load, .forward, .forward_store, .forward_shift, .w_forward_store(forwarding_store),
    .w_forward_shift(forwarding_shift),
    .forward_data, .blocked, .blocked_on, .blocked_until_written,
    .w_valid(load_w_valid), .w_tag(load_w_tag), .w_bytes(load_w_bytes),
    .w_format(load_w_format), .w_purpose(load_w_purpose), .w_selector(load_w_selector),
    .w_outside(load_w_outside),
    .w_offset_write(load_w_offset_write), .w_offset(load_w_offset), .w_blocked(load_w_blocked),
    .w_failed(load_w_failed),
    .w_address(load_w_address), .w_size(load_w_size), .w_store(load_w_store), .w_load(load_w_load),
    .w_blocked_on(load_w_blocked_on), .w_until_written(load_w_until_written), .w_missed(load_w_missed),
    .w_missed_dword(load_w_missed_dword), .w_at_head(load_w_at_head), .w_function(load_w_function),
    .w_merged(load_w_merged), .w_merged_in_rob(load_w_merged_in_rob), .w_merged_source(load_w_merged_source),
    .result_valid(load_result_valid), .result_tag(load_result_tag), .result_value(load_result_value),
    .result_x87(load_result_x87), .result_x87_value(load_result_x87_value), .result_raised(load_result_raised),
    .result_assists(load_result_assists), .result_faults(load_result_faults), .result_raises(load_result_raises),
    .result_page_misses(load_result_page_misses), .result_supervisor(load_result_supervisor),
    .result_page_writes(load_result_page_writes), .data_read_mapped, .data_read_readable, .data_read_writes);
  // the x87 port's signals (the store data port reads its results too; the wakeup, next, its grants)
  logic             x87_granted, x87_granted_speculative, x87_issue_valid, x87_issue_speculative, x87_w_valid;
  tag_t             x87_granted_tag, x87_issue_tag, x87_finishing_tag, x87_long_wake_tag, x87_w_tag;
  logic             x87_finishing_valid, x87_long_wake, x87_granted_long;
  logic             x87_iterative_busy, x87_iterative_claim;
  x87_raised_t      x87_w_raised;
  tag_t [2:0]       x87_grant_source, x87_issue_source;
  uop_t             x87_issue_uop;
  logic [2:0]       x87_issue_in_rob;
  logic [2:0]       x87_read_hit;              // (the x87 port's a and b, the store data's a)
  x87_word_t [2:0]  x87_read_value;
  x87_word_t        x87_w_result;
  // (the integer queue's speculative grants that a failure cancels wake nobody: its request masks them)
  assign wakeup = '{granted: integer_granted, speculative: integer_granted_speculative, entry_tag: integer_entry_tag,
                    entry_one_clock: integer_entry_one_clock,
                    load: load_a_valid, load_tag: load_a_tag, long_wake: port_long_wake,
                    long_tag: port_long_tag, x87: x87_granted && !x87_granted_long, x87_tag: x87_granted_tag,
                    x87_speculative: x87_granted_speculative, x87_long: x87_long_wake, x87_long_tag: x87_long_wake_tag,
                    committed: committing[1:0] & commit_state_made[1:0], committed_tag: commit_tag[1:0]};

  // the store-address port
  logic             address_valid;
  tag_t             address_tag;
  store_position_t  address_store;
  logic [31:0]      store_address;
  logic [1:0]       store_size;
  logic             store_unlocks;
  logic [31:0]      address_segment_base;
  logic             address_assists;
  logic [31:0]      address_offset;
  segment_t         address_segment;
  assign read_tag[ADDRESS_READ +: 2] = memory_grant_source[1][1:0];
  store_address_port u_store_address_port (
    .clk, .reset, .flush, .issue_valid(memory_issue_valid[1]), .issue_uop(memory_issue_uop[1]),
    .issue_tag(memory_issue_tag[1]), .issue_in_rob(memory_issue_in_rob[1][1:0]),
    .issue_source(memory_issue_source[1][1:0]),
    .issue_store(memory_issue_store[1]), .issue_speculative(memory_issue_speculative[1]),
    .read_hit(read_hit[ADDRESS_READ +: 2]), .read_value(read_value[ADDRESS_READ +: 2]), .architectural,
    .all_finishing_valid(producer_finishing_valid), .all_finishing_tag(producer_finishing_tag), .all_w_valid(producer_w_valid), .all_w_tag(producer_w_tag),
    .all_w_result(producer_w_result),
    .load_failed(load_w_failed),
    .segment_base, .a_valid(address_valid), .a_tag(address_tag), .a_store(address_store), .address(store_address),
    .a_size(store_size), .a_unlocks(store_unlocks),
    .a_segment_base(address_segment_base), .a_assists(address_assists), .a_offset(address_offset),
    .a_segment(address_segment));
  // its done a clock later (M4d2), with whether its lines are code lines in flight (compared from flops), and
  // whether its segment's check fails (segment_check.sv: a write); an eight-byte store whose second dword alone
  // fails takes the assist, as one not 4-aligned does: its long form's dword stores keep the first (D84). Under
  // paging (M6e) its pages are checked there too (data_memory's write check): the frames go to its store queue
  // entry, and a page not mapped for the write (when its segment's check passes) is its page miss, at the first
  // byte not mapped (its own, or the next page's first)
  logic             address_done;
  tag_t             address_done_tag;
  store_position_t  done_store;
  logic [31:0]      done_address;
  logic [31:0]      done_segment_base;
  logic             done_misaligned;             // eight bytes not 4-aligned
  logic             done_assists;
  logic [1:0]       done_size;
  logic [31:0]      done_offset;
  segment_t         done_segment;
  logic             done_segment_faults, done_second_faults, done_faults;
  logic [4:0]       done_last;   // the store's last byte from its line's start (16 or more: the next line)
  logic             done_crosses;                // its last byte is in the next page
  logic [1:0][31:12] done_pages, done_frames;
  logic [1:0]       done_mapped;
  logic             done_supervisor, done_page_misses;
  logic [3:0]       done_matches;                // the data breakpoints it matches (M6f: its offset's beside)
  logic [31:0]      done_miss_linear;
  always_ff @(posedge clk) begin
    address_done <= !reset && !flush && address_valid;
    address_done_tag <= address_tag;
    done_store <= address_store;
    done_address <= store_address;
    done_segment_base <= address_segment_base;
    done_misaligned <= address_assists;
    done_size <= store_size;
    done_offset <= address_offset;
    done_segment <= address_segment;
  end
  segment_check u_store_check (.descriptor(descriptors[done_segment == SEGMENT_LINEAR ? SEGMENT_ES : done_segment]),
                               .offset(done_offset), .size(done_size), .write(1'b1), .faults(done_segment_faults),
                               .second_faults(done_second_faults));
  assign done_faults = done_segment != SEGMENT_LINEAR && done_segment_faults;
  assign done_matches = done_segment != SEGMENT_LINEAR ? data_matches(breakpoints, done_address, done_size, 1'b1) : '0;
  assign done_assists = done_misaligned || done_segment != SEGMENT_LINEAR && done_second_faults;
  assign done_last = {1'b0, done_address[3:0]} + (5'd1 << done_size) - 5'd1;
  assign done_crosses = done_address[11:4] == 8'hFF && done_last[4];
  assign done_lines[0] = {done_frames[0], done_address[11:4]};   // (physical, as the code lines in flight)
  assign done_lines[1] = {done_crosses ? done_frames[1] : done_frames[0], done_address[11:4] + 8'(done_last[4])};
  assign done_pages = {done_address[31:12] + 20'd1, done_address[31:12]};
  assign done_supervisor = done_segment == SEGMENT_LINEAR;
  assign done_page_misses = !done_faults && !done_assists && !(done_mapped[0] && (done_mapped[1] || !done_crosses));
  assign done_miss_linear = done_mapped[0] ? {done_pages[1], 12'd0} : done_address;
  // the oldest store address with a page miss (its address for the walk; a flush drops it, as the ROB's entries)
  logic             store_miss_kept;
  tag_t             store_miss_tag;
  logic [31:0]      store_miss_linear;
  always_ff @(posedge clk)
    if (reset || flush) store_miss_kept <= 1'b0;
    else if (address_done && done_page_misses
             && (!store_miss_kept || tag_t'(address_done_tag - retire_tag[0]) < tag_t'(store_miss_tag - retire_tag[0])))
      {store_miss_kept, store_miss_tag, store_miss_linear} <= {1'b1, address_done_tag, done_miss_linear};
  always_comb begin
    committed_tail = commit_code_tail[0];
    for (int k = 1; k < WIDTH; k++) if (committing[k]) committed_tail = commit_code_tail[k];
  end

  // the store-data port
  logic             data_valid;
  tag_t             data_tag;
  store_position_t  data_store;
  logic [63:0]      store_data;
  logic             data_x87_store;
  x87_raised_t      data_raised;
  assign read_tag[DATA_READ] = memory_grant_source[2][1];
  store_data_port u_store_data_port (
    .clk, .reset, .flush, .issue_valid(memory_issue_valid[2]), .issue_uop(memory_issue_uop[2]),
    .issue_tag(memory_issue_tag[2]), .issue_in_rob(memory_issue_in_rob[2][1:0]),
    .issue_source(memory_issue_source[2][1:0]), .issue_store(memory_issue_store[2]),
    .issue_speculative(memory_issue_speculative[2]),
    .read_hit(read_hit[DATA_READ]), .read_value(read_value[DATA_READ]), .architectural,
    .all_finishing_valid(producer_finishing_valid), .all_finishing_tag(producer_finishing_tag), .all_w_valid(producer_w_valid), .all_w_tag(producer_w_tag),
    .all_w_result(producer_w_result),
    .load_valid(load_w_valid), .load_tag(load_w_tag), .load_failed(load_w_failed),
    .load_result_valid, .load_result_tag, .load_result_x87_value, .x87_read_hit(x87_read_hit[2]), .x87_read_value(x87_read_value[2]),
    .x87_file(architectural_x87), .x87_finishing_valid, .x87_finishing_tag, .x87_w_valid, .x87_w_tag, .x87_w_result,
    .d_valid(data_valid), .d_tag(data_tag), .d_store(data_store), .data(store_data), .d_x87_store(data_x87_store),
    .d_raised(data_raised));

  // ---- the x87 queue and port ----
  x87_queue #(.WIDTH(WIDTH)) u_x87_queue (
    .clk, .reset, .flush, .write(dispatch & x87_uop), .write_uop(renamed), .write_tag(new_tag),
    .write_in_rob(in_rob), .write_waiting(waiting), .write_woken_now(woken_now), .write_woken_spec(woken_spec),
    .write_source(source_tag), .room(x87_room), .wakeup, .load_failed(load_w_failed),
    .iterative_busy(x87_iterative_busy), .iterative_claim(x87_iterative_claim), .granted(x87_granted), .granted_long(x87_granted_long), .granted_tag(x87_granted_tag), .granted_speculative(x87_granted_speculative),
    .grant_source(x87_grant_source), .issue_valid(x87_issue_valid), .issue_uop(x87_issue_uop),
    .issue_tag(x87_issue_tag), .issue_in_rob(x87_issue_in_rob), .issue_source(x87_issue_source),
    .issue_speculative(x87_issue_speculative));
  assign read_tag[CONTROL_READ] = x87_grant_source[2];
  x87_port u_x87_port (
    .clk, .reset, .flush, .issue_valid(x87_issue_valid), .issue_uop(x87_issue_uop), .issue_tag(x87_issue_tag),
    .issue_in_rob(x87_issue_in_rob), .issue_source(x87_issue_source), .issue_speculative(x87_issue_speculative),
    .x87_read_hit(x87_read_hit[1:0]), .x87_read_value(x87_read_value[1:0]),
    .x87_file(architectural_x87), .read_hit(read_hit[CONTROL_READ]), .read_value(read_value[CONTROL_READ]),
    .architectural, .all_finishing_valid(producer_finishing_valid), .all_finishing_tag(producer_finishing_tag), .all_w_valid(producer_w_valid),
    .all_w_tag(producer_w_tag), .all_w_result(producer_w_result), .load_valid(load_w_valid), .load_tag(load_w_tag),
    .load_failed(load_w_failed), .load_result_valid, .load_result_tag, .load_result_x87_value,
    .iterative_busy(x87_iterative_busy), .iterative_claim(x87_iterative_claim),
    .long_wake(x87_long_wake), .long_wake_tag(x87_long_wake_tag), .finishing_valid(x87_finishing_valid),
    .finishing_tag(x87_finishing_tag), .w_valid(x87_w_valid), .w_tag(x87_w_tag), .w_result(x87_w_result),
    .w_raised(x87_w_raised), .classed(x87_classed), .classed_special(x87_classed_special));

  // between the store and load queues and the data side (data_memory, below)
  logic        store_write, store_write_unlocks, store_accepted, store_released, fill_ended, fill_uncached, data_quiet;
  logic        head_waiting;                   // the oldest load's head access waits for the stores' quiet
  logic        lines_waiting;                  // a load waits for a line, or to retry once it came
  logic [31:2] store_write_dword;
  logic [7:0]  store_write_lanes;
  logic [63:0] store_write_bytes;
  // ---- the store queue and the load queue ----
  store_queue #(.WIDTH(WIDTH), .RETIRES(WIDTH)) u_store_queue (
    .clk, .reset, .flush, .allocate_count(stores_allocated), .tail(store_tail), .room(store_room),
    .address_write(address_valid), .address_store, .address(store_address), .address_size(store_size),
    .address_unlocks(store_unlocks), .frames_write(address_done), .frames_store(done_store), .frames(done_frames),
    .paging(architectural[CR0][31]),
    .data_write(data_valid), .data_store, .data(store_data),
    .copy(load_w_valid && copies(load_w_size, load_w_format)), .copy_store(load_w_store - store_position_t'(1)),
    .copy_data(load_w_bytes),
    .commit_count(stores_committing), .head(store_head), .addressed_before(stores_addressed_before),
    .load_address(m_address), .load_next_dword(m_next_dword), .load_previous_dword(m_previous_dword), .load_size(m_size), .load_format(m_format), .load_store(m_store),
    .forward, .forward_store, .forward_shift, .forwarding_store, .forwarding_shift, .forward_data,
    .blocked, .blocked_on, .blocked_until_written,
    .write(store_write), .write_dword(store_write_dword), .write_lanes(store_write_lanes),
    .write_data(store_write_bytes), .write_unlocks(store_write_unlocks), .write_accepted(store_accepted),
    .release_head(store_released), .code_line({fetch_frame, fetch_block[11:4]}), .code_written(fetch_stored));

  load_queue #(.WIDTH(WIDTH), .RETIRES(WIDTH)) u_load_queue (
    .clk, .reset, .flush, .allocate_count(loads_allocated), .allocated(allocated_load), .room(load_room),
    .commit_count(loads_committing),
    .block(load_w_blocked), .block_load(load_w_load), .block_tag(load_w_tag), .block_address(load_w_address),
    .block_size(load_w_size), .block_store(load_w_store), .block_on(load_w_blocked_on),
    .block_until_written(load_w_until_written), .block_missed(load_w_missed), .block_at_head(load_w_at_head),
    .block_function(load_w_function), .block_format(load_w_format), .block_merged(load_w_merged), .block_merged_in_rob(load_w_merged_in_rob),
    .block_merged_source(load_w_merged_source), .block_purpose(load_w_purpose), .block_selector(load_w_selector),
    .block_outside(load_w_outside), .block_supervisor(load_w_supervisor),
    .data_coming(data_granted), .coming_store(data_granted_store), .data_reading(memory_issue_valid[2]),
    .reading_store(memory_issue_store[2]), .data_arrived(data_valid),
    .data_store, .store_written(store_released), .written_store(store_head),
    .fill_ended, .fill_uncached, .oldest_tag(retire_tag[0]), .stores_quiet(data_quiet), .heads_held, .head_waiting, .lines_waiting,
    .retry_next, .retry_load, .retry_tag, .retry_address, .retry_size, .retry_store, .retry_at_head, .retry_function, .retry_format,
    .retry_merged, .retry_merged_in_rob, .retry_merged_source, .retry_purpose, .retry_selector, .retry_outside,
    .retry_supervisor);

  // ---- the data cache, the write buffer and the bus ----
  // ---- the code TLB and the code cache (M4d1: its misses read over the bus by data_memory) ----
  // Under paging (M6e) fetch's block is translated by the code TLB in its asking clock, and the code cache is
  // physical. A page the code TLB lacks is turned away while the main TLB's plain lookup, the same clock, fills
  // it; a page neither has (or a user's without U) is answered as a faulted block: NOPs, no bus read (fetch's
  // page miss is its instruction's, decoder.sv). INVLPG drops its page; a CR3 or CR0 write empties it.
  logic         fetch_user, code_tlb_mapped, code_page_hit, code_page_u, fetch_faults, code_hit;
  logic         code_refill /* verilator public_flat_rd */;   // (counted by tb/quake)
  logic [31:12] code_tlb_frame, code_page_frame;
  logic [127:0] code_bytes;
  assign fetch_user = architectural[SELECTOR + int'(SEGMENT_CS)][1:0] == 2'd3;
  logic [WIDTH-1:0] cr3_written, cr0_written;   // a write of CR3 commits: the TLBs empty (CR0: the code TLB)
  logic             tlb_drop;                   // an INVLPG commits: its page leaves both TLBs
  logic [31:12]     tlb_drop_page;
  code_tlb u_code_tlb (.clk, .reset, .page(fetch_block[31:12]), .user(fetch_user), .mapped(code_tlb_mapped),
    .frame(code_tlb_frame), .used(fetch_request && code_tlb_mapped), .fill(code_refill), .fill_page(fetch_block[31:12]),
    .fill_frame(code_page_frame), .fill_u(code_page_u), .drop(tlb_drop), .drop_page(tlb_drop_page),
    .flush(|(committing & (cr3_written | cr0_written))));
  assign fetch_mapped = !architectural[CR0][31] || code_tlb_mapped;
  assign fetch_frame = architectural[CR0][31] ? code_tlb_frame : fetch_block[31:12];
  assign code_refill = architectural[CR0][31] && fetch_request && !code_tlb_mapped && code_page_hit
                    && (!fetch_user || code_page_u);
  assign fetch_faults = architectural[CR0][31] && fetch_request && !code_tlb_mapped
                     && !(code_page_hit && (!fetch_user || code_page_u));
  always_ff @(posedge clk) begin
    arrived_frame <= fetch_frame;
    arrived_faulted <= !reset && fetch_faults;
  end
  assign fetch_hit = code_hit || arrived_faulted;
  assign fetch_bytes = arrived_faulted ? {16{8'h90}} : code_bytes;
  code_cache u_code_cache (
    .clk, .reset, .read(fetch_request), .read_block({fetch_frame, fetch_block[11:4]}), .bytes(code_bytes), .hit(code_hit),
    .turned_away(fetch_turned_away), .stored(fetch_stored || !fetch_mapped), .invalidate(code_store),
    .invalidate_lines(code_store_lines),
    .last_valid(code_last_valid), .last_line(code_last_line), .last_bytes(code_last_bytes),
    .install(code_install), .install_line(code_install_line), .install_bytes(code_install_bytes));

  logic write_back;                         // a WBINVD or INVD commits
  always_comb begin
    write_back = 1'b0;
    for (int k = 0; k < WIDTH; k++) write_back |= committing[k] && commit_action[k].kind == COMMIT_WRITE_BACK;
  end
  always_comb begin
    tlb_drop = 1'b0;
    tlb_drop_page = '0;
    for (int k = 0; k < WIDTH; k++)
      if (committing[k] && commit_action[k].kind == COMMIT_INVLPG) begin
        tlb_drop = 1'b1;
        tlb_drop_page = 20'((commit_value[k] + segment_base[commit_action[k].segment]) >> 12);
      end
  end
  always_comb
    for (int k = 0; k < WIDTH; k++) begin
      cr3_written[k] = !commit_kept[k] && commit_destination[k].valid
                    && commit_destination[k].number == register_number_t'(CR3);
      cr0_written[k] = !commit_kept[k] && commit_destination[k].valid
                    && commit_destination[k].number == register_number_t'(CR0);
    end
  data_memory u_data_memory (
    .clk, .reset, .read_dword(data_read_dword), .read_next_dword(data_read_next_dword),
    .read_at_head(data_read_at_head),
    .read_user(architectural[SELECTOR + int'(SEGMENT_CS)][1:0] == 2'd3 && !data_read_supervisor),
    .read_writes(data_read_writes), .read_readable(data_read_readable),
    .read_bytes(data_read_bytes), .read_hit(data_read_hit), .read_mapped(data_read_mapped), .read_held(data_read_held),
    .write_pages(done_pages), .write_user(architectural[SELECTOR + int'(SEGMENT_CS)][1:0] == 2'd3 && !done_supervisor),
    .write_frames(done_frames), .write_mapped(done_mapped),
    .code_page(fetch_block[31:12]), .code_page_hit, .code_page_frame, .code_page_u,
    .paging(architectural[CR0][31]), .write_protect(architectural[CR0][16]), .page_directory(architectural[CR3]),
    .tlb_flush(|(committing & cr3_written)), .tlb_drop, .tlb_drop_page, .walk(walking && stores_written), .walk_linear,
    .walk_write, .walk_user(architectural[SELECTOR + int'(SEGMENT_CS)][1:0] == 2'd3 && !walk_supervisor),
    .walk_done, .walk_faults, .walk_fault_code,
    .miss(load_w_blocked && load_w_missed), .miss_dword(load_w_missed_dword), .miss_at_head(load_w_at_head), .head_waiting, .walk_waiting(walking), .lines_waiting,
    .miss_function(load_w_function), .miss_offset(load_w_address[1:0]), .miss_size(load_w_size),
    .miss_data(architectural[TEMPORARY]), .fill_ended, .fill_uncached,   // (OUT's data: its move committed)
    .store(store_write), .store_dword(store_write_dword), .store_lanes(store_write_lanes),
    .store_data(store_write_bytes), .store_unlocks(store_write_unlocks), .store_accepted, .store_released, .quiet(data_quiet),
    .write_back(write_back), .code_miss(fetch_miss && !fetch_turned_away),
    .code_miss_line({arrived_frame, fetch_miss_block[11:4]}),
    .code_last_valid,
    .code_last_line, .code_last_bytes, .code_install, .code_install_line, .code_install_bytes, .code_store,
    .code_store_lines,
    .special_request, .special_bytes, .special_accepted, .special_done, .inta_request, .inta_accepted, .inta_done, .inta_vector,
    .bus_a, .bus_be_n, .bus_ads_n, .bus_m_io, .bus_d_c, .bus_w_r, .bus_blast_n, .bus_lock_n, .bus_pcd, .bus_d_out, .bus_d_drive,
    .bus_rdy_n, .bus_brdy_n, .bus_ken_n, .bus_d_in, .bus_boff_n);
  assign stores_written = store_head == store_tail && data_quiet;

  // ---- the ROB and retirement ----
  logic [WIDTH-1:0]       retire, retire_writes_flags, retire_writes_decoded_flags, retire_redirect, retire_last;
  commit_action_t [WIDTH-1:0] allocate_commit_action, retire_commit_action;
  logic [WIDTH-1:0]       retire_refetch;
  logic [WIDTH-1:0]       retire_load;
  logic [WIDTH-1:0]       retire_store /* verilator public_flat_rd */;
  register_t [WIDTH-1:0]  retire_destination;
  logic [WIDTH-1:0][31:0] retire_target;
  logic [WIDTH-1:0]       retire_fell_through;
  register_t [WIDTH-1:0]  allocate_destination;
  logic [WIDTH-1:0]       allocate_writes_flags, allocate_writes_decoded_flags, allocate_last, allocate_exits;
  logic [WIDTH-1:0]       allocate_load, allocate_store;
  branch_t [WIDTH-1:0]    allocate_branch, retire_branch;
  logic [WIDTH-1:0][3:0]  allocate_length, retire_length;
  logic [WIDTH-1:0][32:0] allocate_fetched_last;
  btb_note_t [WIDTH-1:0]  allocate_btb, retire_btb;
  code_position_t [WIDTH-1:0] allocate_code_tail, retire_code_tail;
  logic [WIDTH-1:0]       allocate_state_made, retire_state_made;
  x87_state_t [WIDTH-1:0] allocate_x87_state, retire_x87_state;
  logic                   assist, event_raised, rob_event_raised;
  logic [31:0]            assist_eip, event_eip, rob_event_eip;
  transfer_form_t         assist_form;
  event_t                 event_value, rob_event_value;
  logic [31:0]            event_next_eip;
  after_t [WIDTH-1:0]     allocate_after, retire_after;
  logic                   boundary;

  // an exception's delivery in flight (the front end's; INT n's, INT 3's and INTO's are their instructions'):
  // an event it raises meets its vector by the i486's double-fault rules (the model's): two contributory, or #PF
  // and then either, make #DF (code 0), and one raised delivering #DF shuts down: nothing is delivered, and
  // rename holds (step4_plan.md M6c4; M6d: until NMI). The delivery ends at the first instruction to retire whole
  // (its own: its jump always redirects, so nothing of the handler's retires in its clock)
  logic [7:0] delivered_vector;
  event_t     delivered_value;           // the event raised, or #DF
  function automatic logic [1:0] event_class(input logic [7:0] vector);   // 0 benign, 1 contributory, 2 #PF
    event_class = vector == VECTOR_PF ? 2'd2
                : vector == VECTOR_DE || vector >= VECTOR_TS && vector <= VECTOR_GP ? 2'd1 : 2'd0;
  endfunction
  always_comb begin
    logic in_delivery;                   // (the event is the delivery's)
    logic [1:0] first, second;
    in_delivery = event_raised && delivering;
    first = event_class(delivered_vector);
    second = event_class(event_value.vector_number);
    shuts_down = in_delivery && delivered_vector == VECTOR_DF;
    delivered_value = event_value;
    if (in_delivery && (first == 2'd1 && second == 2'd1 || first == 2'd2 && second != 2'd0))
      delivered_value = '{vector_number: VECTOR_DF, has_code: 1'b1, default: '0};
  end
  always_ff @(posedge clk) begin
    if (reset) delivering <= 1'b0;
    else if (event_raised) {delivering, delivered_vector} <= {!delivered_value.software, delivered_value.vector_number};
    else if (|(retire & retire_last)) delivering <= 1'b0;
    shutdown <= !reset && (shutdown && !external_taken || shuts_down);
  end
  // ---- debug (step4_plan.md M6f): the breakpoints as DR0-DR3 and DR7 commit (a write to one refetches, so a
  // clock late is in time); TF as the head instruction started (`stepping`, as the instruction before ended:
  // TF changes only by one that redirects, so it is current by the next retirement). While debugging,
  // retirement takes one micro-op a clock (rob.sv), so an instruction (or a REP's batch) ends alone, slot 0's:
  // its accesses' data breakpoint matches gather to its end, where a debug trap is left pending for the next
  // boundary (interrupts.sv), BS when it started with TF (but MOV SS and POP SS, and HLT), B0-B3 when an enabled
  // one matched. A delivery (the front end's) is no instruction: neither stepped nor watched (the model's).
  // Each instruction's first byte is compared with the instruction breakpoints as it is allocated (the ROB
  // keeps its matches: the breakpoints change only by a write that refetches what follows), and one enabled is
  // taken at the head's boundary unless RF is set ----
  logic         debugging, ending, stepped, trap_pending, breakpoint;
  logic [3:0]   matched, gathered, code_hits;
  logic [15:0]  trap_status;
  always_ff @(posedge clk) breakpoints <= breakpoints_of(architectural[DR0 + 3:DR0], architectural[DR7]);
  assign debugging = stepping || breakpoints.enabled != '0;
  assign gathered = matched | retire_matches[0];
  assign ending = retire[0] && (retire_last[0] || retire_after[0] == AFTER_BATCH) && !delivering;
  assign stepped = stepping && retire_after[0] != AFTER_STACK_SHADOW && retire_after[0] != AFTER_HLT;
  assign breakpoint = (code_hits & breakpoints.enabled) != '0 && !committed_decoded_flags.resume;
  always_ff @(posedge clk) begin
    stepping <= !reset && committed_stepping;
    if (reset || flush || ending) matched <= '0;
    else if (retire[0]) matched <= gathered;
    if (reset || debug_taken && !breakpoint_taken) trap_pending <= 1'b0;
    else if (ending && (stepped || (gathered & breakpoints.enabled) != '0)) begin
      trap_pending <= 1'b1;
      trap_status <= 16'(stepped) << DR6_BS | 16'((gathered & breakpoints.enabled) != '0 ? gathered : 4'd0);
    end
  end

  // ---- the events at a boundary (interrupts.sv, step4_plan.md M6d, M6f): a debug trap, NMI, INTR, an
  // instruction breakpoint, taken at the ROB head's boundary (the external events also while the core rests:
  // an HLT retired, or a shutdown, the ROB empty, at the address kept as it came to rest, once its special
  // cycle has ended); then delivered as the ROB's own events are ----
  always_comb begin
    {passed, shadowing, stack_shadowing, returned} = '0;
    for (int k = 0; k < WIDTH; k++)
      if (retire[k] && (retire_last[k] || retire_after[k] == AFTER_BATCH)) begin
        passed = 1'b1;
        stack_shadowing = retire_last[k] && retire_after[k] == AFTER_STACK_SHADOW;
        shadowing = stack_shadowing || retire_last[k] && retire_after[k] == AFTER_SHADOW;
        if (retire_last[k] && retire_after[k] == AFTER_IRET) returned = 1'b1;
      end
  end
  always_ff @(posedge clk)
    head_started <= !(reset || flush || |retire) && (head_started || retry_next && retry_at_head);
  interrupts u_interrupts (.clk, .reset, .intr, .nmi, .boundary(boundary && !flush),
    .resting((halted || shutdown) && !special_ending), .shut_down(shutdown), .delivering,
    .interrupts_enabled(architectural_decoded_flags.interrupts),
    .flags_settling(|(committing & commit_writes_decoded_flags)),
    .head_access(head_started || retry_next && retry_at_head), .passed, .shadowing, .stack_shadowing, .returned,
    .restarted,
    .trap_pending, .breakpoint, .inta_request, .inta_accepted, .inta_done, .inta_vector, .heads_held,
    .holding(retirement_held), .taken(external_taken), .vector(external_vector), .debug_taken, .breakpoint_taken);
  assign event_raised = rob_event_raised || external_taken || debug_taken || walk_done && walk_faults;
  assign event_value = walk_done && walk_faults ? '{vector_number: VECTOR_PF, has_code: 1'b1,
                                                   code: 16'(walk_fault_code), default: '0}
                     : external_taken ? '{vector_number: external_vector, at_boundary: 1'b1, default: '0}
                     : debug_taken ? '{vector_number: VECTOR_DB, at_boundary: !breakpoint_taken,
                                       code: breakpoint_taken ? 16'(code_hits) : trap_status, default: '0}
                                   : rob_event_value;
  assign event_eip = walk_done && walk_faults ? walk_eip
                   : !(external_taken || debug_taken) ? rob_event_eip
                   : halted || shutdown ? resting_eip : retire_eip[0];
  // the core at rest: from an HLT's commit (its special cycle, halt's, asked for then) or a shutdown (its own),
  // to the event that ends it; an event is taken at rest once that cycle has ended (`special_ending`: not in
  // the clock its ADS# goes out)
  always_ff @(posedge clk) begin
    if (reset || external_taken) halted <= 1'b0;
    else for (int k = 0; k < WIDTH; k++)
      if (committing[k] && commit_last[k] && commit_after[k] == AFTER_HLT) begin
        halted <= 1'b1;
        resting_eip <= commit_fall_through[k];
        {special_request, special_ending, special_bytes} <= {2'b11, 4'b0100};
      end
    if (shuts_down) {resting_eip, special_request, special_ending, special_bytes} <= {rob_event_eip, 2'b11, 4'b0001};
    if (reset || special_accepted) special_request <= 1'b0;
    if (reset || special_done) special_ending <= 1'b0;
  end
  x87_effect_t [WIDTH-1:0] allocate_x87, retire_x87;
  x87_word_t [WIDTH-1:0]  retire_x87_value;
  x87_raised_t [WIDTH-1:0] retire_raised;
  logic [WIDTH-1:0]       allocate_data_pointer, retire_data_pointer, allocate_raises, allocate_assists;
  logic [WIDTH-1:0]       allocate_page_misses, allocate_waits;
  segment_t [WIDTH-1:0]   allocate_segment, retire_segment;
  logic [WIDTH-1:0]       allocate_watched;
  logic [WIDTH-1:0]       retire_kept /* verilator public_flat_rd */;
  logic [WIDTH-1:0][31:0] retire_offset;
  flags_t [WIDTH-1:0]     retire_flags;
  always_comb
    for (int k = 0; k < WIDTH; k++) begin
      allocate_destination[k] = renamed[k].destination;
      allocate_writes_flags[k] = renamed[k].writes_flags;
      allocate_writes_decoded_flags[k] = renamed[k].writes_decoded_flags;
      allocate_eip[k] = renamed[k].eip;
      allocate_code_hits[k] = code_matches(breakpoints, renamed[k].eip);
      allocate_last[k] = renamed[k].last;
      allocate_exits[k] = renamed[k].exits;
      allocate_commit_action[k] = renamed[k].commit_action;
      allocate_load[k] = renamed[k].kind == KIND_LOAD;
      allocate_branch[k] = renamed[k].branch;
      allocate_length[k] = renamed[k].length;
      allocate_fetched_last[k] = renamed[k].fetched == 4'd0 ? '0   // (fetch_base: as the micro-op was fetched)
                               : {1'b0, renamed[k].eip - fetch_base} + 33'(renamed[k].fetched) - 33'd1;
      allocate_btb[k] = renamed[k].btb;
      allocate_code_tail[k] = renamed[k].front.code_tail;
      allocate_state_made[k] = renamed[k].kind == KIND_X87_STATE;
      allocate_x87_state[k] = renamed[k].x87_state;
      allocate_x87[k] = renamed[k].x87;
      allocate_data_pointer[k] = renamed[k].data_pointer;
      allocate_segment[k] = renamed[k].segment;
      allocate_watched[k] = renamed[k].segment != SEGMENT_LINEAR
                         && (renamed[k].kind == KIND_STORE_ADDRESS
                             || renamed[k].kind == KIND_LOAD && !renamed[k].function_code[LOAD_TOUCHES]
                                && !is_port(load_function_t'(renamed[k].function_code[1:0])));
      allocate_raises[k] = raises_x87(renamed[k]);
      allocate_assists[k] = renamed[k].assists;
      allocate_page_misses[k] = renamed[k].fetch_misses;
      allocate_waits[k] = renamed[k].waits;
      allocate_after[k] = renamed[k].after;
      allocate_store[k] = renamed[k].kind == KIND_STORE_DATA
                       || renamed[k].kind == KIND_LOAD && copies(renamed[k].size, renamed[k].x87_format);
    end
  rob #(.WIDTH(WIDTH), .RETIRES(WIDTH), .PORTS(PORTS), .DONES(2), .READS(READS), .X87_READS(3), .X87_WRITES(2),
        .RAISE_WRITES(3), .OFFSET_WRITES(2)) u_rob (
    .clk, .reset, .flush, .hold(flush || retirement_held), .cr0(architectural[CR0]), .one_at_a_time(debugging),
    .allocate(dispatch), .allocate_destination, .allocate_writes_flags, .allocate_writes_decoded_flags, .allocate_eip, .allocate_code_hits,
    .allocate_last, .allocate_exits, .allocate_commit_action,
    .allocate_load, .allocate_store, .allocate_branch, .allocate_length, .allocate_fetched_last, .code_bound,
    .allocate_btb, .allocate_code_tail,
    .allocate_done(born_done), .allocate_state_made, .allocate_x87_state, .allocate_x87, .allocate_data_pointer, .allocate_segment, .allocate_watched, .allocate_raises,
    .allocate_assists, .allocate_page_misses, .allocate_waits, .x87_pending(unmasked), .fetch_base,
    .allocate_after, .retire_kept,
    .new_tag,
    .room(rob_room),
    .complete(w_valid), .complete_tag(w_tag), .complete_value(w_result), .complete_flags(w_flags),
    .complete_redirect(w_redirect), .complete_target(w_target), .complete_raises(w_raises), .complete_fell_through(w_fell_through),
    .load_done(load_w_valid), .load_done_tag(load_w_tag),
    .load_complete(load_result_valid), .load_complete_tag(load_result_tag), .load_complete_value(load_result_value),
    .load_complete_assists(load_result_assists), .load_complete_faults(load_result_faults),
    .load_complete_raises(load_result_raises),
    .load_complete_page_misses(load_result_page_misses), .load_complete_supervisor(load_result_supervisor),
    .load_complete_page_writes(load_result_page_writes),
    .done_complete({data_valid, address_done}), .done_complete_tag({data_tag, address_done_tag}),
    .done_writes_code({1'b0, store_writes_code}), .done_assists({1'b0, done_assists}),
    .done_faults({1'b0, done_faults}),
    .done_page_misses({1'b0, done_page_misses}), .done_supervisor({1'b0, done_supervisor}), .store_miss_linear,
    .x87_complete({load_result_valid && load_result_x87, x87_w_valid}),
    .x87_complete_tag({load_result_tag, x87_w_tag}), .x87_complete_value({x87_word(load_result_x87_value), x87_w_result}),
    .raise({data_valid && data_x87_store, load_result_valid && load_result_x87, x87_w_valid}),
    .raise_tag({data_tag, load_result_tag, x87_w_tag}), .raised({data_raised, load_result_raised, x87_w_raised}),
    .offset_write({address_done, load_w_offset_write}), .offset_tag({address_done_tag, load_w_tag}),
    .offset({done_matches, done_address - done_segment_base, load_w_offset}),
    .read_tag, .read_hit, .read_value, .read_flags,
    .x87_read_tag({memory_grant_source[2][0], x87_grant_source[1:0]}), .x87_read_hit, .x87_read_value,
    .retire, .retire_tag, .retire_destination, .retire_writes_flags, .retire_writes_decoded_flags, .retire_commit_action,
    .retire_value,
    .retire_flags,
    .retire_eip, .retire_redirect, .retire_refetch, .retire_target, .retire_fell_through, .retire_last, .retire_load, .retire_store, .retire_branch,
    .retire_length, .retire_btb, .retire_code_tail, .retire_x87_value, .retire_x87, .retire_raised,
    .retire_data_pointer, .retire_segment, .retire_offset, .retire_matches, .head_code_hits(code_hits), .retire_state_made, .retire_x87_state, .retire_after,
    .boundary, .assist, .assist_eip, .assist_form, .event_raised(rob_event_raised), .event_value(rob_event_value),
    .event_eip(rob_event_eip), .event_next_eip,
    .page_walk, .page_walk_linear, .page_walk_supervisor, .page_walk_write, .page_walk_eip);

  // ---- a page walk (step4_plan.md M6e): from a load that missed its page at the ROB's head (flushed behind
  // it, its instruction fetched again, rename held), once the committed stores are written; it fills the TLB
  // and rename goes on, or it faults: #PF raised for that instruction, CR2 the linear address ----
  always_ff @(posedge clk) begin
    if (reset) walking <= 1'b0;
    else if (page_walk) walking <= 1'b1;
    else if (walk_done) walking <= 1'b0;
    if (page_walk)
      {walk_linear, walk_supervisor, walk_write, walk_eip} <= {page_walk_linear, page_walk_supervisor, page_walk_write,
                                                               page_walk_eip};
  end
  // an instruction's walk (not a delivery's) can't be cut: NMI and INTR wait for the instruction it fetches again
  // to end, as on HSoC's CPU (interrupts.sv; its tests/cpu/tlb_miss_irq.asm), or for its fault
  always_ff @(posedge clk)
    if (reset) restarted <= 1'b0;
    else if (page_walk && !delivering) restarted <= 1'b1;
    else if (passed || event_raised) restarted <= 1'b0;

  logic [1:0] loads_retiring, stores_retiring;
  always_comb begin
    loads_retiring = '0;
    stores_retiring = '0;
    for (int k = 0; k < WIDTH; k++) begin
      loads_retiring = loads_retiring + 2'(retire[k] && retire_load[k]);
      stores_retiring = stores_retiring + 2'(retire[k] && retire_store[k] && !retire_kept[k]);   // (a kept one:
                                                                                                // the flush's)
    end
  end

  // a resteer: the oldest branch an integer port finds went where fetch didn't, unless a branch older than it
  // resteered already (steering: rename waits for that one's flush), or in a flush's clock (younger than the
  // redirect). One chosen as a redirect retires is younger too, but needs no test: a branch's redirect resteered
  // (and the branch is older), and another's flush, in the resteer's clock, refetches first
  always_ff @(posedge clk) begin
    automatic logic chosen = 1'b0;
    automatic tag_t tag = steered;
    for (int i = 0; i < PORTS; i++)
      if (w_resteer[i] && (!(steering || chosen) || tag_t'(w_tag[i] - retire_tag[0]) < tag_t'(tag - retire_tag[0])))
      begin
        chosen = 1'b1;
        tag = w_tag[i];
        resteer_target <= w_resteer_target[i];
        resteer_state <= w_resteer_state[i];
      end
    chosen = chosen && !flush;
    resteer <= !reset && chosen;
    if (reset || flush) steering <= 1'b0;
    else if (chosen) {steering, steered} <= {1'b1, tag};
  end
  logic [WIDTH-1:0] steered_retiring;
  always_comb for (int k = 0; k < WIDTH; k++) steered_retiring[k] = steering && retire_tag[k] == steered;

  // commit (in order: a younger retirement's write to the same register lands last)
  always_ff @(posedge clk) begin
    committing <= reset ? '0 : retire;           // (none while a flush holds retirement)
    commit_tag <= retire_tag;
    flush <= !reset && (|(retire & (retire_redirect | retire_refetch)) || assist || event_raised || page_walk);
    flush_fetch <= !reset && (|(retire & (retire_redirect & ~steered_retiring | retire_refetch)) || assist
                              || event_raised || page_walk);
    commit_page_walk <= page_walk;
    commit_assist <= assist;
    commit_assist_eip <= assist_eip;
    commit_assist_form <= assist_form;
    // (a page walk in a delivery delivers it again, as it was: none of it has retired, and the walk's instruction
    // is the event's; M6e)
    commit_event <= event_raised && !shuts_down || page_walk && delivering;
    commit_shutdown <= shuts_down;
    if (event_raised) begin
      commit_event_eip <= event_eip;
      // (its pushed EIP: a trap's the next instruction's, and only the ROB's events are traps)
      commit_delivery <= '{vector_number: delivered_value.vector_number, has_code: delivered_value.has_code,
                           code: delivered_value.code, fault: !delivered_value.trap && !delivered_value.at_boundary,
                           software: delivered_value.software,
                           eip: (delivered_value.trap ? event_next_eip : event_eip) - fetch_base};
    end
    commit_redirect <= retire & retire_redirect;
    commit_refetch <= retire & retire_refetch;
    // (a refetch's target: the next instruction, the taken target of a branch it ends with)
    for (int k = 0; k < WIDTH; k++) begin
      commit_fall_through[k] <= retire_eip[k] + 32'(retire_length[k]);
      commit_target[k] <= retire_fell_through[k] || retire_refetch[k] && !retire_redirect[k]
                          && retire_branch[k] == BRANCH_NONE ? retire_eip[k] + 32'(retire_length[k])
                                                             : retire_target[k];
    end
    commit_jump_target <= retire_target;
    commit_taken <= ~retire_fell_through;
    loads_committing <= loads_retiring;
    stores_committing <= stores_retiring;
    commit_destination <= retire_destination;
    commit_writes_flags <= retire_writes_flags;
    commit_writes_decoded_flags <= retire_writes_decoded_flags;
    commit_action <= retire_commit_action;
    commit_value <= retire_value;
    commit_eip <= retire_eip;
    commit_flags <= retire_flags;
    commit_last <= retire_last;
    commit_branch <= retire_branch;
    commit_length <= retire_length;
    commit_btb <= retire_btb;
    commit_code_tail <= retire_code_tail;
    commit_x87_value <= retire_x87_value;
    commit_x87 <= retire_x87;
    commit_state_made <= retire_state_made;
    commit_x87_state <= retire_x87_state;
    commit_after <= retire_after;
    commit_raised <= retire_raised;
    commit_kept <= retire_kept;
    commit_data_pointer <= retire_data_pointer;
    commit_segment <= retire_segment;
    commit_offset <= retire_offset;
    if (reset) begin
      architectural_return_top <= '0;
      architectural_history <= '0;
      architectural <= '0;
      architectural[CONTROL] <= 32'h037F;
      architectural[CR0] <= 32'h31;                    // PE, ET, NE
      architectural_flags <= '0;
      architectural_x87 <= '0;
      architectural_stack <= X87_STACK_RESET;
      {architectural_status, architectural_fip, architectural_fdp, architectural_fop} <= '0;
      {architectural_fcs, architectural_fds} <= '0;
      architectural_rounded_up <= 1'b0;
      {architectural_raised, architectural_pointed} <= '0;
      {architectural_decoded_flags, decoded_written} <= '0;
      descriptors <= {FLAT_DATA, FLAT_DATA, FLAT_DATA, FLAT_DATA, FLAT_CODE, FLAT_DATA};   // (GS ... ES)
      task_descriptor <= '0;
    end else begin
      {descriptors, task_descriptor, staged_descriptor} <= {committed_descriptors, committed_task, committed_staged};
      for (int k = 0; k < WIDTH; k++) begin
        if (committing[k] && (!commit_kept[k] || is_x87_temporary(commit_destination[k]))
            && is_x87_register(commit_destination[k]))
          architectural_x87[5'(commit_destination[k].number - register_number_t'(X87_NAME))] <= commit_x87_value[k];
        else if (committing[k] && !commit_kept[k] && commit_destination[k].valid)   // (a state word's: made now)
          architectural[commit_destination[k].number] <= commit_state_made[k]
            ? state_made(commit_x87_state[k], commit_destination[k]) : commit_value[k];
        if (committing[k] && commit_writes_flags[k]) architectural_flags <= commit_flags[k];
      end
      for (int n = 0; n < SEGMENTS; n++) if (nulled[n]) architectural[SELECTOR + n] <= '0;
      if (walk_done && walk_faults) architectural[CR2] <= walk_linear;
      // a #DB as its delivery starts (M6f; nothing commits with it): DR6's status, and GD cleared with BD
      if (commit_event && commit_delivery.vector_number == VECTOR_DB && !commit_delivery.software) begin
        architectural[DR6] <= debug_status(architectural[DR6], commit_delivery.code);
        if (commit_delivery.code[DR6_BD]) architectural[DR7][DR7_GD] <= 1'b0;
      end
      {architectural_decoded_flags, decoded_written} <= {committed_decoded_flags, committed_decoded_written};
      {architectural_returns, architectural_return_top} <= {committed_returns, committed_return_top};
      architectural_history <= committed_history;
      {architectural_stack, architectural_status} <= {committed_stack, committed_status};
      {architectural_fip, architectural_fdp, architectural_fop} <= {committed_fip, committed_fdp, committed_fop};
      {architectural_fcs, architectural_fds} <= {committed_fcs, committed_fds};
      architectural_rounded_up <= committed_rounded_up && !flush;   // (an assist's: its instruction again)
      {architectural_raised, architectural_pointed} <= flush ? '0 : {committed_raised, committed_pointed};
      {pointed_fdp, pointed_fds} <= {committed_pointed_fdp, committed_pointed_fds};
    end
  end

  assign retired = committing;
  assign retired_last = commit_last;
  always_comb for (int k = 0; k < WIDTH; k++) retired_eip[k] = commit_eip[k] - fetch_base;
  assign registers = architectural[7:0];
  assign flags = architectural_flags;
  assign decoded_flags = architectural_decoded_flags;
endmodule
