// x87_queue: the x87 scheduler (spec §4, step4_plan.md M5): holds renamed
// x87 micro-ops until their sources are ready, then issues the oldest ready
// one to the x87 port. Sources: a and b (x87 values), and c, the control word
// (rename's third slot: hpro_pkg's reads_control). A source is ready once its
// producer wakes it (hpro_pkg's wakeup); a ready bit a load woke counts only
// once confirmed (its age past 2), so no grant here is speculative and none
// is cancelled. Up to WIDTH are written a clock, in program order, into the
// lowest free slots. Age is a matrix: older[i][j] when entry i was written
// before entry j (the memory queue's way).
module x87_queue
  import hpro_pkg::*;
#(
  parameter int ENTRIES = 6,
  parameter int WIDTH   = 3                    // micro-ops written a clock
) (
  input  logic                         clk,
  input  logic                         reset,
  input  logic                         flush,
  // the micro-ops written this clock (of the clock's renamed ones, in order), with their sources' producers
  input  logic [WIDTH-1:0]             write,
  input  uop_t [WIDTH-1:0]             write_uop,
  input  tag_t [WIDTH-1:0]             write_tag,
  input  logic [WIDTH-1:0][2:0]        write_in_rob,      // {c, b, a}: the value will be read from the ROB
  input  logic [WIDTH-1:0][2:0]        write_waiting,     // the producer hasn't woken it before this clock
  input  logic [WIDTH-1:0][2:0]        write_woken_now,   // ... and does this clock
  input  spec_t [WIDTH-1:0][2:0]       write_woken_spec,  // the ready bit's age next clock
  input  tag_t [WIDTH-1:0][2:0]        write_source,
  output logic                         room,              // WIDTH slots are free (a flop)
  // every wakeup of this clock
  input  wakeup_t                      wakeup,
  input  logic                         load_failed,       // the load that woke two clocks ago is blocked
  // the micro-op granted this clock: its tag (it wakes its consumers: one-clock operations, M5a1) and its
  // sources (the ROB is read with them, for its read next clock)
  output logic                         granted,
  output tag_t                         granted_tag,
  output tag_t [2:0]                   grant_source,
  // the micro-op granted last clock, reading its operands now
  output logic                         issue_valid,
  output uop_t                         issue_uop,
  output tag_t                         issue_tag,
  output logic [2:0]                   issue_in_rob,
  output tag_t [2:0]                   issue_source
);
  localparam int WRITER = $clog2(WIDTH + 1);
  localparam int SOURCES = 3;

  logic [ENTRIES-1:0]               valid;
  tag_t                             tag [ENTRIES];
  logic [ENTRIES-1:0][SOURCES-1:0]  in_rob, ready;
  spec_t [ENTRIES-1:0][SOURCES-1:0] spec;           // a ready bit's age while speculative
  tag_t                             source [ENTRIES][SOURCES];
  logic [ENTRIES-1:0][ENTRIES-1:0]  older;

  // each source's wakeup this clock (only while its bit is clear), with the load's outcome: its ready bit next
  // clock, kept (unless the failure clears it) or woken, its age a clock older or the wakeup's
  wake_t [ENTRIES-1:0][SOURCES-1:0] wake;
  spec_t [ENTRIES-1:0][SOURCES-1:0] spec_next;
  always_comb
    for (int i = 0; i < ENTRIES; i++)
      for (int k = 0; k < SOURCES; k++) begin
        wake[i][k] = wakes(source[i][k], wakeup);
        if (ready[i][k]) wake[i][k] = '0;
        spec_next[i][k] = next_spec(wake[i][k], spec[i][k]);
      end

  // select: the oldest entry whose sources are ready and confirmed
  logic [ENTRIES-1:0] request, grant;
  always_comb begin
    for (int i = 0; i < ENTRIES; i++) request[i] = valid[i] && &ready[i] && spec[i] == '0;
    for (int i = 0; i < ENTRIES; i++) begin
      grant[i] = request[i];
      for (int j = 0; j < ENTRIES; j++) if (j != i && request[j] && older[j][i]) grant[i] = 1'b0;
    end
  end
  assign granted = |grant;
  always_comb begin
    granted_tag = '0;
    grant_source = '0;
    for (int i = 0; i < ENTRIES; i++)
      if (grant[i]) begin
        granted_tag = tag[i];
        for (int k = 0; k < SOURCES; k++) grant_source[k] = source[i][k];
      end
  end

  // the slots written: the lowest free ones, in order (each free slot counts the free ones below it)
  logic [ENTRIES-1:0]             written;
  logic [ENTRIES-1:0][WRITER-1:0] writer;          // ... by which write
  always_comb begin
    int below;
    for (int i = 0; i < ENTRIES; i++) begin
      below = 0;
      for (int j = 0; j < i; j++) below = below + int'(!valid[j]);
      writer[i] = WRITER'(below < WIDTH ? below : WIDTH);
      written[i] = !valid[i] && below < WIDTH && write[below < WIDTH ? below : 0];
    end
  end

  // next clock's room: WIDTH free after this clock's writes and its grant
  int free, needs;
  always_comb begin
    free = 0;
    for (int i = 0; i < ENTRIES; i++) free = free + int'(!valid[i]);
    needs = WIDTH - int'(granted);
    for (int k = 0; k < WIDTH; k++) needs = needs + int'(write[k]);
  end

  // the micro-ops, in block RAM (multiport_ram): each write at its slot; the grant read into the issue
  // micro-op next clock (a slot is written a clock before its micro-op can be granted)
  logic [WIDTH-1:0]                      writing;
  logic [WIDTH-1:0][$clog2(ENTRIES)-1:0] write_slot;
  logic [$clog2(ENTRIES)-1:0]            grant_slot;
  always_comb begin
    writing = '0;
    write_slot = '0;
    grant_slot = '0;
    for (int i = 0; i < ENTRIES; i++)
      if (written[i]) begin
        writing[writer[i]] = 1'b1;
        write_slot[writer[i]] = $clog2(ENTRIES)'(i);
      end
    for (int i = 0; i < ENTRIES; i++) if (grant[i]) grant_slot = $clog2(ENTRIES)'(i);
  end
  multiport_ram #(.WORDS(ENTRIES), .WIDTH($bits(uop_t)), .WRITES(WIDTH), .READS(1)) u_uops (
    .clk, .write(writing), .write_address(write_slot), .write_data(write_uop), .read_address(grant_slot),
    .read_data(issue_uop));

  always_ff @(posedge clk) begin
    room <= reset || flush || free >= needs;
    if (reset || flush) begin
      valid <= '0;
      issue_valid <= 1'b0;
    end else begin
      for (int i = 0; i < ENTRIES; i++) begin
        for (int k = 0; k < SOURCES; k++) ready[i][k] <= kept(ready[i][k], spec[i][k], load_failed) || wake[i][k].woken;
        spec[i] <= spec_next[i];
      end
      issue_valid <= granted;
      for (int i = 0; i < ENTRIES; i++)
        if (grant[i]) begin
          valid[i] <= 1'b0;
          issue_tag <= tag[i];
          issue_in_rob <= in_rob[i];
          issue_source <= grant_source;
        end
      for (int i = 0; i < ENTRIES; i++)
        if (written[i]) begin
          automatic int k = int'(writer[i]);
          valid[i] <= 1'b1;
          tag[i] <= write_tag[k];
          in_rob[i] <= write_in_rob[k];
          for (int j = 0; j < SOURCES; j++) begin
            source[i][j] <= write_source[k][j];
            ready[i][j] <= !write_waiting[k][j] || write_woken_now[k][j];
            spec[i][j] <= write_woken_spec[k][j];
          end
          for (int j = 0; j < ENTRIES; j++) begin
            older[j][i] <= valid[j] || (written[j] && writer[j] < writer[i]);
            older[i][j] <= written[j] && writer[i] < writer[j];
          end
        end
    end
  end
endmodule
