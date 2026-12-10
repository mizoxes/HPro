// rename: the map from each renamed register to its newest value's place
// (spec §4): the architectural file, or the ROB entry whose tag the map
// holds. Entries: the eight GPRs, the temporary and the status flags (one
// register). Up to WIDTH micro-ops are renamed a clock, in program order:
// each looks its sources up in the map as it was at the clock's start,
// unless an older one of the same clock writes the register (then that one
// is the producer); then their destinations take their tags, the youngest
// last. Each entry also says whether its producer has woken its consumers
// (an integer micro-op when granted, a load when it has its value), and
// whether it does so this clock (compared with the entry's own tag, so the
// queues compare no renamed source with this clock's wakeups), so a consumer
// knows whether to wait. A commit returns a register to the
// architectural file when the map still names the committing entry. A
// flush (a redirect at retirement) returns every register to the
// architectural file.
module rename
  import hpro_pkg::*;
#(
  parameter int WIDTH   = 3,                 // micro-ops renamed a clock
  parameter int RETIRES = 3                  // micro-ops committed a clock
) (
  input  logic                        clk,
  input  logic                        reset,
  input  logic                        flush,
  // the micro-ops renamed this clock (allocate[k] only with allocate[k - 1])
  input  logic [WIDTH-1:0]            allocate,
  input  uop_t [WIDTH-1:0]            uop,
  input  tag_t [WIDTH-1:0]            new_tag,          // their ROB entries
  // their sources {flags, b, a}: in the ROB (with the producer's tag) or not, and whether that producer
  // has woken its consumers before this clock, or wakes them this clock
  output logic [WIDTH-1:0][2:0]       in_rob,
  output tag_t [WIDTH-1:0][2:0]       source_tag,
  output logic [WIDTH-1:0][2:0]       woken,
  output logic [WIDTH-1:0][2:0]       woken_now,
  // this clock's wakeups
  input  wakeup_t                     wakeup,
  // the micro-ops committing this clock
  input  logic [RETIRES-1:0]          retire,
  input  tag_t [RETIRES-1:0]          retire_tag,
  input  register_t [RETIRES-1:0]     retire_destination,
  input  logic [RETIRES-1:0]          retire_writes_flags
);
  logic [REGISTERS-1:0] register_in_rob, register_woken;   // a register's newest value is in the ROB, under register_tag
  tag_t                 register_tag [REGISTERS];
  logic                 flags_in_rob, flags_woken;
  tag_t                 flags_tag;


  // whether micro-op i writes what source k of micro-op j reads
  function automatic logic produces(input uop_t i, input uop_t j, input int k);
    case (k)
      0:       produces = i.destination.valid && j.source_a.valid && i.destination.number == j.source_a.number;
      1:       produces = i.destination.valid && j.source_b.valid && i.destination.number == j.source_b.number;
      default: produces = i.writes_flags && j.reads_flags;
    endcase
  endfunction

  // each entry's producer waking its consumers this clock
  logic [REGISTERS-1:0] register_woken_now;
  logic                 flags_woken_now;
  always_comb begin
    for (int r = 0; r < REGISTERS; r++) register_woken_now[r] = wakes(register_tag[r], wakeup);
    flags_woken_now = wakes(flags_tag, wakeup);
  end

  always_comb
    for (int j = 0; j < WIDTH; j++) begin
      in_rob[j][0] = uop[j].source_a.valid && register_in_rob[uop[j].source_a.number];
      in_rob[j][1] = uop[j].source_b.valid && register_in_rob[uop[j].source_b.number];
      in_rob[j][2] = uop[j].reads_flags && flags_in_rob;
      source_tag[j][0] = register_tag[uop[j].source_a.number];
      source_tag[j][1] = register_tag[uop[j].source_b.number];
      source_tag[j][2] = flags_tag;
      woken[j][0] = register_woken[uop[j].source_a.number];
      woken[j][1] = register_woken[uop[j].source_b.number];
      woken[j][2] = flags_woken;
      woken_now[j][0] = register_woken_now[uop[j].source_a.number];
      woken_now[j][1] = register_woken_now[uop[j].source_b.number];
      woken_now[j][2] = flags_woken_now;
      // an older micro-op of this clock is the producer (the youngest such)
      for (int i = 0; i < j; i++)
        for (int k = 0; k < 3; k++)
          if (produces(uop[i], uop[j], k)) begin
            in_rob[j][k] = 1'b1;
            source_tag[j][k] = new_tag[i];
            woken[j][k] = 1'b0;
            woken_now[j][k] = 1'b0;
          end
    end

  always_ff @(posedge clk) begin
    if (reset || flush) begin
      register_in_rob <= '0;
      flags_in_rob <= 1'b0;
    end else begin
      for (int r = 0; r < REGISTERS; r++) if (register_woken_now[r]) register_woken[r] <= 1'b1;
      if (flags_woken_now) flags_woken <= 1'b1;
      // (commits first: an allocation in the same clock names the newer value)
      for (int k = 0; k < RETIRES; k++) begin
        if (retire[k] && retire_destination[k].valid && register_tag[retire_destination[k].number] == retire_tag[k])
          register_in_rob[retire_destination[k].number] <= 1'b0;
        if (retire[k] && retire_writes_flags[k] && flags_tag == retire_tag[k]) flags_in_rob <= 1'b0;
      end
      for (int k = 0; k < WIDTH; k++) begin
        if (allocate[k] && uop[k].destination.valid) begin
          register_in_rob[uop[k].destination.number] <= 1'b1;
          register_woken[uop[k].destination.number] <= 1'b0;
          register_tag[uop[k].destination.number] <= new_tag[k];
        end
        if (allocate[k] && uop[k].writes_flags) begin
          flags_in_rob <= 1'b1;
          flags_woken <= 1'b0;
          flags_tag <= new_tag[k];
        end
      end
    end
  end
endmodule
