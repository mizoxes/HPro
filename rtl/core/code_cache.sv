// code_cache: the code cache (spec §5, M4d1): 8 KB, 4 ways of 128 sets of 16-byte lines, read by fetch only.
// A block asked for in one clock is there the next. In the asking clock its set's tags (distributed RAM, read
// at once) are compared with it, and the line is read from the hitting way alone (the lines in block RAM,
// way w's line of set s at {w, s}): the bytes then come from the RAM's register, with no choice of way behind
// it on fetch's arrival path. A line KEN# didn't make cacheable is served from the bus interface's last code
// line instead. A line goes into its set's first invalid way, else the ways in turn (the data cache's
// choice), unless the set has it already; in an install's clock nothing hits (the read may be of the way
// being written).
module code_cache (
  input  logic          clk,
  input  logic          reset,
  // fetch: a block asked for in one clock is there the next (its bytes and whether it hit)
  input  logic          read,
  input  logic [31:4]   read_block,
  output logic [127:0]  bytes,
  output logic          hit,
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

  // the tags, and each line's valid bit
  (* ram_style = "distributed" *) line_tag_t tags [WAYS][SETS];
  logic [WAYS-1:0][SETS-1:0] valid;

  // the asking clock: the set's ways compared (and the last code line), the hitting way's line read
  logic [WAYS-1:0] way_hit;
  way_t            hit_way;
  always_comb begin
    hit_way = '0;
    for (int w = 0; w < WAYS; w++) begin
      way_hit[w] = valid[w][set_of(read_block)] && tags[w][set_of(read_block)] == tag_of(read_block);
      if (way_hit[w]) hit_way = way_t'(w);
    end
  end
  logic         from_last;                       // the block is the bus interface's last code line
  logic [127:0] last_copy;
  always_ff @(posedge clk) begin
    hit <= !reset && read && !install && (|way_hit || last_valid && last_line == read_block);
    from_last <= !(|way_hit);
    last_copy <= last_bytes;
  end

  // an install: its way (the first invalid, else the next in turn), unless its set has the line
  set_t            install_set;
  logic [WAYS-1:0] install_present;
  way_t            victim, turn;
  logic            installing;
  always_comb begin
    install_set = set_of(install_line);
    victim = turn;
    for (int w = WAYS - 1; w >= 0; w--) if (!valid[w][install_set]) victim = way_t'(w);
    for (int w = 0; w < WAYS; w++)
      install_present[w] = valid[w][install_set] && tags[w][install_set] == tag_of(install_line);
  end
  assign installing = install && !(|install_present);
  always_ff @(posedge clk) begin
    if (installing) tags[victim][install_set] <= tag_of(install_line);
    if (reset) begin
      valid <= '0;
      turn <= '0;
    end else if (installing) begin
      valid[victim][install_set] <= 1'b1;
      turn <= turn + 2'd1;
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
