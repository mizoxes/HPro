// code_cache: the code cache (spec §5, M4d1): 8 KB, 4 ways of 128 sets of 16-byte lines, read by fetch only.
// A block asked for in one clock is there the next. In the asking clock its set's tags (distributed RAM, read
// at once) are compared with it, and the line is read from the hitting way alone (the lines in block RAM,
// way w's line of set s at {w, s}): the bytes then come from the RAM's register, with no choice of way behind
// it on fetch's arrival path. A line KEN# didn't make cacheable is served from the bus interface's last code
// line instead. A line goes into its set's first invalid way, else the ways in turn (the data cache's
// choice), unless the set has it already. A block is turned away (neither hit nor missed: fetch asks again)
// in an install's clock (the read may be of the way being written), and while a store in the store queue
// writes its line (M4d2: until the store is written, when the data cache's write invalidates the line
// here, the bus interface's last code line too, so the next read has the store's bytes).
module code_cache (
  input  logic          clk,
  input  logic          reset,
  // fetch: a block asked for in one clock is there the next (its bytes and whether it hit)
  input  logic          read,
  input  logic [31:4]   read_block,
  output logic [127:0]  bytes,
  output logic          hit,
  output logic          turned_away,          // ... or turned away (not a miss)
  input  logic          stored,               // (asking) a store in the store queue writes the block's line
  // a store written into the data cache: its lines (its first byte's, its last's) invalidated
  input  logic          invalidate,
  input  logic [1:0][31:4] invalidate_lines,
  // the bus interface's last code line (until its next code read starts), and a line it read to install
  input  logic          last_valid,
  input  logic [31:4]   last_line,
  input  logic [127:0]  last_bytes,
  input  logic          install,
  input  logic [31:4]   install_line,
  input  logic [127:0]  install_bytes
);
  localparam int WAYS = 4, SETS = 128;
  typedef logic [6:0]  set_t;                    // address bits 10:4
  typedef logic [20:0] line_tag_t;               // address bits 31:11
  typedef logic [1:0]  way_t;
  function automatic set_t set_of(input logic [31:4] line);
    set_of = line[10:4];
  endfunction
  function automatic line_tag_t tag_of(input logic [31:4] line);
    tag_of = line[31:11];
  endfunction

  // each line's valid bit, and the tags: a memory for each way (written alone, so that each is distributed
  // RAM, a copy for each set read: Vivado makes flops of one memory written at a computed way), read at the
  // asking block's set, an install's and a store's two lines'
  logic [WAYS-1:0][SETS-1:0] valid;
  set_t                      install_set;
  set_t [1:0]                written_set;
  way_t                      victim;
  logic                      installing;
  line_tag_t [WAYS-1:0]      read_tags, install_tags;
  line_tag_t [1:0][WAYS-1:0] written_tags;
  genvar way;
  generate
  for (way = 0; way < WAYS; way++) begin : g_way
    (* ram_style = "distributed" *) line_tag_t tags [SETS];
    always_ff @(posedge clk) if (installing && victim == way_t'(way)) tags[install_set] <= tag_of(install_line);
    assign read_tags[way] = tags[set_of(read_block)];
    assign install_tags[way] = tags[install_set];
    assign written_tags[0][way] = tags[written_set[0]];
    assign written_tags[1][way] = tags[written_set[1]];
  end
  endgenerate

  // the asking clock: the set's ways compared (and the last code line), the hitting way's line read
  logic [WAYS-1:0] way_hit;
  way_t            hit_way;
  always_comb begin
    hit_way = '0;
    for (int w = 0; w < WAYS; w++) begin
      way_hit[w] = valid[w][set_of(read_block)] && read_tags[w] == tag_of(read_block);
      if (way_hit[w]) hit_way = way_t'(w);
    end
  end
  logic         from_last;                       // the block is the bus interface's last code line
  logic [127:0] last_copy;
  always_ff @(posedge clk) begin
    turned_away <= install || stored;
    hit <= !reset && read && !install && !stored && (|way_hit || last_valid && last_line == read_block);
    from_last <= !(|way_hit);
    last_copy <= last_bytes;
  end

  // an install: its way (the first invalid, else the next in turn), unless its set has the line, or a store
  // written now invalidates it
  logic [WAYS-1:0] install_present;
  way_t            turn;
  assign install_set = set_of(install_line);
  always_comb begin
    victim = turn;
    for (int w = WAYS - 1; w >= 0; w--) if (!valid[w][install_set]) victim = way_t'(w);
    for (int w = 0; w < WAYS; w++)
      install_present[w] = valid[w][install_set] && install_tags[w] == tag_of(install_line);
  end
  assign installing = install && !(|install_present)
                    && !(invalidate && (invalidate_lines[0] == install_line || invalidate_lines[1] == install_line));
  // the ways a store's lines are in
  logic [1:0][WAYS-1:0] written;
  assign written_set = {set_of(invalidate_lines[1]), set_of(invalidate_lines[0])};
  always_comb
    for (int l = 0; l < 2; l++) begin
      for (int w = 0; w < WAYS; w++)
        written[l][w] = invalidate && written_tags[l][w] == tag_of(invalidate_lines[l]);
    end
  always_ff @(posedge clk) begin
    if (reset) begin
      valid <= '0;
      turn <= '0;
    end else begin
      if (installing) begin
        valid[victim][install_set] <= 1'b1;
        turn <= turn + 2'd1;
      end
      for (int l = 0; l < 2; l++)
        for (int w = 0; w < WAYS; w++) if (written[l][w]) valid[w][written_set[l]] <= 1'b0;
    end
  end

  // the lines: a dword of every line in each of four block RAMs
  logic [127:0] line;
  genvar d;
  generate
  for (d = 0; d < 4; d++) begin : g_dword
    block_ram #(.WORDS(WAYS * SETS)) u_line (
      .clk, .read_address({hit_way, set_of(read_block)}), .read_data(line[32 * d +: 32]), .write(installing),
      .write_address({victim, install_set}), .write_bytes(4'hF), .write_data(install_bytes[32 * d +: 32]));
  end
  endgenerate
  assign bytes = from_last ? last_copy : line;
endmodule
