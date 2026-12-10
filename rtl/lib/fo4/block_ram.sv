// block_ram, as the FO4 flow sees it (spec §3 rules 1 and 11): rtl/lib/block_ram.sv's ports as a black box.
// The flow's cells (osu035) have no RAM, and Yosys would make the words flops; a registered RAM's timing is
// a flop's, so its outputs start paths and its inputs end them, as the box's do.
(* blackbox *)
module block_ram #(
  parameter int WORDS = 256,                  // the words
  parameter int ADDRESS = $clog2(WORDS)
) (
  input  logic               clk,
  input  logic [ADDRESS-1:0] read_address,
  output logic [31:0]        read_data,       // the word read at the last edge
  input  logic               write,
  input  logic [ADDRESS-1:0] write_address,
  input  logic [3:0]         write_bytes,     // the bytes written
  input  logic [31:0]        write_data
);
endmodule
