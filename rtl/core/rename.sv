// rename: the map from each renamed register to its newest value's place
// (spec §4): the architectural file, or the ROB entry whose tag the map
// holds. Entries: the eight GPRs, the temporary and the status flags (one
// register). Up to WIDTH micro-ops are renamed a clock, in program order:
// each looks its sources up in the map as it was at the clock's start,
// unless an older one of the same clock writes the register (then that one
// is the producer; but the first of a pair, renamed together, is not its
// second's: hpro_pkg's paired); then their destinations take their tags,
// the youngest last. Each entry also says whether its producer has woken
// its consumers (an integer micro-op when granted or, long, from its port; a
// load early, from its address stage: hpro_pkg's wakeup), with that
// wakeup's age while it is speculative, and whether it does so this clock
// (compared with the entry's own tag, so the queues compare no renamed
// source with this clock's wakeups), so a consumer knows whether to wait,
// and how old its ready bit is. A commit returns a register to the
// architectural file when the map still names the committing entry, and a
// micro-op renamed in that clock already reads it there. A
// flush (a redirect at retirement) returns every register to the
// architectural file. The third source is the flags, or the destination
// register's old value for a micro-op that reads it (hpro_pkg's
// reads_destination: a merge's base, a divide's dividend; an x87 load's
// low dword, the temporary's: merged_register), the x87 control word for
// an x87 micro-op that rounds (reads_control), or the GDT's limit for a
// checked descriptor's load (reads_gdt_limit). The x87's
// value names and temporary are renamed as the GPRs are.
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
  // their sources {flags or a narrow load's destination, b, a}: in the ROB (with the producer's tag) or not, and whether that producer
  // has woken its consumers before this clock (and not a failing load), or wakes them this clock; with the
  // ready bit's age next clock
  output logic [WIDTH-1:0][2:0]       in_rob,
  output tag_t [WIDTH-1:0][2:0]       source_tag,
  output logic [WIDTH-1:0][2:0]       woken,
  output logic [WIDTH-1:0][2:0]       woken_now,
  output spec_t [WIDTH-1:0][2:0]      woken_spec,
  // this clock's wakeups
  input  wakeup_t                     wakeup,
  input  logic                        load_failed,      // the load that woke two clocks ago is blocked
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
  spec_t [REGISTERS-1:0] register_spec;          // the age of a register's woken bit
  spec_t                flags_spec;


  // the third source's register, when it is one (else it is the flags)
  function automatic logic third_is_register(input uop_t u);
    third_is_register = reads_destination(u) || reads_control(u) || reads_gdt_limit(u);
  endfunction
  function automatic register_number_t third_register(input uop_t u);
    automatic register_t merged = merged_register(u);   // (a local: Yosys selects no field of a call)
    third_register = reads_control(u) ? register_number_t'(CONTROL) : reads_gdt_limit(u) ? register_number_t'(GDT_LIMIT)
                   : merged.number;
  endfunction
  // whether micro-op i writes what source k of micro-op j reads
  function automatic logic produces(input uop_t i, input uop_t j, input int k);
    case (k)
      0:       produces = i.destination.valid && j.source_a.valid && i.destination.number == j.source_a.number;
      1:       produces = i.destination.valid && j.source_b.valid && i.destination.number == j.source_b.number;
      default: produces = third_is_register(j) ? i.destination.valid && i.destination.number == third_register(j)
                                               : i.writes_flags && j.reads_flags;
    endcase
  endfunction

  // each entry's woken bit as it is kept, and its producer waking its consumers this clock (only while the
  // bit is clear: a ROB tag is reused, and a stale tag's wakeup must not touch a confirmed bit)
  wake_t [REGISTERS-1:0] register_wake;
  wake_t                 flags_wake;
  logic [REGISTERS-1:0]  register_kept;
  logic                  flags_kept;
  always_comb begin
    for (int r = 0; r < REGISTERS; r++) begin
      register_kept[r] = kept(register_woken[r], register_spec[r], load_failed);
      register_wake[r] = register_woken[r] ? '0 : wakes(register_tag[r], wakeup);
    end
    flags_kept = kept(flags_woken, flags_spec, load_failed);
    flags_wake = flags_woken ? '0 : wakes(flags_tag, wakeup);
  end

  // a register whose producer commits this clock is renamed as in the file (written as this clock ends,
  // before any micro-op renamed now reads it): a source named by tag after its producer has left the ROB
  // could find the tag reused by a younger micro-op, if it waited long enough (a load retried at the head)
  logic [REGISTERS-1:0] register_stays;
  logic                 flags_stay;
  always_comb begin
    register_stays = register_in_rob;
    flags_stay = flags_in_rob;
    for (int k = 0; k < RETIRES; k++) begin
      if (retire[k] && retire_destination[k].valid && register_tag[retire_destination[k].number] == retire_tag[k])
        register_stays[retire_destination[k].number] = 1'b0;
      if (retire[k] && retire_writes_flags[k] && flags_tag == retire_tag[k]) flags_stay = 1'b0;
    end
  end

  wake_t [2:0] source_wake;
  always_comb
    for (int j = 0; j < WIDTH; j++) begin
      automatic logic       third = third_is_register(uop[j]);
      automatic register_number_t merged = third_register(uop[j]);   // (the third source when it is a register)
      in_rob[j][0] = uop[j].source_a.valid && register_stays[uop[j].source_a.number];
      in_rob[j][1] = uop[j].source_b.valid && register_stays[uop[j].source_b.number];
      in_rob[j][2] = third ? register_stays[merged] : uop[j].reads_flags && flags_stay;
      source_tag[j][0] = register_tag[uop[j].source_a.number];
      source_tag[j][1] = register_tag[uop[j].source_b.number];
      source_tag[j][2] = third ? register_tag[merged] : flags_tag;
      woken[j][0] = register_kept[uop[j].source_a.number];
      woken[j][1] = register_kept[uop[j].source_b.number];
      woken[j][2] = third ? register_kept[merged] : flags_kept;
      // (this clock's wakeup compared with each source's own tag, so a grant, late, comes last)
      source_wake[0] = register_woken[uop[j].source_a.number] ? '0 : wakes(source_tag[j][0], wakeup);
      source_wake[1] = register_woken[uop[j].source_b.number] ? '0 : wakes(source_tag[j][1], wakeup);
      source_wake[2] = !third ? flags_wake
                     : register_woken[merged] ? '0 : wakes(source_tag[j][2], wakeup);
      for (int k = 0; k < 3; k++) woken_now[j][k] = source_wake[k].woken;
      woken_spec[j][0] = next_spec(source_wake[0], register_spec[uop[j].source_a.number]);
      woken_spec[j][1] = next_spec(source_wake[1], register_spec[uop[j].source_b.number]);
      woken_spec[j][2] = next_spec(source_wake[2], third ? register_spec[merged] : flags_spec);
      for (int k = 0; k < 3; k++) if (!in_rob[j][k]) woken_spec[j][k] = '0;   // (a value in the file is confirmed)
      // an older micro-op of this clock is the producer (the youngest such; not the first of a pair for the
      // second, which reads what the first read)
      for (int i = 0; i < j; i++)
        for (int k = 0; k < 3; k++)
          if (produces(uop[i], uop[j], k) && !(i == j - 1 && paired(uop[i]))) begin
            in_rob[j][k] = 1'b1;
            source_tag[j][k] = new_tag[i];
            woken[j][k] = 1'b0;
            woken_now[j][k] = 1'b0;
            woken_spec[j][k] = '0;
          end
    end

  always_ff @(posedge clk) begin
    if (reset || flush) begin
      register_in_rob <= '0;
      flags_in_rob <= 1'b0;
    end else begin
      for (int r = 0; r < REGISTERS; r++) begin
        register_woken[r] <= register_kept[r] || register_wake[r].woken;
        register_spec[r] <= next_spec(register_wake[r], register_spec[r]);
      end
      flags_woken <= flags_kept || flags_wake.woken;
      flags_spec <= next_spec(flags_wake, flags_spec);
      // (commits first: an allocation in the same clock names the newer value)
      register_in_rob <= register_stays;
      flags_in_rob <= flags_stay;
      for (int k = 0; k < WIDTH; k++) begin
        if (allocate[k] && uop[k].destination.valid) begin
          register_in_rob[uop[k].destination.number] <= 1'b1;
          register_woken[uop[k].destination.number] <= 1'b0;
          register_spec[uop[k].destination.number] <= '0;
          register_tag[uop[k].destination.number] <= new_tag[k];
        end
        if (allocate[k] && uop[k].writes_flags) begin
          flags_in_rob <= 1'b1;
          flags_woken <= 1'b0;
          flags_spec <= '0;
          flags_tag <= new_tag[k];
        end
      end
    end
  end
endmodule
