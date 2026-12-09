// integer_queue: the integer scheduler (spec §4; the loop measured in
// rtl/explore/explore_scheduler.sv). Holds renamed micro-ops until their
// sources are on their way, then issues each port's oldest ready one. A
// micro-op is given its port when it is written: shifts and LEA to port 0
// (the unit with the shifter), the others alternately. Every result here
// takes one clock, so an issue wakes its consumers at once: a consumer is
// granted the clock after its producer and executes the clock after it.
// Sources: a, b and the flags. Age is a matrix: older[i][j] when entry i
// was written before entry j.
module integer_queue
  import hpro_pkg::*;
#(
  parameter int ENTRIES = 8
) (
  input  logic                    clk,
  input  logic                    reset,
  input  logic                    flush,
  // a micro-op written this clock, with its sources' producers (where they are in the ROB)
  input  logic                    write,
  input  uop_t                    write_uop,
  input  tag_t                    write_tag,
  input  logic [2:0]              write_in_rob,     // {flags, b, a}: the value will be read from the ROB
  input  logic [2:0]              write_waiting,    // the producer hasn't issued (as of this clock's start)
  input  tag_t [2:0]              write_source,
  output logic                    full,
  // this clock's grants, for the ROB's record of what has issued
  output logic [PORTS-1:0]        granted,
  output tag_t [PORTS-1:0]        granted_tag,
  // the micro-ops issued last clock, executing now
  output logic [PORTS-1:0]        issue_valid,
  output uop_t [PORTS-1:0]        issue_uop,
  output tag_t [PORTS-1:0]        issue_tag,
  output logic [PORTS-1:0][2:0]   issue_in_rob,
  output tag_t [PORTS-1:0][2:0]   issue_source
);
  localparam int PORTS = 2;
  localparam int SLOT = $clog2(ENTRIES);

  logic [ENTRIES-1:0]             valid;
  logic [ENTRIES-1:0]             port;           // (two ports)
  uop_t                           uop [ENTRIES];
  tag_t                           tag [ENTRIES];
  logic [ENTRIES-1:0][2:0]        in_rob, ready;
  tag_t                           source [ENTRIES][3];
  logic [ENTRIES-1:0][ENTRIES-1:0] older;
  logic                           alternate;      // the port the next micro-op that may use either takes

  assign full = &valid;

  // select: each port grants its oldest requesting entry
  logic [ENTRIES-1:0]             request;
  logic [PORTS-1:0][ENTRIES-1:0]  grant;
  always_comb begin
    for (int i = 0; i < ENTRIES; i++) request[i] = valid[i] && &ready[i];
    for (int p = 0; p < PORTS; p++)
      for (int i = 0; i < ENTRIES; i++) begin
        grant[p][i] = request[i] && port[i] == 1'(p);
        for (int j = 0; j < ENTRIES; j++)
          if (j != i && request[j] && port[j] == 1'(p) && older[j][i]) grant[p][i] = 1'b0;
      end
  end
  always_comb
    for (int p = 0; p < PORTS; p++) begin
      granted[p] = |grant[p];
      granted_tag[p] = '0;
      for (int i = 0; i < ENTRIES; i++) if (grant[p][i]) granted_tag[p] = tag[i];
    end

  // wakeup: a source is ready once the micro-op it waits for has been granted
  function automatic logic woken(input tag_t t, input logic [PORTS-1:0] g, input tag_t [PORTS-1:0] gt);
    woken = 1'b0;
    for (int p = 0; p < PORTS; p++) if (g[p] && gt[p] == t) woken = 1'b1;
  endfunction

  // the slot written next: the lowest free one
  logic [SLOT-1:0] free_slot;
  always_comb begin
    free_slot = '0;
    for (int i = ENTRIES - 1; i >= 0; i--) if (!valid[i]) free_slot = SLOT'(i);
  end
  logic either_port, write_port;
  assign either_port = write_uop.kind != KIND_SHIFT && write_uop.kind != KIND_LEA;
  assign write_port = either_port && alternate;

  always_ff @(posedge clk) begin
    if (reset || flush) begin
      valid <= '0;
      issue_valid <= '0;
      alternate <= 1'b0;
    end else begin
      for (int i = 0; i < ENTRIES; i++)
        for (int k = 0; k < 3; k++) if (woken(source[i][k], granted, granted_tag)) ready[i][k] <= 1'b1;
      for (int p = 0; p < PORTS; p++) begin
        issue_valid[p] <= granted[p];
        issue_tag[p] <= granted_tag[p];
        for (int i = 0; i < ENTRIES; i++)
          if (grant[p][i]) begin
            valid[i] <= 1'b0;
            issue_uop[p] <= uop[i];
            issue_in_rob[p] <= in_rob[i];
            for (int k = 0; k < 3; k++) issue_source[p][k] <= source[i][k];
          end
      end
      if (write) begin
        valid[free_slot] <= 1'b1;
        port[free_slot] <= write_port;
        uop[free_slot] <= write_uop;
        tag[free_slot] <= write_tag;
        in_rob[free_slot] <= write_in_rob;
        for (int k = 0; k < 3; k++) begin
          source[free_slot][k] <= write_source[k];
          ready[free_slot][k] <= !write_waiting[k] || woken(write_source[k], granted, granted_tag);
        end
        for (int i = 0; i < ENTRIES; i++) begin
          older[i][free_slot] <= valid[i];       // (a slot's row and column are rewritten when it is)
          older[free_slot][i] <= 1'b0;
        end
        if (either_port) alternate <= !alternate;
      end
    end
  end
endmodule
