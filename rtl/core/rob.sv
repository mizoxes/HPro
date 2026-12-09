// rob: the reorder buffer (spec §4): every micro-op from rename to
// retirement, in program order, with its result once it is done. Its
// entries also hold the results the architectural file doesn't have yet,
// read by tag: a tag is an entry number and the wrap bit it was given with,
// so it names its entry only while the entry is valid with that wrap bit.
// Up to WIDTH allocations and RETIRES retirements a clock; retirement stops
// after a branch found taken, which is retired as a redirect (no prediction
// yet).
module rob
  import hpro_pkg::*;
#(
  parameter int WIDTH   = 3,                  // allocations a clock
  parameter int RETIRES = 3,                  // retirements a clock
  parameter int PORTS   = 2,                  // execution ports: issue and completion reports
  parameter int READS   = 6                   // operand reads by tag (three a port)
) (
  input  logic                         clk,
  input  logic                         reset,
  input  logic                         flush,
  input  logic                         hold,          // no retirement this clock (a redirect is under way)
  // allocation (allocate[k] only with allocate[k - 1])
  input  logic [WIDTH-1:0]             allocate,
  input  register_t [WIDTH-1:0]        allocate_destination,
  input  logic [WIDTH-1:0]             allocate_writes_flags,
  input  logic [WIDTH-1:0][31:0]       allocate_eip,
  output tag_t [WIDTH-1:0]             new_tag,       // the tags the allocations take
  output logic                         room,          // WIDTH entries are free
  // issue: a granted micro-op wakes its consumers now, so a later rename sees its value as on its way
  input  logic [PORTS-1:0]             issued,
  input  tag_t [PORTS-1:0]             issued_tag,
  // completion
  input  logic [PORTS-1:0]             complete,
  input  tag_t [PORTS-1:0]             complete_tag,
  input  logic [PORTS-1:0][31:0]       complete_value,
  input  flags_t [PORTS-1:0]           complete_flags,
  input  logic [PORTS-1:0]             complete_redirect,       // a taken branch
  input  logic [PORTS-1:0][31:0]       complete_target,
  // rename asks whether producers have issued
  input  tag_t [WIDTH*3-1:0]           query_tag,
  output logic [WIDTH*3-1:0]           query_issued,
  // operand reads: a hit is the value in the ROB, else it is in the architectural file
  input  tag_t [READS-1:0]             read_tag,
  output logic [READS-1:0]             read_hit,
  output logic [READS-1:0][31:0]       read_value,
  output flags_t [READS-1:0]           read_flags,
  // retirement: the oldest entries, once done, in order
  output logic [RETIRES-1:0]           retire,
  output tag_t [RETIRES-1:0]           retire_tag,
  output register_t [RETIRES-1:0]      retire_destination,
  output logic [RETIRES-1:0]           retire_writes_flags,
  output logic [RETIRES-1:0][31:0]     retire_value,
  output flags_t [RETIRES-1:0]         retire_flags,
  output logic [RETIRES-1:0][31:0]     retire_eip,
  output logic [RETIRES-1:0]           retire_redirect,
  output logic [RETIRES-1:0][31:0]     retire_target
);
  logic [ROB_ENTRIES-1:0]       valid, wrap, done, woken, redirect, writes_flags;
  register_t                    destination [ROB_ENTRIES];
  logic [31:0]                  value [ROB_ENTRIES], eip [ROB_ENTRIES], target [ROB_ENTRIES];
  flags_t                       flags [ROB_ENTRIES];
  tag_t                         head, tail;   // positions with the wrap bit

  // an entry's number, and whether it holds a tag's micro-op
  function automatic logic [ROB_INDEX-1:0] entry(input tag_t t);
    entry = t[ROB_INDEX-1:0];
  endfunction
  function automatic logic holds(input tag_t t, input logic [ROB_ENTRIES-1:0] v, input logic [ROB_ENTRIES-1:0] w);
    holds = v[entry(t)] && w[entry(t)] == t[ROB_INDEX];
  endfunction

  tag_t used;
  assign used = tail - head;
  assign room = used <= tag_t'(ROB_ENTRIES - WIDTH);
  always_comb for (int k = 0; k < WIDTH; k++) new_tag[k] = tail + tag_t'(k);

  always_comb
    for (int q = 0; q < WIDTH * 3; q++) query_issued[q] = holds(query_tag[q], valid, wrap) && woken[entry(query_tag[q])];
  always_comb
    for (int r = 0; r < READS; r++) begin
      read_hit[r] = holds(read_tag[r], valid, wrap);
      read_value[r] = value[entry(read_tag[r])];
      read_flags[r] = flags[entry(read_tag[r])];
    end

  // retirement: each of the oldest entries in turn while they are done, none after a redirect
  logic [RETIRES-1:0][ROB_INDEX-1:0] oldest;
  always_comb begin
    logic going;
    going = !hold;
    for (int k = 0; k < RETIRES; k++) begin
      retire_tag[k] = head + tag_t'(k);
      oldest[k] = entry(retire_tag[k]);
      going = going && valid[oldest[k]] && done[oldest[k]];
      retire[k] = going;
      going = going && !redirect[oldest[k]];
      retire_destination[k] = destination[oldest[k]];
      retire_writes_flags[k] = writes_flags[oldest[k]];
      retire_value[k] = value[oldest[k]];
      retire_flags[k] = flags[oldest[k]];
      retire_eip[k] = eip[oldest[k]];
      retire_redirect[k] = redirect[oldest[k]];
      retire_target[k] = target[oldest[k]];
    end
  end
  // how many bits are set (of up to eight)
  function automatic tag_t count(input logic [7:0] bits);
    count = '0;
    for (int k = 0; k < 8; k++) count = count + tag_t'(bits[k]);
  endfunction

  // the entries written this clock
  logic [PORTS-1:0][ROB_INDEX-1:0] issuing, completing;
  logic [WIDTH-1:0][ROB_INDEX-1:0] allocating;
  always_comb begin
    for (int p = 0; p < PORTS; p++) begin
      issuing[p] = entry(issued_tag[p]);
      completing[p] = entry(complete_tag[p]);
    end
    for (int k = 0; k < WIDTH; k++) allocating[k] = entry(new_tag[k]);
  end

  always_ff @(posedge clk) begin
    if (reset || flush) begin
      valid <= '0;
      head <= '0;
      tail <= '0;
    end else begin
      for (int p = 0; p < PORTS; p++) begin
        if (issued[p]) woken[issuing[p]] <= 1'b1;
        if (complete[p]) begin
          done[completing[p]] <= 1'b1;
          value[completing[p]] <= complete_value[p];
          flags[completing[p]] <= complete_flags[p];
          redirect[completing[p]] <= complete_redirect[p];
          target[completing[p]] <= complete_target[p];
        end
      end
      for (int k = 0; k < RETIRES; k++)
        if (retire[k]) valid[oldest[k]] <= 1'b0;
      head <= head + count(8'(retire));
      for (int k = 0; k < WIDTH; k++)
        if (allocate[k]) begin
          valid[allocating[k]] <= 1'b1;
          wrap[allocating[k]] <= new_tag[k][ROB_INDEX];
          done[allocating[k]] <= 1'b0;
          woken[allocating[k]] <= 1'b0;
          destination[allocating[k]] <= allocate_destination[k];
          writes_flags[allocating[k]] <= allocate_writes_flags[k];
          eip[allocating[k]] <= allocate_eip[k];
        end
      tail <= tail + count(8'(allocate));
    end
  end
endmodule
