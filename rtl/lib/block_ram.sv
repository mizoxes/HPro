// block_ram: a simple dual-port RAM of dwords with byte enables (spec §3
// rule 11): a block RAM for 256 words (the XCK26's RAMB18, a Cyclone V's
// M10K). One write port and one read port on one clock: the addresses and
// the write's inputs are captured at a clock's end, and the read data is the
// captured word in the next clock. A read of the word being written at the
// same edge gives the old value. The words start at zero (as the FPGA's
// configuration leaves them, and Verilator's).
// (A statement for each byte, as Intel's template: Quartus Standard infers no
// RAM from a loop over the bytes; and the words flat, as Vivado infers a block
// RAM only from slices of a vector, not from a packed array's bytes.)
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
  logic [31:0] words [WORDS];
  always_ff @(posedge clk) begin
    if (write) begin
      if (write_bytes[0]) words[write_address][7:0] <= write_data[7:0];
      if (write_bytes[1]) words[write_address][15:8] <= write_data[15:8];
      if (write_bytes[2]) words[write_address][23:16] <= write_data[23:16];
      if (write_bytes[3]) words[write_address][31:24] <= write_data[31:24];
    end
    read_data <= words[read_address];
  end
endmodule
