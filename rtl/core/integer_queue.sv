// integer_queue: the integer scheduler (spec §4; the loop measured in
// rtl/explore/explore_scheduler.sv). Holds renamed micro-ops until their
// sources are on their way, then issues them: port 0 its oldest ready one,
// port 1 its oldest ready one that only it may take, else its youngest
// (unless that is port 0's): the two picks side by side, not one after the
// other. Shifts and LEA are port 0's (the unit with the shifter), and
// RDTSC's read of the counter (so successive RDTSCs read it in program
// order: port 0 grants its oldest, and the read has no source), divides
// port 1's (the divider's); the others go where they are picked (a port
// given at the write left one port idle while the other had two ready: 8
// SCAS 12 clocks, the P6's 9). Up to WIDTH are written a clock, in program order,
// into the lowest free slots. A source is ready once its producer wakes it:
// a one-clock integer micro-op as it is granted (its consumer is granted
// the clock after it and executes the clock after it), a long one (multiply,
// check, divide) from its port three clocks before its write stage, the same
// distance (hpro_pkg's wakeup), a load early, from its address
// stage (hpro_pkg's wakeup): its consumer is granted two clocks before the
// load has its value, and takes it as it executes, from the load's result
// (the load port's write stage its finishing stage: hpro_pkg's PRODUCERS). Such a ready
// bit is speculative until the load's outcome is known, two clocks after its
// wakeup: a failure clears it, and a micro-op granted on it the clock before
// is cancelled in its read stage. So a micro-op granted on a bit of age 1
// stays in its slot a clock (held), freed when the load has its value, else
// waiting again. A bit takes a wakeup only while it is clear (a ROB tag is
// reused: a stale tag's wakeup must not touch a confirmed bit). A port's write stage takes one result a clock: a long wakeup on a port
// blocks its one-clock grants that clock (they would write with it), the
// divider's write six clocks ahead blocks port 1's multiplies and checks (each written its grant's sixth
// clock: hpro_pkg's writes_sixth), and a divide
// waits for the divider (busy, or a divide granted in the two clocks before
// it starts). Sources: a, b and the third (the flags, or the destination's
// register: hpro_pkg's reads_destination). Age is a matrix: older[i][j] when
// entry i was written before entry j.
module integer_queue
  import hpro_pkg::*;
#(
  parameter int ENTRIES = INTEGER_ENTRIES,
  parameter int WIDTH   = 3                    // micro-ops written a clock
) (
  input  logic                            clk,
  input  logic                            reset,
  input  logic                            flush,
  // the micro-ops written this clock (of the clock's renamed ones, in order: the others go to the other
  // queue), with their sources' producers
  input  logic [WIDTH-1:0]                write,
  input  uop_t [WIDTH-1:0]                write_uop,
  input  tag_t [WIDTH-1:0]                write_tag,
  input  logic [WIDTH-1:0][2:0]           write_in_rob,     // {flags, b, a}: the value will be read from the ROB
  input  logic [WIDTH-1:0][2:0]           write_waiting,    // the producer hasn't woken it before this clock
  input  logic [WIDTH-1:0][2:0]           write_woken_now,  // ... and does this clock
  input  spec_t [WIDTH-1:0][2:0]          write_woken_spec, // the ready bit's age next clock
  input  tag_t [WIDTH-1:0][2:0]           write_source,
  output logic                            room,             // WIDTH slots are free (a flop)
  // this clock's grants as the entries granted, with every entry's tag (they wake consumers); every
  // wakeup of this clock
  output logic [ENTRIES-1:0]              granted_entries,
  output logic [ENTRIES-1:0]              granted_speculative,   // ... on a ready bit of age 1
  output tag_t [ENTRIES-1:0]              entry_tag,
  output logic [ENTRIES-1:0]              entry_one_clock,  // ... and whether it wakes at its grant (else from its
                                                            // port: a long one)
  input  wakeup_t                         wakeup,
  input  logic                            load_failed,      // the load that woke two clocks ago is blocked
  input  logic [INTEGER_PORTS-1:0]        long_wake,        // each port's long wakeup this clock (the wakeup's:
                                                            // apart, as the grants are in it)
  input  logic                            divider_busy,     // port 1's divider: a divide under way, or its remainder
                                                            // not taken
  input  logic                            divider_writes_in_6,   // ... its quotient's write stage six clocks ahead
  // the micro-ops granted this clock: their sources (the ROB is read with them, for their read next clock)
  output tag_t [INTEGER_PORTS-1:0][2:0]   grant_source,
  // the micro-ops granted last clock, reading their operands now
  output logic [INTEGER_PORTS-1:0]        issue_valid,
  output uop_t [INTEGER_PORTS-1:0]        issue_uop,
  output tag_t [INTEGER_PORTS-1:0]        issue_tag,
  output logic [INTEGER_PORTS-1:0][2:0]   issue_in_rob,
  output tag_t [INTEGER_PORTS-1:0][2:0]   issue_source,
  output logic [INTEGER_PORTS-1:0]        issue_speculative // granted on a ready bit of age 1: cancelled at read
                                                            // by a failure (load_failed)
);
  localparam int WRITER = $clog2(WIDTH + 1);

  logic [ENTRIES-1:0]             either;         // may use either port
  function automatic logic reads_counter(input uop_t uop);   // RDTSC's first micro-op
    return uop.kind == KIND_SYSTEM && system_function_t'(uop.function_code) == SYSTEM_TSC_LOW;
  endfunction
  logic [ENTRIES-1:0]             port;           // ... else its port (two)
  tag_t                           tag [ENTRIES];
  logic [ENTRIES-1:0][2:0]        in_rob, ready;
  spec_t [ENTRIES-1:0][2:0]       spec;           // a ready bit's age while speculative
  logic [ENTRIES-1:0]             valid;          // waiting to be granted
  logic [ENTRIES-1:0]             held;           // granted last clock on a bit of age 1: its slot kept until its
                                                  // load's outcome (valid again if the load fails)
  logic [ENTRIES-1:0]             young;          // a source's bit has age 2 (from the ages: a flop for the select)
  logic [ENTRIES-1:0]             one_clock, sixth, divide;   // the micro-op's latency class (the remainder is
                                                             // one-clock)
  logic                           divide_granted, divide_starting;   // a divide granted last clock, the clock before
  tag_t                           source [ENTRIES][3];
  logic [ENTRIES-1:0][ENTRIES-1:0] older;


  // each source's wakeup this clock (only while its bit is clear), with the load's outcome: its ready bit
  // next clock, kept (unless the failure clears it) or woken, its age a clock older or the wakeup's
  wake_t [ENTRIES-1:0][2:0]       wake;
  logic [ENTRIES-1:0][2:0]        ready_next;
  spec_t [ENTRIES-1:0][2:0]       spec_next;
  logic                           failed;
  assign failed = load_failed;
  always_comb
    for (int i = 0; i < ENTRIES; i++) begin
      for (int k = 0; k < 3; k++) begin
        wake[i][k] = wakes(source[i][k], wakeup);
        if (ready[i][k]) wake[i][k] = '0;
      end
      for (int k = 0; k < 3; k++) begin
        ready_next[i][k] = kept(ready[i][k], spec[i][k], failed) || wake[i][k].woken;
        spec_next[i][k] = next_spec(wake[i][k], spec[i][k]);
      end
    end

  // select: the entries each port may grant (not one whose bit the failure clears, nor one whose write stage
  // another has on that port, nor a divide while the divider is taken); port 0 grants its oldest, port 1 its
  // oldest of its own (a divide), else its youngest, unless port 0 grants that one
  logic [ENTRIES-1:0]             request, speculative;
  logic                           divider_taken;
  assign divider_taken = divider_busy || divide_granted || divide_starting;
  logic [INTEGER_PORTS-1:0][ENTRIES-1:0]  asks, grant;
  logic [ENTRIES-1:0]             own, oldest_own, youngest;   // port 1's
  logic [INTEGER_PORTS-1:0]       granted;
  tag_t [INTEGER_PORTS-1:0]       granted_tag;
  always_comb begin
    for (int i = 0; i < ENTRIES; i++) begin
      speculative[i] = spec[i][0][0] || spec[i][1][0] || spec[i][2][0];
      request[i] = valid[i] && &ready[i] && !(failed && young[i]);
      for (int p = 0; p < INTEGER_PORTS; p++)
        asks[p][i] = request[i] && (either[i] || port[i] == 1'(p))
                  && !(one_clock[i] && long_wake[p] || sixth[i] && p == 1 && divider_writes_in_6
                       || divide[i] && divider_taken);
      own[i] = asks[1][i] && !either[i];
    end
    for (int i = 0; i < ENTRIES; i++) begin
      grant[0][i] = asks[0][i];
      oldest_own[i] = own[i];
      youngest[i] = asks[1][i];
      for (int j = 0; j < ENTRIES; j++)
        if (j != i) begin
          if (asks[0][j] && older[j][i]) grant[0][i] = 1'b0;
          if (own[j] && older[j][i]) oldest_own[i] = 1'b0;
          if (asks[1][j] && older[i][j]) youngest[i] = 1'b0;
        end
    end
    grant[1] = |own ? oldest_own : youngest & ~grant[0];
  end
  always_comb
    for (int p = 0; p < INTEGER_PORTS; p++) begin
      granted[p] = |grant[p];
      granted_tag[p] = '0;
      for (int i = 0; i < ENTRIES; i++) if (grant[p][i]) granted_tag[p] = tag[i];
    end
  always_comb
    for (int i = 0; i < ENTRIES; i++) begin
      granted_entries[i] = 1'b0;
      for (int p = 0; p < INTEGER_PORTS; p++) granted_entries[i] = granted_entries[i] || grant[p][i];
      granted_speculative[i] = speculative[i];
      entry_tag[i] = tag[i];
      entry_one_clock[i] = one_clock[i];
    end

  // the slots written: the lowest free ones, in order. Each free slot counts the free ones below it (at most
  // WIDTH): the write of that number lands there, if there is one (the counts side by side, not a chain of
  // choices, one a write)
  logic [ENTRIES-1:0]             written;
  logic [ENTRIES-1:0][WRITER-1:0] writer;          // ... by which write
  always_comb begin
    logic [ENTRIES-1:0] free;
    int                 below;
    free = ~(valid | held);
    for (int i = 0; i < ENTRIES; i++) begin
      below = 0;
      for (int j = 0; j < i; j++) below = below + int'(free[j]);   // (Quartus Lite has no $countones)
      writer[i] = WRITER'(below < WIDTH ? below : WIDTH);
      written[i] = free[i] && below < WIDTH && write[below < WIDTH ? below : 0];
    end
  end


  // next clock's room: WIDTH free after this clock's writes and frees. A slot is freed by a grant (not a
  // speculative one), or, held, a clock later by its load's success. The free count's compares are made
  // ahead (flops), the writes and the held slots choose among them for each count of grants, and the grants
  // (late) choose last
  logic [ENTRIES:0]       free_at_least;
  logic [INTEGER_PORTS:0] fits;                  // [n]: the room if n grants free their slots
  int                     free, needs, freed;
  always_comb begin
    free = 0;
    for (int i = 0; i < ENTRIES; i++) free = free + int'(!valid[i] && !held[i]);
    for (int n = 0; n <= ENTRIES; n++) free_at_least[n] = free >= n;
    needs = WIDTH;
    for (int k = 0; k < WIDTH; k++) needs = needs + int'(write[k]);
    for (int i = 0; i < ENTRIES; i++) needs = needs - int'(held[i] && !failed);
    for (int n = 0; n <= INTEGER_PORTS; n++) fits[n] = needs - n <= 0 || free_at_least[needs - n < 0 ? 0 : needs - n];
    freed = 0;
    for (int p = 0; p < INTEGER_PORTS; p++) freed = freed + int'(|(grant[p] & ~speculative));
  end

  always_comb
    for (int p = 0; p < INTEGER_PORTS; p++) begin
      grant_source[p] = '0;
      for (int i = 0; i < ENTRIES; i++)
        if (grant[p][i]) for (int k = 0; k < 3; k++) grant_source[p][k] = source[i][k];
    end

  // the micro-ops, in block RAM (multiport_ram): each write at its slot; each port's grant read into its issue
  // micro-op, next clock (a slot is written a clock before its micro-op can be granted)
  logic [WIDTH-1:0]                     writing;      // each write lands in a slot
  logic [WIDTH-1:0][$clog2(ENTRIES)-1:0] write_slot;
  logic [INTEGER_PORTS-1:0][$clog2(ENTRIES)-1:0] grant_slot;
  always_comb begin
    writing = '0;
    write_slot = '0;
    grant_slot = '0;
    for (int i = 0; i < ENTRIES; i++)
      if (written[i]) begin
        writing[writer[i]] = 1'b1;
        write_slot[writer[i]] = $clog2(ENTRIES)'(i);
      end
    for (int p = 0; p < INTEGER_PORTS; p++)
      for (int i = 0; i < ENTRIES; i++) if (grant[p][i]) grant_slot[p] = $clog2(ENTRIES)'(i);
  end
  multiport_ram #(.WORDS(ENTRIES), .WIDTH($bits(uop_t)), .WRITES(WIDTH), .READS(INTEGER_PORTS)) u_uops (
    .clk, .write(writing), .write_address(write_slot), .write_data(write_uop), .read_address(grant_slot),
    .read_data(issue_uop));

  always_ff @(posedge clk) begin
    room <= reset || flush || fits[freed];
    if (reset || flush) begin
      valid <= '0;
      held <= '0;
      issue_valid <= '0;
      divide_granted <= 1'b0;
      divide_starting <= 1'b0;
    end else begin
      for (int i = 0; i < ENTRIES; i++) begin
        ready[i] <= ready_next[i];
        spec[i] <= spec_next[i];
        young[i] <= spec_next[i][0][1] || spec_next[i][1][1] || spec_next[i][2][1];
        // a held micro-op: its slot freed by its load's success, else waiting again (the failure clears its bit)
        held[i] <= 1'b0;
        if (held[i] && failed) valid[i] <= 1'b1;
      end
      for (int p = 0; p < INTEGER_PORTS; p++) begin
        issue_valid[p] <= granted[p];
        issue_tag[p] <= granted_tag[p];
        for (int i = 0; i < ENTRIES; i++)
          if (grant[p][i]) begin
            valid[i] <= 1'b0;
            held[i] <= speculative[i];
            issue_speculative[p] <= speculative[i];
            issue_in_rob[p] <= in_rob[i];
            issue_source[p] <= grant_source[p];
          end
      end
      for (int i = 0; i < ENTRIES; i++)
        if (written[i]) begin
          automatic int k = int'(writer[i]);
          valid[i] <= 1'b1;
          either[i] <= write_uop[k].kind != KIND_SHIFT && write_uop[k].kind != KIND_LEA
                    && write_uop[k].kind != KIND_DIVIDE && !reads_counter(write_uop[k]);
          port[i] <= write_uop[k].kind == KIND_DIVIDE;
          one_clock[i] <= !long_latency(write_uop[k]);
          sixth[i] <= writes_sixth(write_uop[k]);
          divide[i] <= write_uop[k].kind == KIND_DIVIDE && !write_uop[k].function_code[DIVIDE_REMAINDER];
          tag[i] <= write_tag[k];
          in_rob[i] <= write_in_rob[k];
          for (int j = 0; j < 3; j++) begin
            source[i][j] <= write_source[k][j];
            ready[i][j] <= !write_waiting[k][j] || write_woken_now[k][j];
            spec[i][j] <= write_woken_spec[k][j];
          end
          young[i] <= write_woken_spec[k][0][1] || write_woken_spec[k][1][1] || write_woken_spec[k][2][1];
          // younger than every entry there, and than this clock's earlier writes; older than its later ones (a
          // slot's row and column are rewritten when it is)
          for (int j = 0; j < ENTRIES; j++) begin
            older[j][i] <= valid[j] || held[j] || (written[j] && writer[j] < writer[i]);
            older[i][j] <= written[j] && writer[i] < writer[j];
          end
        end
      divide_granted <= |(grant[1] & divide);
      divide_starting <= divide_granted;
    end
  end
endmodule
