// integer_queue: the integer scheduler (spec §4; the loop measured in
// rtl/explore/explore_scheduler.sv). Holds renamed micro-ops until their
// sources are on their way, then issues each port's oldest ready one. A
// micro-op is given its port when it is written: shifts and LEA to port 0
// (the unit with the shifter), divides to port 1 (the divider's), the
// others alternately. Up to WIDTH are written a clock, in program order,
// into the lowest free slots. A source is ready once its producer wakes it:
// a one-clock integer micro-op as it is granted (its consumer is granted
// the clock after it and executes the clock after it), a long one (multiply,
// divide) from its port three clocks before its write stage, the same
// distance (hpro_pkg's wakeup), a load early, from its address
// stage (hpro_pkg's wakeup): its consumer is granted two clocks before the
// load has its value, and reads it from the load's write stage. Such a ready
// bit is speculative until the load's outcome is known, two clocks after its
// wakeup: a failure clears it, and a micro-op granted on it the clock before
// is cancelled in its read stage. So a micro-op granted on a bit of age 1
// stays in its slot a clock (held), freed when the load has its value, else
// waiting again. A bit takes a wakeup only while it is clear (a ROB tag is
// reused: a stale tag's wakeup must not touch a confirmed bit). The
// exception to the timing is a shift's count register: execute takes the
// count as read, not from the bypass, so that source wakes a clock later.
// A port's write stage takes one result a clock: a long wakeup on a port
// blocks its one-clock grants that clock (they would write with it), the
// divider's write six clocks ahead blocks port 1's multiplies, and a divide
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

  logic [ENTRIES-1:0]             port;           // (two ports)
  uop_t                           uop [ENTRIES];
  tag_t                           tag [ENTRIES];
  logic [ENTRIES-1:0][2:0]        in_rob, ready;
  spec_t [ENTRIES-1:0][2:0]       spec;           // a ready bit's age while speculative
  logic [ENTRIES-1:0]             valid;          // waiting to be granted
  logic [ENTRIES-1:0]             held;           // granted last clock on a bit of age 1: its slot kept until its
                                                  // load's outcome (valid again if the load fails)
  logic [ENTRIES-1:0]             young;          // a source's bit has age 2 (from the ages: a flop for the select)
  logic [ENTRIES-1:0]             one_clock, multiply, divide;   // the micro-op's latency class (the remainder is
                                                                 // one-clock)
  logic                           divide_granted, divide_starting;   // a divide granted last clock, the clock before
  logic [ENTRIES-1:0]             late;           // source b is a shift's count: it wakes a clock later
  logic [ENTRIES-1:0]             soon;           // ... and its producer woke it last clock
  spec_t [ENTRIES-1:0]            soon_spec;      // ... that wakeup's age
  tag_t                           source [ENTRIES][3];
  logic [ENTRIES-1:0][ENTRIES-1:0] older;
  logic                           alternate;      // the port the next micro-op that may use either takes


  // each source's wakeup this clock (only while its bit is clear), with the load's outcome: its ready bit
  // next clock, kept (unless the failure clears it) or woken, its age a clock older or the wakeup's; a
  // shift's count woken into soon, ready a clock later
  wake_t [ENTRIES-1:0][2:0]       wake;
  logic [ENTRIES-1:0]             soon_kept;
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
      soon_kept[i] = kept(soon[i], soon_spec[i], failed);
      for (int k = 0; k < 3; k++)
        if (k == 1 && late[i]) begin
          ready_next[i][1] = kept(ready[i][1], spec[i][1], failed) || soon_kept[i];
          spec_next[i][1] = soon_kept[i] ? aged(soon_spec[i]) : aged(spec[i][1]);
        end else begin
          ready_next[i][k] = kept(ready[i][k], spec[i][k], failed) || wake[i][k].woken;
          spec_next[i][k] = next_spec(wake[i][k], spec[i][k]);
        end
    end

  // select: each port grants its oldest requesting entry (not one whose bit the failure clears, nor one whose
  // write stage another has, nor a divide while the divider is taken)
  logic [ENTRIES-1:0]             request, speculative, blocked;
  logic                           divider_taken;
  assign divider_taken = divider_busy || divide_granted || divide_starting;
  logic [INTEGER_PORTS-1:0][ENTRIES-1:0]  grant;
  logic [INTEGER_PORTS-1:0]       granted;
  tag_t [INTEGER_PORTS-1:0]       granted_tag;
  always_comb begin
    for (int i = 0; i < ENTRIES; i++) begin
      speculative[i] = spec[i][0][0] || spec[i][1][0] || spec[i][2][0];
      blocked[i] = one_clock[i] && long_wake[port[i]] || multiply[i] && port[i] && divider_writes_in_6
                || divide[i] && divider_taken;
      request[i] = valid[i] && &ready[i] && !(failed && young[i]) && !blocked[i];
    end
    for (int p = 0; p < INTEGER_PORTS; p++)
      for (int i = 0; i < ENTRIES; i++) begin
        grant[p][i] = request[i] && port[i] == 1'(p);
        for (int j = 0; j < ENTRIES; j++)
          if (j != i && request[j] && port[j] == 1'(p) && older[j][i]) grant[p][i] = 1'b0;
      end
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

  // the ports: alternating among the writes that may use either
  logic [WIDTH-1:0] either_port, write_port;
  logic             next_alternate;
  always_comb begin
    logic turn;
    turn = alternate;
    for (int k = 0; k < WIDTH; k++) begin
      either_port[k] = write_uop[k].kind != KIND_SHIFT && write_uop[k].kind != KIND_LEA
                    && write_uop[k].kind != KIND_DIVIDE;
      write_port[k] = either_port[k] ? turn : write_uop[k].kind == KIND_DIVIDE;
      if (write[k] && either_port[k]) turn = !turn;
    end
    next_alternate = turn;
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

  always_ff @(posedge clk) begin
    room <= reset || flush || fits[freed];
    if (reset || flush) begin
      valid <= '0;
      held <= '0;
      issue_valid <= '0;
      alternate <= 1'b0;
      divide_granted <= 1'b0;
      divide_starting <= 1'b0;
    end else begin
      for (int i = 0; i < ENTRIES; i++) begin
        ready[i] <= ready_next[i];
        spec[i] <= spec_next[i];
        young[i] <= spec_next[i][0][1] || spec_next[i][1][1] || spec_next[i][2][1];
        soon[i] <= late[i] && wake[i][1].woken;
        soon_spec[i] <= wake[i][1].spec;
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
            issue_uop[p] <= uop[i];
            issue_in_rob[p] <= in_rob[i];
            for (int k = 0; k < 3; k++) issue_source[p][k] <= source[i][k];
          end
      end
      for (int i = 0; i < ENTRIES; i++)
        if (written[i]) begin
          automatic int k = int'(writer[i]);
          valid[i] <= 1'b1;
          port[i] <= write_port[k];
          uop[i] <= write_uop[k];
          one_clock[i] <= !long_latency(write_uop[k]);
          multiply[i] <= write_uop[k].kind == KIND_MULTIPLY;
          divide[i] <= write_uop[k].kind == KIND_DIVIDE && !write_uop[k].function_code[DIVIDE_REMAINDER];
          tag[i] <= write_tag[k];
          in_rob[i] <= write_in_rob[k];
          late[i] <= write_uop[k].kind == KIND_SHIFT && !write_uop[k].use_immediate;
          soon[i] <= 1'b0;
          for (int j = 0; j < 3; j++) begin
            source[i][j] <= write_source[k][j];
            ready[i][j] <= !write_waiting[k][j] || write_woken_now[k][j];
            spec[i][j] <= write_woken_spec[k][j];
          end
          young[i] <= write_woken_spec[k][0][1] || write_woken_spec[k][1][1] || write_woken_spec[k][2][1];
          if (write_uop[k].kind == KIND_SHIFT && !write_uop[k].use_immediate && write_waiting[k][1]) begin
            ready[i][1] <= 1'b0;
            spec[i][1] <= '0;
            young[i] <= write_woken_spec[k][0][1] || write_woken_spec[k][2][1];
            soon[i] <= write_woken_now[k][1];
            soon_spec[i] <= write_woken_spec[k][1];
          end
          // younger than every entry there, and than this clock's earlier writes; older than its later ones (a
          // slot's row and column are rewritten when it is)
          for (int j = 0; j < ENTRIES; j++) begin
            older[j][i] <= valid[j] || held[j] || (written[j] && writer[j] < writer[i]);
            older[i][j] <= written[j] && writer[i] < writer[j];
          end
        end
      alternate <= next_alternate;
      divide_granted <= |(grant[1] & divide);
      divide_starting <= divide_granted;
    end
  end
endmodule
