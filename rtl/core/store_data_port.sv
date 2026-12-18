// store_data_port: the store-data port after its grant (spec §4), a clock
// each:
//   read    the data: its register (as an integer port reads; and, as
//           there, cancelled when granted speculatively by a failure), a high
//           byte moved down, or the immediate; an x87 store's (its x87
//           format), the x87 value, source a, as the x87 port reads it, and
//           the control word, its register;
//   data    a register whose producer was in its finishing stage at read
//           takes its result from its write stage, an x87 value whose
//           producer was in the x87 port's finishing stage or the load's
//           write stage takes it from that port's write stage or the load's
//           result; FST's value converted
//           (x87_store_convert.sv) or FIST's (x87_store_integer.sv) with
//           the flags it raises, or FSTP m80's piece of it as it is
//           (raising none), or a dword of any (an assist's long form);
//           written into the store's queue entry; the micro-op is done.
module store_data_port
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
  // the ROB's answer for its source, the architectural file, the producers' finishing and write stages
  input  logic                           read_hit,
  input  logic [31:0]                    read_value,
  input  logic [REGISTERS-1:0][31:0]     architectural,
  input  logic [PRODUCERS-1:0]           all_finishing_valid,
  input  tag_t [PRODUCERS-1:0]           all_finishing_tag,
  input  logic [PRODUCERS-1:0]           all_w_valid,
  input  tag_t [PRODUCERS-1:0]           all_w_tag,
  input  logic [PRODUCERS-1:0][31:0]     all_w_result,
  // the load's write stage (its finishing stage: its failure drops a consumer granted on its early wakeup), and
  // its result (an x87 value's write stage)
  input  logic                           load_valid,
  input  tag_t                           load_tag,
  input  logic                           load_failed,
  input  logic                           load_result_valid,
  input  tag_t                           load_result_tag,
  input  x87_value_t                     load_result_x87_value,
  // FST's value: the ROB's answer for a, the x87 file, the x87 port's execute and write stages
  input  logic                           x87_read_hit,
  input  x87_word_t                      x87_read_value,
  input  x87_word_t [X87_WORDS-1:0]      x87_file,
  input  logic                           x87_finishing_valid,
  input  tag_t                           x87_finishing_tag,
  input  logic                           x87_w_valid,
  input  tag_t                           x87_w_tag,
  input  x87_word_t                      x87_w_result,
  // the data stage: the store queue's write, and the ROB's completion
  output logic                           d_valid,
  output tag_t                           d_tag,
  output store_position_t                d_store,
  output logic [63:0]                    data,     // (a fast string's eight bytes: the element repeated)
  output logic                           d_x87_store,  // an x87 store's (its format not none): ...
  output x87_raised_t                    d_raised      // ... the flags it raises
);
  logic [31:0]              register_read, d_data;    // the data as read
  logic                     d_high_byte;
  logic [1:0]               d_size;
  logic                     d_wide;              // eight bytes
  assign d_wide = d_size == 2'd3;
  logic [1:0]               d_element;           // ... of elements of this size
  x87_format_t              d_format;
  logic [PRODUCERS-1:0]     d_bypass;
  assign register_read = register_value(issue_uop.source_b, issue_in_rob[1], read_hit, read_value,
                                        architectural[issue_uop.source_b.number],
                                        producer_in(issue_in_rob[1], issue_source[1], all_w_valid, all_w_tag),
                                        all_w_result);
  // FST's value as read (x87_port.sv's operand read), and whether its producer is in the x87 port's finishing
  // stage or the load's (the one whose result is written next clock)
  x87_value_t x87_read, d_x87;
  logic       d_x87_bypass, d_load_bypass;
  always_comb begin
    x87_read = issue_in_rob[0] && x87_read_hit ? x87_read_value.value
             : x87_file[5'(issue_uop.source_a.number - register_number_t'(X87_NAME))].value;
    if (issue_in_rob[0] && x87_w_valid && x87_w_tag == issue_source[0]) x87_read = x87_w_result.value;
    if (issue_in_rob[0] && load_result_valid && load_result_tag == issue_source[0]) x87_read = load_result_x87_value;
  end
  always_ff @(posedge clk) begin
    d_valid <= !reset && !flush && issue_valid && !(issue_speculative && load_failed);
    d_tag <= issue_tag;
    d_store <= issue_store;
    d_data <= issue_uop.use_immediate ? issue_uop.immediate
            : issue_uop.source_b.high_byte ? {24'd0, register_read[15:8]} : register_read;
    d_high_byte <= issue_uop.source_b.high_byte;
    d_size <= issue_uop.size;
    d_element <= issue_uop.function_code[1:0];
    d_bypass <= producer_in(issue_in_rob[1], issue_source[1], all_finishing_valid, all_finishing_tag);
    d_format <= issue_uop.x87_format;
    d_x87 <= x87_read;
    d_x87_bypass <= issue_in_rob[0] && x87_finishing_valid && x87_finishing_tag == issue_source[0];
    d_load_bypass <= issue_in_rob[0] && load_valid && load_tag == issue_source[0];
  end
  logic [31:0] value, repeated;
  assign value = bypassed(d_data, d_bypass, d_high_byte, all_w_result);
  assign repeated = d_element == 2'd0 ? {4{value[7:0]}} : d_element == 2'd1 ? {2{value[15:0]}} : value;
  // an x87 store's: FST's value converted, rounded by the control word's RC; FSTP m80's piece
  x87_value_t  x87_value;
  logic [63:0] converted;
  x87_raised_t converted_raised;
  assign x87_value = d_x87_bypass ? x87_w_result.value : d_load_bypass ? load_result_x87_value : d_x87;
  logic        double, converts;
  assign double = d_format == X87_FORMAT_DOUBLE || d_format == X87_FORMAT_DOUBLE_LOW
               || d_format == X87_FORMAT_DOUBLE_HIGH;
  assign converts = double || d_format == X87_FORMAT_SINGLE;
  x87_store_convert u_convert (.value(x87_value), .m64(double), .rounding(value[11:10]),
                               .overflow_masked(value[3]), .underflow_masked(value[4]),
                               .stored(converted), .raised(converted_raised));
  // FIST's: the integer, its size the access's (a dword of a qword in the long form: _LOW, _HIGH)
  logic        integer_store;
  logic [63:0] integer_converted;
  x87_raised_t integer_raised;
  assign integer_store = d_format == X87_FORMAT_INTEGER || d_format == X87_FORMAT_INTEGER_LOW
                      || d_format == X87_FORMAT_INTEGER_HIGH;
  x87_store_integer u_integer (.value(x87_value), .size(d_format == X87_FORMAT_INTEGER ? d_size : 2'd3),
                               .rounding(value[11:10]), .stored(integer_converted), .raised(integer_raised));
  assign d_x87_store = d_format != X87_FORMAT_NONE;
  assign d_raised = converts ? converted_raised : integer_store ? integer_raised : '0;
  always_comb
    case (d_format)
      X87_FORMAT_NONE:          data = d_wide ? {repeated, repeated} : {32'd0, value};
      X87_FORMAT_SIGNIFICAND:   data = x87_value.significand;
      X87_FORMAT_SIGN_EXPONENT: data = {48'd0, x87_value.sign, x87_value.exponent};
      X87_FORMAT_DOUBLE_LOW:    data = {32'd0, converted[31:0]};
      X87_FORMAT_DOUBLE_HIGH:   data = {32'd0, converted[63:32]};
      X87_FORMAT_SIGNIFICAND_LOW:  data = {32'd0, x87_value.significand[31:0]};
      X87_FORMAT_SIGNIFICAND_HIGH: data = {32'd0, x87_value.significand[63:32]};
      X87_FORMAT_INTEGER:       data = integer_converted;
      X87_FORMAT_INTEGER_LOW:   data = {32'd0, integer_converted[31:0]};
      X87_FORMAT_INTEGER_HIGH:  data = {32'd0, integer_converted[63:32]};
      default:                  data = converted;
    endcase
endmodule
