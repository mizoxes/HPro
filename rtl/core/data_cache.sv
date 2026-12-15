// data_cache: the data cache (spec §5): 16 KB, 4 ways of 256 sets of
// 16-byte lines, write-back (D22). Two banks, the even and the odd lines
// (address bit 4), so an access reads its line and the next at once: a load
// or a store across a line's end takes one access. In each bank a way's 128
// lines are four block RAMs of dwords, and its tags one more; a tag is
// the physical address bits 31:12 with a valid bit and a dirty bit for each
// dword (stored to since the line came in: written back when it leaves).
// A way is a page (4 KB, the set address bits 11:5), so a line's set is the
// same in its linear and its physical address: under paging a line has one
// place, and the set is read while the TLB is (step4_plan.md M6e).
// The load port's lookup, a clock each:
//   address the sets of the lines of the load's dword and of the next dword
//           go into the arrays;
//   memory  each bank's ways compared and its line chosen: the two dwords,
//           and whether each one's line is here.
// The write pipeline, an operation a clock, in order:
//   S0 a filled line to install (first) or a committed store reads its sets'
//      tags (from a copy of the tags of its own);
//   S1 a store writes its bytes into each way holding one of its lines,
//      marking their dwords dirty. A store with a line not here waits
//      (parked: no other store enters, and the one behind it, already in
//      S0, parks too, as the store queue releases in order): that line is
//      asked for (the fill buffer brings it after the write buffer empties),
//      and when its install has ended they run again in order (what a parked
//      store wrote into lines here, for timing, it writes again: the store
//      queue keeps both stores for loads until then); bytes then still in a
//      line not here go to the write buffer, as at once when the
//      line's page is one of the last four that gave a line KEN# didn't make
//      cacheable (`uncacheable`). A locked instruction's store (`unlocks`)
//      goes to the write buffer whole, the unlocking write (D69), besides
//      into the lines here, so it never parks (a store parks or pushes,
//      never both). A
//      line goes into its set's first invalid
//      way, else the ways in turn (not when the set has it already, nor when
//      the fill buffer cancels it); when that way holds dirty dwords, the
//      install waits: the way's line is read through the load's port (one
//      clock, the load then in its address stage retrying: a miss; never a
//      head access taking its held bytes, as none is held while the fill
//      buffer installs), its dirty dwords go to the write buffer, and the
//      install runs again;
//   S2 the store is released (not when it parked): the store queue frees it
//      now, as a load that read the arrays before its write still finds it
//      there; the install has ended (loads waiting for a line try again).
// A flush (M4d1: a code read's line, so the bus has every byte stored into
// it; M6's snoops) runs as an install whose way is the one holding its line,
// if any: a dirty line leaves as an install's victim does, and the way's tag
// is written invalid. A flush of a way (WBINVD's and INVD's sweep,
// data_memory.sv) takes the way it names in its line's set, whatever line
// that holds. (Its caller asks only while no head
// access is held: the leaving line's read takes the load's port.)
// No operation enters S0 in the clock after an install's or a flush's (that
// read would miss the tags written at its S1 edge). A store's tag write (its
// dirty bits) at one S1 edge is passed to the next S1, whose read missed it
// (the two sets compared a clock ahead, in S0 and S1).
// The stores written into the arrays, and the lines installs replace, are
// visible to the testbench (`cached`, `evicted`: memory as the program sees
// it is the bus's with the bytes stored into lines still here).
module data_cache (
  input  logic              clk,
  input  logic              reset,
  // the load's lookup: in its address stage, its dword and the next
  input  logic [31:2]       read_dword,
  input  logic [31:2]       read_next_dword,
  // ... and in its memory stage, each bank's candidate frames (physical 31:12: where its line's page may be,
  // data_memory's TLB lookup; without paging the linear 31:12 alone), the two dwords, and whether each one's
  // line is here
  input  logic [1:0][3:0][19:0] read_frames,
  input  logic [1:0][3:0]   read_frame_valid,
  output logic [63:0]       read_bytes,
  output logic [1:0]        read_hit,
  // a committed store (the store queue's oldest unsent): a dword's and the next's byte lanes
  input  logic              store,
  input  logic [31:2]       store_dword,
  input  logic [7:0]        store_lanes,
  input  logic [63:0]       store_data,
  input  logic              store_unlocks,       // ... a locked instruction's
  input  logic              write_buffer_tight,  // (no room for a store and the one in S1)
  output logic              store_accepted,      // it enters S0 this clock
  output logic              store_released,      // the oldest store accepted leaves S2
  output logic              store_writing,       // a store is in S1 (written, pushed or parked): its lines
  output logic [1:0][31:4]  store_writing_lines,
  // the store in S1's bytes in lines not here, or a dirty line leaving: to the write buffer
  output logic              push,
  output logic [29:0]       push_dword,
  output logic [7:0]        push_lanes,
  output logic [63:0]       push_data,
  output logic              push_unlock,         // ... the locked instruction's store, ending LOCK#
  // the parked store's line, asked for until the fill buffer takes it
  output logic              asking,
  output logic [31:4]       asked_line,
  input  logic              asked_taken,
  input  logic              uncacheable,         // a fill's line KEN# didn't make cacheable (install_line's)
  // a filled line to install (held until its install has ended), and whether to leave it out after all
  input  logic              install,
  input  logic [31:4]       install_line,
  input  logic [127:0]      install_bytes,
  input  logic              install_cancelled,   // (read in S1)
  output logic              install_accepted,    // it enters S0 this clock
  output logic              install_ended,       // it leaves S2 (written at the last edge, or left out)
  // a line to write back if dirty and drop (held until it has ended); or the line a way of its set holds
  input  logic              flush,
  input  logic [31:4]       flush_line,
  input  logic              flush_named,         // ... the way named
  input  logic [1:0]        flush_way,
  output logic              flush_accepted,      // it enters S0 this clock
  output logic              flush_ended,         // it leaves S2 (its line gone, or never here)
  output logic              busy                 // an operation in S1 or S2
);
  localparam int WAYS = 4, SETS = 128;
  typedef logic [6:0]  set_t;                    // address bits 11:5
  typedef logic [19:0] line_tag_t;               // physical address bits 31:12
  typedef struct packed {
    logic [6:0]  spare;
    logic [3:0]  dirty;                          // each dword's: stored to since the line came in
    logic        valid;
    line_tag_t   tag;
  } tag_word_t;                                  // (a dword)

  function automatic set_t set_of(input logic [31:4] line);
    set_of = line[11:5];
  endfunction
  function automatic line_tag_t tag_of(input logic [31:4] line);
    tag_of = line[31:12];
  endfunction
  // of an access's two lines (its dword's and the next dword's), the one in bank b
  function automatic logic [31:4] in_bank(input logic b, input logic [31:4] line0, input logic [31:4] line1);
    in_bank = line0[4] == b ? line0 : line1;
  endfunction

  // ---- the arrays: [bank][way] ----
  logic [1:0][WAYS-1:0][127:0] line_data;        // the load's read
  tag_word_t [1:0][WAYS-1:0]   load_tag, pipe_tag;
  set_t [1:0]                  load_set, pipe_set, write_set;
  logic [1:0][WAYS-1:0]        data_write, tag_write;
  logic [1:0][15:0]            write_bytes;
  logic [1:0][127:0]           write_data;
  tag_word_t [1:0][WAYS-1:0]   new_tag;
  genvar b, w, d;
  generate
  for (b = 0; b < 2; b++) begin : g_bank
    for (w = 0; w < WAYS; w++) begin : g_way
      for (d = 0; d < 4; d++) begin : g_dword
        block_ram #(.WORDS(SETS)) u_data (
          .clk, .read_address(load_set[b]), .read_data(line_data[b][w][32 * d +: 32]), .write(data_write[b][w]),
          .write_address(write_set[b]), .write_bytes(write_bytes[b][4 * d +: 4]),
          .write_data(write_data[b][32 * d +: 32]));
      end
      block_ram #(.WORDS(SETS)) u_load_tag (
        .clk, .read_address(load_set[b]), .read_data(load_tag[b][w]), .write(tag_write[b][w]),
        .write_address(write_set[b]), .write_bytes(4'hF), .write_data(new_tag[b][w]));
      block_ram #(.WORDS(SETS)) u_pipe_tag (
        .clk, .read_address(pipe_set[b]), .read_data(pipe_tag[b][w]), .write(tag_write[b][w]),
        .write_address(write_set[b]), .write_bytes(4'hF), .write_data(new_tag[b][w]));
    end
  end
  endgenerate

  // ---- the load's lookup (its port taken a clock for a dirty line leaving: stealing) ----
  logic [31:4]          read_line0, read_line1;
  logic                 m_bank0, m_bank1;        // ... the two dwords' banks and places in their lines
  logic [1:0]           m_index0, m_index1;
  logic                 stealing, m_stolen;      // the arrays read for the leaving line (the load's lookup lost)
  set_t                 leaving_set;
  assign read_line0 = read_dword[31:4];
  assign read_line1 = read_next_dword[31:4];
  always_comb
    for (int k = 0; k < 2; k++) load_set[k] = stealing ? leaving_set : set_of(in_bank(1'(k), read_line0, read_line1));
  always_ff @(posedge clk) begin
    m_stolen <= stealing;
    m_bank0 <= read_line0[4];
    m_bank1 <= read_line1[4];
    m_index0 <= read_dword[3:2];
    m_index1 <= read_next_dword[3:2];
  end
  logic [1:0]                 bank_hit;
  logic [1:0][3:0][31:0]      bank_line;
  always_comb
    for (int k = 0; k < 2; k++) begin
      bank_hit[k] = 1'b0;
      bank_line[k] = '0;
      for (int v = 0; v < WAYS; v++)
        for (int j = 0; j < 4; j++)   // (16 compares a bank, each way's tag against each candidate)
          if (load_tag[k][v].valid && read_frame_valid[k][j] && load_tag[k][v].tag == read_frames[k][j]) begin
            bank_hit[k] = 1'b1;
            bank_line[k] = bank_line[k] | line_data[k][v];
          end
    end
  assign read_bytes = {bank_line[m_bank1][m_index1], bank_line[m_bank0][m_index0]};
  assign read_hit = {bank_hit[m_bank1], bank_hit[m_bank0]} & {2{!m_stolen}};

  // ---- the write pipeline ----
  logic        s1_store, s1_install, s2_store, s2_install;
  logic        s1_flush, s2_flush, s1_op, s2_op;   // (an install or a flush)
  logic        s1_named;                         // a flush of a way: s1_way
  logic [1:0]  s1_way;
  logic        s0_flush;                         // a flush enters S0
  logic [31:4] s0_line0, s0_line1, s1_line0, s1_line1;
  logic [31:2] s1_dword;
  logic [7:0]  s1_lanes;
  logic [63:0] s1_data;
  logic        s1_unlocks;
  logic [1:0]  turn;                             // the way an install takes when its set has no invalid way
  // a dirty line leaving before an install: none; the arrays read (its port stolen); its line captured from
  // them; its two halves (dwords 0-1, 2-3) to the write buffer; saved (the install runs again)
  typedef enum logic [2:0] {LEAVING_NONE, LEAVING_READ, LEAVING_CAPTURE, LEAVING_LOW, LEAVING_HIGH,
                            LEAVING_SAVED} leaving_t;
  leaving_t    leaving;
  logic        leaving_flush;                    // ... before a flush, not an install
  logic        redo, again;                      // the install or flush runs again (entering S0), and is that one
  // a store parked for its line (and the one behind it): none; asking for it; its fill taken (until its install
  // ends); to run again, the first, then the second
  typedef enum logic [1:0] {PARKED_NONE, PARKED_ASKING, PARKED_FILLING, PARKED_READY} parked_t;
  parked_t           parked;
  logic [1:0][31:2]  parked_dword;
  logic [1:0][7:0]   parked_lanes;
  logic [1:0][63:0]  parked_data;
  logic              parked_two, rerun_second;   // the second parked too; it runs next
  logic              rerun, s1_rerun;            // a parked store runs again (entering S0), and is that one
  logic [31:2] s0_dword;
  logic [7:0]  s0_lanes;
  logic [63:0] s0_data;
  assign s1_op = s1_install || s1_flush;
  assign s2_op = s2_install || s2_flush;
  assign redo = leaving == LEAVING_SAVED && !s1_op && !s2_op;
  assign install_accepted = install && !s1_op && leaving == LEAVING_NONE;
  assign flush_accepted = flush && !install && !s1_op && leaving == LEAVING_NONE;
  assign rerun = parked == PARKED_READY && !install && !flush && !s1_op && !write_buffer_tight
              && leaving == LEAVING_NONE;
  assign store_accepted = store && !install && !flush && !s1_op && !write_buffer_tight && leaving == LEAVING_NONE
                       && parked == PARKED_NONE;
  // S0: a store's lines are its dword's and the next dword's (an install's or a flush's, its line twice)
  assign s0_dword = rerun ? parked_dword[rerun_second] : store_dword;
  assign s0_lanes = rerun ? parked_lanes[rerun_second] : store_lanes;
  assign s0_data = rerun ? parked_data[rerun_second] : store_data;
  assign s0_flush = redo ? leaving_flush : !install && flush;
  assign s0_line0 = install || flush || redo ? (s0_flush ? flush_line : install_line) : s0_dword[31:4];
  assign s0_line1 = install || flush || redo ? (s0_flush ? flush_line : install_line)
                                             : s0_dword[31:4] + 28'(s0_dword[3:2] == 2'd3);
  always_comb for (int k = 0; k < 2; k++) pipe_set[k] = set_of(in_bank(1'(k), s0_line0, s0_line1));
  always_ff @(posedge clk) begin
    s1_store <= !reset && (store_accepted || rerun);
    s1_rerun <= rerun;
    s1_install <= !reset && (install_accepted || redo && !leaving_flush);
    s1_flush <= !reset && (flush_accepted || redo && leaving_flush);
    {s1_named, s1_way} <= {flush_named, flush_way};   // (held by the caller until the flush has ended)
    again <= redo;
    s2_store <= !reset && s1_store;
    s2_install <= !reset && s1_install;
    s2_flush <= !reset && s1_flush;
    s1_line0 <= s0_line0;
    s1_line1 <= s0_line1;
    s1_dword <= s0_dword;
    s1_lanes <= s0_lanes;
    s1_data <= s0_data;
    s1_unlocks <= store_unlocks && !rerun;    // (a rerun is never a locked store's: it never parks)
  end

  assign store_writing = s1_store;
  assign store_writing_lines = {s1_line1, s1_line0};

  // S1: its sets' tags (with the last edge's write, which their read missed: the same set, as S0 found it), and
  // each bank's ways holding its line
  logic [1:0][WAYS-1:0]      way_hit, s2_tag_write;
  logic [1:0]                same_set;           // each bank's set the one S1 had a clock ago
  tag_word_t [1:0][WAYS-1:0] s2_tag, s1_tag;
  always_ff @(posedge clk) begin
    s2_tag_write <= reset ? '0 : tag_write;
    for (int k = 0; k < 2; k++) same_set[k] <= pipe_set[k] == write_set[k];
    s2_tag <= new_tag;
  end
  always_comb
    for (int k = 0; k < 2; k++) begin
      write_set[k] = set_of(in_bank(1'(k), s1_line0, s1_line1));
      for (int v = 0; v < WAYS; v++) begin
        s1_tag[k][v] = s2_tag_write[k][v] && same_set[k] ? s2_tag[k][v] : pipe_tag[k][v];
        way_hit[k][v] = s1_tag[k][v].valid && s1_tag[k][v].tag == tag_of(in_bank(1'(k), s1_line0, s1_line1));
      end
    end
  // a store's bytes placed in each bank's line: its dword's lanes, then the next dword's
  logic [1:0][15:0]  store_bytes;
  logic [1:0][127:0] store_line;
  logic [1:0]        index0, index1;
  assign index0 = s1_dword[3:2];
  assign index1 = s1_dword[3:2] + 2'd1;
  always_comb
    for (int k = 0; k < 2; k++) begin
      store_bytes[k] = '0;
      store_line[k] = '0;
      if (s1_line0[4] == 1'(k)) begin
        store_bytes[k] = store_bytes[k] | 16'(s1_lanes[3:0]) << {index0, 2'd0};
        store_line[k] = store_line[k] | 128'(s1_data[31:0]) << {index0, 5'd0};
      end
      if (s1_line1[4] == 1'(k)) begin
        store_bytes[k] = store_bytes[k] | 16'(s1_lanes[7:4]) << {index1, 2'd0};
        store_line[k] = store_line[k] | 128'(s1_data[63:32]) << {index1, 5'd0};
      end
    end
  // the dwords of a bank's line a store's bytes touch
  function automatic logic [3:0] dwords_of(input logic [15:0] bytes);
    for (int j = 0; j < 4; j++) dwords_of[j] = |bytes[4 * j +: 4];
  endfunction
  // an install's way: the first invalid, else the next in turn (a flush's: the one holding its line, or the
  // way named); it waits while that way's line is dirty
  logic             op_bank, present, wanted, found, dirty_victim, installing, dropping;
  logic [WAYS-1:0]  victim;
  tag_word_t        victim_tag;
  always_comb begin
    op_bank = s1_line0[4];
    present = |way_hit[op_bank];
    victim = WAYS'(1) << turn;
    for (int v = WAYS - 1; v >= 0; v--) if (!s1_tag[op_bank][v].valid) victim = WAYS'(1) << v;
    if (s1_flush) victim = s1_named ? WAYS'(1) << s1_way : way_hit[op_bank];
    victim_tag = '0;
    for (int v = 0; v < WAYS; v++) if (victim[v]) victim_tag = s1_tag[op_bank][v];
  end
  assign wanted = s1_install && !present && !install_cancelled;
  assign found = s1_flush && (s1_named ? victim_tag.valid : present);
  assign dirty_victim = victim_tag.valid && victim_tag.dirty != 4'd0;
  assign installing = wanted && (again || !dirty_victim);
  assign dropping = found && (again || !dirty_victim);
  // a store with a line not here: parked (pushing nothing), unless it runs again or that line's page gave an
  // uncacheable line (then those bytes go to the write buffer; each line's page looked up in S0)
  logic [1:0]       line_hit;                    // the store's first line, its second
  logic [7:0]       missed_lanes;
  logic [31:4]      missed_line;
  logic [3:0][31:12] uncacheable_page;           // the last four pages that gave an uncacheable line
  logic [3:0]       uncacheable_valid;
  logic [1:0]       uncacheable_next;
  logic [1:0]       page_uncacheable;            // the store's first line's page, its second's
  logic             known_uncacheable, parks;
  function automatic logic among_uncacheable(input logic [31:12] page);
    among_uncacheable = 1'b0;
    for (int k = 0; k < 4; k++) among_uncacheable |= uncacheable_valid[k] && uncacheable_page[k] == page;
  endfunction
  always_ff @(posedge clk) page_uncacheable <= {among_uncacheable(s0_line1[31:12]), among_uncacheable(s0_line0[31:12])};
  assign line_hit = {|way_hit[s1_line1[4]], |way_hit[s1_line0[4]]};
  assign missed_lanes = {s1_lanes[7:4] & {4{!(index0 == 2'd3 ? line_hit[1] : line_hit[0])}},
                         s1_lanes[3:0] & {4{!line_hit[0]}}};
  assign missed_line = !line_hit[0] ? s1_line0 : s1_line1;
  assign known_uncacheable = !line_hit[0] ? page_uncacheable[0] : page_uncacheable[1];
  assign parks = s1_store && !s1_rerun && !s1_unlocks
              && (missed_lanes != '0 && !known_uncacheable || parked != PARKED_NONE);
  always_ff @(posedge clk) begin
    if (reset) begin
      uncacheable_valid <= '0;
      uncacheable_next <= '0;
    end else if (uncacheable) begin
      uncacheable_valid[uncacheable_next] <= 1'b1;
      uncacheable_page[uncacheable_next] <= install_line[31:12];
      uncacheable_next <= uncacheable_next + 2'd1;
    end
    if (reset) parked <= PARKED_NONE;
    else
      case (parked)
        PARKED_NONE: if (parks) parked <= PARKED_ASKING;
        PARKED_ASKING: if (asked_taken) parked <= PARKED_FILLING;
        PARKED_FILLING: if (install_ended) parked <= PARKED_READY;
        default: if (rerun && (rerun_second || !parked_two)) parked <= PARKED_NONE;   // PARKED_READY
      endcase
    if (parks) begin
      parked_dword[parked != PARKED_NONE] <= s1_dword;
      parked_lanes[parked != PARKED_NONE] <= s1_lanes;
      parked_data[parked != PARKED_NONE] <= s1_data;
    end
    if (parks && parked == PARKED_NONE) asked_line <= missed_line;
    if (parked == PARKED_NONE) parked_two <= 1'b0;
    else if (parks) parked_two <= 1'b1;
    if (parked != PARKED_READY) rerun_second <= 1'b0;
    else if (rerun) rerun_second <= 1'b1;
  end
  assign asking = parked == PARKED_ASKING;

  always_comb
    for (int k = 0; k < 2; k++) begin
      for (int v = 0; v < WAYS; v++) begin
        tag_write[k][v] = (installing || dropping) && op_bank == 1'(k) && victim[v]
                       || s1_store && way_hit[k][v] && store_bytes[k] != '0;
        data_write[k][v] = tag_write[k][v] && !s1_flush;
        new_tag[k][v].spare = '0;
        new_tag[k][v].dirty = s1_op ? 4'd0 : s1_tag[k][v].dirty | dwords_of(store_bytes[k]);
        new_tag[k][v].valid = !s1_flush;
        new_tag[k][v].tag = s1_install ? tag_of(install_line) : s1_tag[k][v].tag;
      end
      write_bytes[k] = s1_install ? '1 : store_bytes[k];
      write_data[k] = s1_install ? install_bytes : store_line[k];
    end
  always_ff @(posedge clk)
    if (reset) turn <= '0;
    else if (installing) turn <= turn + 2'd1;

  // the leaving line: its set, way and line (from its tag), read through the load's port, captured, pushed
  logic             leaving_bank;
  logic [WAYS-1:0]  leaving_way;
  tag_word_t [WAYS-1:0] leaving_tags;            // its set's tags (the way's chosen a clock later, for timing)
  logic [31:4]      leaving_line;
  logic [3:0]       leaving_dirty;
  logic [127:0]     leaving_bytes;
  assign stealing = leaving == LEAVING_READ;
  always_ff @(posedge clk) begin
    if (reset) leaving <= LEAVING_NONE;
    else
      case (leaving)
        LEAVING_NONE: if ((wanted || found) && !again && dirty_victim) leaving <= LEAVING_READ;
        LEAVING_READ: leaving <= LEAVING_CAPTURE;
        LEAVING_CAPTURE: leaving <= LEAVING_LOW;
        LEAVING_LOW: if (!write_buffer_tight) leaving <= LEAVING_HIGH;
        LEAVING_HIGH: if (!write_buffer_tight) leaving <= LEAVING_SAVED;
        default: if (redo) leaving <= LEAVING_NONE;     // LEAVING_SAVED
      endcase
    if (leaving == LEAVING_NONE) begin
      leaving_flush <= s1_flush;
      leaving_bank <= op_bank;
      leaving_set <= write_set[op_bank];
      leaving_way <= victim;
      leaving_tags <= s1_tag[op_bank];
    end
    if (leaving == LEAVING_READ)
      for (int v = 0; v < WAYS; v++)
        if (leaving_way[v]) begin
          leaving_line <= {leaving_tags[v].tag, leaving_set, leaving_bank};
          leaving_dirty <= leaving_tags[v].dirty;
        end
    if (leaving == LEAVING_CAPTURE)
      for (int v = 0; v < WAYS; v++) if (leaving_way[v]) leaving_bytes <= line_data[leaving_bank][v];
  end

  // to the write buffer: the store's bytes in lines not here (its dword's lanes in its first line, the next
  // dword's in its second) when it doesn't park, a locked store's every byte, or a half of the leaving line's
  // dirty dwords
  logic       leaving_push;
  assign leaving_push = (leaving == LEAVING_LOW && leaving_dirty[1:0] != 2'd0
                         || leaving == LEAVING_HIGH && leaving_dirty[3:2] != 2'd0) && !write_buffer_tight;
  always_comb begin
    push = s1_store && (s1_unlocks || !parks && missed_lanes != '0) || leaving_push;
    push_dword = s1_dword;
    push_lanes = s1_unlocks ? s1_lanes : missed_lanes;
    push_data = s1_data;
    push_unlock = s1_unlocks;
    if (leaving == LEAVING_LOW || leaving == LEAVING_HIGH) begin
      push_dword = {leaving_line, leaving == LEAVING_HIGH, 1'b0};
      push_lanes = leaving == LEAVING_HIGH ? {{4{leaving_dirty[3]}}, {4{leaving_dirty[2]}}}
                                           : {{4{leaving_dirty[1]}}, {4{leaving_dirty[0]}}};
      push_data = leaving == LEAVING_HIGH ? leaving_bytes[127:64] : leaving_bytes[63:0];
      push_unlock = 1'b0;
    end
  end

  // the stores written into the arrays, for the testbench: the store in S1's bytes in lines here
  logic        cached /* verilator public_flat_rd */;
  logic [31:2] cached_dword /* verilator public_flat_rd */;
  logic [7:0]  cached_lanes /* verilator public_flat_rd */;
  logic [63:0] cached_data /* verilator public_flat_rd */;
  assign cached = s1_store && (s1_lanes & ~missed_lanes) != '0;
  assign cached_dword = s1_dword;
  assign cached_lanes = s1_lanes & ~missed_lanes;
  assign cached_data = s1_data;
  logic        evicted /* verilator public_flat_rd */;
  logic [31:4] evicted_line /* verilator public_flat_rd */;
  assign evicted = (installing || dropping) && victim_tag.valid;
  assign evicted_line = {victim_tag.tag, write_set[op_bank], op_bank};

  // S2 (a store that parked is not released; an install or a flush that waits for its leaving line has not ended)
  logic s2_parked, s2_waits;
  always_ff @(posedge clk) begin
    s2_parked <= parks;
    s2_waits <= (wanted || found) && !again && dirty_victim;
  end
  assign store_released = s2_store && !s2_parked;
  assign install_ended = s2_install && !s2_waits;
  assign flush_ended = s2_flush && !s2_waits;
  assign busy = s1_store || s1_op || s2_store || s2_op || leaving != LEAVING_NONE || parked != PARKED_NONE;
endmodule
