// code_tlb: the code TLB (step4_plan.md M6e, HSoC's D16): four entries in flops beside the main TLB (tlb.sv),
// fetch's alone. An entry: {valid, page (linear 31:12), frame (physical 31:12), U}; W and D are no fetch's
// concern. Its lookup is combinational, a fetch's block's page against every entry. A miss is filled from the
// main TLB (else by a walk, core.sv). Replacement is true LRU, as the model's: an entry used gets age 0 and the
// younger ones age by one; a fill takes the first invalid entry, else the oldest. The ages stay a permutation of
// the four entries, invalid ones included, so the valid ones keep the model's order. INVLPG drops its page, a
// CR3 write empties it.
module code_tlb (
  input  logic         clk,
  input  logic         reset,
  input  logic [31:12] page,                // the lookup
  input  logic         user,                // ... a user's: the entry needs U
  output logic         mapped,              // ... an entry has the page, for the privilege
  output logic [31:12] frame,               // ... its frame
  input  logic         used,                // the lookup's entry was used (fetch took its block)
  input  logic         fill,                // a page from the main TLB
  input  logic [31:12] fill_page,
  input  logic [31:12] fill_frame,
  input  logic         fill_u,
  input  logic         drop,                // INVLPG's page
  input  logic [31:12] drop_page,
  input  logic         flush                // a CR3 write
);
  localparam int ENTRIES = 4;
  logic [ENTRIES-1:0]         valid, u;
  logic [ENTRIES-1:0][31:12]  pages, frames;
  logic [ENTRIES-1:0][1:0]    age;

  logic [ENTRIES-1:0] hits;
  always_comb begin
    frame = '0;
    for (int e = 0; e < ENTRIES; e++) begin
      hits[e] = valid[e] && pages[e] == page;
      if (hits[e]) frame = frame | frames[e];         // (a page is in one entry at most)
    end
    mapped = |(hits & (user ? u : '1));
  end

  // an entry made the youngest: those younger than it age by one
  function automatic logic [ENTRIES-1:0][1:0] aged(input logic [ENTRIES-1:0][1:0] ages, input int youngest);
    aged = ages;
    for (int e = 0; e < ENTRIES; e++) if (ages[e] < ages[youngest]) aged[e] = ages[e] + 2'd1;
    aged[youngest] = '0;
  endfunction
  int victim, touched;
  always_comb begin
    victim = 0;
    for (int e = ENTRIES - 1; e >= 0; e--) if (age[e] == 2'd3) victim = e;
    for (int e = ENTRIES - 1; e >= 0; e--) if (!valid[e]) victim = e;
    touched = 0;
    for (int e = 0; e < ENTRIES; e++) if (hits[e]) touched = e;
  end

  always_ff @(posedge clk)
    if (reset || flush) begin
      valid <= '0;
      age <= {2'd3, 2'd2, 2'd1, 2'd0};               // (distinct, so one entry is always the oldest)
    end else if (fill) begin
      valid[victim] <= 1'b1;
      pages[victim] <= fill_page;
      frames[victim] <= fill_frame;
      u[victim] <= fill_u;
      age <= aged(age, victim);
    end else if (drop) begin
      for (int e = 0; e < ENTRIES; e++) if (pages[e] == drop_page) valid[e] <= 1'b0;
    end else if (used && |hits)
      age <= aged(age, touched);
endmodule
