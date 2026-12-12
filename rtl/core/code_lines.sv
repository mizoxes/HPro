// code_lines: the code lines in flight (M4d2, step4_plan.md: self-modifying code). The line of every block
// fetch writes into its ring, in order, a line listed again only when fetch comes back to it from another (or
// after a cut); a store's lines are compared with them all (`written`: an instruction in flight may have the
// old bytes). Each block written is told its place (the entry its line is at), and each instruction carries
// the place after its last block's (front_state_t's code_tail). Retirement moves the head to the youngest
// instruction retiring's last block (that line may be the next instruction's too). A flush empties the list
// (nothing is left in flight); a resteer or a decode redirect cuts it back to its instruction's tail: what
// follows was the wrong path. So the list holds the lines of the instructions in flight and of the ring's
// blocks, and nothing else. Fetch waits while it has room for no more than one (the block in flight is listed
// as it arrives). Too many lines is safe: a store matching a line whose instructions have gone only refetches
// needlessly (a line may be listed twice).
module code_lines
  import hpro_pkg::*;
(
  input  logic             clk,
  input  logic             reset,
  input  logic             flush,              // nothing in flight
  input  logic             cut,                // the entries from cut_tail on are dropped
  input  code_position_t   cut_tail,
  // fetch: a block written into the ring and its line's place; whether fetch must wait
  input  logic             write,
  input  logic [31:4]      write_line,
  output code_position_t   place,
  output logic             full,
  // retirement: the youngest instruction retiring, its tail
  input  logic             retiring,
  input  code_position_t   retiring_tail,
  // a store's lines (its first byte's, its last's) the clock after its address, and whether either is listed
  input  logic [1:0][31:4] store_lines,
  output logic             written
);
  localparam int LINES = CODE_LINES, INDEX = $clog2(LINES);
  typedef code_position_t position_t;
  logic [31:4]  lines [LINES];
  position_t    head, tail;
  logic [31:4]  newest;                        // the line listed last
  logic         restarted;                     // the list emptied or cut since: the next block is listed
  position_t    count;
  assign count = tail - head;
  assign full = count >= position_t'(LINES - 1);

  // the entries from the head to the tail; the block written this clock too (asked for before the store queue
  // knew the store's address, which turns away the blocks asked for after)
  always_comb begin
    written = write && (write_line == store_lines[0] || write_line == store_lines[1]);
    for (int e = 0; e < LINES; e++)
      written |= position_t'(INDEX'(e) - INDEX'(head)) < count
              && (lines[e] == store_lines[0] || lines[e] == store_lines[1]);
  end

  logic listing;
  assign listing = write && (restarted || count == '0 || write_line != newest);
  assign place = listing ? tail : tail - 1'b1;
  always_ff @(posedge clk) begin
    if (listing) begin
      lines[INDEX'(tail)] <= write_line;
      newest <= write_line;
    end
    if (reset || flush) begin
      head <= '0;
      tail <= '0;
      restarted <= 1'b1;
    end else begin
      if (retiring) head <= retiring_tail - 1'b1;
      if (cut) begin                           // (fetch writes no block in a cut's clock: a refetch)
        tail <= cut_tail;
        restarted <= 1'b1;
      end else if (listing) begin
        tail <= tail + 1'b1;
        restarted <= 1'b0;
      end
    end
  end
endmodule
