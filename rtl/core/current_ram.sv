// current_ram: a multiport_ram whose reads give each word as it is after the
// writes of the edge that captured the read's address: those writes, which
// the RAM's read missed, are kept a clock (flops) and passed to the reads of
// their words. A clock's writes are to different words.
module current_ram #(
  parameter int WORDS  = 32,
  parameter int WIDTH  = 32,
  parameter int WRITES = 1,
  parameter int READS  = 1,
  parameter int ADDRESS = $clog2(WORDS)
) (
  input  logic                              clk,
  input  logic                              reset,
  input  logic [WRITES-1:0]                 write,
  input  logic [WRITES-1:0][ADDRESS-1:0]    write_address,
  input  logic [WRITES-1:0][WIDTH-1:0]      write_data,
  input  logic [READS-1:0][ADDRESS-1:0]     read_address,
  output logic [READS-1:0][WIDTH-1:0]       read_data       // the words at the read addresses of the last edge
);
  logic [READS-1:0][WIDTH-1:0]    read;
  multiport_ram #(.WORDS(WORDS), .WIDTH(WIDTH), .WRITES(WRITES), .READS(READS)) u_words (
    .clk, .write, .write_address, .write_data, .read_address, .read_data(read));
  logic [WRITES-1:0]              passed;
  logic [WRITES-1:0][ADDRESS-1:0] passed_address;
  logic [WRITES-1:0][WIDTH-1:0]   passed_data;
  logic [READS-1:0][ADDRESS-1:0]  reading;
  always_ff @(posedge clk) begin
    passed <= reset ? '0 : write;
    passed_address <= write_address;
    passed_data <= write_data;
    reading <= read_address;
  end
  always_comb
    for (int r = 0; r < READS; r++) begin
      read_data[r] = read[r];
      for (int w = 0; w < WRITES; w++) if (passed[w] && passed_address[w] == reading[r]) read_data[r] = passed_data[w];
    end
endmodule
