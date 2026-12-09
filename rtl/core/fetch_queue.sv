`include "predecode.svh"
// fetch_queue: fetch for milestone M1 (step4_plan.md). Asks memory for one
// aligned 16-byte block at a time (the answer comes the next clock) and
// keeps the bytes in a 32-byte queue whose head is the next instruction's
// first byte, each with its predecode bits (HSoC's predecode, D20: what the
// byte would mean as an opcode, a ModRM or a SIB), made as the block
// arrives. The aligner sees the whole queue and says how many bytes it
// took. A redirect empties the queue and starts again at the target,
// skipping the target's block's bytes before it. (M4 adds prediction.)
module fetch_queue (
  input  logic          clk,
  input  logic          reset,
  // memory: a block asked for in one clock is answered in the next
  output logic          fetch_request,
  output logic [31:4]   fetch_block,
  input  logic [127:0]  fetch_bytes,          // the block asked for in the previous clock, byte 0 lowest
  // the aligner
  output logic [31:0][7:0]          bytes,    // the queue, its head at 0 (zero past `available`)
  output logic [31:0][`PD_BITS-1:0] predecoded,
  output logic [5:0]    available,            // valid bytes, 0 to 32
  input  logic [4:0]    taken,                // bytes taken this clock
  // a redirect: everything in the queue and in flight is dropped
  input  logic          redirect,
  input  logic [31:0]   redirect_target
);
  localparam int PD = `PD_BITS;
  logic [31:4]      next_block;               // the block to ask for next
  logic [3:0]       skip;                     // bytes to drop from the next block (a redirect's offset)
  logic             in_flight;                // a block was asked for last clock: it arrives now
  logic [3:0]       in_flight_skip;

  // a block is asked for when it will fit with the one in flight
  logic [5:0] after_taken;
  assign after_taken = available - 6'(taken);
  assign fetch_request = !reset && !redirect && (after_taken + (in_flight ? 6'd16 : 6'd0) <= 6'd16);
  assign fetch_block = next_block;

  // the arriving block, predecoded, from its skip onward, appended behind what stays
  logic [15:0][PD-1:0] block_predecoded;
  genvar b;
  generate
  for (b = 0; b < 16; b++) begin : g_predecode
    predecode u_predecode (.b(fetch_bytes[8 * b +: 8]), .bits(block_predecoded[b]));
  end
  endgenerate
  logic [31:0][7:0]    arriving_bytes;
  logic [31:0][PD-1:0] arriving_predecoded;
  logic [4:0]          arriving_count;
  always_comb begin
    arriving_bytes = 256'(fetch_bytes >> (8 * in_flight_skip)) << (8 * after_taken);
    arriving_predecoded = (32 * PD)'(block_predecoded >> (PD * in_flight_skip)) << (PD * after_taken);
    arriving_count = 5'd16 - 5'(in_flight_skip);
  end

  always_ff @(posedge clk) begin
    if (reset || redirect) begin
      bytes <= '0;                            // (the bytes past `available` are always zero: arrivals are ORed in)
      predecoded <= '0;
      available <= '0;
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
      bytes <= (bytes >> (8 * taken)) | (in_flight ? arriving_bytes : '0);
      predecoded <= (predecoded >> (PD * taken)) | (in_flight ? arriving_predecoded : '0);
      available <= after_taken + (in_flight ? 6'(arriving_count) : 6'd0);
    end
  end
endmodule
