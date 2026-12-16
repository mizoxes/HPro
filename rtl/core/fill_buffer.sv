// fill_buffer: a missed line on its way into the data cache (spec §5), one
// line at a time; or, for the oldest load, its access without a line
// (step4_plan.md, M2c). A load that misses asks, or a store parked for its
// line (data_cache.sv: the cache allocates, D22); the buffer takes it when
// idle (else the load waits for this access's end and tries again, and the
// store goes on asking, after any load):
//   asking     the bus interface is asked for the load's dword (KEN# makes
//              the read a line, from that dword in the burst order);
//   reading    the line's dwords, as they arrive;
//   installing the read over: the data cache is asked to install the line;
//   waiting    ... until it has. The install is cancelled when the line
//              isn't cacheable, or a store to it went to the write buffer
//              since it was asked for (the bus may bring the line without
//              that store's bytes);
// then, when the line was cacheable, its partner (the other half of its
// 32 bytes: address bit 4 flipped, the cache's other bank, the same set) is
// brought the same way, a second burst, as a miss brings 32 bytes
// (step4_plan.md M7c; the cache drops its install if the set has it);
// then idle, with `ended` at each install's end (loads waiting for a line
// try again), and
// `ended_uncached` when KEN# didn't make a load's line cacheable (those loads
// then wait to be the oldest); `uncacheable` says so of any line. The
// oldest load's miss (at_head) is a head access: a memory read of its
// dword, and of the next when its bytes cross into it,
// each uncached (KEN# whatever; a locked instruction's with LOCK#, which
// the bus interface holds until the unlocking write); or IN's I/O reads, or OUT's I/O writes of
// EAX, the same way, at the port (its lanes the bus enables). Then it is
// held, with `ended`, until that load's retry takes it (`held_taken`: it
// reads the bytes in place of the cache's; OUT none), with `ended` again: the
// loads whose misses the held buffer refused meanwhile retry. BOFF# abandons
// a read or an I/O cycle: it is asked for again (after the write buffer
// empties, as every data read). (The oldest load is never flushed: nothing
// older retires to redirect, so a held access always meets its load.)
module fill_buffer
  import hpro_pkg::*;
(
  input  logic         clk,
  input  logic         reset,
  // a load's miss: the dword it wants; for the oldest load (a head access), its first dword, its function,
  // its first byte's offset in that dword, its size and (OUT) EAX
  input  logic         miss,
  input  logic [31:2]  miss_dword,
  input  logic [31:2]  miss_next_dword,      // ... and the dword after it (physical: maybe the next page's)
  input  logic         miss_at_head,
  input  load_function_t miss_function,
  input  logic [1:0]   miss_offset,
  input  logic [1:0]   miss_size,
  input  logic [31:0]  miss_data,
  input  logic         miss_store,           // ... a store's line (no load waits for it)
  // the bus interface's data read
  output logic         read_request,
  output logic [29:0]  read_dword,           // (an I/O cycle's too)
  output logic         read_uncached,        // ... a head access's: no line, KEN# whatever
  output logic         read_lock,            // ... a locked instruction's: LOCK# (D69), its bytes alone enabled
  output logic [3:0]   read_be,
  input  logic         read_accepted,
  input  logic         read_done,            // the read ended at the last edge
  input  logic         read_abandoned,       // BOFF# dropped the read or the I/O cycle: ask again
  input  logic         transfer,             // a read transfer at this edge (an I/O read's too)
  input  logic [29:0]  transfer_dword,
  input  logic [31:0]  transfer_data,
  input  logic         line_last,            // ... the line's last
  input  logic         line_cacheable,       // ... and KEN# allows its install
  output logic         idle,                 // asking or idle (a data read may start)
  output logic         free,                 // idle: a miss is taken
  // ... and its I/O cycle
  output logic         io_request,
  output logic         io_write,
  output logic [3:0]   io_lanes,
  output logic [31:0]  io_data,
  input  logic         io_accepted,
  input  logic         io_done,              // the cycle's transfer at this edge
  // a store going to the write buffer (one touching the line cancels its install)
  input  logic         push,
  input  logic [29:0]  push_dword,
  input  logic [7:0]   push_lanes,
  // the install
  output logic         install,
  output logic [31:4]  install_line,
  output logic [127:0] install_bytes,
  output logic         install_cancelled,
  input  logic         install_accepted,
  input  logic         install_ended,
  // a head access, held: the two dwords' bytes (the second's when it crossed)
  output logic         held,
  output logic [63:0]  held_bytes,
  output logic         held_port,            // ... IN's (its address a port)
  input  logic         held_taken,           // the oldest load read them this clock
  output logic         ended,                // the access is over: a line installed (or not), or a head access held,
                                             // or taken
  output logic         ended_uncached,       // ... a load's line KEN# didn't make cacheable
  output logic         uncacheable           // ... any line KEN# didn't make cacheable (install_line's)
);
  typedef enum logic [2:0] {IDLE, ASKING, READING, INSTALLING, WAITING, HOLDING} state_t;
  state_t           state;
  logic [31:2]      dword;                   // the load's
  logic [31:2]      next_dword;              // ... and the next (a head access crossing into it)
  logic [3:0][31:0] line;
  logic             cacheable, spoiled;
  logic             for_store;               // a store's line
  logic             partner;                 // the missed line's partner (no load or store waits for it)
  logic             at_head;                 // a head access
  logic             port, port_write;        // ... an I/O one (IN, OUT)
  logic             locked;                  // ... a locked instruction's read
  logic [7:0]       lanes;                   // ... its bytes in its two dwords (IN's, OUT's, a locked read's)
  logic [63:0]      out_bytes;               // ... OUT's EAX at those lanes
  logic             second;                  // ... at its second dword
  logic [1:0][31:0] head_words;              // ... what it read
  logic             hold_began;              // the head access's last cycle ended at the last edge

  logic        needs_next, done;
  assign needs_next = lanes[7:4] != 4'd0;
  assign done = port ? io_done : read_done;
  assign read_request = state == ASKING && !port;
  assign read_dword = second ? next_dword : dword;
  assign read_uncached = at_head;
  assign read_lock = locked;
  assign read_be = !locked ? 4'hF : second ? lanes[7:4] : lanes[3:0];
  assign io_request = state == ASKING && port;
  assign io_write = port_write;
  assign io_lanes = second ? lanes[7:4] : lanes[3:0];
  assign io_data = second ? out_bytes[63:32] : out_bytes[31:0];
  assign idle = state == IDLE || state == ASKING;
  assign free = state == IDLE;
  assign install = state == INSTALLING;
  assign install_line = dword[31:4];
  assign install_bytes = line;
  assign install_cancelled = spoiled || !cacheable;
  assign held = state == HOLDING;
  assign held_bytes = head_words;
  assign held_port = port;
  assign ended = install_ended || hold_began || (held && held_taken);
  assign ended_uncached = install_ended && !cacheable && !for_store && !partner;
  assign uncacheable = install_ended && !cacheable;

  // a store touching the line: its dword's lanes, or the next dword's
  logic [31:4] push_next_line;
  logic        touched;
  assign push_next_line = push_dword[29:2] + 28'(push_dword[1:0] == 2'd3);
  assign touched = push && ((push_dword[29:2] == dword[31:4] && push_lanes[3:0] != 4'd0)
                            || (push_next_line == dword[31:4] && push_lanes[7:4] != 4'd0));

  always_ff @(posedge clk) begin
    hold_began <= 1'b0;
    if (reset) state <= IDLE;
    else
      case (state)
        IDLE:
          if (miss) begin
            state <= ASKING;
            dword <= miss_dword;
            next_dword <= miss_next_dword;
            cacheable <= 1'b0;
            spoiled <= 1'b0;
            for_store <= miss_store;
            partner <= 1'b0;
            at_head <= miss_at_head;
            port <= miss_at_head && is_port(miss_function);
            locked <= miss_at_head && miss_function == LOAD_LOCKED;
            port_write <= miss_function == LOAD_OUT;
            lanes <= (miss_size == 2'd0 ? 8'h01 : miss_size == 2'd1 ? 8'h03 : miss_size == 2'd2 ? 8'h0F : 8'hFF)
                     << miss_offset;
            out_bytes <= {32'd0, miss_data} << {miss_offset, 3'd0};
            second <= 1'b0;
          end
        ASKING: if (read_accepted || io_accepted) state <= READING;
        READING:
          if (read_abandoned) state <= ASKING;
          else if (done && !at_head) state <= INSTALLING;
          else if (done && needs_next && !second) begin
            state <= ASKING;
            second <= 1'b1;
          end else if (done) begin
            state <= HOLDING;
            hold_began <= 1'b1;
          end
        INSTALLING: if (install_accepted) state <= WAITING;
        WAITING:
          if (install_ended && cacheable && !partner) begin
            state <= ASKING;
            dword <= {dword[31:5], !dword[4], 2'd0};
            {partner, cacheable, spoiled} <= 3'b100;
          end else if (install_ended) state <= IDLE;
        HOLDING: if (held_taken) state <= IDLE;
        default: state <= IDLE;
      endcase
    if (state != IDLE && touched) spoiled <= 1'b1;
    if (state == READING && transfer && !at_head) line[transfer_dword[1:0]] <= transfer_data;
    if (state == READING && transfer && at_head) head_words[second] <= transfer_data;
    if (state == READING && transfer && line_last) cacheable <= line_cacheable;
  end
endmodule
