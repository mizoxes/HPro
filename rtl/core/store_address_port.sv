// store_address_port: the store-address port after its grant (spec §4), a
// clock each:
//   read    the address's base and index (as an integer port reads; and,
//           as there, cancelled when granted speculatively by a failure);
//   address the linear address (a source whose producer was in an integer
//           port's finishing stage at read takes its result from the write
//           stage),
//           written with the size (and whether it is a locked
//           instruction's, the unlocking write) into the store's queue
//           entry; the micro-op is done. An x87 store's (data_pointer)
//           gives its segment's base too, for its offset (FDP's); an
//           eight-byte one not 4-aligned (a fast string's are aligned) is
//           done to take the assist (its long form stores dwords:
//           decoder.sv). Its offset (its own adder) and segment go to the
//           done stage's check (core.sv, segment_check.sv).
module store_address_port
  import hpro_pkg::*;
(
  input  logic                           clk,
  input  logic                           reset,
  input  logic                           flush,
  // the micro-op granted last clock, and its sources {b, a}
  input  logic                           issue_valid,
  input  uop_t                           issue_uop,
  input  tag_t                           issue_tag,
  input  logic [1:0]                     issue_in_rob,
  input  tag_t [1:0]                     issue_source,
  input  store_position_t                issue_store,      // its store queue entry
  input  logic                           issue_speculative, // granted on a ready bit of age 1
  // the ROB's answers for its sources, the architectural file, the integer finishing and write stages
  input  logic [1:0]                     read_hit,
  input  logic [1:0][31:0]               read_value,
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
  input  logic [SEGMENTS:0][31:0]        segment_base,   // (SEGMENT_LINEAR's 0)
  // the address stage: the store queue's write, and the ROB's completion
  output logic                           a_valid,
  output tag_t                           a_tag,
  output store_position_t                a_store,
  output logic [31:0]                    address,
  output logic [1:0]                     a_size,
  output logic                           a_unlocks,        // a locked instruction's store
  output logic                           a_data_pointer,
  output logic [31:0]                    a_segment_base,
  output logic [31:0]                    a_offset,         // the address before the segment's base
  output segment_t                       a_segment,
  output logic                           a_assists         // eight bytes not 4-aligned: the assist
);
  uop_t             a_uop;
  logic [31:0]      a_base, a_index;
  logic [1:0][INTEGER_PORTS-1:0] a_bypass;         // [source][from port]
  always_ff @(posedge clk) begin
    a_valid <= !reset && !flush && issue_valid && !(issue_speculative && load_failed);
    a_tag <= issue_tag;
    a_uop <= issue_uop;
    a_store <= issue_store;
    a_base <= register_value(issue_uop.source_a, issue_in_rob[0], read_hit[0], read_value[0],
                             architectural[issue_uop.source_a.number],
                             producer_in(issue_in_rob[0], issue_source[0], all_w_valid, all_w_tag), all_w_result,
                             load_producer(issue_in_rob[0], issue_source[0], load_valid, load_tag), load_value);
    a_index <= register_value(issue_uop.source_b, issue_in_rob[1], read_hit[1], read_value[1],
                              architectural[issue_uop.source_b.number],
                              producer_in(issue_in_rob[1], issue_source[1], all_w_valid, all_w_tag), all_w_result,
                              load_producer(issue_in_rob[1], issue_source[1], load_valid, load_tag), load_value);
    for (int j = 0; j < 2; j++) a_bypass[j] <= producer_in(issue_in_rob[j], issue_source[j], all_finishing_valid, all_finishing_tag);
  end
  assign a_size = a_uop.size;
  assign a_unlocks = a_uop.function_code[STORE_UNLOCKS];
  assign a_data_pointer = a_uop.data_pointer;
  assign a_segment_base = segment_base[a_uop.segment];
  assign a_assists = a_uop.size == 2'd3 && address[1:0] != 2'd0;
  assign a_segment = a_uop.segment;
  logic [31:0] base, index;
  assign base = bypassed(a_base, a_bypass[0], 1'b0, all_w_result);
  assign index = bypassed(a_index, a_bypass[1], 1'b0, all_w_result);
  address_unit u_address (.segment_base(a_segment_base), .base, .index, .scale(a_uop.scale),
                          .displacement(a_uop.immediate), .linear(address));
  address_unit u_offset (.segment_base(32'd0), .base, .index, .scale(a_uop.scale),
                         .displacement(a_uop.immediate), .linear(a_offset));
endmodule
