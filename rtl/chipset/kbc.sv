// (Brought over from HSoC, commit e281d0b, unchanged; the notes it names are HSoC's: board/chipset.md.)
// kbc: the PS/2 keyboard controller (board/chipset.md §11; the C model
// board/chipset/kbc, which this follows register for register).
//
// CLK and DATA are open collector: the controller only pulls them low
// (clock_low, data_low: registers) and reads them through two synchronizer
// flops each. The device makes the clock in both directions. Times are in
// microseconds: a prescaler divides the bus clock by TCLK.
// Receive: 11-bit frames (start 0, 8 data bits LSB first, odd parity, stop
// 1), a bit at each falling edge of CLK; a bad start, stop or parity bit
// drops the frame (FERR, PERR), a frame stalled 2 ms too (FERR); good bytes
// go into an 8-entry FIFO (OVR when full).
// Transmit (a DATA write): wait for a frame coming in to end; hold CLK low
// 100 us; pull DATA low and release CLK; after each falling edge the next
// data bit, the parity, the stop bit; at the 11th edge DATA low is the
// device's ACK (TXDONE), else TXERR. The device has 15 ms to start and 2 ms
// a bit.
// With CTRL.EN = 0 the controller holds CLK low (the keyboard keeps its bytes).
//
// Registers (dwords at I/O E0h): 00 ID, 04 DATA (R: pop the FIFO, bit 31 set
// when empty; W: send), 08 STATUS (0 RXRDY, 1 TXBUSY, 2 PERR, 3 FERR, 4 OVR,
// 5 TXERR, 6 TXDONE: 2-6 write 1 to clear; 11:8 the FIFO's count), 0C CTRL
// (0 EN, 1 RXIE, 2 TXIE, 3 ERRIE), 10 TCLK (bus clocks a microsecond; 50).
module kbc (
  input  logic        clk,
  input  logic        rst,
  // the PS/2 lines (asynchronous) and the pull-downs
  input  logic        ps2_clock, ps2_data,
  output logic        clock_low, data_low,
  // a register access from the system controller
  input  logic        write,              // a register write completes this clock
  input  logic        read,               // a register read is taken this clock (DATA pops)
  input  logic [4:0]  offset,
  input  logic [31:0] write_data,
  output logic [31:0] read_data,
  output logic        irq                 // interrupt line 5 (a registered level)
);
  localparam logic [31:0] ID = 32'h0143_424B;        // "KBC", version 1
  // STATUS's sticky bits, by their positions in `errors`
  localparam int PERR = 2, FERR = 3, OVR = 4, TXERR = 5, TXDONE = 6;
  // the transmitter's states
  localparam logic [2:0] T_IDLE = 3'd0, T_WAIT = 3'd1, T_INHIBIT = 3'd2, T_REQUEST = 3'd3, T_BITS = 3'd4, T_RELEASE = 3'd5;

  logic [3:0]  control;               // {ERRIE, TXIE, RXIE, EN}
  logic [7:0]  clocks_per_us;         // TCLK
  logic [6:0]  errors;                // STATUS bits 6:2 (bits 1:0 unused)
  logic [7:0][7:0] fifo;
  logic [2:0]  fifo_read, fifo_write;
  logic [3:0]  fifo_count;
  logic [1:0]  clock_sync, data_sync; // the synchronizers
  logic        clock_previous;        // CLK's edge detector
  logic [31:0] prescale;              // the microsecond prescaler
  logic [15:0] us;                    // microseconds since the last CLK edge, or in this step
  logic [3:0]  us_reached;            // us >= 5, 100, 2000, 15000 (set as us steps onto each)
  logic [3:0]  receive_bits;
  logic [10:0] receive_shift;
  logic [2:0]  send_state;
  logic [3:0]  send_bits;
  logic [7:0]  send_byte;

  logic line_clock, line_data, tick, falling;
  assign line_clock = clock_sync[1];
  assign line_data  = data_sync[1];
  assign tick       = prescale == 32'd0;
  assign falling    = clock_previous && !line_clock;

  // the parity bit that makes a byte's nine bits odd
  function automatic logic odd_parity(input logic [7:0] b);
    odd_parity = ~^b;
  endfunction

  always_comb
    case (offset[4:2])
      3'd0:    read_data = ID;
      3'd1:    read_data = fifo_count != 4'd0 ? {24'd0, fifo[fifo_read]} : 32'h8000_0000;
      3'd2:    read_data = {20'd0, fifo_count, 1'b0, errors[6:2], send_state != T_IDLE, fifo_count != 4'd0};
      3'd3:    read_data = {28'd0, control};
      3'd4:    read_data = {24'd0, clocks_per_us};
      default: read_data = 32'd0;
    endcase

  // ---- the next state, in the C model's order ----
  logic        pop, push, clear_us, receiving, stalled, send_timeout, will_hold_byte;
  logic [10:0] frame;
  logic [7:0]  frame_byte;
  logic [3:0]  n_control, n_receive_bits, n_send_bits;
  logic [6:0]  n_errors;
  logic [2:0]  n_send_state;
  logic        n_clock_low, n_data_low;
  logic [7:0]  n_send_byte, n_clocks_per_us;
  assign frame      = {line_data, receive_shift[10:1]};          // the shifted-in frame
  assign frame_byte = frame[8:1];
  assign pop        = read && offset[4:2] == 3'd1 && fifo_count != 4'd0;
  // the timeouts, flat: every condition from the registers
  assign receiving    = send_state == T_IDLE || send_state == T_WAIT;
  assign stalled      = receiving && !(falling && control[0]) && receive_bits != 4'd0 && us_reached[2];
  assign send_timeout = send_state == T_BITS && !falling
                     && ((send_bits == 4'd0 && us_reached[3]) || (send_bits != 4'd0 && us_reached[2]));
  always_comb begin
    n_control = control; n_receive_bits = receive_bits; n_send_bits = send_bits; n_errors = errors;
    n_send_state = send_state; n_clock_low = clock_low; n_data_low = data_low; n_send_byte = send_byte;
    n_clocks_per_us = clocks_per_us;
    push = 1'b0; clear_us = 1'b0;
    // the receiver (not while transmitting)
    if (receiving) begin
      if (falling && control[0]) begin
        n_receive_bits = receive_bits + 4'd1;
        clear_us = 1'b1;
        if (receive_bits == 4'd10) begin                         // the 11th bit: the frame
          n_receive_bits = 4'd0;
          if (frame[0] || !frame[10])                    n_errors[FERR] = 1'b1;
          else if (frame[9] != odd_parity(frame_byte))   n_errors[PERR] = 1'b1;
          else if (fifo_count == 4'd8 && !pop)           n_errors[OVR] = 1'b1;
          else                                           push = 1'b1;
        end
      end else if (stalled) begin                                // a stalled frame
        n_receive_bits = 4'd0; n_errors[FERR] = 1'b1;
      end
    end
    // the transmitter
    case (send_state)
      T_WAIT:    if (receive_bits == 4'd0) begin n_send_state = T_INHIBIT; n_clock_low = 1'b1; clear_us = 1'b1; end
      T_INHIBIT: if (us_reached[1]) begin n_data_low = 1'b1; n_send_state = T_REQUEST; clear_us = 1'b1; end
      T_REQUEST: if (us_reached[0]) begin n_clock_low = 1'b0; n_send_state = T_BITS; n_send_bits = 4'd0; clear_us = 1'b1; end
      T_BITS:
        if (falling) begin
          clear_us = 1'b1;
          n_send_bits = send_bits + 4'd1;
          if (send_bits < 4'd8)       n_data_low = !send_byte[send_bits[2:0]];
          else if (send_bits == 4'd8) n_data_low = !odd_parity(send_byte);
          else if (send_bits == 4'd9) n_data_low = 1'b0;         // the stop bit: DATA released
          else begin                                             // the 11th falling edge: the ACK
            if (line_data) n_errors[TXERR] = 1'b1; else n_errors[TXDONE] = 1'b1;
            n_send_state = T_RELEASE;
          end
        end else if (send_timeout) begin
          n_errors[TXERR] = 1'b1; n_data_low = 1'b0; n_send_state = T_RELEASE;
        end
      T_RELEASE: if (line_clock && line_data) begin n_send_state = T_IDLE; n_clock_low = !control[0]; end
      default: ;
    endcase
    // the registers
    if (write)
      case (offset[4:2])
        3'd1: if (send_state == T_IDLE) begin
                n_send_byte = write_data[7:0]; n_send_state = T_WAIT; n_errors[TXDONE] = 1'b0; n_errors[TXERR] = 1'b0;
              end
        3'd2: n_errors = n_errors & ~{write_data[6:2], 2'b00};
        3'd3: begin
                n_control = write_data[3:0];
                if (send_state == T_IDLE) n_clock_low = !write_data[0];
                if (!write_data[0]) n_receive_bits = 4'd0;
              end
        3'd4: n_clocks_per_us = write_data[7:0];
        default: ;
      endcase
  end
  // "the FIFO will hold a byte", from the count and this clock's push and pop
  assign will_hold_byte = push || (fifo_count != 4'd0 && !(pop && fifo_count == 4'd1));

  always_ff @(posedge clk)
    if (rst) begin
      control <= '0; clocks_per_us <= 8'd50; errors <= '0; fifo <= '0; fifo_read <= '0; fifo_write <= '0; fifo_count <= '0;
      clock_sync <= 2'b11; data_sync <= 2'b11; clock_previous <= 1'b1; prescale <= '0; us <= '0; us_reached <= '0;
      receive_bits <= '0; receive_shift <= '0; send_state <= T_IDLE; send_bits <= '0; send_byte <= '0;
      clock_low <= 1'b1; data_low <= 1'b0; irq <= 1'b0;          // (inhibited until enabled)
    end else begin
      clock_sync <= {clock_sync[0], ps2_clock}; clock_previous <= line_clock;
      data_sync  <= {data_sync[0], ps2_data};
      prescale   <= tick ? (clocks_per_us != 8'd0 ? {24'd0, clocks_per_us} - 32'd1 : 32'd0) : prescale - 32'd1;
      if (clear_us) begin us <= '0; us_reached <= '0; end
      else if (tick && us != 16'hFFFF) begin
        us <= us + 16'd1;
        if (us == 16'd4)     us_reached[0] <= 1'b1;
        if (us == 16'd99)    us_reached[1] <= 1'b1;
        if (us == 16'd1999)  us_reached[2] <= 1'b1;
        if (us == 16'd14999) us_reached[3] <= 1'b1;
      end
      if (receiving && falling && control[0]) receive_shift <= frame;
      if (push) begin fifo[fifo_write] <= frame_byte; fifo_write <= fifo_write + 3'd1; end
      if (pop)  fifo_read <= fifo_read + 3'd1;
      fifo_count <= fifo_count + {3'd0, push} - {3'd0, pop};
      control <= n_control; clocks_per_us <= n_clocks_per_us; errors <= n_errors; receive_bits <= n_receive_bits;
      send_state <= n_send_state; send_bits <= n_send_bits; send_byte <= n_send_byte;
      clock_low <= n_clock_low; data_low <= n_data_low;
      irq <= (will_hold_byte && n_control[1]) || (n_errors[TXDONE] && n_control[2])
          || ((n_errors[PERR] || n_errors[FERR] || n_errors[OVR] || n_errors[TXERR]) && n_control[3]);
    end
endmodule
