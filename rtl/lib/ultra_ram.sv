// ultra_ram: a simple dual-port RAM of 128-bit words with byte enables, in
// the ZU7EV's UltraRAM (block RAM elsewhere). One write port and one read
// port on one clock: the addresses and the write's inputs are captured at a
// clock's end; the read data is the captured word two clocks later (the
// RAM's own register, then its output register: UltraRAM's timing at the
// core's clock). A read of the word being written at the same edge gives the
// old value. The words start at zero (Verilator's; the RAM's at
// configuration).
module ultra_ram #(
  parameter int WORDS = 16384,
  parameter int ADDRESS = $clog2(WORDS)
) (
  input  logic               clk,
  input  logic [ADDRESS-1:0] read_address,
  output logic [127:0]       read_data,       // the word read two edges ago
  input  logic               write,
  input  logic [ADDRESS-1:0] write_address,
  input  logic [15:0]        write_bytes,     // the bytes written
  input  logic [127:0]       write_data
);
  (* ram_style = "ultra" *) logic [127:0] words [WORDS];
  logic [127:0] read_word;
  always_ff @(posedge clk) begin
    for (int b = 0; b < 16; b++)
      if (write && write_bytes[b]) words[write_address][8*b +: 8] <= write_data[8*b +: 8];
    read_word <= words[read_address];
    read_data <= read_word;
  end
endmodule
