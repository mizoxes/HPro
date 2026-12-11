// rob: the reorder buffer (spec §4): every micro-op from rename to
// retirement, in program order, with its result once it is done. Its
// entries also hold the results the architectural file doesn't have yet,
// read by tag: a tag is an entry number and the wrap bit it was given with,
// so it names its entry only while the entry is valid with that wrap bit.
// Up to WIDTH allocations and RETIRES retirements a clock; retirement stops
// after a redirect (a branch that went where fetch didn't, a POPF that
// changes DF or ID, a string batch predicted wrong). The architectural file takes a retirement's result the
// clock after it, so the entry stays valid (readable) that clock too,
// though the head has moved past it. Completions come from the integer
// ports (a value, flags, and a redirect with its target, and whether a
// relative branch fell through), the load port (a value), and the
// store address and store data ports (done alone). Retirement says which
// retiring micro-ops are loads (their load queue entries are freed), store
// data (their stores are committed), and write DF, and which end their
// instructions (the last, or one marked `exits` that redirects: a REPE's
// exit; a REP's check that redirects to the instruction itself ends none),
// and, for the predictor, each branch's kind, length and BTB note.
module rob
  import hpro_pkg::*;
#(
  parameter int WIDTH   = 3,                  // allocations a clock
  parameter int RETIRES = 3,                  // retirements a clock
  parameter int PORTS   = 2,                  // integer ports reporting completions
  parameter int DONES   = 2,                  // ports reporting completions without a result
  parameter int READS   = 6                   // operand reads by tag
) (
  input  logic                         clk,
  input  logic                         reset,
  input  logic                         flush,
  input  logic                         hold,          // no retirement this clock (a redirect is under way)
  // allocation (allocate[k] only with allocate[k - 1])
  input  logic [WIDTH-1:0]             allocate,
  input  register_t [WIDTH-1:0]        allocate_destination,
  input  logic [WIDTH-1:0]             allocate_writes_flags,
  input  logic [WIDTH-1:0]             allocate_writes_decoded_flags,   // DF and ID from the value (CLD, STD, POPF)
  input  logic [WIDTH-1:0][31:0]       allocate_eip,
  input  logic [WIDTH-1:0]             allocate_last,          // the instruction's last micro-op
  input  logic [WIDTH-1:0]             allocate_exits,         // ... or its last when it redirects (uop_t)
  input  logic [WIDTH-1:0]             allocate_load,
  input  logic [WIDTH-1:0]             allocate_store,         // a store's data
  input  branch_t [WIDTH-1:0]          allocate_branch,        // an instruction's branch (uop_t)
  input  logic [WIDTH-1:0][3:0]        allocate_length,        // ... its instruction's length
  input  btb_note_t [WIDTH-1:0]        allocate_btb,           // ... the BTB's entry as fetch found it
  output tag_t [WIDTH-1:0]             new_tag,       // the tags the allocations take
  output logic                         room,          // WIDTH entries are free (a flop)
  // completion
  input  logic [PORTS-1:0]             complete,
  input  tag_t [PORTS-1:0]             complete_tag,
  input  logic [PORTS-1:0][31:0]       complete_value,
  input  flags_t [PORTS-1:0]           complete_flags,
  input  logic [PORTS-1:0]             complete_redirect,       // a redirect: a jump taken, a POPF changing DF or ID
  input  logic [PORTS-1:0][31:0]       complete_target,
  input  logic [PORTS-1:0]             complete_fell_through,   // ... a relative branch not taken: the target its
                                                                // taken one
  input  logic                         load_complete,
  input  tag_t                         load_complete_tag,
  input  logic [31:0]                  load_complete_value,
  input  logic [DONES-1:0]             done_complete,
  input  tag_t [DONES-1:0]             done_complete_tag,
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
  output logic [RETIRES-1:0]           retire_writes_decoded_flags,
  output logic [RETIRES-1:0][31:0]     retire_value,
  output flags_t [RETIRES-1:0]         retire_flags,
  output logic [RETIRES-1:0][31:0]     retire_eip,
  output logic [RETIRES-1:0]           retire_redirect,
  output logic [RETIRES-1:0][31:0]     retire_target,
  output logic [RETIRES-1:0]           retire_fell_through,
  output logic [RETIRES-1:0]           retire_last,
  output logic [RETIRES-1:0]           retire_load,
  output logic [RETIRES-1:0]           retire_store,
  output branch_t [RETIRES-1:0]        retire_branch,
  output logic [RETIRES-1:0][3:0]      retire_length,
  output btb_note_t [RETIRES-1:0]      retire_btb
);
  logic [ROB_ENTRIES-1:0]       valid, wrap, done, redirect, fell_through, writes_flags, writes_decoded_flags, last, exits,
                                load, store;
  register_t                    destination [ROB_ENTRIES];
  logic [31:0]                  value [ROB_ENTRIES], eip [ROB_ENTRIES], target [ROB_ENTRIES];
  flags_t                       flags [ROB_ENTRIES];
  branch_t                      branch [ROB_ENTRIES];
  logic [3:0]                   length [ROB_ENTRIES];
  btb_note_t                    btb [ROB_ENTRIES];
  tag_t                         head, tail;   // positions with the wrap bit
  logic [RETIRES-1:0]           released;     // last clock's retirements, cleared now
  logic [RETIRES-1:0][ROB_INDEX-1:0] released_entry;

  // an entry's number, and whether it holds a tag's micro-op
  function automatic logic [ROB_INDEX-1:0] entry(input tag_t t);
    entry = t[ROB_INDEX-1:0];
  endfunction
  function automatic logic holds(input tag_t t, input logic [ROB_ENTRIES-1:0] v, input logic [ROB_ENTRIES-1:0] w);
    holds = v[entry(t)] && w[entry(t)] == t[ROB_INDEX];
  endfunction

  always_comb for (int k = 0; k < WIDTH; k++) new_tag[k] = tail + tag_t'(k);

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
      retire_writes_decoded_flags[k] = writes_decoded_flags[oldest[k]];
      retire_value[k] = value[oldest[k]];
      retire_flags[k] = flags[oldest[k]];
      retire_eip[k] = eip[oldest[k]];
      retire_redirect[k] = redirect[oldest[k]];
      retire_target[k] = target[oldest[k]];
      retire_fell_through[k] = fell_through[oldest[k]];
      retire_last[k] = last[oldest[k]] || redirect[oldest[k]] && exits[oldest[k]];
      retire_load[k] = load[oldest[k]];
      retire_store[k] = store[oldest[k]];
      retire_branch[k] = branch[oldest[k]];
      retire_length[k] = length[oldest[k]];
      retire_btb[k] = btb[oldest[k]];
    end
  end
  // how many bits are set (of up to eight)
  function automatic tag_t count(input logic [7:0] bits);
    count = '0;
    for (int k = 0; k < 8; k++) count = count + tag_t'(bits[k]);
  endfunction

  // the entries written this clock
  logic [PORTS-1:0][ROB_INDEX-1:0] completing;
  logic [DONES-1:0][ROB_INDEX-1:0] finishing;
  logic [ROB_INDEX-1:0]            loading;
  logic [WIDTH-1:0][ROB_INDEX-1:0] allocating;
  always_comb begin
    for (int p = 0; p < PORTS; p++) completing[p] = entry(complete_tag[p]);
    for (int p = 0; p < DONES; p++) finishing[p] = entry(done_complete_tag[p]);
    loading = entry(load_complete_tag);
    for (int k = 0; k < WIDTH; k++) allocating[k] = entry(new_tag[k]);
  end

  // next clock's room: WIDTH free after this clock's allocations and retirements, from compares of the
  // entries in use made ahead (flops) and chosen by those counts (late)
  logic [ROB_ENTRIES:0] used_at_most;
  int                   room_limit;
  always_comb begin
    for (int n = 0; n <= ROB_ENTRIES; n++) used_at_most[n] = tag_t'(tail - head) <= tag_t'(n);
    room_limit = ROB_ENTRIES - WIDTH;
    for (int k = 0; k < WIDTH; k++) room_limit = room_limit - int'(allocate[k]);
    for (int k = 0; k < RETIRES; k++) room_limit = room_limit + int'(retire[k]);
  end

  always_ff @(posedge clk) begin
    room <= reset || flush || used_at_most[room_limit];
    if (reset || flush) begin
      valid <= '0;
      head <= '0;
      tail <= '0;
      released <= '0;
    end else begin
      for (int p = 0; p < PORTS; p++) begin
        if (complete[p]) begin
          done[completing[p]] <= 1'b1;
          value[completing[p]] <= complete_value[p];
          flags[completing[p]] <= complete_flags[p];
          redirect[completing[p]] <= complete_redirect[p];
          target[completing[p]] <= complete_target[p];
          fell_through[completing[p]] <= complete_fell_through[p];
        end
      end
      if (load_complete) begin
        done[loading] <= 1'b1;
        value[loading] <= load_complete_value;
      end
      for (int p = 0; p < DONES; p++) if (done_complete[p]) done[finishing[p]] <= 1'b1;
      for (int k = 0; k < RETIRES; k++)
        if (released[k]) valid[released_entry[k]] <= 1'b0;
      released <= retire;
      released_entry <= oldest;
      head <= head + count(8'(retire));
      for (int k = 0; k < WIDTH; k++)
        if (allocate[k]) begin
          valid[allocating[k]] <= 1'b1;
          wrap[allocating[k]] <= new_tag[k][ROB_INDEX];
          done[allocating[k]] <= 1'b0;
          destination[allocating[k]] <= allocate_destination[k];
          writes_flags[allocating[k]] <= allocate_writes_flags[k];
          writes_decoded_flags[allocating[k]] <= allocate_writes_decoded_flags[k];
          eip[allocating[k]] <= allocate_eip[k];
          last[allocating[k]] <= allocate_last[k];
          exits[allocating[k]] <= allocate_exits[k];
          load[allocating[k]] <= allocate_load[k];
          store[allocating[k]] <= allocate_store[k];
          branch[allocating[k]] <= allocate_branch[k];
          length[allocating[k]] <= allocate_length[k];
          btb[allocating[k]] <= allocate_btb[k];
          redirect[allocating[k]] <= 1'b0;
        end
      tail <= tail + count(8'(allocate));
    end
  end
endmodule
