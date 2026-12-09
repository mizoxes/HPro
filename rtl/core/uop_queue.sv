// uop_queue: the micro-op queue between the decoders and rename (spec §4):
// decoded micro-ops in program order, up to WRITES a clock in at the tail
// and up to READS a clock out at the head. A shifting queue: entry 0 is the
// oldest. `room` says WRITES more fit, whatever leaves this clock.
module uop_queue
  import hpro_pkg::*;
#(
  parameter int ENTRIES = 12,
  parameter int WRITES  = 2,
  parameter int READS   = 3
) (
  input  logic                            clk,
  input  logic                            reset,
  input  logic                            flush,
  input  logic [WRITES-1:0]               write,       // in order: write[k] only with write[k - 1]
  input  uop_t [WRITES-1:0]               write_uop,
  output logic                            room,
  output logic [READS-1:0]                head_valid,
  output uop_t [READS-1:0]                head_uop,
  input  logic [$clog2(READS + 1)-1:0]    read_count   // the first read_count head entries leave
);
  localparam int COUNT = $clog2(ENTRIES + 1);
  uop_t             entry [ENTRIES];
  logic [COUNT-1:0] count, remaining, written;

  assign room = count <= COUNT'(ENTRIES - WRITES);
  always_comb
    for (int k = 0; k < READS; k++) begin
      head_valid[k] = count > COUNT'(k);
      head_uop[k] = entry[k];
    end
  assign remaining = count - COUNT'(read_count);
  always_comb begin
    written = '0;
    for (int k = 0; k < WRITES; k++) written = written + COUNT'(write[k]);
  end

  always_ff @(posedge clk) begin
    if (reset || flush) count <= '0;
    else begin
      for (int e = 0; e < ENTRIES; e++)
        for (int r = 1; r <= READS; r++)
          if (COUNT'(r) == COUNT'(read_count) && e + r < ENTRIES) entry[e] <= entry[e + r];
      for (int k = 0; k < WRITES; k++)
        if (write[k]) entry[remaining + COUNT'(k)] <= write_uop[k];
      count <= remaining + written;
    end
  end
endmodule
