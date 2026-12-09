// rob: the reorder buffer (spec §4): every micro-op from rename to
// retirement, in program order, with its result once it is done. Its
// entries also hold the results the architectural file doesn't have yet,
// read by tag (a tag names its entry only while the entry holds the micro-op
// it was given to). Milestone M1: one allocation and one retirement a clock;
// a branch found taken is retired as a redirect (no prediction yet).
module rob
  import hpro_pkg::*;
#(
  parameter int PORTS = 2,                    // execution ports: issue and completion reports
  parameter int READS = 6                     // operand reads by tag (three a port)
) (
  input  logic                  clk,
  input  logic                  reset,
  input  logic                  flush,
  input  logic                  hold,          // no retirement this clock (a redirect is under way)
  // allocation
  input  logic                  allocate,
  input  register_t             allocate_destination,
  input  logic                  allocate_writes_flags,
  input  logic [31:0]           allocate_eip,
  output tag_t                  tail_tag,      // the tag the next allocation takes
  output logic                  full,
  // issue: a granted micro-op wakes its consumers now, so a later rename sees its value as on its way
  input  logic [PORTS-1:0]      issued,
  input  tag_t [PORTS-1:0]      issued_tag,
  // completion
  input  logic [PORTS-1:0]      complete,
  input  tag_t [PORTS-1:0]      complete_tag,
  input  logic [PORTS-1:0][31:0] complete_value,
  input  flags_t [PORTS-1:0]    complete_flags,
  input  logic [PORTS-1:0]      complete_redirect,       // a taken branch
  input  logic [PORTS-1:0][31:0] complete_target,
  // rename asks whether a producer has issued
  input  tag_t [2:0]            query_tag,
  output logic [2:0]            query_issued,
  // operand reads: a hit is the value in the ROB, else it is in the architectural file
  input  tag_t [READS-1:0]      read_tag,
  output logic [READS-1:0]      read_hit,
  output logic [READS-1:0][31:0] read_value,
  output flags_t [READS-1:0]    read_flags,
  // retirement (the head, once done)
  output logic                  retire,
  output tag_t                  retire_tag,
  output register_t             retire_destination,
  output logic                  retire_writes_flags,
  output logic [31:0]           retire_value,
  output flags_t                retire_flags,
  output logic [31:0]           retire_eip,
  output logic                  retire_redirect,
  output logic [31:0]           retire_target
);
  logic [ROB_ENTRIES-1:0]       valid, done, woken, redirect;
  tag_t                         tag [ROB_ENTRIES];
  register_t                    destination [ROB_ENTRIES];
  logic [ROB_ENTRIES-1:0]       writes_flags;
  logic [31:0]                  value [ROB_ENTRIES], eip [ROB_ENTRIES], target [ROB_ENTRIES];
  flags_t                       flags [ROB_ENTRIES];
  tag_t                         head, tail;   // positions with the wrap bit: equal low bits and unequal wrap is full

  assign tail_tag = tail;
  assign full = head[ROB_INDEX-1:0] == tail[ROB_INDEX-1:0] && head[ROB_INDEX] != tail[ROB_INDEX];

  // an entry holds a tag's micro-op while it is valid with that tag
  function automatic logic holds(input tag_t t, input logic [ROB_ENTRIES-1:0] v, input tag_t tags [ROB_ENTRIES]);
    holds = v[t[ROB_INDEX-1:0]] && tags[t[ROB_INDEX-1:0]] == t;
  endfunction

  always_comb
    for (int q = 0; q < 3; q++) query_issued[q] = holds(query_tag[q], valid, tag) && woken[query_tag[q][ROB_INDEX-1:0]];
  always_comb
    for (int r = 0; r < READS; r++) begin
      read_hit[r] = holds(read_tag[r], valid, tag);
      read_value[r] = value[read_tag[r][ROB_INDEX-1:0]];
      read_flags[r] = flags[read_tag[r][ROB_INDEX-1:0]];
    end

  logic [ROB_INDEX-1:0] h;
  assign h = head[ROB_INDEX-1:0];
  assign retire = valid[h] && done[h] && !hold;
  assign retire_tag = head;
  assign retire_destination = destination[h];
  assign retire_writes_flags = writes_flags[h];
  assign retire_value = value[h];
  assign retire_flags = flags[h];
  assign retire_eip = eip[h];
  assign retire_redirect = redirect[h];
  assign retire_target = target[h];

  always_ff @(posedge clk) begin
    if (reset || flush) begin
      valid <= '0;
      head <= '0;
      tail <= '0;
    end else begin
      for (int p = 0; p < PORTS; p++) begin
        if (issued[p]) woken[issued_tag[p][ROB_INDEX-1:0]] <= 1'b1;
        if (complete[p]) begin
          done[complete_tag[p][ROB_INDEX-1:0]] <= 1'b1;
          value[complete_tag[p][ROB_INDEX-1:0]] <= complete_value[p];
          flags[complete_tag[p][ROB_INDEX-1:0]] <= complete_flags[p];
          redirect[complete_tag[p][ROB_INDEX-1:0]] <= complete_redirect[p];
          target[complete_tag[p][ROB_INDEX-1:0]] <= complete_target[p];
        end
      end
      if (retire) begin
        valid[h] <= 1'b0;
        head <= head + 1'b1;
      end
      if (allocate) begin
        valid[tail[ROB_INDEX-1:0]] <= 1'b1;
        done[tail[ROB_INDEX-1:0]] <= 1'b0;
        woken[tail[ROB_INDEX-1:0]] <= 1'b0;
        tag[tail[ROB_INDEX-1:0]] <= tail;
        destination[tail[ROB_INDEX-1:0]] <= allocate_destination;
        writes_flags[tail[ROB_INDEX-1:0]] <= allocate_writes_flags;
        eip[tail[ROB_INDEX-1:0]] <= allocate_eip;
        tail <= tail + 1'b1;
      end
    end
  end
endmodule
