// (Brought over from HSoC, commit e33f112, unchanged: step4_plan.md.)
// line_pkg: a line address in carry-save form, and its compares (D49, D76;
// the whole-CPU timing). EX completes an access's upper 21 bits only where it
// must; a line event (a store leaving EX, a snoop) goes out as the low 7
// bits complete and the upper 21 as sum, carry and the low part's carry, and
// every holder tests "my line equals it" without the carry chain: with
// x_i = t_i ^ s_i ^ c_i (the carry the sum needs into bit i), t equals
// s + c + cin exactly when x_0 is cin and each x_(i+1) is the carry bit i
// makes from s_i, c_i and x_i.
package line_pkg;
  typedef struct packed {
    logic [20:0] s, c;        // bits 31:11 (line bits 27:7), carry-save
    logic        cin;         // the carry into bit 11
    logic [6:0]  low;         // bits 10:4 (line bits 6:0), complete
  } line_cs_t;

  function automatic line_cs_t complete_line(input logic [27:0] l);
    complete_line = {l[27:7], 21'd0, 1'b0, l[6:0]};      // ({s, c, cin, low})
  endfunction

  function automatic logic tag_equals(input logic [20:0] t, input line_cs_t e);
    logic [20:0] x, carry_out;
    x = t ^ e.s ^ e.c;
    carry_out = (e.s & e.c) | (e.s & x) | (e.c & x);
    tag_equals = x[0] == e.cin && x[20:1] == carry_out[19:0];
  endfunction

  function automatic logic line_equals(input logic [27:0] l, input line_cs_t e);
    line_equals = l[6:0] == e.low && tag_equals(l[27:7], e);
  endfunction

  // a line's bytes outside CS's range (step 3, stage B; D79: the front works in linear addresses). The range
  // is lo = CS's base, hi = base + limit (mod 2^32), wrap = that sum's carry; a byte at x is inside when
  // wrap ? x >= lo || x <= hi : lo <= x <= hi (its offset x - base, mod 2^32, is at most the limit)
  function automatic logic [15:0] outside_cs(input logic [27:0] line, input logic [31:0] lo, input logic [31:0] hi,
                                             input logic wrap);
    logic above_lo, at_lo, below_hi, at_hi, ge_lo, le_hi;
    above_lo = line > lo[31:4]; at_lo = line == lo[31:4];
    below_hi = line < hi[31:4]; at_hi = line == hi[31:4];
    for (int k = 0; k < 16; k++) begin
      ge_lo = above_lo || (at_lo && 4'(k) >= lo[3:0]);
      le_hi = below_hi || (at_hi && 4'(k) <= hi[3:0]);
      outside_cs[k] = !(wrap ? ge_lo || le_hi : ge_lo && le_hi);
    end
  endfunction

  // Paging (stage E; code_tlb.sv, icache.sv): the code cache's tags are physical. One of five tags: the
  // line's own (no paging), or the frame of the entry that holds its page, with the line's bit 11
  function automatic logic [20:0] expected_tag(input logic no_paging, input logic [20:0] own, input logic [3:0] wanted,
                                               input logic [3:0][19:0] frames, input logic bit11);
    expected_tag = ({21{no_paging}} & own) | ({21{wanted[0]}} & {frames[0], bit11}) | ({21{wanted[1]}} & {frames[1], bit11})
                 | ({21{wanted[2]}} & {frames[2], bit11}) | ({21{wanted[3]}} & {frames[3], bit11});
  endfunction
  // a registered line's entries (usable: valid, fetchable at this privilege, and CR0.PG) ...
  function automatic logic [3:0] holding(input logic [27:0] line, input logic [3:0] usable, input logic [3:0][19:0] pages);
    for (int e = 0; e < 4; e++) holding[e] = usable[e] && pages[e] == line[27:8];
  endfunction
  // ... and the tag its read expects, with whether any way can hit: {can hit, tag}
  function automatic logic [21:0] expected_of(input logic [27:0] line, input logic no_paging, input logic [3:0] usable,
                                              input logic [3:0][19:0] pages, input logic [3:0][19:0] frames);
    logic [3:0] wanted;
    wanted = holding(line, usable, pages);
    expected_of = {no_paging || |wanted, expected_tag(no_paging, line[27:7], wanted, frames, line[7])};
  endfunction

  // (the testbench's and the checks' view: the line itself)
  function automatic logic [27:0] line_value(input line_cs_t e);
    line_value = {e.s + e.c + {20'd0, e.cin}, e.low};
  endfunction
  // with paging (stage E): a physical line (31:4) against an access's: its set bits, its bit 11, and its
  // frame against the TLB way that hits (form 7: the frame compares need no address, only the TLB's set's
  // frames and the stored line; the hit selects last). The data cache's compares and the code side's holders
  // A store's line event against a held physical line (D71's drop-only holders): without paging the
  // store's carry-save line is the physical one; with it, the held line's frame against the TLB's ways' frames
  // (early, flops) with the store's hit way selecting (late), as paged_line
  function automatic logic store_hits(input logic [27:0] physical, input line_cs_t e, input logic paged,
                                      input logic [3:0] hits, input logic [3:0][19:0] frames, input logic b11);
    store_hits = paged ? paged_line(physical, e.low, hits, frames, b11) : line_equals(physical, e);
  endfunction

  function automatic logic paged_line(input logic [27:0] l, input logic [10:4] low, input logic [3:0] hits,
                                      input logic [3:0][19:0] frames, input logic b11);
    logic [3:0] eq;
    for (int k = 0; k < 4; k++) eq[k] = l[27:8] == frames[k];
    paged_line = l[6:0] == low && l[7] == b11 && |(hits & eq);
  endfunction
  // the fill buffer has a byte of its line (offset b): its dword arrived, or a store wrote the byte (the
  // newest: the bus's later bytes don't replace it). The data cache's lookup finds a load's missing bytes
  // by it, and they are taken by it later: in WB for its word, in EX for a crossing load's first part kept
  // while the second part waits
  function automatic logic fb_byte_there(input logic [3:0] b, input logic [3:0] arrived, input logic [15:0] written);
    fb_byte_there = arrived[b[3:2]] || written[b];
  endfunction
endpackage
