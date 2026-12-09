// fetch_queue: fetch for milestone M1 (step4_plan.md). Asks memory for one
// aligned 16-byte block at a time (the answer comes the next clock) and
// keeps the bytes in a 32-byte queue whose head is the next instruction's
// first byte. The decoder sees the first 16 bytes and says how many it took.
// A redirect empties the queue and starts again at the target, skipping the
// target's block's bytes before it. (M3 replaces it with HSoC's prefetch
// queue and predecode; M4 adds prediction.)
module fetch_queue (
  input  logic          clk,
  input  logic          reset,
  // memory: a block asked for in one clock is answered in the next
  output logic          fetch_request,
  output logic [31:4]   fetch_block,
  input  logic [127:0]  fetch_bytes,          // the block asked for in the previous clock, byte 0 lowest
  // the decoder
  output logic [15:0][7:0] window,            // the queue's first 16 bytes
  output logic [4:0]    available,            // how many of them are valid (up to 16)
  input  logic [3:0]    taken,                // bytes the decoder took this clock (0: none)
  // a redirect: everything in the queue and in flight is dropped
  input  logic          redirect,
  input  logic [31:0]   redirect_target
);
  logic [31:0][7:0] queue;                    // queue[0] is the head
  logic [5:0]       count;                    // valid bytes, 0 to 32
  logic [31:4]      next_block;               // the block to ask for next
  logic [3:0]       skip;                     // bytes to drop from the next block (a redirect's offset)
  logic             in_flight;                // a block was asked for last clock: it arrives now
  logic [3:0]       in_flight_skip;

  assign window = queue[15:0];
  assign available = count > 6'd16 ? 5'd16 : count[4:0];

  // a block is asked for when it will fit with the one in flight
  logic [5:0] after_taken;
  assign after_taken = count - 6'(taken);
  assign fetch_request = !reset && !redirect && (after_taken + (in_flight ? 6'd16 : 6'd0) <= 6'd16);
  assign fetch_block = next_block;

  // the arriving block's bytes from its skip onward, appended behind what stays
  logic [31:0][7:0] shifted, arriving;
  logic [4:0]       arriving_count;
  always_comb begin
    shifted = queue >> (8 * taken);
    arriving = 256'(fetch_bytes >> (8 * in_flight_skip)) << (8 * after_taken);
    arriving_count = 5'd16 - 5'(in_flight_skip);
  end

  always_ff @(posedge clk) begin
    if (reset || redirect) begin
      queue <= '0;                            // (the bytes past `count` are always zero: arrivals are ORed in)
      count <= '0;
      in_flight <= 1'b0;
      next_block <= reset ? '0 : redirect_target[31:4];
      skip <= reset ? 4'd0 : redirect_target[3:0];
    end else begin
      in_flight <= fetch_request;
      in_flight_skip <= skip;
      if (fetch_request) begin
        next_block <= next_block + 28'd1;
        skip <= 4'd0;
      end
      if (in_flight) begin
        queue <= shifted | arriving;
        count <= after_taken + 6'(arriving_count);
      end else begin
        queue <= shifted;
        count <= after_taken;
      end
    end
  end
endmodule
