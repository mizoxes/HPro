// (Brought over from HSoC, commit e33f112, unchanged; the notes it names are HSoC's: step4_plan.md M6e.)
// tlb: the main TLB (step 3, stage E; docs/notes/paging.md): the i486's 32
// entries, 4-way set associative, 8 sets by linear bits 14:12, the tag linear
// bits 31:15, the i486's pseudo-LRU (three bits a set, the caches' tree).
// An entry: {valid, tag, frame (physical 31:12), U, W (the two levels'
// rights combined), D, PCD, PWT}.
//
// This module is the storage and its plain lookup (a set's four ways read by
// the linear page, the hit and its fields). The timing form of the lookup
// beside the data cache's tag compare (Fable's form 7: partial tag compares
// in D2, the set decoded early) reads the same storage through its outputs.
// Writes: a fill (a walk's result: into the way already holding the page, or
// an invalid way, or the tree's victim), a touch (a lookup that was used:
// the tree points away from its way), INVLPG's drop of one page, a flush (a
// CR3 write). One write a clock: a fill wins over a drop, a drop over a touch.
//
// The entries are one packed array per field, index set * 4 + way (Yosys
// drops an array of structs' member accesses: the timing flow).
module tlb (
  input  logic         clk,
  input  logic         rst,
  // the plain lookup (combinational)
  input  logic [31:12] page,
  output logic         hit,
  output logic [1:0]   hit_way,
  output logic [31:12] frame,
  output logic         u, w, d, pcd, pwt,
  // a used lookup: point the set's tree away from the way
  input  logic         touch,
  input  logic [2:0]   touch_set,
  input  logic [1:0]   touch_way,
  // a walk's result
  input  logic         fill,
  input  logic [31:12] fill_page,
  input  logic [31:12] fill_frame,
  input  logic         fill_u, fill_w, fill_d, fill_pcd, fill_pwt,
  // INVLPG (one page), a CR3 write (all)
  input  logic         drop,
  input  logic [31:12] drop_page,
  input  logic         flush,
  // the storage, for the timing form's lookup
  output logic [31:0]       e_valid,
  output logic [31:0][16:0] e_tag,
  output logic [31:0][19:0] e_frame,
  output logic [31:0]       e_u, e_w, e_d, e_pcd, e_pwt
);
  logic [7:0][2:0] plru;

  // ---- the plain lookup ----
  logic [2:0] set;
  logic [3:0] way_hit;
  logic [4:0] at;
  assign set = page[14:12];
  always_comb begin
    for (int k = 0; k < 4; k++) way_hit[k] = e_valid[{set, 2'(k)}] && e_tag[{set, 2'(k)}] == page[31:15];
    hit = |way_hit;
    hit_way = way_hit[3] ? 2'd3 : way_hit[2] ? 2'd2 : way_hit[1] ? 2'd1 : 2'd0;
  end
  assign at = {set, hit_way};
  assign frame = e_frame[at];
  assign {u, w, d, pcd, pwt} = {e_u[at], e_w[at], e_d[at], e_pcd[at], e_pwt[at]};

  // ---- the tree: victim and touch (b0 picks the pair, b1 or b2 the way in it) ----
  function automatic logic [1:0] victim(input logic [2:0] b);
    victim = b[0] ? (b[2] ? 2'd3 : 2'd2) : (b[1] ? 2'd1 : 2'd0);
  endfunction
  function automatic logic [2:0] touched(input logic [2:0] b, input logic [1:0] way);
    touched = b;
    if (way[1] == 1'b0) begin touched[0] = 1'b1; touched[1] = way == 2'd0; end
    else                begin touched[0] = 1'b0; touched[2] = way == 2'd2; end
  endfunction

  // ---- a fill's way: the page's own, else the lowest invalid way, else the victim ----
  // (chosen a clock ahead and registered: fill_page must be the same in the clock before `fill`, with no
  // write in that clock. A walk's page is held through the walk, and nothing writes the TLB meanwhile)
  logic [2:0] fill_set;
  logic [1:0] fill_way;
  logic [4:0] fill_at;
  assign fill_set = fill_page[14:12];
  always_comb begin
    fill_way = victim(plru[fill_set]);
    for (int k = 3; k >= 0; k--)
      if (!e_valid[{fill_set, 2'(k)}]) fill_way = 2'(k);
    for (int k = 3; k >= 0; k--)
      if (e_valid[{fill_set, 2'(k)}] && e_tag[{fill_set, 2'(k)}] == fill_page[31:15]) fill_way = 2'(k);
  end
  always_ff @(posedge clk) fill_at <= {fill_set, fill_way};

  always_ff @(posedge clk) begin
    if (rst || flush) begin
      e_valid <= 32'd0;
      for (int s = 0; s < 8; s++) plru[s] <= 3'd0;
    end else if (fill) begin
      e_valid[fill_at] <= 1'b1; e_tag[fill_at] <= fill_page[31:15]; e_frame[fill_at] <= fill_frame;
      e_u[fill_at] <= fill_u; e_w[fill_at] <= fill_w; e_d[fill_at] <= fill_d; e_pcd[fill_at] <= fill_pcd; e_pwt[fill_at] <= fill_pwt;
      plru[fill_at[4:2]] <= touched(plru[fill_at[4:2]], fill_at[1:0]);
    end else if (drop) begin
      for (int k = 0; k < 4; k++)
        if (e_tag[{drop_page[14:12], 2'(k)}] == drop_page[31:15]) e_valid[{drop_page[14:12], 2'(k)}] <= 1'b0;
    end else if (touch) begin
      plru[touch_set] <= touched(plru[touch_set], touch_way);
    end
  end
endmodule
