// btb: the branch target buffer (spec §4, step4_plan.md M4a3): 64 sets of
// eight ways in block RAM, a set by a block's bits 9:4 (a block's branches
// share its set: fetch reads them at once). A way is two words: kind (an
// empty way's BRANCH_NONE), whether the branch crosses into the next block,
// its last byte and the tag (bits 31:10) in one, the target in the other (a
// conditional's direction is gshare's). The set of the block asked for in one clock
// is read out in the next, as the block arrives (block_ram). One write a
// clock: an entry into a way, or a clear. Each set's next way to replace is
// round robin (`victim`, flops), moved by each install into the set.
module btb
  import hpro_pkg::*;
(
  input  logic                         clk,
  input  logic                         reset,
  input  logic [31:4]                  read_block,     // asked for this clock
  output btb_entry_t [BTB_WAYS-1:0]    ways,           // the set read last clock
  input  logic                         write,
  input  logic [$clog2(BTB_SETS)-1:0]  write_set,
  input  btb_way_t                     write_way,
  input  btb_entry_t                   write_entry,
  input  logic                         install,        // the write fills the set's victim (moving it on)
  input  logic [$clog2(BTB_SETS)-1:0]  victim_set,
  output btb_way_t                     victim_way
);
  localparam int SET = $clog2(BTB_SETS);
  btb_way_t victim [BTB_SETS];
  assign victim_way = victim[victim_set];
  always_ff @(posedge clk)
    if (reset) for (int s = 0; s < BTB_SETS; s++) victim[s] <= '0;
    else if (write && install) victim[write_set] <= write_way + 1'b1;

  genvar w;
  generate
  for (w = 0; w < BTB_WAYS; w++) begin : g_way
    logic [31:0] head_word, target_word;
    logic        writing;
    assign writing = write && write_way == btb_way_t'(w);
    block_ram #(.WORDS(BTB_SETS)) u_head (
      .clk, .read_address(read_block[SET+3:4]), .read_data(head_word), .write(writing), .write_address(write_set),
      .write_bytes(4'hF), .write_data({2'b00, write_entry.kind, write_entry.crosses, write_entry.last,
                                       write_entry.tag}));
    block_ram #(.WORDS(BTB_SETS)) u_target (
      .clk, .read_address(read_block[SET+3:4]), .read_data(target_word), .write(writing), .write_address(write_set),
      .write_bytes(4'hF), .write_data(write_entry.target));
    assign ways[w] = {head_word[$bits(btb_entry_t)-33:0], target_word};
  end
  endgenerate
endmodule
