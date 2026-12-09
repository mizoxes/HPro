// explore_regfile: the integer result registers, alone, to measure their
// ALMs and Fmax against entries and ports (step 3, the performance model's
// rob_entries and the ports' register reads). Not a design block. Flops
// with a write decoder per port and a multiplexer per read port: the form a
// many-ported file takes on an FPGA whose block RAMs have two ports. Each
// clock: WRITES results written, READS operands read, all registered.
module explore_regfile #(
  parameter int ENTRIES = 32,
  parameter int WIDTH   = 32,
  parameter int WRITES  = 4,                 // two ALUs, the load port, one more (the x87's moves)
  parameter int READS   = 9                  // two an ALU, load base and index, store base, index, data
) (
  input  logic                                   clk,
  input  logic [WRITES-1:0]                      write_valid,
  input  logic [WRITES-1:0][$clog2(ENTRIES)-1:0] write_index,
  input  logic [WRITES-1:0][WIDTH-1:0]           write_data,
  input  logic [READS-1:0][$clog2(ENTRIES)-1:0]  read_index,
  output logic [READS-1:0][WIDTH-1:0]            read_data
);
  localparam int INDEX = $clog2(ENTRIES);

  logic [WRITES-1:0]                        write_valid_q;
  logic [WRITES-1:0][INDEX-1:0]             write_index_q;
  logic [WRITES-1:0][WIDTH-1:0]             write_data_q;
  logic [READS-1:0][INDEX-1:0]              read_index_q;
  logic [ENTRIES-1:0][WIDTH-1:0]            entry;
  always_ff @(posedge clk) begin
    write_valid_q <= write_valid; write_index_q <= write_index; write_data_q <= write_data;
    read_index_q <= read_index;
    for (int w = 0; w < WRITES; w++)          // (two writes never name one entry: each result has its own)
      if (write_valid_q[w]) entry[write_index_q[w]] <= write_data_q[w];
    for (int r = 0; r < READS; r++) read_data[r] <= entry[read_index_q[r]];
  end
endmodule
