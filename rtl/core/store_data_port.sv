// store_data_port: the store-data port after its grant (spec §4), a clock
// each:
//   read    the data: its register (as an integer port reads; and, as
//           there, cancelled when granted speculatively by a failure), a high
//           byte moved down, or the immediate;
//   data    a register whose producer was in an integer port's finishing
//           stage at read takes its result from the write stage; written
//           into the store's queue entry; the micro-op is done.
module store_data_port
  import hpro_pkg::*;
(
  input  logic                           clk,
  input  logic                           reset,
  input  logic                           flush,
  // the micro-op granted last clock, and its source (b)
  input  logic                           issue_valid,
  input  uop_t                           issue_uop,
  input  tag_t                           issue_tag,
  input  logic                           issue_in_rob,
  input  tag_t                           issue_source,
  input  store_position_t                issue_store,      // its store queue entry
  input  logic                           issue_speculative, // granted on a ready bit of age 1
  // the ROB's answer for its source, the architectural file, the integer finishing and write stages
  input  logic                           read_hit,
  input  logic [31:0]                    read_value,
  input  logic [REGISTERS-1:0][31:0]     architectural,
  input  logic [INTEGER_PORTS-1:0]       all_finishing_valid,
  input  tag_t [INTEGER_PORTS-1:0]       all_finishing_tag,
  input  logic [INTEGER_PORTS-1:0]       all_w_valid,
  input  tag_t [INTEGER_PORTS-1:0]       all_w_tag,
  input  logic [INTEGER_PORTS-1:0][31:0] all_w_result,
  // the load's write stage: its value (read by a consumer granted on its early wakeup), or its failure
  input  logic                           load_valid,
  input  tag_t                           load_tag,
  input  logic [31:0]                         load_value,
  input  logic                           load_failed,
  // the data stage: the store queue's write, and the ROB's completion
  output logic                           d_valid,
  output tag_t                           d_tag,
  output store_position_t                d_store,
  output logic [63:0]                    data      // (a fast string's eight bytes: the element repeated)
);
  logic [31:0]              register_read, d_data;    // the data as read
  logic                     d_high_byte;
  logic                     d_wide;              // eight bytes
  logic [1:0]               d_element;           // ... of elements of this size
  logic [INTEGER_PORTS-1:0] d_bypass;
  assign register_read = register_value(issue_uop.source_b, issue_in_rob, read_hit, read_value,
                                        architectural[issue_uop.source_b.number],
                                        producer_in(issue_in_rob, issue_source, all_w_valid, all_w_tag), all_w_result,
                                        load_producer(issue_in_rob, issue_source, load_valid, load_tag), load_value);
  always_ff @(posedge clk) begin
    d_valid <= !reset && !flush && issue_valid && !(issue_speculative && load_failed);
    d_tag <= issue_tag;
    d_store <= issue_store;
    d_data <= issue_uop.use_immediate ? issue_uop.immediate
            : issue_uop.source_b.high_byte ? {24'd0, register_read[15:8]} : register_read;
    d_high_byte <= issue_uop.source_b.high_byte;
    d_wide <= issue_uop.size == 2'd3;
    d_element <= issue_uop.function_code[1:0];
    d_bypass <= producer_in(issue_in_rob, issue_source, all_finishing_valid, all_finishing_tag);
  end
  logic [31:0] value, repeated;
  assign value = bypassed(d_data, d_bypass, d_high_byte, all_w_result);
  assign repeated = d_element == 2'd0 ? {4{value[7:0]}} : d_element == 2'd1 ? {2{value[15:0]}} : value;
  assign data = d_wide ? {repeated, repeated} : {32'd0, value};
endmodule
