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
// An instruction's address is its ring quarter's block and its offset.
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
  output logic [1:0]            valid,         // whole instructions: the first, and the second after it
  output logic [1:0][15:0][7:0] window,        // each instruction at byte 0
  output logic [1:0][3:0]       length,
  output hpro_pkg::shape_t [1:0] shape,
  output logic [1:0][31:0]      address,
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
  assign shape = {shapes[0][second], shapes[ahead66][first]};
  assign window[0] = from(bytes, first);
  assign window[1] = from(bytes, second);
  assign address[0] = {blocks[first[5:4]], first[3:0]};
  assign address[1] = {blocks[second[5:4]], second[3:0]};

  logic first_whole, second_whole;
  assign first_whole = first_length != 4'd0 && 7'(first_length) <= available;
  assign second_whole = first_whole && !alone && second_length != 4'd0 && 7'(second_length) <= after_first
                        && (shapes[ahead66][first].opcode.form == hpro_pkg::FORM_STRING
                            ? shapes[0][second].opcode.count <= 3'd1
                            : 4'(shapes[ahead66][first].opcode.count) + 4'(shapes[0][second].opcode.count) <= 4'd4);
  assign valid = {second_whole, first_whole};
  always_comb begin
    next_head = head;
    if (take && second_whole) next_head = {head[6] ^ wraps[ahead66][first] ^ wraps[0][second], ends[0][second]};
    else if (take && first_whole) next_head = {head[6] ^ wraps[ahead66][first], second};
  end
endmodule
