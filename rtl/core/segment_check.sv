// segment_check: whether an access faults by its segment's hidden part
// (the i486's checks, HSoC's model's mem.c check(); step4_plan.md M6c2):
// a null segment; a write to code or to read-only data; a read of
// execute-only code; past the limit (G scaling it by 4 K), or for
// expand-down data, at or below the limit or past the top (64 K, or 4 G
// with B). The offset is the access's before the segment's base; the last
// byte is counted in 33 bits, so an access across 4 G is past any limit.
// An eight-byte access is the model's two dwords, each checked: `faults`
// is its first's, `second_faults` its second's (at offset + 4, wrapping at
// 4 G as the model's offset does). Combinational.
module segment_check
  import hpro_pkg::*;
(
  input  descriptor_t descriptor,        // the segment's hidden part, as committed
  input  logic [31:0] offset,
  input  logic [1:0]  size,              // 1, 2, 4 or 8 bytes
  input  logic        write,
  output logic        faults,            // the access, or an eight-byte one's first dword
  output logic        second_faults      // an eight-byte access's second dword, past the bounds
);
  logic        present, code, readable_or_writable, expand_down, big;
  logic [31:0] limit;
  assign present = descriptor.high[15];
  assign code = descriptor.high[11];
  assign readable_or_writable = descriptor.high[9];   // (code: readable; data: writable)
  assign expand_down = !code && descriptor.high[10];
  assign big = descriptor.high[22];
  assign limit = limit_of(descriptor);
  function automatic logic outside(input logic [31:0] first, input logic [1:0] bytes_size);
    automatic logic [32:0] last = {1'b0, first} + (33'd1 << bytes_size) - 33'd1;
    outside = expand_down ? first <= limit || last > {1'b0, big ? 32'hFFFF_FFFF : 32'h0000_FFFF}
                          : last > {1'b0, limit};
  endfunction
  assign faults = !present
               || (write ? code || !readable_or_writable : code && !readable_or_writable)
               || outside(offset, size == 2'd3 ? 2'd2 : size);
  assign second_faults = size == 2'd3 && outside(offset + 32'd4, 2'd2);
endmodule
