// multiport_ram, as the FO4 flow sees it (spec §3 rules 1 and 11): rtl/lib/multiport_ram.sv with each block
// RAM copy a black box (as fo4/block_ram.sv: a registered RAM's timing is a flop's), and its live value table
// and the choice of copy as they are, logic the flow times.
(* blackbox *)
module multiport_copy #(
  parameter int DEPTH = 32,
  parameter int WIDTH = 32,
  parameter int ADDRESS = $clog2(DEPTH)
) (
  input  logic               clk,
  input  logic               write,
  input  logic [ADDRESS-1:0] write_address,
  input  logic [WIDTH-1:0]   write_data,
  input  logic [ADDRESS-1:0] read_address,
  output logic [WIDTH-1:0]   read_data        // the word read at the last edge
);
endmodule

module multiport_ram #(
  parameter int WORDS  = 32,
  parameter int WIDTH  = 32,
  parameter int WRITES = 1,
  parameter int READS  = 1,
  parameter int ADDRESS = $clog2(WORDS)
) (
  input  logic                              clk,
  input  logic [WRITES-1:0]                 write,
  input  logic [WRITES-1:0][ADDRESS-1:0]    write_address,
  input  logic [WRITES-1:0][WIDTH-1:0]      write_data,
  input  logic [READS-1:0][ADDRESS-1:0]     read_address,
  output logic [READS-1:0][WIDTH-1:0]       read_data
);
  localparam int WRITER = WRITES > 1 ? $clog2(WRITES) : 1;
  localparam int DEPTH = 2 ** ADDRESS;
  logic [WRITER-1:0]                       live [DEPTH];
  logic [READS-1:0][WRITER-1:0]            read_live;
  logic [WRITES-1:0][READS-1:0][WIDTH-1:0] copy_data;
  always_ff @(posedge clk) begin
    for (int w = 0; w < WRITES; w++) if (write[w]) live[write_address[w]] <= WRITER'(w);
    for (int r = 0; r < READS; r++) read_live[r] <= live[read_address[r]];
  end
  genvar w, r;
  generate
  for (w = 0; w < WRITES; w++) begin : g_write
    for (r = 0; r < READS; r++) begin : g_read
      multiport_copy #(.DEPTH(DEPTH), .WIDTH(WIDTH)) u_copy (.clk, .write(write[w]),
        .write_address(write_address[w]), .write_data(write_data[w]), .read_address(read_address[r]),
        .read_data(copy_data[w][r]));
    end
  end
  endgenerate
  always_comb for (int k = 0; k < READS; k++) read_data[k] = copy_data[read_live[k]][k];
endmodule
