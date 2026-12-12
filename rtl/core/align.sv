// align: finds the next two instructions in the fetch ring and lines each
// up at byte 0 for its decoder (spec §4). The ring knows, for each byte,
// the length of an instruction starting there and where it ends, so the
// second instruction is where the first ends and the new head is where the
// second (or the first) ends: two small choices, no adder in the head's
// loop. An instruction is whole when its length is known and its bytes are
// all in the ring. The second goes with the first only when the two make
// at most four micro-ops (the micro-op queue's writes a clock), or after a
// string instruction (counted four: alone) when it has one at most (it goes
// in the string's last clock, which gives three at most:
// string_sequencer.sv), and not after a prefix alone (FORM_PREFIX: a clock for each prefix past one, as
// the Pentium Pro's). The first takes the ring's length and shape for a 66h
// passed on when a prefix alone left one (ahead66, a flop); the second never
// has one (it follows no prefix alone).
// A quarter where fetch turned (fetch_queue.sv) jumps: an instruction ending
// where its branch ends (`jumped`) goes on at the next quarter's start, once
// that block is there (the tail past its first byte), and no second goes
// with it; one crossing from a quarter that jumps into the next is not
// given (`crossing`: those bytes are the target's, so the entry is stale).
// An instruction's address is its ring quarter's block and its offset.
// After an assist's flush (`long_form`), the first instruction but a prefix
// alone is the assisted one: it goes alone, its form FORM_ROUTINE (count
// four), and its decoder gives its long form (decoder.sv).
// Combinational.
module align (
  input  logic [63:0][7:0]      bytes,         // the fetch ring (four blocks)
  // [66h passed on][byte]:
  input  logic [1:0][63:0][3:0] lengths,       // an instruction's length from each byte (0: not known yet)
  input  logic [1:0][63:0][5:0] ends,          // where it ends
  input  logic [1:0][63:0]      wraps,         // the end is past the ring's last byte
  input  hpro_pkg::shape_t [1:0][63:0] shapes, // its shape (its micro-ops' count)
  input  logic [3:0][31:4]      blocks,        // the block in each quarter of the ring
  input  logic [6:0]            head,          // with its wrap bit
  input  logic [6:0]            available,     // bytes from the head
  input  logic                  take,          // the instructions found move on this clock
  input  logic                  ahead66,       // a prefix alone before the head left a 66h
  input  logic                  long_form,     // the first, unless a prefix alone, is an assist's: alone, long
  input  logic [6:0]            tail,          // past the newest byte, with its wrap bit
  input  logic [3:0]            jumps,         // each quarter's jump: there is one
  input  logic [3:0][5:0]       jump_from,     // ... where it is (the position after its branch)
  input  logic [3:0][3:0]       starts,        // each quarter's first byte
  output logic [1:0]            valid,         // whole instructions: the first, and the second after it
  output logic [1:0][15:0][7:0] window,        // each instruction at byte 0
  output logic [1:0][3:0]       length,
  output hpro_pkg::shape_t [1:0] shape,
  output logic [1:0][31:0]      address,
  output logic [1:0][5:0]       at,            // each one's first byte in the ring
  output logic [1:0][5:0]       last,          // each one's last byte in the ring
  output logic [1:0]            jumped,        // ... is a jump's branch
  output logic                  crossing,      // the first crosses out of a quarter that jumps
  output logic [6:0]            next_head
);
  // the ring's sixteen bytes from a position
  function automatic logic [15:0][7:0] from(input logic [63:0][7:0] ring, input logic [5:0] start);
    for (int b = 0; b < 16; b++) from[b] = ring[start + 6'(b)];
  endfunction

  logic [5:0] first, second;                   // where each starts
  logic [3:0] first_length, second_length;
  logic [6:0] after_first;                     // the bytes left after the first
  logic       alone;                           // the first is a prefix alone
  assign first = head[5:0];
  assign alone = shapes[ahead66][first].opcode.form == hpro_pkg::FORM_PREFIX;
  assign first_length = lengths[ahead66][first];
  assign second = ends[ahead66][first];
  assign second_length = lengths[0][second];
  assign after_first = available - 7'(first_length);
  assign length = {second_length, first_length};
  logic assisted;                              // the first is the assist's
  assign assisted = long_form && !alone;
  always_comb begin
    shape = {shapes[0][second], shapes[ahead66][first]};
    if (assisted) begin
      shape[0].opcode.form = hpro_pkg::FORM_ROUTINE;
      shape[0].opcode.count = 3'd4;
    end
  end
  assign window[0] = from(bytes, first);
  assign window[1] = from(bytes, second);
  assign address[0] = {blocks[first[5:4]], first[3:0]};
  assign address[1] = {blocks[second[5:4]], second[3:0]};
  assign at = {second, first};

  // a jump at an instruction's end, its quarter, and where the stream goes on (whether its block is there)
  logic [1:0]      jumping, ready;
  logic [1:0][1:0] jump_quarter;
  logic [1:0][5:0] resume;
  logic [5:0]      second_end;
  assign second_end = ends[0][second];
  always_comb
    for (int i = 0; i < 2; i++) begin
      jumping[i] = 1'b0;
      jump_quarter[i] = 2'd0;
      for (int q = 0; q < 4; q++)
        if (jumps[q] && jump_from[q] == (i == 0 ? second : second_end)) begin
          jumping[i] = 1'b1;
          jump_quarter[i] = 2'(q);
        end
      resume[i] = {jump_quarter[i] + 2'd1, starts[jump_quarter[i] + 2'd1]};
      ready[i] = tail[5:0] != {jump_quarter[i] + 2'd1, 4'd0};
    end
  assign jumped = jumping;
  assign last = {second_end - 6'd1, second - 6'd1};
  // crossing: from the first's quarter, which jumps, into the next (not at its jump)
  assign crossing = first_length != 4'd0 && jumps[first[5:4]] && second[5:4] == first[5:4] + 2'd1 && !jumping[0];

  logic first_whole, second_whole;
  assign first_whole = first_length != 4'd0 && 7'(first_length) <= available && !crossing
                       && (!jumping[0] || ready[0]);
  assign second_whole = first_whole && !alone && !assisted && !jumping[0] && second_length != 4'd0
                        && 7'(second_length) <= after_first && (!jumping[1] || ready[1])
                        && !(jumps[second[5:4]] && second_end[5:4] == second[5:4] + 2'd1 && !jumping[1])
                        && (shapes[ahead66][first].opcode.form == hpro_pkg::FORM_STRING
                            ? shapes[0][second].opcode.count <= 3'd1
                            : 4'(shapes[ahead66][first].opcode.count) + 4'(shapes[0][second].opcode.count) <= 4'd4);
  assign valid = {second_whole, first_whole};
  // the new head: past the second, or the first; at a jump, where the stream goes on (its wrap bit flipping
  // when that is below the head: the ring's end passed)
  always_comb begin
    next_head = head;
    if (take && second_whole)
      next_head = jumping[1] ? {head[6] ^ (resume[1] < head[5:0]), resume[1]}
                             : {head[6] ^ wraps[ahead66][first] ^ wraps[0][second], second_end};
    else if (take && first_whole)
      next_head = jumping[0] ? {head[6] ^ (resume[0] < head[5:0]), resume[0]}
                             : {head[6] ^ wraps[ahead66][first], second};
  end
endmodule
