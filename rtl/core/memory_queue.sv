// memory_queue: the memory scheduler (spec §4): holds renamed loads, store
// addresses and store data until their sources are on their way, then
// issues each port's oldest ready one: port 0 loads, port 1 store
// addresses, port 2 store data. Sources: a and b (an address's base and
// index; the store data's register in b), and c, a narrow load's
// destination (the register its bytes merge into: hpro_pkg's merges, in
// rename's third slot). A source is ready once its
// producer wakes it, as in the integer queue, speculatively too: a micro-op
// granted on a ready bit of age 1 is held a clock and cancelled in its
// port's read stage by its load's failure. A load also waits until every
// older store's address is known (spec §4: no load passes a store whose
// address is unknown): the stores older than it are those before its store
// position, and the store queue says, by position, whether every store
// before it has its address. Up to WIDTH are written a clock, in program order, into the
// lowest free slots. Age is a matrix: older[i][j] when entry i was written
// before entry j.
module memory_queue
  import hpro_pkg::*;
#(
  parameter int ENTRIES = 8,
  parameter int WIDTH   = 3                    // micro-ops written a clock
) (
  input  logic                         clk,
  input  logic                         reset,
  input  logic                         flush,
  // the micro-ops written this clock (of the clock's renamed ones, in order: the others go to the other
  // queue), with their sources' producers
  input  logic [WIDTH-1:0]             write,
  input  uop_t [WIDTH-1:0]             write_uop,
  input  tag_t [WIDTH-1:0]             write_tag,
  input  logic [WIDTH-1:0][2:0]        write_in_rob,      // {c, b, a}: the value will be read from the ROB
  input  logic [WIDTH-1:0][2:0]        write_waiting,     // the producer hasn't woken it before this clock
  input  logic [WIDTH-1:0][2:0]        write_woken_now,   // ... and does this clock
  input  spec_t [WIDTH-1:0][2:0]       write_woken_spec,  // the ready bit's age next clock
  input  tag_t [WIDTH-1:0][2:0]        write_source,
  input  store_position_t [WIDTH-1:0]  write_store,       // a store's entry; a load's first younger store
  input  load_index_t [WIDTH-1:0]      write_load,        // a load's load queue entry
  output logic                         room,              // WIDTH slots are free (a flop)
  // every wakeup of this clock
  input  wakeup_t                      wakeup,
  input  logic                         load_failed,       // the load that woke two clocks ago is blocked
  // the store queue, by position: every store before it has its address
  input  logic [2*STORE_ENTRIES-1:0]   stores_addressed_before,
  input  logic                         load_port_held,    // no load is granted this clock (a retry takes the port)
  // the store data micro-op granted this clock (the loads waiting on its store retry now) and its store
  output logic                         data_granted,
  output store_position_t              data_granted_store,
  // the micro-ops granted this clock: their sources (the ROB is read with them, for their read next clock)
  output tag_t [2:0][2:0]              grant_source,
  // the micro-ops granted last clock, reading their operands now: [0] load, [1] store address, [2] store data
  output logic [2:0]                   issue_valid,
  output uop_t [2:0]                   issue_uop,
  output tag_t [2:0]                   issue_tag,
  output logic [2:0][2:0]              issue_in_rob,      // [port][source]
  output tag_t [2:0][2:0]              issue_source,
  output store_position_t [2:0]        issue_store,
  output load_index_t [2:0]            issue_load,
  output logic [2:0]                   issue_speculative  // granted on a ready bit of age 1: cancelled at read
                                                          // by a failure (load_failed)
);
  localparam int WRITER = $clog2(WIDTH + 1);
  localparam int PORTS = 3;
  localparam int SOURCES = 3;

  logic [ENTRIES-1:0]              valid;          // waiting to be granted
  logic [ENTRIES-1:0][1:0]         port;           // the kind's port
  tag_t                            tag [ENTRIES];
  logic [ENTRIES-1:0][SOURCES-1:0] in_rob, ready;
  spec_t [ENTRIES-1:0][SOURCES-1:0] spec;          // a ready bit's age while speculative
  logic [ENTRIES-1:0]              held;           // granted last clock on a bit of age 1: its slot kept until its
                                                   // load's outcome (valid again if the load fails)
  logic [ENTRIES-1:0]              young;          // a source's bit has age 2 (from the ages: a flop for the select)
  tag_t                            source [ENTRIES][SOURCES];
  store_position_t                 store [ENTRIES];
  load_index_t                     load [ENTRIES];
  logic [ENTRIES-1:0][ENTRIES-1:0] older;

  function automatic logic [1:0] port_of(input kind_t kind);
    port_of = kind == KIND_LOAD ? 2'd0 : kind == KIND_STORE_ADDRESS ? 2'd1 : 2'd2;
  endfunction


  // each source's wakeup this clock (only while its bit is clear), with the load's outcome: its ready bit
  // next clock, kept (unless the failure clears it) or woken, its age a clock older or the wakeup's
  wake_t [ENTRIES-1:0][SOURCES-1:0] wake;
  spec_t [ENTRIES-1:0][SOURCES-1:0] spec_next;
  logic                            failed;
  assign failed = load_failed;
  always_comb
    for (int i = 0; i < ENTRIES; i++)
      for (int k = 0; k < SOURCES; k++) begin
        wake[i][k] = wakes(source[i][k], wakeup);
        if (ready[i][k]) wake[i][k] = '0;
        spec_next[i][k] = next_spec(wake[i][k], spec[i][k]);
      end

  // select: each port grants its oldest requesting entry (not one whose bit the failure clears)
  logic [ENTRIES-1:0]              request, speculative;
  logic [ENTRIES-1:0]              older_stores_addressed;   // (a load's)
  logic [PORTS-1:0][ENTRIES-1:0]   grant;
  logic [PORTS-1:0]                granted;
  always_comb begin
    for (int i = 0; i < ENTRIES; i++) begin
      older_stores_addressed[i] = stores_addressed_before[store[i]];
      speculative[i] = spec[i][0][0] || spec[i][1][0] || spec[i][2][0];
      request[i] = valid[i] && &ready[i] && !(failed && young[i])
                && (port[i] != 2'd0 || (older_stores_addressed[i] && !load_port_held));
    end
    for (int p = 0; p < PORTS; p++) begin
      for (int i = 0; i < ENTRIES; i++) begin
        grant[p][i] = request[i] && port[i] == 2'(p);
        for (int j = 0; j < ENTRIES; j++)
          if (j != i && request[j] && port[j] == 2'(p) && older[j][i]) grant[p][i] = 1'b0;
      end
      granted[p] = |grant[p];
    end
  end
  assign data_granted = granted[2];
  always_comb begin
    data_granted_store = '0;
    for (int i = 0; i < ENTRIES; i++) if (grant[2][i]) data_granted_store = data_granted_store | store[i];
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
  logic [ENTRIES:0] free_at_least;
  logic [PORTS:0]   fits;                        // [n]: the room if n grants free their slots
  int               free, needs, freed;
  always_comb begin
    free = 0;
    for (int i = 0; i < ENTRIES; i++) free = free + int'(!valid[i] && !held[i]);
    for (int n = 0; n <= ENTRIES; n++) free_at_least[n] = free >= n;
    needs = WIDTH;
    for (int k = 0; k < WIDTH; k++) needs = needs + int'(write[k]);
    for (int i = 0; i < ENTRIES; i++) needs = needs - int'(held[i] && !failed);
    for (int n = 0; n <= PORTS; n++) fits[n] = needs - n <= 0 || free_at_least[needs - n < 0 ? 0 : needs - n];
    freed = 0;
    for (int p = 0; p < PORTS; p++) freed = freed + int'(|(grant[p] & ~speculative));
  end

  always_comb
    for (int p = 0; p < PORTS; p++) begin
      grant_source[p] = '0;
      for (int i = 0; i < ENTRIES; i++)
        if (grant[p][i]) for (int k = 0; k < SOURCES; k++) grant_source[p][k] = source[i][k];
    end

  // the micro-ops, in block RAM (multiport_ram): each write at its slot; each port's grant read into its issue
  // micro-op, next clock (a slot is written a clock before its micro-op can be granted)
  logic [WIDTH-1:0]                     writing;      // each write lands in a slot
  logic [WIDTH-1:0][$clog2(ENTRIES)-1:0] write_slot;
  logic [PORTS-1:0][$clog2(ENTRIES)-1:0] grant_slot;
  always_comb begin
    writing = '0;
    write_slot = '0;
    grant_slot = '0;
    for (int i = 0; i < ENTRIES; i++)
      if (written[i]) begin
        writing[writer[i]] = 1'b1;
        write_slot[writer[i]] = $clog2(ENTRIES)'(i);
      end
    for (int p = 0; p < PORTS; p++)
      for (int i = 0; i < ENTRIES; i++) if (grant[p][i]) grant_slot[p] = $clog2(ENTRIES)'(i);
  end
  multiport_ram #(.WORDS(ENTRIES), .WIDTH($bits(uop_t)), .WRITES(WIDTH), .READS(PORTS)) u_uops (
    .clk, .write(writing), .write_address(write_slot), .write_data(write_uop), .read_address(grant_slot),
    .read_data(issue_uop));

  always_ff @(posedge clk) begin
    room <= reset || flush || fits[freed];
    if (reset || flush) begin
      valid <= '0;
      held <= '0;
      issue_valid <= '0;
    end else begin
      for (int i = 0; i < ENTRIES; i++) begin
        for (int k = 0; k < SOURCES; k++) ready[i][k] <= kept(ready[i][k], spec[i][k], failed) || wake[i][k].woken;
        spec[i] <= spec_next[i];
        young[i] <= spec_next[i][0][1] || spec_next[i][1][1] || spec_next[i][2][1];
        // a held micro-op: its slot freed by its load's success, else waiting again (the failure clears its bit)
        held[i] <= 1'b0;
        if (held[i] && failed) valid[i] <= 1'b1;
      end
      for (int p = 0; p < PORTS; p++) begin
        issue_valid[p] <= granted[p];
        for (int i = 0; i < ENTRIES; i++)
          if (grant[p][i]) begin
            valid[i] <= 1'b0;
            held[i] <= speculative[i];
            issue_speculative[p] <= speculative[i];
            issue_tag[p] <= tag[i];
            issue_in_rob[p] <= in_rob[i];
            issue_source[p] <= grant_source[p];
            issue_store[p] <= store[i];
            issue_load[p] <= load[i];
          end
      end
      for (int i = 0; i < ENTRIES; i++)
        if (written[i]) begin
          automatic int k = int'(writer[i]);
          valid[i] <= 1'b1;
          port[i] <= port_of(write_uop[k].kind);
          tag[i] <= write_tag[k];
          in_rob[i] <= write_in_rob[k];
          store[i] <= write_store[k];
          load[i] <= write_load[k];
          for (int j = 0; j < SOURCES; j++) begin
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
    end
  end
endmodule
