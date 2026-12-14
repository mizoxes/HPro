// x87_divider_bench: the divider with the normalize the x87 port gives it
// (x87_port.sv), for x87_divider.cpp.
module x87_divider_bench
  import hpro_pkg::*;
(
  input  logic                   clk,
  input  logic                   reset,
  input  logic                   flush,
  input  logic                   start,
  input  x87_value_t             a,
  input  x87_value_t             b,
  input  x87_divider_operation_t operation,
  input  logic                   denormal_operand,
  input  logic [1:0]             precision,
  input  logic [1:0]             rounding,
  input  logic                   overflow_masked,
  input  logic                   underflow_masked,
  output logic                   busy,
  output logic                   claim,
  output logic                   waking,
  output logic                   finishing,
  output x87_value_t             result,
  output x87_raised_t            raised
);
  x87_to_normalize_t to_normalize;
  x87_normalized_t   normalized;
  x87_divider u_divider (.*);
  x87_normalize u_normalize (.value(to_normalize.value), .top_exponent(to_normalize.top_exponent),
                             .bounded(to_normalize.bounded), .normalized(normalized.normalized),
                             .exponent(normalized.exponent), .unbounded(normalized.unbounded));
endmodule
