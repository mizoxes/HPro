// ps2_device: the device's side of a PS/2 wire, a keyboard's or a mouse's (docs/arm_bridge.md; step4_plan.md,
// the virtual PS/2 cable), for HSoC's controller (kbc.sv) on the same lines. Its bytes come from the relay
// (the ARM: the laptop's keys and mouse as the network brings them), pushed into a FIFO, and its answers to the
// controller's commands go ahead of them. It behaves as HSoC's keyboard model (board/sim/ps2kbd, read, never
// changed) does:
//   device to host: an 11-bit frame for each byte (start 0, 8 data bits LSB first, odd parity, stop 1), the
//     device making CLK, a half period HALF clocks, DATA changed in the middle of CLK's high phase; sent only
//     after both lines have been high for 50 us; the host holding CLK low before the 10th clock aborts the
//     frame, its byte sent again later;
//   host to device: after a request to send (CLK low, DATA low, CLK released) it clocks in 8 data bits, the
//     parity and the stop bit (sampled as it raises CLK), then pulls DATA low for the ACK clock, and answers:
//       FF reset         FA AA (a mouse: FA AA 00), its FIFO emptied
//       F2 identify      FA AB 83 (a mouse: FA 00)
//       EE echo          EE
//       ED, F3, F0, E8   FA, the next byte their argument (FA)
//       F4, F5           FA (a mouse: its reports on, off; off at reset, its pushed bytes dropped while off)
//       others           FA;   a parity error: FE (send it again)
// The lines are the wired AND of both sides' pull-downs (HSoC's chipset.sv), in this clock's domain.
module ps2_device #(
  parameter bit          MOUSE = 1'b0,
  parameter int unsigned HALF = 6000,       // CLK's half period in clocks (12.5 kHz at 150 MHz)
  parameter int unsigned MICROSECOND = 150  // clocks a microsecond
) (
  input  logic       clk,
  input  logic       rst,
  input  logic       clock_line,            // the lines as they are
  input  logic       data_line,
  output logic       clock_low,             // this side's pull-downs
  output logic       data_low,
  input  logic       push,                  // a byte for the host (the relay's)
  input  logic [7:0] push_byte,
  output logic [4:0] free                   // the FIFO's free entries
);
  localparam int DEPTH = 16;
  localparam int IDLE_CLOCKS = 50 * MICROSECOND;

  // ---- the bytes to send: the answer first (at most three bytes), then the FIFO ----
  logic [DEPTH-1:0][7:0] fifo;
  logic [3:0]            fifo_head;
  logic [4:0]            fifo_count;
  logic [2:0][7:0]       answer;              // (its byte 0 next)
  logic [1:0]            answer_count;
  logic                  reporting;           // a mouse's reports on (F4)
  assign free = 5'(DEPTH) - fifo_count;

  logic       has_byte;
  logic [7:0] next_byte;
  assign has_byte = answer_count != '0 || fifo_count != '0;
  assign next_byte = answer_count != '0 ? answer[0] : fifo[fifo_head];

  // ---- the wire ----
  typedef enum logic [2:0] {IDLE, SEND, WAIT, TAKE, ACK} state_t;
  state_t      state;
  logic [15:0] count;                       // clocks in this step
  logic [15:0] idle;                        // clocks both lines have been high
  logic [1:0]  phase;                       // SEND: 0 CLK high (DATA set), 1 CLK low, 2 CLK high; TAKE: 0 high, 1 low
  logic [3:0]  bit_index;
  logic [10:0] frame;
  logic        clock_was, argument_next;

  function automatic logic odd_parity(input logic [7:0] b);
    odd_parity = ~^b;
  endfunction

  logic       sent, taken;                  // a byte sent; a byte taken from the host (its frame in `frame`)
  always_ff @(posedge clk) begin
    sent <= 1'b0;
    taken <= 1'b0;
    clock_was <= clock_line;
    idle <= clock_line && data_line ? (idle == 16'hFFFF ? idle : idle + 16'd1) : '0;
    if (rst) begin
      state <= IDLE;
      {clock_low, data_low} <= '0;
      count <= '0;
    end else
      case (state)
        IDLE:
          if (!clock_low && !data_low && clock_line && !clock_was && !data_line) begin   // a request to send
            state <= WAIT;
            count <= '0;
          end else if (has_byte && idle >= 16'(IDLE_CLOCKS)) begin
            frame <= {1'b1, odd_parity(next_byte), next_byte, 1'b0};
            data_low <= 1'b1;                   // the start bit, CLK high
            state <= SEND;
            {phase, bit_index, count} <= '0;
          end
        SEND:
          if (!clock_low && !clock_line && bit_index < 4'd10) begin   // the host's inhibit: the frame aborted
            data_low <= 1'b0;
            state <= IDLE;
          end else if (count + 16'd1 < 16'(phase == 2'd1 ? HALF : HALF / 2)) count <= count + 16'd1;
          else begin
            count <= '0;
            case (phase)
              2'd0: {clock_low, phase} <= {1'b1, 2'd1};               // falling: the host samples
              2'd1: begin                                             // rising
                clock_low <= 1'b0;
                if (bit_index == 4'd10) begin
                  data_low <= 1'b0;
                  state <= IDLE;
                  sent <= 1'b1;
                end else phase <= 2'd2;
              end
              default: begin                                          // the next bit, mid high phase
                bit_index <= bit_index + 4'd1;
                data_low <= !frame[bit_index + 4'd1];
                phase <= 2'd0;
              end
            endcase
          end
        WAIT:
          if (count + 16'd1 < 16'(HALF)) count <= count + 16'd1;
          else begin
            {count, bit_index, frame} <= '0;
            {clock_low, phase} <= {1'b1, 2'd1};
            state <= TAKE;
          end
        TAKE:
          if (count + 16'd1 < 16'(HALF)) count <= count + 16'd1;
          else begin
            count <= '0;
            if (phase == 2'd1) begin                                  // rising: sample
              clock_low <= 1'b0;
              phase <= 2'd0;
              frame[bit_index] <= data_line;
              bit_index <= bit_index + 4'd1;
              if (bit_index == 4'd9) state <= ACK;                    // 8 data bits, the parity, the stop bit
            end else {clock_low, phase} <= {1'b1, 2'd1};              // falling
          end
        default: begin                                                // ACK: DATA low, the 11th clock
          count <= count + 16'd1;
          if (count == 16'(HALF / 2)) data_low <= 1'b1;
          if (count == 16'(HALF)) clock_low <= 1'b1;
          if (count == 16'(2 * HALF)) {clock_low, data_low} <= '0;
          if (count == 16'(2 * HALF + 1)) begin
            state <= IDLE;
            taken <= 1'b1;
          end
        end
      endcase
  end

  // ---- the bytes: a command's answer, the relay's pushes, a byte sent ----
  logic [7:0] command;
  assign command = frame[7:0];
  always_ff @(posedge clk) begin
    if (sent) begin
      if (answer_count != '0) begin
        answer <= {8'h00, answer[2:1]};
        answer_count <= answer_count - 2'd1;
      end else begin
        fifo_head <= fifo_head + 4'd1;
        fifo_count <= fifo_count - 5'd1;
      end
    end
    if (push && fifo_count != 5'(DEPTH) && (!MOUSE || reporting)) begin
      fifo[fifo_head + fifo_count[3:0]] <= push_byte;
      fifo_count <= fifo_count + 5'd1 - 5'(sent && answer_count == '0);
    end
    if (taken) begin
      argument_next <= 1'b0;
      {answer, answer_count} <= {24'h0000FA, 2'd1};
      if (frame[8] != odd_parity(command)) answer[0] <= 8'hFE;
      else if (!argument_next)
        case (command)
          8'hFF: begin
            {answer, answer_count} <= MOUSE ? {24'h00AAFA, 2'd3} : {24'h00AAFA, 2'd2};
            {fifo_head, fifo_count} <= '0;
            reporting <= 1'b0;
          end
          8'hF2: {answer, answer_count} <= MOUSE ? {24'h0000FA, 2'd2} : {24'h83ABFA, 2'd3};
          8'hEE: answer[0] <= 8'hEE;
          8'hED, 8'hF3, 8'hF0, 8'hE8: argument_next <= 1'b1;
          8'hF4: reporting <= 1'b1;
          8'hF5: reporting <= 1'b0;
          default: ;
        endcase
    end
    if (rst) begin
      {fifo_head, fifo_count, answer_count, reporting, argument_next} <= '0;
    end
  end
endmodule
