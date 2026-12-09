// explore_scheduler: the scheduler's wakeup/select loop, alone, to measure
// its ALMs and Fmax against its size (step 3, the performance model's
// scheduler_entries). Not a design block: it has the loop a real scheduler
// must close in one clock so dependent one-clock micro-ops issue back to
// back, and only enough around it to keep it from being optimised away.
//
// The loop: each entry's ready bits -> a request -> each port grants its
// oldest requesting entry -> the granted entries' destination tags ->
// compared with every waiting source tag -> the ready bits. Each entry is
// given a port when it is written (static assignment), so the ports select
// independently. Age is a matrix: older[i][j] is set when entry j was
// written after entry i.
module explore_scheduler #(
  parameter int ENTRIES = 16,
  parameter int PORTS   = 6,                 // two ALUs, load, store address, store data, x87
  parameter int WRITES  = 3,                 // entries written a clock (the rename width)
  parameter int TAG     = 6,                 // a ROB entry's number
  parameter int LATE    = 1                  // results from outside the loop a clock (other queues, loads)
) (
  input  logic                                   clk,
  // entries written this clock: their slot, port, source tags and readiness, destination tag
  input  logic [WRITES-1:0]                      write_valid,
  input  logic [WRITES-1:0][$clog2(ENTRIES)-1:0] write_slot,
  input  logic [WRITES-1:0][$clog2(PORTS)-1:0]   write_port,
  input  logic [WRITES-1:0][1:0][TAG-1:0]        write_source,
  input  logic [WRITES-1:0][1:0]                 write_source_ready,
  input  logic [WRITES-1:0][TAG-1:0]             write_destination,
  // results from outside the loop this clock (a load's, another queue's), as tags
  input  logic [LATE-1:0]                        late_valid,
  input  logic [LATE-1:0][TAG-1:0]               late_tag,
  // each port's grant: the entry's destination tag, registered
  output logic [PORTS-1:0]                       issue_valid,
  output logic [PORTS-1:0][TAG-1:0]              issue_tag,
  output logic [ENTRIES-1:0]                     free     // the slots empty after this clock, registered
);
  localparam int SLOT_BITS = $clog2(ENTRIES);
  localparam int PORT_BITS = $clog2(PORTS);

  // the inputs, registered (the block is measured from register to register)
  logic [WRITES-1:0]                     write_valid_q;
  logic [WRITES-1:0][SLOT_BITS-1:0] write_slot_q;
  logic [WRITES-1:0][PORT_BITS-1:0]   write_port_q;
  logic [WRITES-1:0][1:0][TAG-1:0]        write_source_q;
  logic [WRITES-1:0][1:0]                 write_source_ready_q;
  logic [WRITES-1:0][TAG-1:0]             write_destination_q;
  logic [LATE-1:0]                       late_valid_q;
  logic [LATE-1:0][TAG-1:0]              late_tag_q;
  always_ff @(posedge clk) begin
    write_valid_q <= write_valid; write_slot_q <= write_slot; write_port_q <= write_port;
    write_source_q <= write_source; write_source_ready_q <= write_source_ready;
    write_destination_q <= write_destination; late_valid_q <= late_valid; late_tag_q <= late_tag;
  end

  // the entries
  logic [ENTRIES-1:0]                    valid;
  logic [ENTRIES-1:0][PORT_BITS-1:0] port;
  logic [ENTRIES-1:0][1:0][TAG-1:0]      source;
  logic [ENTRIES-1:0][1:0]               source_ready;
  logic [ENTRIES-1:0][TAG-1:0]           destination;
  logic [ENTRIES-1:0][ENTRIES-1:0]       older;     // older[i][j]: entry i is older than entry j

  // select: each port grants its oldest requesting entry
  logic [ENTRIES-1:0]                    request;
  logic [PORTS-1:0][ENTRIES-1:0]         grant;
  always_comb begin
    for (int i = 0; i < ENTRIES; i++) request[i] = valid[i] && source_ready[i][0] && source_ready[i][1];
    for (int p = 0; p < PORTS; p++)
      for (int i = 0; i < ENTRIES; i++) begin
        grant[p][i] = request[i] && port[i] == PORT_BITS'(p);
        for (int j = 0; j < ENTRIES; j++)
          if (j != i && request[j] && port[j] == PORT_BITS'(p) && older[j][i]) grant[p][i] = 1'b0;
      end
  end

  // the granted tags (one-hot selects), broadcast for wakeup
  logic [PORTS-1:0]                      granted;
  logic [PORTS-1:0][TAG-1:0]             granted_tag;
  always_comb
    for (int p = 0; p < PORTS; p++) begin
      granted[p] = |grant[p];
      granted_tag[p] = '0;
      for (int i = 0; i < ENTRIES; i++) if (grant[p][i]) granted_tag[p] |= destination[i];
    end

  // wakeup: a source is ready once a granted tag or a late tag matches it
  function automatic logic woken(input logic [TAG-1:0] tag, input logic [PORTS-1:0] valid_tags,
                                 input logic [PORTS-1:0][TAG-1:0] tags, input logic [LATE-1:0] late,
                                 input logic [LATE-1:0][TAG-1:0] late_tags);
    woken = 1'b0;
    for (int p = 0; p < PORTS; p++) if (valid_tags[p] && tags[p] == tag) woken = 1'b1;
    for (int l = 0; l < LATE; l++) if (late[l] && late_tags[l] == tag) woken = 1'b1;
  endfunction

  logic [ENTRIES-1:0] taken;                          // granted this clock: emptied
  always_comb begin
    taken = '0;
    for (int p = 0; p < PORTS; p++) taken |= grant[p];
  end

  always_ff @(posedge clk) begin
    for (int i = 0; i < ENTRIES; i++) begin
      if (taken[i]) valid[i] <= 1'b0;
      for (int s = 0; s < 2; s++)
        if (woken(source[i][s], granted, granted_tag, late_valid_q, late_tag_q)) source_ready[i][s] <= 1'b1;
    end
    // writes: a new entry is younger than every entry already there and every earlier write this clock
    for (int w = 0; w < WRITES; w++)
      for (int slot = 0; slot < ENTRIES; slot++)
        if (write_valid_q[w] && write_slot_q[w] == SLOT_BITS'(slot)) begin
          valid[slot] <= 1'b1;
          port[slot] <= write_port_q[w];
          source[slot] <= write_source_q[w];
          destination[slot] <= write_destination_q[w];
          for (int s = 0; s < 2; s++)
            source_ready[slot][s] <= write_source_ready_q[w][s] ||
                                     woken(write_source_q[w][s], granted, granted_tag, late_valid_q, late_tag_q);
          for (int j = 0; j < ENTRIES; j++) begin
            older[j][slot] <= valid[j] && !taken[j];
            older[slot][j] <= 1'b0;
          end
          for (int earlier = 0; earlier < w; earlier++)
            if (write_valid_q[earlier]) older[write_slot_q[earlier]][slot] <= 1'b1;
        end
    issue_valid <= granted;
    issue_tag <= granted_tag;
    free <= ~valid | taken;
  end
endmodule
