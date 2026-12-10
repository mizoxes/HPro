// data_cache: the data cache (spec §5): 32 KB, 4 ways of 512 sets of
// 16-byte lines, write-through with no allocation on a write miss. Two
// banks, the even and the odd lines (address bit 4), so an access reads its
// line and the next at once: a load or a store across a line's end takes
// one access. In each bank a way's 256 lines are four block RAMs of dwords,
// and its tags one more; a tag is address bits 31:13 with a valid bit.
// The load port's lookup, a clock each:
//   address the sets of the lines of the load's dword and of the next dword
//           go into the arrays;
//   memory  each bank's ways compared and its line chosen: the two dwords,
//           and whether each one's line is here.
// The write pipeline, an operation a clock, in order:
//   S0 a filled line to install (first) or a committed store reads its sets'
//      tags (from a copy of the tags of its own);
//   S1 a store writes its bytes into each way holding one of its lines, and
//      goes to the write buffer; a line goes into its set's first invalid
//      way, else the ways in turn (not when the set has it already, nor when
//      the fill buffer cancels it);
//   S2 the store is released: the store queue frees it now, as a load that
//      read the arrays before its write still finds it there; the install
//      has ended (loads waiting for a line try again).
// No operation enters S0 in the clock after an install's (that read would
// miss the tags written at the install's S1 edge).
module data_cache (
  input  logic              clk,
  input  logic              reset,
  // the load's lookup: in its address stage, its dword and the next
  input  logic [31:2]       read_dword,
  input  logic [31:2]       read_next_dword,
  // ... and in its memory stage, the two dwords and whether each one's line is here
  output logic [63:0]       read_bytes,
  output logic [1:0]        read_hit,
  // a committed store (the store queue's oldest unsent): a dword's and the next's byte lanes
  input  logic              store,
  input  logic [31:2]       store_dword,
  input  logic [7:0]        store_lanes,
  input  logic [63:0]       store_data,
  input  logic              write_buffer_tight,  // (no room for a store and the one in S1)
  output logic              store_accepted,      // it enters S0 this clock
  output logic              store_released,      // the oldest store accepted leaves S2
  // the store in S1, to the write buffer
  output logic              push,
  output logic [29:0]       push_dword,
  output logic [7:0]        push_lanes,
  output logic [63:0]       push_data,
  // a filled line to install (held until its install has ended), and whether to leave it out after all
  input  logic              install,
  input  logic [31:4]       install_line,
  input  logic [127:0]      install_bytes,
  input  logic              install_cancelled,   // (read in S1)
  output logic              install_accepted,    // it enters S0 this clock
  output logic              install_ended,       // it leaves S2 (written at the last edge, or left out)
  output logic              busy                 // an operation in S1 or S2
);
  localparam int WAYS = 4, SETS = 256;
  typedef logic [7:0]  set_t;                    // address bits 12:5
  typedef logic [18:0] line_tag_t;               // address bits 31:13
  typedef struct packed {
    logic [11:0] spare;
    logic        valid;
    line_tag_t   tag;
  } tag_word_t;                                  // (a dword)

  function automatic set_t set_of(input logic [31:4] line);
    set_of = line[12:5];
  endfunction
  function automatic line_tag_t tag_of(input logic [31:4] line);
    tag_of = line[31:13];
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
  tag_word_t                   new_tag;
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
        .write_address(write_set[b]), .write_bytes(4'hF), .write_data(new_tag));
      block_ram #(.WORDS(SETS)) u_pipe_tag (
        .clk, .read_address(pipe_set[b]), .read_data(pipe_tag[b][w]), .write(tag_write[b][w]),
        .write_address(write_set[b]), .write_bytes(4'hF), .write_data(new_tag));
    end
  end
  endgenerate

  // ---- the load's lookup ----
  logic [31:4]          read_line0, read_line1;
  line_tag_t [1:0]      m_tag;                   // the memory stage: each bank's line's tag
  logic                 m_bank0, m_bank1;        // ... the two dwords' banks and places in their lines
  logic [1:0]           m_index0, m_index1;
  assign read_line0 = read_dword[31:4];
  assign read_line1 = read_next_dword[31:4];
  always_comb for (int k = 0; k < 2; k++) load_set[k] = set_of(in_bank(1'(k), read_line0, read_line1));
  always_ff @(posedge clk) begin
    for (int k = 0; k < 2; k++) m_tag[k] <= tag_of(in_bank(1'(k), read_line0, read_line1));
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
        if (load_tag[k][v].valid && load_tag[k][v].tag == m_tag[k]) begin
          bank_hit[k] = 1'b1;
          bank_line[k] = bank_line[k] | line_data[k][v];
        end
    end
  assign read_bytes = {bank_line[m_bank1][m_index1], bank_line[m_bank0][m_index0]};
  assign read_hit = {bank_hit[m_bank1], bank_hit[m_bank0]};

  // ---- the write pipeline ----
  logic        s1_store, s1_install, s2_store, s2_install;
  logic [31:4] s0_line0, s0_line1, s1_line0, s1_line1;
  logic [31:2] s1_dword;
  logic [7:0]  s1_lanes;
  logic [63:0] s1_data;
  logic [1:0]  turn;                             // the way an install takes when its set has no invalid way
  assign install_accepted = install && !s1_install;
  assign store_accepted = store && !install && !s1_install && !write_buffer_tight;
  // S0: a store's lines are its dword's and the next dword's (an install's, its line twice)
  assign s0_line0 = install ? install_line : store_dword[31:4];
  assign s0_line1 = install ? install_line : store_dword[31:4] + 28'(store_dword[3:2] == 2'd3);
  always_comb for (int k = 0; k < 2; k++) pipe_set[k] = set_of(in_bank(1'(k), s0_line0, s0_line1));
  always_ff @(posedge clk) begin
    s1_store <= !reset && store_accepted;
    s1_install <= !reset && install_accepted;
    s2_store <= !reset && s1_store;
    s2_install <= !reset && s1_install;
    s1_line0 <= s0_line0;
    s1_line1 <= s0_line1;
    s1_dword <= store_dword;
    s1_lanes <= store_lanes;
    s1_data <= store_data;
  end

  // S1: each bank's ways holding its line
  logic [1:0][WAYS-1:0] way_hit;
  always_comb
    for (int k = 0; k < 2; k++) begin
      write_set[k] = set_of(in_bank(1'(k), s1_line0, s1_line1));
      for (int v = 0; v < WAYS; v++)
        way_hit[k][v] = pipe_tag[k][v].valid && pipe_tag[k][v].tag == tag_of(in_bank(1'(k), s1_line0, s1_line1));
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
  // an install's way: the first invalid, else the next in turn
  logic             install_bank, present, installing;
  logic [WAYS-1:0]  victim;
  always_comb begin
    install_bank = install_line[4];
    present = |way_hit[install_bank];
    victim = WAYS'(1) << turn;
    for (int v = WAYS - 1; v >= 0; v--) if (!pipe_tag[install_bank][v].valid) victim = WAYS'(1) << v;
  end
  assign installing = s1_install && !present && !install_cancelled;
  assign new_tag = '{spare: '0, valid: 1'b1, tag: tag_of(install_line)};
  always_comb
    for (int k = 0; k < 2; k++) begin
      for (int v = 0; v < WAYS; v++) begin
        tag_write[k][v] = installing && install_bank == 1'(k) && victim[v];
        data_write[k][v] = tag_write[k][v] || (s1_store && way_hit[k][v] && store_bytes[k] != '0);
      end
      write_bytes[k] = s1_install ? '1 : store_bytes[k];
      write_data[k] = s1_install ? install_bytes : store_line[k];
    end
  always_ff @(posedge clk)
    if (reset) turn <= '0;
    else if (installing) turn <= turn + 2'd1;

  assign push = s1_store;
  assign push_dword = s1_dword;
  assign push_lanes = s1_lanes;
  assign push_data = s1_data;
  // S2
  assign store_released = s2_store;
  assign install_ended = s2_install;
  assign busy = s1_store || s1_install || s2_store || s2_install;
endmodule
