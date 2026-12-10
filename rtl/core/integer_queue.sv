// integer_queue: the integer scheduler (spec §4; the loop measured in
// rtl/explore/explore_scheduler.sv). Holds renamed micro-ops until their
// sources are on their way, then issues each port's oldest ready one. A
// micro-op is given its port when it is written: shifts and LEA to port 0
// (the unit with the shifter), the others alternately. Up to WIDTH are
// written a clock, in program order, into the lowest free slots. Every result here
// takes one clock, so an issue wakes its consumers at once: a consumer is
// granted the clock after its producer and executes the clock after it.
// The exception is a shift's count register: execute takes the count as
// read, not from the bypass, so that source wakes a clock later.
// Sources: a, b and the flags. Age is a matrix: older[i][j] when entry i
// was written before entry j.
module integer_queue
  import hpro_pkg::*;
#(
  parameter int ENTRIES = 8,
  parameter int WIDTH   = 3                    // micro-ops written a clock
) (
  input  logic                            clk,
  input  logic                            reset,
  input  logic                            flush,
  // the micro-ops written this clock (write[k] only with write[k - 1]), with their sources' producers
  input  logic [WIDTH-1:0]                write,
  input  uop_t [WIDTH-1:0]                write_uop,
  input  tag_t [WIDTH-1:0]                write_tag,
  input  logic [WIDTH-1:0][2:0]           write_in_rob,     // {flags, b, a}: the value will be read from the ROB
  input  logic [WIDTH-1:0][2:0]           write_waiting,    // the producer hasn't issued (as of this clock's start)
  input  tag_t [WIDTH-1:0][2:0]           write_source,
  output logic                            room,             // WIDTH slots are free
  // this clock's grants, for the ROB's record of what has issued
  output logic [INTEGER_PORTS-1:0]        granted,
  output tag_t [INTEGER_PORTS-1:0]        granted_tag,
  // the micro-ops granted last clock, reading their operands now
  output logic [INTEGER_PORTS-1:0]        issue_valid,
  output uop_t [INTEGER_PORTS-1:0]        issue_uop,
  output tag_t [INTEGER_PORTS-1:0]        issue_tag,
  output logic [INTEGER_PORTS-1:0][2:0]   issue_in_rob,
  output tag_t [INTEGER_PORTS-1:0][2:0]   issue_source
);
  localparam int SLOT = $clog2(ENTRIES);

  logic [ENTRIES-1:0]             valid;
  logic [ENTRIES-1:0]             port;           // (two ports)
  uop_t                           uop [ENTRIES];
  tag_t                           tag [ENTRIES];
  logic [ENTRIES-1:0][2:0]        in_rob, ready;
  logic [ENTRIES-1:0]             late;           // source b is a shift's count: it wakes a clock later
  logic [ENTRIES-1:0]             soon;           // ... and its producer was granted last clock
  tag_t                           source [ENTRIES][3];
  logic [ENTRIES-1:0][ENTRIES-1:0] older;
  logic                           alternate;      // the port the next micro-op that may use either takes

  always_comb begin
    int free;
    free = 0;
    for (int i = 0; i < ENTRIES; i++) free = free + int'(!valid[i]);
    room = free >= WIDTH;
  end

  // select: each port grants its oldest requesting entry
  logic [ENTRIES-1:0]             request;
  logic [INTEGER_PORTS-1:0][ENTRIES-1:0]  grant;
  always_comb begin
    for (int i = 0; i < ENTRIES; i++) request[i] = valid[i] && &ready[i];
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

  // wakeup: a source is ready once the micro-op it waits for has been granted
  function automatic logic woken(input tag_t t, input logic [INTEGER_PORTS-1:0] g, input tag_t [INTEGER_PORTS-1:0] gt);
    woken = 1'b0;
    for (int p = 0; p < INTEGER_PORTS; p++) if (g[p] && gt[p] == t) woken = 1'b1;
  endfunction

  // the slots written: the lowest free ones, in order; the ports: alternating among those that may use either
  logic [WIDTH-1:0][SLOT-1:0] slot;
  logic [WIDTH-1:0]           either_port, write_port;
  logic                       next_alternate;
  always_comb begin
    logic [ENTRIES-1:0] taken;
    logic               turn;
    taken = valid;
    turn = alternate;
    for (int k = 0; k < WIDTH; k++) begin
      slot[k] = '0;
      for (int i = ENTRIES - 1; i >= 0; i--) if (!taken[i]) slot[k] = SLOT'(i);
      taken[slot[k]] = 1'b1;
      either_port[k] = write_uop[k].kind != KIND_SHIFT && write_uop[k].kind != KIND_LEA;
      write_port[k] = either_port[k] && turn;
      if (write[k] && either_port[k]) turn = !turn;
    end
    next_alternate = turn;
  end

  always_ff @(posedge clk) begin
    if (reset || flush) begin
      valid <= '0;
      issue_valid <= '0;
      alternate <= 1'b0;
    end else begin
      for (int i = 0; i < ENTRIES; i++) begin
        for (int k = 0; k < 3; k++)
          if (woken(source[i][k], granted, granted_tag)) begin
            if (k == 1 && late[i]) soon[i] <= 1'b1;
            else ready[i][k] <= 1'b1;
          end
        if (soon[i]) ready[i][1] <= 1'b1;
      end
      for (int p = 0; p < INTEGER_PORTS; p++) begin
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
      for (int k = 0; k < WIDTH; k++)
        if (write[k]) begin
          valid[slot[k]] <= 1'b1;
          port[slot[k]] <= write_port[k];
          uop[slot[k]] <= write_uop[k];
          tag[slot[k]] <= write_tag[k];
          in_rob[slot[k]] <= write_in_rob[k];
          late[slot[k]] <= write_uop[k].kind == KIND_SHIFT && !write_uop[k].use_immediate;
          soon[slot[k]] <= 1'b0;
          for (int j = 0; j < 3; j++) begin
            source[slot[k]][j] <= write_source[k][j];
            ready[slot[k]][j] <= !write_waiting[k][j] || woken(write_source[k][j], granted, granted_tag);
          end
          if (write_uop[k].kind == KIND_SHIFT && !write_uop[k].use_immediate && write_waiting[k][1]) begin
            ready[slot[k]][1] <= 1'b0;
            soon[slot[k]] <= woken(write_source[k][1], granted, granted_tag);
          end
          // younger than every entry there; a slot's row and column are rewritten when it is
          for (int i = 0; i < ENTRIES; i++) begin
            older[i][slot[k]] <= valid[i];
            older[slot[k]][i] <= 1'b0;
          end
        end
      // among this clock's, the earlier is older
      for (int k = 0; k < WIDTH; k++)
        for (int m = k + 1; m < WIDTH; m++)
          if (write[k] && write[m]) older[slot[k]][slot[m]] <= 1'b1;
      alternate <= next_alternate;
    end
  end
endmodule
