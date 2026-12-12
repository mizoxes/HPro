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
// and each one's instruction's length (a refetch's next instruction; for
// the predictor, a branch's fall-through), and each branch's kind and BTB
// note. The results, the fields given at allocation and the targets are kept in block
// RAM (multiport_ram), read a clock ahead: an operand's read with the tag
// given the clock before (its micro-op's grant), retirement's with the
// entries the next head names; a word written at that edge is taken from the
// writes, kept a clock (`passed`). The bits retirement's choice reads
// (valid, done, redirect) are flops.
// A store-address micro-op found writing a code line in flight (M4d2: its
// done says so) makes its instruction refetch: retirement stops after the
// instruction's last micro-op (`retire_refetch`), as after a redirect, and
// fetch starts again at the next instruction (core.sv).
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
  input  code_position_t [WIDTH-1:0]   allocate_code_tail,     // ... its tail in the code lines (front_state_t)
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
  input  logic [DONES-1:0]             done_writes_code,       // ... its store writes a code line in flight
  // operand reads, a clock ahead: a hit is the value in the ROB, else it is in the architectural file
  input  tag_t [READS-1:0]             read_tag,      // the tags read next clock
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
  output logic [RETIRES-1:0]           retire_refetch,         // an instruction's last, whose store wrote code
  output logic [RETIRES-1:0][31:0]     retire_target,
  output logic [RETIRES-1:0]           retire_fell_through,
  output logic [RETIRES-1:0]           retire_last,
  output logic [RETIRES-1:0]           retire_load,
  output logic [RETIRES-1:0]           retire_store,
  output branch_t [RETIRES-1:0]        retire_branch,
  output logic [RETIRES-1:0][3:0]      retire_length,
  output btb_note_t [RETIRES-1:0]      retire_btb,
  output code_position_t [RETIRES-1:0] retire_code_tail
);
  logic [ROB_ENTRIES-1:0]       valid, wrap, done, redirect, fell_through, writes_code;
  logic                         code_written;   // a micro-op retired of the instruction retiring wrote code
  logic                         code_written_next;
  tag_t                         head, tail;   // positions with the wrap bit
  tag_t                         head_next;    // ... head's next clock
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

  // the block RAMs: the results (the integer ports', then the load's) read by the operand reads, then by
  // retirement; the fields given at allocation, and the integer ports' targets, read by retirement
  typedef struct packed {
    logic [31:0] value;
    flags_t      flags;                       // (a load's: none, never read)
  } result_t;
  typedef struct packed {
    register_t   destination;
    logic        writes_flags, writes_decoded_flags, last, exits, load, store;
    logic [31:0] eip;
    branch_t     branch;
    logic [3:0]  length;
    btb_note_t   btb;
    code_position_t code_tail;
  } allocated_t;
  localparam int RESULT_READS = READS + RETIRES;
  logic [PORTS:0]                          result_write;
  logic [PORTS:0][ROB_INDEX-1:0]           result_entry;
  result_t [PORTS:0]                       result_written;
  logic [RESULT_READS-1:0][ROB_INDEX-1:0]  result_address;
  result_t [RESULT_READS-1:0]              result_read;
  logic [RETIRES-1:0][ROB_INDEX-1:0]       next_oldest;    // the entries next clock's head names
  allocated_t [WIDTH-1:0]                  allocated_written;
  allocated_t [RETIRES-1:0]                allocated_read;
  logic [RETIRES-1:0][31:0]                target_read;
  always_comb begin
    for (int p = 0; p < PORTS; p++) begin
      result_write[p] = complete[p];
      result_entry[p] = entry(complete_tag[p]);
      result_written[p].value = complete_value[p];
      result_written[p].flags = complete_flags[p];
    end
    result_write[PORTS] = load_complete;
    result_entry[PORTS] = entry(load_complete_tag);
    result_written[PORTS].value = load_complete_value;
    result_written[PORTS].flags = '0;
    for (int k = 0; k < RETIRES; k++) next_oldest[k] = entry(head_next + tag_t'(k));
    for (int r = 0; r < READS; r++) result_address[r] = entry(read_tag[r]);
    for (int k = 0; k < RETIRES; k++) result_address[READS + k] = next_oldest[k];
    for (int k = 0; k < WIDTH; k++) begin   // (field by field: Quartus takes no assignment pattern of variables)
      allocated_written[k].destination = allocate_destination[k];
      allocated_written[k].writes_flags = allocate_writes_flags[k];
      allocated_written[k].writes_decoded_flags = allocate_writes_decoded_flags[k];
      allocated_written[k].last = allocate_last[k];
      allocated_written[k].exits = allocate_exits[k];
      allocated_written[k].load = allocate_load[k];
      allocated_written[k].store = allocate_store[k];
      allocated_written[k].eip = allocate_eip[k];
      allocated_written[k].branch = allocate_branch[k];
      allocated_written[k].length = allocate_length[k];
      allocated_written[k].btb = allocate_btb[k];
      allocated_written[k].code_tail = allocate_code_tail[k];
    end
  end
  multiport_ram #(.WORDS(ROB_ENTRIES), .WIDTH($bits(result_t)), .WRITES(PORTS + 1), .READS(RESULT_READS)) u_results (
    .clk, .write(result_write), .write_address(result_entry), .write_data(result_written),
    .read_address(result_address), .read_data(result_read));
  multiport_ram #(.WORDS(ROB_ENTRIES), .WIDTH($bits(allocated_t)), .WRITES(WIDTH), .READS(RETIRES)) u_allocated (
    .clk, .write(allocate), .write_address(allocating), .write_data(allocated_written),
    .read_address(next_oldest), .read_data(allocated_read));
  multiport_ram #(.WORDS(ROB_ENTRIES), .WIDTH(32), .WRITES(PORTS), .READS(RETIRES)) u_targets (
    .clk, .write(complete), .write_address(result_entry[PORTS-1:0]), .write_data(complete_target),
    .read_address(next_oldest), .read_data(target_read));
  // last clock's result writes, which the reads of their entries now missed
  logic [PORTS:0]                passed;
  logic [PORTS:0][ROB_INDEX-1:0] passed_entry;
  result_t [PORTS:0]             passed_result;
  logic [PORTS-1:0][31:0]        passed_target;
  always_ff @(posedge clk) begin
    passed <= reset ? '0 : result_write;
    passed_entry <= result_entry;
    passed_result <= result_written;
    passed_target <= complete_target;
  end
  function automatic result_t result_of(input result_t read, input logic [ROB_INDEX-1:0] e);
    result_of = read;
    for (int w = 0; w <= PORTS; w++) if (passed[w] && passed_entry[w] == e) result_of = passed_result[w];
  endfunction
  function automatic logic [31:0] target_of(input logic [31:0] read, input logic [ROB_INDEX-1:0] e);
    target_of = read;
    for (int w = 0; w < PORTS; w++) if (passed[w] && passed_entry[w] == e) target_of = passed_target[w];
  endfunction

  // operand reads: the tags given last clock
  tag_t [READS-1:0] reading;
  always_ff @(posedge clk) reading <= read_tag;
  always_comb
    for (int r = 0; r < READS; r++) begin
      automatic result_t result = result_of(result_read[r], entry(reading[r]));
      read_hit[r] = holds(reading[r], valid, wrap);
      read_value[r] = result.value;
      read_flags[r] = result.flags;
    end

  // retirement: each of the oldest entries in turn while they are done, none after a redirect or a refetch
  logic [RETIRES-1:0][ROB_INDEX-1:0] oldest;
  always_comb begin
    logic going, written;
    going = !hold;
    written = code_written;
    code_written_next = code_written;
    for (int k = 0; k < RETIRES; k++) begin
      automatic result_t result;
      retire_tag[k] = head + tag_t'(k);
      oldest[k] = entry(retire_tag[k]);
      result = result_of(result_read[READS + k], oldest[k]);
      going = going && valid[oldest[k]] && done[oldest[k]];
      retire[k] = going;
      retire_last[k] = allocated_read[k].last || redirect[oldest[k]] && allocated_read[k].exits;
      written = written || writes_code[oldest[k]];
      retire_refetch[k] = written && retire_last[k];
      if (retire_last[k]) written = 1'b0;
      if (going) code_written_next = written;
      going = going && !redirect[oldest[k]] && !retire_refetch[k];
      retire_destination[k] = allocated_read[k].destination;
      retire_writes_flags[k] = allocated_read[k].writes_flags;
      retire_writes_decoded_flags[k] = allocated_read[k].writes_decoded_flags;
      retire_value[k] = result.value;
      retire_flags[k] = result.flags;
      retire_eip[k] = allocated_read[k].eip;
      retire_redirect[k] = redirect[oldest[k]];
      retire_target[k] = target_of(target_read[k], oldest[k]);
      retire_fell_through[k] = fell_through[oldest[k]];
      retire_load[k] = allocated_read[k].load;
      retire_store[k] = allocated_read[k].store;
      retire_branch[k] = allocated_read[k].branch;
      retire_length[k] = allocated_read[k].length;
      retire_btb[k] = allocated_read[k].btb;
      retire_code_tail[k] = allocated_read[k].code_tail;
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

  // (an entry retires no sooner than three clocks after its allocation: the fields given then are in the RAM)
  assign head_next = reset || flush ? '0 : head + count(8'(retire));

  always_ff @(posedge clk) begin
    room <= reset || flush || used_at_most[room_limit];
    code_written <= !(reset || flush) && code_written_next;
    if (reset || flush) begin
      valid <= '0;
      head <= '0;
      tail <= '0;
      released <= '0;
    end else begin
      for (int p = 0; p < PORTS; p++) begin
        if (complete[p]) begin
          done[completing[p]] <= 1'b1;
          redirect[completing[p]] <= complete_redirect[p];
          fell_through[completing[p]] <= complete_fell_through[p];
        end
      end
      if (load_complete) done[loading] <= 1'b1;
      for (int p = 0; p < DONES; p++)
        if (done_complete[p]) begin
          done[finishing[p]] <= 1'b1;
          writes_code[finishing[p]] <= done_writes_code[p];
        end
      for (int k = 0; k < RETIRES; k++)
        if (released[k]) valid[released_entry[k]] <= 1'b0;
      released <= retire;
      released_entry <= oldest;
      head <= head_next;
      for (int k = 0; k < WIDTH; k++)
        if (allocate[k]) begin
          valid[allocating[k]] <= 1'b1;
          wrap[allocating[k]] <= new_tag[k][ROB_INDEX];
          done[allocating[k]] <= 1'b0;
          redirect[allocating[k]] <= 1'b0;
          writes_code[allocating[k]] <= 1'b0;
        end
      tail <= tail + count(8'(allocate));
    end
  end
endmodule
