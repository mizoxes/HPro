// align: finds the next two instructions in the fetch ring and lines each
// up at byte 0 for its decoder (spec §4). The ring knows the length of an
// instruction starting at each byte, so the second instruction is found by
// reading the length at the head, then the length where the first ends: two
// small choices, not a decode. An instruction is whole when its length is
// known and its bytes are all in the ring. Combinational.
module align (
  input  logic [31:0][7:0]      bytes,         // the fetch ring
  input  logic [31:0][3:0]      lengths,       // an instruction's length from each byte (0: not known yet)
  input  logic [4:0]            head,
  input  logic [5:0]            available,     // valid bytes from the head
  output logic [1:0]            valid,         // whole instructions: the first, and the second after it
  output logic [1:0][3:0]       length,
  output logic [1:0][15:0][7:0] window         // each instruction at byte 0
);
  // the ring's sixteen bytes from a position
  function automatic logic [15:0][7:0] from(input logic [31:0][7:0] ring, input logic [4:0] start);
    for (int b = 0; b < 16; b++) from[b] = ring[start + 5'(b)];
  endfunction

  logic [3:0] first_length, second_length;
  logic [4:0] second;                          // where the second starts
  assign first_length = lengths[head];
  assign second = head + 5'(first_length);
  assign second_length = lengths[second];
  assign length = {second_length, first_length};
  assign window[0] = from(bytes, head);
  assign window[1] = from(bytes, second);

  logic first_whole;
  assign first_whole = first_length != 4'd0 && 6'(first_length) <= available;
  assign valid = {first_whole && second_length != 4'd0 && 6'(first_length) + 6'(second_length) <= available,
                  first_whole};
endmodule
