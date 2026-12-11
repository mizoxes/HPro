// uop_queue: the micro-op queue between the decoders and rename (spec §4):
// decoded micro-ops in program order, up to WRITES a clock in at the tail
// and up to READS a clock out at the head. A ring: entries stay where they
// are written, and the head and tail move. `room` says WRITES more fit,
// whatever leaves this clock.
// The head's READS entries are also kept in flops (the window), so rename
// starts on them at once: next clock's window is chosen late, by this
// clock's read count, among the entries from the head on: the window's own
// for the first READS, then the ring's, with this clock's writes after the
// last. The ring is block RAM (multiport_ram), read a clock ahead: the
// AHEAD entries from the head's READS-th on, of which the window then takes
// those its read count reaches (a read count known late, so it never
// addresses the RAM), an entry written at that edge from the writes kept a
// clock.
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
  output logic [READS-1:0]                head_valid,  // (flops)
  output uop_t [READS-1:0]                head_uop,    // (flops)
  input  logic [$clog2(READS + 1)-1:0]    read_count   // the first read_count head entries leave
);
  localparam int INDEX = $clog2(ENTRIES);
  localparam int COUNT = $clog2(ENTRIES + 1);
  localparam int AHEAD = 2 * READS;          // the entries next clock's window may come from
  logic [INDEX-1:0] head, tail;
  logic [COUNT-1:0] count, written;

  // the position k after i, around the ring
  function automatic logic [INDEX-1:0] after(input logic [INDEX-1:0] i, input int k);
    after = int'(i) + k >= ENTRIES ? INDEX'(int'(i) + k - ENTRIES) : INDEX'(int'(i) + k);
  endfunction

  assign room = count <= COUNT'(ENTRIES - WRITES);
  always_comb begin
    written = '0;
    for (int k = 0; k < WRITES; k++) written = written + COUNT'(write[k]);
  end

  // the entries written this clock
  logic [WRITES-1:0][INDEX-1:0] writing;
  always_comb for (int k = 0; k < WRITES; k++) writing[k] = after(tail, k);

  // the ring, read at the entries next clock's window may take from it (READS on, from each head it may have)
  logic [AHEAD-1:0][INDEX-1:0]  ring_address;
  uop_t [AHEAD-1:0]             ring_read;
  always_comb for (int i = 0; i < AHEAD; i++) ring_address[i] = after(head, READS + i);
  multiport_ram #(.WORDS(ENTRIES), .WIDTH($bits(uop_t)), .WRITES(WRITES), .READS(AHEAD)) u_ring (
    .clk, .write(write & {WRITES{!(reset || flush)}}), .write_address(writing), .write_data(write_uop),
    .read_address(ring_address), .read_data(ring_read));
  logic [$clog2(READS + 1)-1:0] moved;          // last clock's read count: the head's move past the entries read
  logic [WRITES-1:0]            passed;         // last clock's writes
  logic [WRITES-1:0][INDEX-1:0] passed_entry;
  uop_t [WRITES-1:0]            passed_uop;
  always_ff @(posedge clk) begin
    moved <= read_count;
    passed <= reset || flush ? '0 : write;
    passed_entry <= writing;
    passed_uop <= write_uop;
  end

  // the entries from the head on, with this clock's writes after the last
  uop_t [AHEAD-1:0] ahead;
  always_comb
    for (int j = 0; j < AHEAD; j++) begin
      if (j < READS) ahead[j] = head_uop[j % READS];
      else begin
        ahead[j] = ring_read[int'(moved) + j - READS];
        for (int k = 0; k < WRITES; k++) if (passed[k] && passed_entry[k] == after(head, j)) ahead[j] = passed_uop[k];
      end
      for (int k = 0; k < WRITES; k++) if (j == int'(count) + k) ahead[j] = write_uop[k];
    end

  always_ff @(posedge clk) begin
    if (reset || flush) begin
      head <= '0;
      tail <= '0;
      count <= '0;
      head_valid <= '0;
    end else begin
      head <= after(head, int'(read_count));
      tail <= after(tail, int'(written));
      count <= count - COUNT'(read_count) + written;
      for (int k = 0; k < READS; k++) begin
        head_valid[k] <= COUNT'(k) + COUNT'(read_count) < count + written;
        head_uop[k] <= ahead[k + int'(read_count)];
      end
    end
  end
endmodule
