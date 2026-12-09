// rename: the map from each architectural register to its newest value's
// place (spec §4): the architectural file, or the ROB entry whose tag the
// map holds. Entries: the eight GPRs and the status flags (one register).
// Up to WIDTH micro-ops are renamed a clock, in program order: each looks
// its sources up in the map as it was at the clock's start, unless an
// older one of the same clock writes the register (then that one is the
// producer); then their destinations take their tags, the youngest last. A
// retirement returns a register to the architectural file when the map
// still names the retiring entry. A flush (a redirect at retirement)
// returns every register to the architectural file.
module rename
  import hpro_pkg::*;
#(
  parameter int WIDTH   = 3,                 // micro-ops renamed a clock
  parameter int RETIRES = 3                  // micro-ops retired a clock
) (
  input  logic                        clk,
  input  logic                        reset,
  input  logic                        flush,
  // the micro-ops renamed this clock (allocate[k] only with allocate[k - 1])
  input  logic [WIDTH-1:0]            allocate,
  input  uop_t [WIDTH-1:0]            uop,
  input  tag_t [WIDTH-1:0]            new_tag,          // their ROB entries
  // their sources {flags, b, a}: in the ROB (with the producer's tag) or not
  output logic [WIDTH-1:0][2:0]       in_rob,
  output tag_t [WIDTH-1:0][2:0]       source_tag,
  // the micro-ops retiring this clock
  input  logic [RETIRES-1:0]          retire,
  input  tag_t [RETIRES-1:0]          retire_tag,
  input  register_t [RETIRES-1:0]     retire_destination,
  input  logic [RETIRES-1:0]          retire_writes_flags
);
  logic [7:0] gpr_in_rob;                    // each GPR's newest value is in the ROB, under gpr_tag
  tag_t       gpr_tag [8];
  logic       flags_in_rob;
  tag_t       flags_tag;

  // whether micro-op i writes what source k of micro-op j reads
  function automatic logic produces(input uop_t i, input uop_t j, input int k);
    case (k)
      0:       produces = i.destination.valid && j.source_a.valid && i.destination.number == j.source_a.number;
      1:       produces = i.destination.valid && j.source_b.valid && i.destination.number == j.source_b.number;
      default: produces = i.writes_flags && j.reads_flags;
    endcase
  endfunction

  always_comb
    for (int j = 0; j < WIDTH; j++) begin
      in_rob[j][0] = uop[j].source_a.valid && gpr_in_rob[uop[j].source_a.number];
      in_rob[j][1] = uop[j].source_b.valid && gpr_in_rob[uop[j].source_b.number];
      in_rob[j][2] = uop[j].reads_flags && flags_in_rob;
      source_tag[j][0] = gpr_tag[uop[j].source_a.number];
      source_tag[j][1] = gpr_tag[uop[j].source_b.number];
      source_tag[j][2] = flags_tag;
      // an older micro-op of this clock is the producer (the youngest such)
      for (int i = 0; i < j; i++)
        for (int k = 0; k < 3; k++)
          if (produces(uop[i], uop[j], k)) begin
            in_rob[j][k] = 1'b1;
            source_tag[j][k] = new_tag[i];
          end
    end

  always_ff @(posedge clk) begin
    if (reset || flush) begin
      gpr_in_rob <= '0;
      flags_in_rob <= 1'b0;
    end else begin
      // (retirements first: an allocation in the same clock names the newer value)
      for (int k = 0; k < RETIRES; k++) begin
        if (retire[k] && retire_destination[k].valid && gpr_tag[retire_destination[k].number] == retire_tag[k])
          gpr_in_rob[retire_destination[k].number] <= 1'b0;
        if (retire[k] && retire_writes_flags[k] && flags_tag == retire_tag[k]) flags_in_rob <= 1'b0;
      end
      for (int k = 0; k < WIDTH; k++) begin
        if (allocate[k] && uop[k].destination.valid) begin
          gpr_in_rob[uop[k].destination.number] <= 1'b1;
          gpr_tag[uop[k].destination.number] <= new_tag[k];
        end
        if (allocate[k] && uop[k].writes_flags) begin
          flags_in_rob <= 1'b1;
          flags_tag <= new_tag[k];
        end
      end
    end
  end
endmodule
