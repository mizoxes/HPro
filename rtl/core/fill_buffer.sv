// fill_buffer: a missed line on its way into the data cache (spec §5), one
// line at a time. A load that misses asks for its line; the buffer takes it
// when idle (else the load waits for this fill's end and tries again):
//   asking     the bus interface is asked for the load's dword (KEN# makes
//              the read a line, from that dword in the burst order);
//   reading    the line's dwords, as they arrive;
//   installing the read over: the data cache is asked to install the line;
//   waiting    ... until it has. The install is cancelled when the line
//              isn't cacheable, or a store to it went to the write buffer
//              since it was asked for (the bus may bring the line without
//              that store's bytes);
// then idle, with `ended` (loads waiting for a line try again). BOFF#
// abandons the read: it is asked for again (after the write buffer
// empties, as every data read).
// (A line KEN# doesn't make cacheable is never installed, so its load would
// miss again: uncached reads come with M2c, from the oldest instruction.)
module fill_buffer (
  input  logic         clk,
  input  logic         reset,
  // a load's miss: the dword it wants
  input  logic         miss,
  input  logic [31:2]  miss_dword,
  // the bus interface's data read
  output logic         read_request,
  output logic [29:0]  read_dword,
  input  logic         read_accepted,
  input  logic         read_done,            // the read ended at the last edge
  input  logic         read_abandoned,       // BOFF# dropped it: ask again
  input  logic         transfer,             // a read transfer at this edge
  input  logic [29:0]  transfer_dword,
  input  logic [31:0]  transfer_data,
  input  logic         line_last,            // ... the line's last
  input  logic         line_cacheable,       // ... and KEN# allows its install
  output logic         idle,                 // asking or idle (a data read may start)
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
  output logic         ended                 // the fill is over
);
  typedef enum logic [2:0] {IDLE, ASKING, READING, INSTALLING, WAITING} state_t;
  state_t           state;
  logic [31:2]      dword;                   // the load's
  logic [3:0][31:0] line;
  logic             cacheable, spoiled;

  assign read_request = state == ASKING;
  assign read_dword = dword;
  assign idle = state == IDLE || state == ASKING;
  assign install = state == INSTALLING;
  assign install_line = dword[31:4];
  assign install_bytes = line;
  assign install_cancelled = spoiled || !cacheable;
  assign ended = install_ended;

  // a store touching the line: its dword's lanes, or the next dword's
  logic [31:4] push_next_line;
  logic        touched;
  assign push_next_line = push_dword[29:2] + 28'(push_dword[1:0] == 2'd3);
  assign touched = push && ((push_dword[29:2] == dword[31:4] && push_lanes[3:0] != 4'd0)
                            || (push_next_line == dword[31:4] && push_lanes[7:4] != 4'd0));

  always_ff @(posedge clk) begin
    if (reset) state <= IDLE;
    else
      case (state)
        IDLE:
          if (miss) begin
            state <= ASKING;
            dword <= miss_dword;
            cacheable <= 1'b0;
            spoiled <= 1'b0;
          end
        ASKING: if (read_accepted) state <= READING;
        READING:
          if (read_abandoned) state <= ASKING;
          else if (read_done) state <= INSTALLING;
        INSTALLING: if (install_accepted) state <= WAITING;
        WAITING: if (install_ended) state <= IDLE;
        default: state <= IDLE;
      endcase
    if (state != IDLE && touched) spoiled <= 1'b1;
    if (state == READING && transfer) line[transfer_dword[1:0]] <= transfer_data;
    if (state == READING && transfer && line_last) cacheable <= line_cacheable;
  end
endmodule
