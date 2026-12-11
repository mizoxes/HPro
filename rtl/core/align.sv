// align: finds the next two instructions in the fetch ring and lines each
// up at byte 0 for its decoder (spec §4). The ring knows, for each byte,
// the length of an instruction starting there and where it ends, so the
// second instruction is where the first ends and the new head is where the
// second (or the first) ends: two small choices, no adder in the head's
// loop. An instruction is whole when its length is known and its bytes are
// all in the ring. The second goes with the first only when the two make
// at most four micro-ops (the micro-op queue's writes a clock), and not
// after a prefix alone (FORM_PREFIX: a clock for each prefix past one, as
// the Pentium Pro's). The first takes the ring's length and shape for a 66h
// passed on when a prefix alone left one (ahead66, a flop); the second never
// has one (it follows no prefix alone).
// An instruction's address is its ring half's block and its offset.
// Combinational.
module align (
  input  logic [31:0][7:0]      bytes,         // the fetch ring
  // [66h passed on][byte]:
  input  logic [1:0][31:0][3:0] lengths,       // an instruction's length from each byte (0: not known yet)
  input  logic [1:0][31:0][4:0] ends,          // where it ends
  input  logic [1:0][31:0]      wraps,         // the end is past the ring's last byte
  input  hpro_pkg::shape_t [1:0][31:0] shapes, // its shape (its micro-ops' count)
  input  logic [1:0][31:4]      half_block,    // the block in each half of the ring
  input  logic [5:0]            head,          // with its wrap bit
  input  logic [5:0]            available,     // bytes from the head
  input  logic                  take,          // the instructions found move on this clock
  input  logic                  ahead66,       // a prefix alone before the head left a 66h
  output logic [1:0]            valid,         // whole instructions: the first, and the second after it
  output logic [1:0][15:0][7:0] window,        // each instruction at byte 0
  output logic [1:0][3:0]       length,
  output hpro_pkg::shape_t [1:0] shape,
  output logic [1:0][31:0]      address,
  output logic [5:0]            next_head
);
  // the ring's sixteen bytes from a position
  function automatic logic [15:0][7:0] from(input logic [31:0][7:0] ring, input logic [4:0] start);
    for (int b = 0; b < 16; b++) from[b] = ring[start + 5'(b)];
  endfunction

  logic [4:0] first, second;                   // where each starts
  logic [3:0] first_length, second_length;
  logic [5:0] after_first;                     // the bytes left after the first
  logic       alone;                           // the first is a prefix alone
  assign first = head[4:0];
  assign alone = shapes[ahead66][first].opcode.form == hpro_pkg::FORM_PREFIX;
  assign first_length = lengths[ahead66][first];
  assign second = ends[ahead66][first];
  assign second_length = lengths[0][second];
  assign after_first = available - 6'(first_length);
  assign length = {second_length, first_length};
  assign shape = {shapes[0][second], shapes[ahead66][first]};
  assign window[0] = from(bytes, first);
  assign window[1] = from(bytes, second);
  assign address[0] = {half_block[first[4]], first[3:0]};
  assign address[1] = {half_block[second[4]], second[3:0]};

  logic first_whole, second_whole;
  assign first_whole = first_length != 4'd0 && 6'(first_length) <= available;
  assign second_whole = first_whole && !alone && second_length != 4'd0 && 6'(second_length) <= after_first
                        && 4'(shapes[ahead66][first].opcode.count) + 4'(shapes[0][second].opcode.count) <= 4'd4;
  assign valid = {second_whole, first_whole};
  always_comb begin
    next_head = head;
    if (take && second_whole) next_head = {head[5] ^ wraps[ahead66][first] ^ wraps[0][second], ends[0][second]};
    else if (take && first_whole) next_head = {head[5] ^ wraps[ahead66][first], second};
  end
endmodule
