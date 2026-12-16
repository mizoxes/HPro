// (Brought over from HSoC, commit a12afd3, unchanged; the notes it names are HSoC's: board/chipset.md.)
// hit: the interval timer (board/chipset.md §2; the C model
// board/chipset/hit, which this follows register for register).
//
// A reference clock (`tref`, its own oscillator) passes two synchronizer
// flops and an edge detector; a shared prescaler divides its periods by
// DIV + 1 into the timer's tick. Two channels, each a 32-bit down-counter:
// periodic (reload and go on) or one-shot (stop). At its terminal count a
// channel sets its STATUS bit; its interrupt output is the level
// STATUS & CTRL.IE, held until software clears STATUS. Channel n drives
// interrupt line n.
// RELOAD = 0 means 2^32 ticks; a RELOAD written while running is used at the
// next reload; enabling a channel loads its counter; COUNT reads the live
// counter.
//
// Registers (dwords at I/O 40h + offset): 00 DIV, 04 STATUS (write 1 to
// clear), 08 ID (R); channel n at 10h + 10h n: +0 CTRL (bit 0 enable, 1
// one-shot, 2 interrupt enable), +4 RELOAD, +8 COUNT (R).
module hit #(
  parameter int CHANNELS = 2
) (
  input  logic        clk,
  input  logic        rst,
  input  logic        tref,           // the reference clock (asynchronous)
  // a register access from the system controller
  input  logic        write,          // a register write completes this clock
  input  logic [7:0]  offset,
  input  logic [31:0] write_data,
  input  logic [3:0]  byte_enable,
  output logic [31:0] read_data,      // the register at `offset`
  output logic [CHANNELS-1:0] irq     // to the interrupt controller's lines 0, 1 (registered levels)
);
  localparam logic [31:0] ID = 32'h0254_4948;        // "HIT", version 2
  localparam logic [7:0]  DIV_AT = 8'h00, STATUS_AT = 8'h04, ID_AT = 8'h08;

  logic [31:0] div, prescale;         // the prescaler's reload and its count
  logic [31:0] status;
  logic [CHANNELS-1:0][2:0]  ctrl;    // {interrupt enable, one-shot, enable}
  logic [CHANNELS-1:0][31:0] reload, count;
  logic [1:0]  tref_sync;             // the synchronizer
  logic        tref_previous;         // ... and the edge detector

  // one reference period, and the tick the prescaler makes of it
  logic edge_seen, tick;
  assign edge_seen = tref_sync[1] && !tref_previous;
  assign tick      = edge_seen && prescale == 32'd0;

  // a write's byte lanes merged into a register
  function automatic logic [31:0] merged(input logic [31:0] old, input logic [31:0] value, input logic [3:0] lanes);
    for (int k = 0; k < 4; k++) merged[8 * k +: 8] = lanes[k] ? value[8 * k +: 8] : old[8 * k +: 8];
  endfunction

  // a channel's registers are at offset bits 7:4 = channel + 1, the
  // register by bits 3:2
  logic [1:0] register_select;
  assign register_select = offset[3:2];
  always_comb begin
    read_data = 32'd0;
    for (int n = 0; n < CHANNELS; n++)
      if (offset[7:4] == 4'(n + 1))
        read_data = register_select == 2'd0 ? {29'd0, ctrl[n]} : register_select == 2'd1 ? reload[n]
                  : register_select == 2'd2 ? count[n] : 32'd0;
    if (offset == DIV_AT)    read_data = div;
    if (offset == STATUS_AT) read_data = status;
    if (offset == ID_AT)     read_data = ID;
  end

  logic [31:0] next_status;
  logic [CHANNELS-1:0][2:0] next_ctrl;
  logic [31:0] written_div;
  assign written_div = merged(div, write_data, byte_enable);
  always_comb begin
    next_status = status;
    next_ctrl   = ctrl;
    for (int n = 0; n < CHANNELS; n++)
      // the terminal count, tested on the register beside the decrement
      if (tick && ctrl[n][0] && count[n] == 32'd1) begin
        next_status[n] = 1'b1;
        if (ctrl[n][1]) next_ctrl[n][0] = 1'b0;      // one-shot: stop
      end
    if (write && offset == STATUS_AT) next_status = next_status & ~merged(32'd0, write_data, byte_enable);
    for (int n = 0; n < CHANNELS; n++)
      if (write && offset[7:4] == 4'(n + 1) && register_select == 2'd0)
        next_ctrl[n] = 3'(merged({29'd0, ctrl[n]}, write_data, byte_enable));
  end

  always_ff @(posedge clk)
    if (rst) begin
      div <= '0; prescale <= '0; status <= '0; ctrl <= '0; reload <= '0; count <= '0;
      tref_sync <= '0; tref_previous <= 1'b0; irq <= '0;
    end else begin
      tref_sync <= {tref_sync[0], tref};
      tref_previous <= tref_sync[1];
      if (edge_seen) prescale <= tick ? div : prescale - 32'd1;
      if (write && offset == DIV_AT) begin div <= written_div; prescale <= written_div; end
      status <= next_status;
      ctrl   <= next_ctrl;
      for (int n = 0; n < CHANNELS; n++) begin
        if (tick && ctrl[n][0])
          count[n] <= (count[n] == 32'd1 && !ctrl[n][1]) ? reload[n] : count[n] - 32'd1;
        if (write && offset[7:4] == 4'(n + 1)) begin
          // enabling a stopped channel loads its counter
          if (register_select == 2'd0 && next_ctrl[n][0] && !ctrl[n][0]) count[n] <= reload[n];
          if (register_select == 2'd1) reload[n] <= merged(reload[n], write_data, byte_enable);
        end
        irq[n] <= next_status[n] && next_ctrl[n][2];
      end
    end
endmodule
