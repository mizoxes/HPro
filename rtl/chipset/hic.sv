// (Brought over from HSoC, commit a12afd3, unchanged; the notes it names are HSoC's: board/chipset.md.)
// hic: the interrupt controller (board/chipset.md §1; the C model
// board/chipset/hic, which this follows register for register).
//
// 32 request lines, fixed priority (line 0 highest), no cascade. Per line:
// edge or level triggering (TRIG), automatic EOI (AEOI). The vector is
// VBASE + the line. The CPU's two interrupt-acknowledge cycles:
//   INTA 1  the best eligible line is chosen and frozen, so the answer
//           can't change between the cycles;
//   INTA 2  the vector goes out; the line's ISR bit is set (unless AEOI) and
//           an edge request is consumed.
// With nothing eligible at INTA 1 the answer is the spurious vector
// VBASE + 31 and ISR stays.
// INTR is up while a line is requested, unmasked, and above every line in
// service (so interrupts nest).
//
// Registers (dwords at I/O 20h + offset): 00 IRR (R), 04 ISR (R), 08 IMR,
// 0C EOI (W: a line number, or FFFFFFFFh for the highest in service),
// 10 TRIG, 14 AEOI, 18 VBASE (bits 7:5), 1C ID (R).
module hic (
  input  logic        clk,
  input  logic        rst,
  input  logic [31:0] lines,          // the request inputs' levels
  // a register access from the system controller
  input  logic        write,          // a register write completes this clock
  input  logic [4:0]  offset,         // the register's offset (bits 4:2 used)
  input  logic [31:0] write_data,
  input  logic [3:0]  byte_enable,    // the write's byte lanes
  output logic [31:0] read_data,      // the register at `offset`
  // the interrupt-acknowledge cycles
  input  logic        inta1,          // the first cycle completes this clock
  input  logic        inta2,          // the second
  output logic [7:0]  inta_vector,         // INTA 2's data
  output logic        intr            // to the CPU's INTR pin
);
  localparam logic [31:0] ID = 32'h0143_4948;        // "HIC", version 1
  localparam logic [4:0]  SPURIOUS = 5'd31;

  logic [31:0] irr, isr, imr, trig, aeoi;
  logic [7:0]  vbase;
  logic [31:0] previous_lines;        // last clock's levels (the edge detect)
  logic [4:0]  frozen;                // the line INTA 1 chose
  logic        frozen_valid;          // ... a real one (INTA 2 pending)

  // bit i = any of bits 0..i: a prefix OR, five levels
  function automatic logic [31:0] prefix_or(input logic [31:0] v);
    logic [31:0] p;
    p = v;
    for (int s = 1; s < 32; s = s * 2) p = p | (p << s);
    prefix_or = p;
  endfunction

  // the lines that may interrupt: requested, unmasked, and with no line at
  // or above them in service. A mask, not a compare of two encoders
  logic [31:0] candidates;
  assign candidates = irr & ~imr & ~prefix_or(isr);
  assign intr = |candidates;

  // the best candidate: its lowest set bit alone, then its index as five ORs
  logic [31:0] lowest;
  logic [4:0]  best;
  assign lowest = candidates & ~(prefix_or(candidates) << 1);
  for (genvar i = 0; i < 5; i++) begin : g_best
    logic [31:0] has;
    for (genvar k = 0; k < 32; k++) begin : g_k
      assign has[k] = 1'((k >> i) & 1);
    end
    assign best[i] = |(lowest & has);
  end

  assign inta_vector = {vbase[7:5], frozen_valid ? frozen : SPURIOUS};

  always_comb
    case (offset[4:2])
      3'd0:    read_data = irr;
      3'd1:    read_data = isr;
      3'd2:    read_data = imr;
      3'd4:    read_data = trig;
      3'd5:    read_data = aeoi;
      3'd6:    read_data = {24'd0, vbase};
      3'd7:    read_data = ID;
      default: read_data = 32'd0;                    // (EOI is write-only)
    endcase

  // a write's byte lanes merged into a register
  function automatic logic [31:0] merged(input logic [31:0] old, input logic [31:0] value, input logic [3:0] lanes);
    for (int k = 0; k < 4; k++) merged[8 * k +: 8] = lanes[k] ? value[8 * k +: 8] : old[8 * k +: 8];
  endfunction

  logic [31:0] rising, frozen_bit, next_irr, next_isr;
  assign rising     = lines & ~previous_lines;
  assign frozen_bit = 32'd1 << frozen;
  always_comb begin
    // requests: an edge line keeps a rising edge; a level line follows its input
    next_irr = ((irr | rising) & ~trig) | (lines & trig);
    next_isr = isr;
    if (inta2 && frozen_valid) begin
      if (!aeoi[frozen]) next_isr = next_isr | frozen_bit;
      next_irr = next_irr & ~(frozen_bit & ~trig);   // an edge request is consumed
    end
    if (write && offset[4:2] == 3'd3) begin
      // EOI: the highest line in service (ISR's lowest bit), or the line named
      if (write_data == 32'hFFFF_FFFF) next_isr = next_isr & ~(isr & ~(prefix_or(isr) << 1));
      else                             next_isr = next_isr & ~(32'd1 << write_data[4:0]);
    end
  end

  always_ff @(posedge clk)
    if (rst) begin
      irr <= '0; isr <= '0; imr <= '1; trig <= '0; aeoi <= '0; vbase <= 8'h20;
      previous_lines <= '0; frozen <= '0; frozen_valid <= 1'b0;
    end else begin
      previous_lines <= lines;
      irr <= next_irr;
      isr <= next_isr;
      if (inta1) begin frozen_valid <= intr; frozen <= intr ? best : SPURIOUS; end
      if (inta2) frozen_valid <= 1'b0;
      if (write)
        case (offset[4:2])
          3'd2: imr  <= merged(imr, write_data, byte_enable);
          3'd4: trig <= merged(trig, write_data, byte_enable);
          3'd5: aeoi <= merged(aeoi, write_data, byte_enable);
          3'd6: vbase <= {byte_enable[0] ? write_data[7:5] : vbase[7:5], 5'd0};
          default: ;
        endcase
    end
endmodule
