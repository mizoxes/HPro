// front_end: the in-order front of the core (spec §4), a clock each:
//   fetch  the fetch queue asks memory for 16-byte blocks in order;
//   align  up to two instructions found at the ring's head, each lined up
//          (two only when they make four micro-ops at most, and not after a
//          prefix alone: align.sv);
//   decode each into its micro-ops, registered as each decoder's (an
//          instruction past four micro-ops stays, alone, for as many clocks
//          as it takes: the sequencer's, decoder.sv; a string instruction's
//          are string_sequencer.sv's, and the second, if any, goes in its
//          last clock);
//   queue  placed in order (the first instruction's micro-ops, then the
//          second's) into the micro-op queue, whose head rename reads.
// The stages move together, when the queue has room for four. A flush (a
// redirect at retirement) empties them all and fetch starts again at its
// target. DF is decode's (hpro_pkg): the decoders pass it from one
// instruction to the next as their instructions move on; a flush starts it
// again from the committed DF. ID too (only a flush changes it). So are the
// prefixes alone (decoder.sv); a flush drops them.
module front_end
  import hpro_pkg::*;
#(
  parameter int READS = 3                     // micro-ops rename may take a clock
) (
  input  logic                           clk,
  input  logic                           reset,
  input  logic                           flush,
  input  logic [31:0]                    flush_target,
  input  logic                           flush_direction,   // the committed DF
  input  logic                           flush_identification,   // ... and ID
  // instruction memory: a block asked for in one clock is answered in the next
  output logic                           fetch_request,
  output logic [31:4]                    fetch_block,
  input  logic [127:0]                   fetch_bytes,
  // a REP string's batch, as an integer port writes its setup, and a predicted batch found wrong
  // (string_sequencer.sv)
  input  logic                           string_setup,
  input  string_batch_t                  string_batch,
  input  logic                           string_miss,
  input  logic [31:0]                    string_miss_eip,
  // the micro-op queue's head
  output logic [READS-1:0]               head_valid,
  output uop_t [READS-1:0]               head_uop,
  input  logic [$clog2(READS + 1)-1:0]   read_count      // the first read_count leave this clock
);
  // fetch and align: up to two instructions a clock
  logic [63:0][7:0] ring_bytes;          // (a ring of four blocks: fetch_queue.sv)
  logic [1:0][63:0][3:0] ring_lengths;   // [66h passed on][byte]
  logic [1:0][63:0][5:0] ring_ends;
  logic [1:0][63:0]      ring_wraps;
  shape_t [1:0][63:0]    ring_shapes;
  logic [3:0][31:4] ring_blocks;
  logic [6:0]       ring_head, next_head, available;
  fetch_queue u_fetch (.clk, .reset, .fetch_request, .fetch_block, .fetch_bytes, .bytes(ring_bytes),
                       .lengths(ring_lengths), .ends(ring_ends), .wraps(ring_wraps), .shapes(ring_shapes),
                       .blocks(ring_blocks), .head(ring_head), .available, .next_head, .redirect(flush),
                       .redirect_target(flush_target));

  // decode moves on when the micro-op queue has room for four micro-ops; the aligned instructions with it,
  // unless the first has more clocks (moves)
  logic                  room, advance, hold, moves;
  logic [1:0]            found;
  logic [1:0][15:0][7:0] found_window;
  logic [1:0][3:0]       found_length;
  shape_t [1:0]          found_shape;
  logic [1:0][31:0]      found_address;
  assign advance = room && !flush;
  assign moves = advance && !hold;
  // a 66h alone passed on to the next instruction (ahead66): kept by a prefix alone, dropped by any other
  logic             ahead66;
  align u_align (.bytes(ring_bytes), .lengths(ring_lengths), .ends(ring_ends), .wraps(ring_wraps),
                 .shapes(ring_shapes), .blocks(ring_blocks), .head(ring_head), .available, .take(moves), .ahead66,
                 .valid(found), .window(found_window), .length(found_length), .shape(found_shape),
                 .address(found_address), .next_head);
  function automatic logic passes66(input logic passed, input shape_t shape, input logic [7:0] first_byte);
    passes66 = shape.opcode.form == FORM_PREFIX && (passed || first_byte == 8'h66);
  endfunction
  always_ff @(posedge clk) begin
    if (reset || flush) ahead66 <= 1'b0;
    else if (moves && found[1]) ahead66 <= passes66(1'b0, found_shape[1], found_window[1][0]);
    else if (moves && found[0]) ahead66 <= passes66(ahead66, found_shape[0], found_window[0][0]);
  end

  logic [1:0]            aligned;
  logic [1:0][15:0][7:0] aligned_window;
  logic [1:0][3:0]       aligned_length;
  shape_t [1:0]          aligned_shape;
  logic [1:0][31:0]      aligned_eip;
  always_ff @(posedge clk) begin
    if (reset || flush) aligned <= '0;
    else if (moves) begin
      aligned <= found;
      aligned_window <= found_window;
      aligned_length <= found_length;
      aligned_shape <= found_shape;
      aligned_eip <= found_address;
    end
  end

  // decode, registered; then placed in order into the queue
  localparam int SLOTS = UOPS_PER_INSTRUCTION;
  uop_t [1:0][SLOTS-1:0] decoder_uops, decoding;   // the decoders'; what each gives (a string: the sequencer's)
  logic                  direction;         // DF before the aligned instructions
  logic                  identification;    // ID
  logic [1:0]            direction_after;   // ... after each
  prefixes_t             prefixes;          // the prefixes alone before the first (the aligner pairs no
                                            // instruction after a prefix alone: the second has its own)
  prefixes_t [1:0]       prefixes_after;    // ... after each
  string_t [1:0]         string_instruction;   // a string instruction's description (the first's)
  logic [1:0][2:0]       decoder_count, count;   // each one's micro-ops this clock
  logic [1:0]            decoder_more, more;     // ... and another clock follows (the first's: the sequencer's)
  logic [4:0]            step;              // the first's clock within it
  genvar d;
  generate
  for (d = 0; d < 2; d++) begin : g_decoder
    decoder #(.SEQUENCER(d == 0)) u_decoder (
      .window(aligned_window[d]), .length(aligned_length[d]), .eip(aligned_eip[d]), .shape(aligned_shape[d]),
      .direction(d == 0 ? direction : direction_after[0]), .identification, .prefixes(d == 0 ? prefixes : '0),
      .step(d == 0 ? step : 5'd0), .uops(decoder_uops[d]), .count(decoder_count[d]), .more(decoder_more[d]),
      .direction_after(direction_after[d]), .prefixes_after(prefixes_after[d]),
      .string_instruction(string_instruction[d]));
  end
  endgenerate
  // a string instruction's micro-ops are the string sequencer's (the aligner pairs none with it)
  string_t               string_first;
  uop_t [SLOTS-1:0]      string_uops;
  logic [2:0]            string_count;
  logic                  string_more;
  assign string_first = aligned[0] ? string_instruction[0] : '0;
  logic [1:0] giving;                       // each decoder gives its micro-ops this clock (the second, in the
  assign giving = {aligned[1] && !hold, aligned[0]};   // first's last)
  // ECX, ESI and EDI as the instructions decoded leave them, while the last to write each is MOV r, imm32 (a
  // REP's batch is predicted from them: the sequencer's check catches a wrong one, as on a path a flush
  // discards)
  localparam logic [2:0][3:0] KNOWN = {4'd7, 4'd6, 4'd1};   // (string_sequencer's order)
  logic [2:0]       known;
  logic [2:0][31:0] known_value;
  always_ff @(posedge clk)
    if (reset || flush) known <= '0;
    else if (advance)
      for (int i = 0; i < 2; i++)
        for (int k = 0; k < SLOTS; k++)
          for (int r = 0; r < 3; r++)
            if (giving[i] && 3'(k) < count[i] && decoding[i][k].destination.valid
                && decoding[i][k].destination.number == KNOWN[r]) begin
              known[r] <= decoding[i][k].kind == KIND_MOVE && decoding[i][k].use_immediate
                       && decoding[i][k].size == 2'd2;
              known_value[r] <= decoding[i][k].immediate;
            end
  string_sequencer u_strings (.clk, .reset, .flush, .instruction(string_first), .advance, .setup(string_setup),
                              .batch(string_batch), .miss(string_miss), .miss_eip(string_miss_eip), .known,
                              .known_value, .followed(aligned[1]),
                              .uops(string_uops), .count(string_count), .more(string_more));
  always_comb begin
    decoding = decoder_uops;
    count = decoder_count;
    more = decoder_more;
    if (string_first.valid) begin
      decoding[0] = string_uops;
      count[0] = string_count;
      more[0] = string_more;
    end
  end
  assign hold = aligned[0] && more[0];
  uop_t [1:0][SLOTS-1:0] decoded;
  logic [1:0]            decoded_valid;
  logic [1:0][2:0]       decoded_count;
  always_ff @(posedge clk) begin
    if (reset || flush) decoded_valid <= '0;
    else if (advance) begin
      decoded_valid <= giving;
      if (aligned[0] && !hold) direction <= aligned[1] ? direction_after[1] : direction_after[0];
      if (aligned[0] && !hold) prefixes <= aligned[1] ? prefixes_after[1] : prefixes_after[0];
      decoded <= decoding;
      decoded_count <= count;
    end
    if (reset || flush) step <= 5'd0;
    else if (advance) step <= hold ? step + 5'd1 : 5'd0;
    if (reset) {identification, direction} <= 2'b00;
    else if (flush) {identification, direction} <= {flush_identification, flush_direction};
    if (reset || flush) prefixes <= '0;
  end
  uop_t [SLOTS-1:0]      placed;
  logic [SLOTS-1:0]      placed_valid;
  always_comb
    for (int i = 0; i < SLOTS; i++)
      // (the aligner pairs instructions of four micro-ops at most)
      if (i < int'(decoded_count[0])) begin
        placed_valid[i] = decoded_valid[0];
        placed[i] = decoded[0][i];
      end else begin
        placed_valid[i] = decoded_valid[1] && i - int'(decoded_count[0]) < int'(decoded_count[1]);
        placed[i] = decoded[1][2'(i - int'(decoded_count[0]))];
      end
  uop_queue #(.WRITES(SLOTS), .READS(READS)) u_uops (
    .clk, .reset, .flush, .write(advance ? placed_valid : '0), .write_uop(placed),
    .room, .head_valid, .head_uop, .read_count);

endmodule
