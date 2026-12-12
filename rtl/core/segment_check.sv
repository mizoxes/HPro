// segment_check: whether an access faults by its segment's hidden part
// (the i486's checks, HSoC's model's mem.c check(); step4_plan.md M6c2):
// a null segment; a write to code or to read-only data; a read of
// execute-only code; past the limit (G scaling it by 4 K), or for
// expand-down data, at or below the limit or past the top (64 K, or 4 G
// with B). The offset is the access's before the segment's base; the last
// byte is counted in 33 bits, so an access across 4 G is past any limit.
// Combinational.
module segment_check
  import hpro_pkg::*;
(
  input  descriptor_t descriptor,        // the segment's hidden part, as committed
  input  logic [31:0] offset,
  input  logic [1:0]  size,              // 1, 2, 4 or 8 bytes
  input  logic        write,
  output logic        faults
);
  logic        present, code, readable_or_writable, expand_down, big;
  logic [31:0] limit;
  logic [32:0] last;
  assign present = descriptor.high[15];
  assign code = descriptor.high[11];
  assign readable_or_writable = descriptor.high[9];   // (code: readable; data: writable)
  assign expand_down = !code && descriptor.high[10];
  assign big = descriptor.high[22];
  assign limit = descriptor.high[23] ? {descriptor.high[19:16], descriptor.low[15:0], 12'hFFF}
                                     : {12'd0, descriptor.high[19:16], descriptor.low[15:0]};
  assign last = {1'b0, offset} + (33'd1 << size) - 33'd1;
  assign faults = !present
               || (write ? code || !readable_or_writable : code && !readable_or_writable)
               || (expand_down ? offset <= limit || last > {1'b0, big ? 32'hFFFF_FFFF : 32'h0000_FFFF}
                               : last > {1'b0, limit});
endmodule
