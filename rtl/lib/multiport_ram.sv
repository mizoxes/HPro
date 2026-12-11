// multiport_ram: WORDS words of WIDTH bits with WRITES write ports and
// READS read ports, on one clock, built of block RAMs (spec §3 rule 11): a
// copy of the words for each write port and read port (written by that
// write port, read by that read port), and a live value table in flops
// naming each word's last writer. A clock's writes are to different words.
// A read's address is captured at a clock's end and its word given in the
// next clock, as it was before that edge's writes (the caller bypasses a
// word written then). The words start at zero (as the FPGA's configuration
// leaves them, and Verilator's), their last writer port 0. (The blocks hold
// a power of two of words: Quartus makes no RAM of another depth.)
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
  output logic [READS-1:0][WIDTH-1:0]       read_data       // the words at the read addresses of the last edge
);
  localparam int WRITER = WRITES > 1 ? $clog2(WRITES) : 1;
  localparam int DEPTH = 2 ** ADDRESS;
  logic [WRITER-1:0]                       live [DEPTH];
  logic [READS-1:0][WRITER-1:0]            read_live;   // the word's last writer, as read
  logic [WRITES-1:0][READS-1:0][WIDTH-1:0] copy_data;
  always_ff @(posedge clk) begin
    for (int w = 0; w < WRITES; w++) if (write[w]) live[write_address[w]] <= WRITER'(w);
    for (int r = 0; r < READS; r++) read_live[r] <= live[read_address[r]];
  end
  genvar w, r;
  generate
  for (w = 0; w < WRITES; w++) begin : g_write
    for (r = 0; r < READS; r++) begin : g_read
      (* ramstyle = "M10K, no_rw_check" *) logic [WIDTH-1:0] words [DEPTH];
      always_ff @(posedge clk) begin
        if (write[w]) words[write_address[w]] <= write_data[w];
        copy_data[w][r] <= words[read_address[r]];
      end
    end
  end
  endgenerate
  always_comb for (int k = 0; k < READS; k++) read_data[k] = copy_data[read_live[k]][k];
endmodule
