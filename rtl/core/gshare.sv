// gshare: the conditional branches' direction counters (spec §4,
// step4_plan.md M4b): 2^16 two-bit counters in 4K rows of 16. A row is read
// with each block fetch asks for (the block's bits 15:4 xor the history's)
// and given the clock after, as the block arrives; a branch's counter is at
// the offset of its last byte xor the history's low four bits (the model's
// eip xor history, a row's columns its offsets permuted). Sixteen columns of
// 4K x 2 (an M10K each); one counter written a clock (training, at commit).
// A counter is kept xor 01, so the RAM's zeros start each at 1, weakly not
// taken (the model's start).
module gshare
  import hpro_pkg::*;
(
  input  logic                   clk,
  input  logic [GSHARE_ROW-1:0]  read_row,        // asked for this clock
  output logic [15:0][1:0]       counters,        // the row read last clock
  input  logic                   write,
  input  logic [GSHARE_ROW-1:0]  write_row,
  input  logic [3:0]             write_column,
  input  logic [1:0]             write_counter
);
  genvar c;
  generate
  for (c = 0; c < 16; c++) begin : g_column
    logic [1:0] column [GSHARE_ROWS];
    logic [1:0] stored;
    always_ff @(posedge clk) begin
      if (write && write_column == 4'(c)) column[write_row] <= write_counter ^ 2'b01;
      stored <= column[read_row];
    end
    assign counters[c] = stored ^ 2'b01;
  end
  endgenerate
endmodule
