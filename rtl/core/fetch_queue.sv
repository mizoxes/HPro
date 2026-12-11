`include "predecode.svh"
// fetch_queue: fetch for milestones M1-M2 (step4_plan.md). Asks memory for one
// aligned 16-byte block at a time (the answer comes the next clock) and
// keeps the bytes in a ring of four blocks (so it runs up to three ahead of
// the head's: two let the aligner run dry on long instructions, as a block
// asked for when the head leaves its quarter is aligned two clocks later),
// between `head` (the next
// instruction's first byte) and `tail` (past the newest byte); both carry a
// wrap bit, so the bytes there are tail - head, and nothing moves as the
// head advances. With each byte the ring keeps what an instruction starting
// there would be: its length and where it ends (the next one's start, and
// whether that wraps the ring), and its shape (hpro_pkg: its form, from
// opcode_form, and its micro-ops' count), worked out once as its block arrives (HSoC's
// predecode and instruction_length, D20), each twice: as it is, and with a
// 66h passed on from a prefix alone before it ([1]: 66h changes an
// immediate's size and some shapes). A length needs the bytes up
// to four after its start, so the last five of the newest block get theirs
// when the next block comes (until then their length is 0, unknown). A
// prefix directly before the opcode is counted with its instruction; one
// before another prefix is an instruction of its own, length 1, whose prefix
// the decoders pass on (instruction_shape.sv). A redirect empties the ring
// and starts again at the target, from its offset in its block.
// (M4 adds prediction.)
module fetch_queue (
  input  logic          clk,
  input  logic          reset,
  // memory: a block asked for in one clock is answered in the next
  output logic          fetch_request,
  output logic [31:4]   fetch_block,
  input  logic [127:0]  fetch_bytes,          // the block asked for in the previous clock, byte 0 lowest
  // the aligner
  output logic [63:0][7:0]  bytes,            // the ring
  // [66h passed on][byte]:
  output logic [1:0][63:0][3:0]  lengths,     // an instruction's length from each byte (0: not known yet)
  output logic [1:0][63:0][5:0]  ends,        // where it ends: the next instruction's start
  output logic [1:0][63:0]       wraps,       // the end is past the ring's last byte
  output hpro_pkg::shape_t [1:0][63:0] shapes,   // its shape
  output logic [3:0][31:4]  blocks,           // the block in each quarter of the ring
  output logic [6:0]        head,             // with its wrap bit
  output logic [6:0]        available,        // bytes from the head, 0 to 64
  input  logic [6:0]        next_head,        // where the aligner leaves the head
  // a redirect: everything in the ring and in flight is dropped
  input  logic          redirect,
  input  logic [31:0]   redirect_target
);
  localparam int PD = `PD_BITS;
  localparam int LOOKAHEAD = 5;               // bytes after a start a length may read (the prefix, then four)
  logic [6:0]       tail;                     // past the newest byte, with its wrap bit
  logic [1:0]       quarter, newest;          // the ring quarter the next block goes into; the newest block's
  logic [31:4]      next_block;               // the block to ask for next
  logic             in_flight;                // a block was asked for last clock: it arrives now
  logic [31:4]      in_flight_block;
  logic [3:0]       skip, in_flight_skip;     // bytes before the stream in the next block (a redirect's offset)
  logic [LOOKAHEAD-1:0][PD-1:0] tail_predecoded;   // the newest block's last bytes, predecoded

  assign quarter = tail[5:4];
  assign newest = quarter - 2'd1;
  assign available = tail - head;
  // a block is asked for when it will fit with the one in flight
  assign fetch_request = !reset && !redirect && (available + (in_flight ? 7'd16 : 7'd0) <= 7'd48);
  assign fetch_block = next_block;

  // the arriving block, predecoded; the instructions from the newest block's last five bytes and the
  // arriving block's first eleven (span position i is ring byte `at`)
  logic [15:0][PD-1:0]               arriving;
  logic [LOOKAHEAD+15:0][PD-1:0]     span;
  logic [LOOKAHEAD+15:0][7:0]        span_bytes;
  hpro_pkg::shape_t [1:0][15:0]      span_shape;    // [66h passed on][position]
  logic [1:0][15:0][3:0]             span_length;
  logic [1:0][15:0][6:0]             span_end;
  logic [15:0][5:0]                  span_at;
  genvar i;
  generate
  for (i = 0; i < 16; i++) begin : g_byte
    predecode u_predecode (.b(fetch_bytes[8 * i +: 8]), .bits(arriving[i]));
  end
  endgenerate
  assign span = {arriving, tail_predecoded};
  generate
  for (i = 0; i < LOOKAHEAD + 16; i++) begin : g_span_byte
    if (i < LOOKAHEAD) begin : g_old
      assign span_bytes[i] = bytes[{newest, 4'(16 - LOOKAHEAD + i)}];
    end else begin : g_new
      assign span_bytes[i] = fetch_bytes[8 * (i - LOOKAHEAD) +: 8];
    end
  end
  endgenerate
  // each byte read as an opcode (the byte after it its ModRM) in both maps, with and without 66h: a position
  // then chooses among them by its prefix and 0Fh, the choice after the decode
  localparam int OPCODES = 18;                // (a position's opcode is at most two bytes after it)
  hpro_pkg::opcode_shape_t [OPCODES-1:0][1:0][1:0] opcode_shape;   // [byte][two-byte map][66h]
  genvar m, w;
  generate
  for (i = 0; i < OPCODES; i++) begin : g_opcode
    for (m = 0; m < 2; m++) begin : g_map
      for (w = 0; w < 2; w++) begin : g_size
        hpro_pkg::form_t     form;
        logic                known;
        hpro_pkg::sequence_t roles;
        opcode_form u_form (.opcode(span_bytes[i]), .modrm(span_bytes[i + 1]), .two_byte(1'(m)),
                            .operand16(1'(w)), .form, .known);
        assign roles = hpro_pkg::form_sequence(form);
        assign opcode_shape[i][m][w] = {known, form, roles.count};   // (opcode_shape_t's order)
      end
    end
  end
  endgenerate
  generate
  for (i = 0; i < 16; i++) begin : g_length
    logic [5:0] at;
    assign at = i < LOOKAHEAD ? {newest, 4'(16 - LOOKAHEAD + i)} : {quarter, 4'(i - LOOKAHEAD)};
    assign span_at[i] = at;
    for (w = 0; w < 2; w++) begin : g_passed
      instruction_shape u_shape (.predecoded(span[i +: 5]), .bytes(span_bytes[i +: 3]),
                                 .opcode_shape(opcode_shape[i +: 3]), .operand16_ahead(1'(w)),
                                 .length(span_length[w][i]), .shape(span_shape[w][i]));
      assign span_end[w][i] = 7'(at) + 7'(span_length[w][i]);
    end
  end
  endgenerate

  always_ff @(posedge clk) begin
    if (reset || redirect) begin
      in_flight <= 1'b0;
      next_block <= reset ? '0 : redirect_target[31:4];
      skip <= reset ? 4'd0 : redirect_target[3:0];
      head <= reset ? 7'd0 : {1'b0, quarter, redirect_target[3:0]};
      tail <= reset ? 7'd0 : {1'b0, quarter, redirect_target[3:0]};
    end else begin
      in_flight <= fetch_request;
      in_flight_block <= next_block;
      in_flight_skip <= skip;
      if (fetch_request) begin
        next_block <= next_block + 28'd1;
        skip <= 4'd0;
      end
      head <= next_head;
      if (in_flight) begin
        tail <= tail + 7'd16 - 7'(in_flight_skip);
        blocks[quarter] <= in_flight_block;
        tail_predecoded <= arriving[15:16-LOOKAHEAD];
        for (int b = 0; b < 16; b++) bytes[{quarter, 4'(b)}] <= fetch_bytes[8 * b +: 8];
        for (int k = 0; k < 16; k++) begin
          for (int p = 0; p < 2; p++) begin
            lengths[p][span_at[k]] <= span_length[p][k];
            ends[p][span_at[k]] <= span_end[p][k][5:0];
            wraps[p][span_at[k]] <= span_end[p][k][6];
            shapes[p][span_at[k]] <= span_shape[p][k];
          end
        end
        for (int b = 16 - LOOKAHEAD; b < 16; b++) for (int p = 0; p < 2; p++) lengths[p][{quarter, 4'(b)}] <= 4'd0;
      end
    end
  end
endmodule
