// rename: the map from each architectural register to its newest value's
// place (spec §4): the architectural file, or the ROB entry whose tag the
// map holds. Entries: the eight GPRs and the status flags (one register).
// A micro-op renamed this clock looks its sources up in the map as it was
// at the clock's start, then its destination and flags take its tag. A
// retirement returns a register to the architectural file when the map
// still names the retiring entry. A flush (a redirect at retirement)
// returns every register to the architectural file.
module rename
  import hpro_pkg::*;
(
  input  logic         clk,
  input  logic         reset,
  input  logic         flush,
  // the micro-op renamed this clock
  input  logic         allocate,
  input  uop_t         uop,
  input  tag_t         new_tag,              // its ROB entry
  // its sources' places: in the ROB (with the producer's tag) or not
  output logic         a_in_rob, b_in_rob, flags_in_rob,
  output tag_t         a_tag, b_tag, flags_tag,
  // the micro-op retiring this clock
  input  logic         retire,
  input  tag_t         retire_tag,
  input  register_t    retire_destination,
  input  logic         retire_writes_flags
);
  logic [7:0] gpr_in_rob;                    // each GPR's newest value is in the ROB, under gpr_tag
  tag_t       gpr_tag [8];
  logic       flags_in_rob_q;
  tag_t       flags_tag_q;

  assign a_in_rob = uop.source_a.valid && gpr_in_rob[uop.source_a.number];
  assign b_in_rob = uop.source_b.valid && gpr_in_rob[uop.source_b.number];
  assign flags_in_rob = uop.reads_flags && flags_in_rob_q;
  assign a_tag = gpr_tag[uop.source_a.number];
  assign b_tag = gpr_tag[uop.source_b.number];
  assign flags_tag = flags_tag_q;

  always_ff @(posedge clk) begin
    if (reset || flush) begin
      gpr_in_rob <= '0;
      flags_in_rob_q <= 1'b0;
    end else begin
      // (retirement first: an allocation in the same clock names the newer value)
      if (retire && retire_destination.valid && gpr_tag[retire_destination.number] == retire_tag)
        gpr_in_rob[retire_destination.number] <= 1'b0;
      if (retire && retire_writes_flags && flags_tag_q == retire_tag) flags_in_rob_q <= 1'b0;
      if (allocate && uop.destination.valid) begin
        gpr_in_rob[uop.destination.number] <= 1'b1;
        gpr_tag[uop.destination.number] <= new_tag;
      end
      if (allocate && uop.writes_flags) begin
        flags_in_rob_q <= 1'b1;
        flags_tag_q <= new_tag;
      end
    end
  end
endmodule
