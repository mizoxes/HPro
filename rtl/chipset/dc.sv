// (Brought over from HSoC, commit 0978430, unchanged; the notes it names are HSoC's: board/chipset.md.)
// dc: the display controller, with its own video memory (board/chipset.md
// §9; the C model board/chipset/dc, which this follows register for
// register).
//
// Two clock domains. The bus clock: the registers, VRAM port A (from the
// system controller), palette port A. The pixel clock: the timing counters
// and the scan-out, one pixel a clock in three stages (P0 the counters and
// VRAM port B's read, P1 the pixel's byte and the palette's read, P2 the
// output registers); HSYNC, VSYNC and DE pass the same stages.
// Crossings: CTRL.EN through two flops in the pixel domain; vblank through
// two flops and an edge detector in the bus domain (STATUS.VBI); START by a
// toggle handshake, taken at the next frame boundary (at once while
// disabled). The timings, DBL, PITCH and the polarities are read directly by
// the pixel domain: change them only while EN = 0.
// The line's base starts at START each frame and adds PITCH after each
// active line (every second with DBL): no multiply.
//
// Registers (dwords at I/O 120h): 00 ID, 04 CTRL (0 EN, 1 DBL, 2 VBIE, 3
// HSYNC active high, 4 VSYNC active high), 08 STATUS (0 VBI: write 1 to
// clear; 1 VBLANK; 2 FLIPPEND), 0C START, 10 PITCH, 14 HTIM1 (active 11:0,
// total 27:16), 18 HTIM2 (sync start, end), 1C VTIM1, 20 VTIM2, 24 PALIDX,
// 28 PALDATA (palette[PALIDX]; a read or write moves PALIDX on by one).
//
// The two memories are arrays here (VRAM 512 KB as dwords, the palette 256 x
// 24 bits), each read through a register: dual-port macros in silicon.
module dc #(
  parameter int VRAM_BITS = 19                  // VRAM is 2^VRAM_BITS bytes
) (
  input  logic        clk,                      // the bus clock
  input  logic        rst,
  // a register access from the system controller
  input  logic        write,                    // a register write completes this clock
  input  logic        read,                     // a register read is taken this clock (PALDATA moves the index)
  input  logic [5:0]  offset,
  input  logic [31:0] write_data,
  input  logic [3:0]  byte_enable,
  output logic [31:0] read_data,
  output logic        irq,                      // interrupt line 4 (vblank; a registered level)
  // VRAM port A, from the system controller: a read (its data next clock) or a write at this edge
  input  logic        vram_enable, vram_write,
  input  logic [3:0]  vram_be,
  input  logic [31:0] vram_address,             // a byte address in the window
  input  logic [31:0] vram_wdata,
  output logic [31:0] vram_data,                // port A's output register
  // the pixel side
  input  logic        pixel_clk,
  output logic [7:0]  red, green, blue,
  output logic        hsync, vsync, display_enable
);
  localparam logic [31:0] ID = 32'h0150_5344;   // "DSP", version 1

  // (public: a testbench reads the screen out of them, tb/board/quake)
  logic [31:0] vram [2 ** (VRAM_BITS - 2)] /* verilator public_flat_rd */;
  logic [23:0] palette [256] /* verilator public_flat_rd */;

  // ================= the bus clock's domain =================
  logic [4:0]  control /* verilator public_flat_rd */;   // {VSYNC high, HSYNC high, VBIE, DBL, EN}
  logic        vblank_seen;                     // STATUS.VBI
  logic [VRAM_BITS-1:0] start /* verilator public_flat_rd */;   // (dword aligned)
  logic [15:0] pitch /* verilator public_flat_rd */;
  logic [11:0] h_active /* verilator public_flat_rd */, h_total, h_sync_start, h_sync_end;
  logic [11:0] v_active /* verilator public_flat_rd */, v_total, v_sync_start, v_sync_end;
  logic [7:0]  palette_index;
  logic [23:0] palette_data;                    // palette port A's output (the read-ahead)
  logic        flip_request;                    // START's handshake: toggled by a write
  logic [1:0]  flip_ack_sync, vblank_sync;      // from the pixel domain
  logic        vblank_previous;
  // (the pixel domain's two signals that cross)
  logic        flip_ack, vblank;

  logic flip_pending;
  assign flip_pending = flip_request != flip_ack_sync[1];

  always_comb
    case (offset[5:2])
      4'd0:    read_data = ID;
      4'd1:    read_data = {27'd0, control};
      4'd2:    read_data = {29'd0, flip_pending, vblank_sync[1], vblank_seen};
      4'd3:    read_data = {{(32 - VRAM_BITS){1'b0}}, start};
      4'd4:    read_data = {16'd0, pitch};
      4'd5:    read_data = {4'd0, h_total, 4'd0, h_active};
      4'd6:    read_data = {4'd0, h_sync_end, 4'd0, h_sync_start};
      4'd7:    read_data = {4'd0, v_total, 4'd0, v_active};
      4'd8:    read_data = {4'd0, v_sync_end, 4'd0, v_sync_start};
      4'd9:    read_data = {24'd0, palette_index};
      4'd10:   read_data = {8'd0, palette_data};
      default: read_data = 32'd0;
    endcase

  // a write's byte lanes merged into a register
  function automatic logic [31:0] merged(input logic [31:0] old, input logic [31:0] value, input logic [3:0] lanes);
    for (int k = 0; k < 4; k++) merged[8 * k +: 8] = lanes[k] ? value[8 * k +: 8] : old[8 * k +: 8];
  endfunction
  logic [31:0] written;                         // the register at `offset` with this write merged
  always_comb
    case (offset[5:2])
      4'd1:    written = merged({27'd0, control}, write_data, byte_enable);
      4'd3:    written = merged({{(32 - VRAM_BITS){1'b0}}, start}, write_data, byte_enable);
      4'd4:    written = merged({16'd0, pitch}, write_data, byte_enable);
      4'd5:    written = merged({4'd0, h_total, 4'd0, h_active}, write_data, byte_enable);
      4'd6:    written = merged({4'd0, h_sync_end, 4'd0, h_sync_start}, write_data, byte_enable);
      4'd7:    written = merged({4'd0, v_total, 4'd0, v_active}, write_data, byte_enable);
      4'd8:    written = merged({4'd0, v_sync_end, 4'd0, v_sync_start}, write_data, byte_enable);
      default: written = merged(32'd0, write_data, byte_enable);
    endcase

  logic palette_write, next_vblank_seen;
  logic [4:0] next_control;
  assign palette_write = write && offset[5:2] == 4'd10;
  always_comb begin
    next_vblank_seen = vblank_seen || (vblank_sync[1] && !vblank_previous);    // vblank started
    if (write && offset[5:2] == 4'd2 && written[0]) next_vblank_seen = 1'b0;   // write 1 to clear
    next_control = (write && offset[5:2] == 4'd1) ? written[4:0] : control;
  end
  logic [VRAM_BITS-3:0] port_a_index;
  assign port_a_index = vram_address[VRAM_BITS-1:2];

  always_ff @(posedge clk)
    if (rst) begin
      control <= '0; vblank_seen <= 1'b0; start <= '0; pitch <= 16'd640;
      h_active <= 12'd640; h_total <= 12'd800; h_sync_start <= 12'd656; h_sync_end <= 12'd752;
      v_active <= 12'd480; v_total <= 12'd525; v_sync_start <= 12'd490; v_sync_end <= 12'd492;
      palette_index <= '0; palette_data <= '0; vram_data <= '0; flip_request <= 1'b0;
      flip_ack_sync <= '0; vblank_sync <= '0; vblank_previous <= 1'b0; irq <= 1'b0;
    end else begin
      flip_ack_sync <= {flip_ack_sync[0], flip_ack};
      vblank_sync   <= {vblank_sync[0], vblank};
      vblank_previous <= vblank_sync[1];
      vblank_seen <= next_vblank_seen;
      control     <= next_control;
      // VRAM port A: the output register reads; a write lands at this edge (the read sees the old dword)
      if (vram_enable) begin
        vram_data <= vram[port_a_index];
        if (vram_write)
          for (int k = 0; k < 4; k++) if (vram_be[k]) vram[port_a_index][8 * k +: 8] <= vram_wdata[8 * k +: 8];
      end
      if (write)
        case (offset[5:2])
          4'd3: if (!flip_pending) begin start <= {written[VRAM_BITS-1:2], 2'b00}; flip_request <= !flip_request; end
          4'd4: pitch <= written[15:0];
          4'd5: begin h_active <= written[11:0]; h_total <= written[27:16]; end
          4'd6: begin h_sync_start <= written[11:0]; h_sync_end <= written[27:16]; end
          4'd7: begin v_active <= written[11:0]; v_total <= written[27:16]; end
          4'd8: begin v_sync_start <= written[11:0]; v_sync_end <= written[27:16]; end
          4'd9: if (byte_enable[0]) palette_index <= write_data[7:0];
          default: ;
        endcase
      if (palette_write) palette[palette_index] <= write_data[23:0];
      if (palette_write || (read && offset[5:2] == 4'd10)) palette_index <= palette_index + 8'd1;
      // palette port A reads ahead at the current index (a write shows through)
      palette_data <= palette_write ? write_data[23:0] : palette[palette_index];
      irq <= next_vblank_seen && next_control[2];
    end

  // ================= the pixel clock's domain =================
  logic [1:0]  enable_sync, flip_request_sync;  // from the bus domain
  logic        enabled;
  logic [VRAM_BITS-1:0] pixel_start /* verilator public_flat_rd */, line_base;
  logic [15:0] h, v;
  logic [31:0] scan_dword;                      // P1: VRAM port B's output
  logic [1:0]  scan_byte;                       //     which byte of it
  logic        de1, hs1, vs1;
  logic [23:0] colour;                          // P2: palette port B's output
  logic        de2, hs2, vs2;

  logic        doubled, h_wraps, v_wraps, take_start;
  logic [VRAM_BITS-1:0] scan_address;
  logic        h_sync_now, v_sync_now;
  assign doubled      = control[1];
  assign scan_address = line_base + VRAM_BITS'(doubled ? {1'b0, h[15:1]} : h);
  assign h_sync_now   = h >= {4'd0, h_sync_start} && h < {4'd0, h_sync_end};
  assign v_sync_now   = v >= {4'd0, v_sync_start} && v < {4'd0, v_sync_end};
  // the wraps, from the registers beside the increments
  assign h_wraps    = !({1'b0, h} + 17'd1 < {5'd0, h_total});
  assign v_wraps    = !({1'b0, v} + 17'd1 < {5'd0, v_total});
  assign take_start = flip_request_sync[1] != flip_ack;          // a pending START

  always_ff @(posedge pixel_clk)
    if (rst) begin
      enable_sync <= '0; flip_request_sync <= '0; enabled <= 1'b0; flip_ack <= 1'b0; pixel_start <= '0; line_base <= '0;
      h <= '0; v <= '0; vblank <= 1'b0; scan_dword <= '0; scan_byte <= '0; de1 <= 1'b0; hs1 <= 1'b0; vs1 <= 1'b0;
      colour <= '0; de2 <= 1'b0; hs2 <= 1'b0; vs2 <= 1'b0;
      red <= '0; green <= '0; blue <= '0; hsync <= 1'b1; vsync <= 1'b1; display_enable <= 1'b0;   // (the syncs idle high)
    end else begin
      enable_sync       <= {enable_sync[0], control[0]};
      flip_request_sync <= {flip_request_sync[0], flip_request};
      enabled           <= enable_sync[1];
      if (!enabled) begin
        // disabled: no syncs, the counters at the frame's start, START taken at once
        h <= '0; v <= '0;
        if (take_start) begin pixel_start <= start; flip_ack <= flip_request_sync[1]; end
        line_base <= take_start ? start : pixel_start;
        vblank <= 1'b0;
        de1 <= 1'b0; de2 <= 1'b0; display_enable <= 1'b0;
        hs1 <= !control[3]; hs2 <= !control[3]; hsync <= !control[3];
        vs1 <= !control[4]; vs2 <= !control[4]; vsync <= !control[4];
        red <= '0; green <= '0; blue <= '0;
      end else begin
        // P2 -> the pins
        red   <= de2 ? colour[23:16] : 8'd0;
        green <= de2 ? colour[15:8]  : 8'd0;
        blue  <= de2 ? colour[7:0]   : 8'd0;
        display_enable <= de2; hsync <= hs2; vsync <= vs2;
        // P1 -> P2: the pixel's byte, palette port B
        colour <= palette[scan_dword[8 * scan_byte +: 8]];
        de2 <= de1; hs2 <= hs1; vs2 <= vs1;
        // P0 -> P1: the byte's address, VRAM port B
        scan_dword <= vram[scan_address[VRAM_BITS-1:2]];
        scan_byte  <= scan_address[1:0];
        de1 <= h < {4'd0, h_active} && v < {4'd0, v_active};
        hs1 <= control[3] ? h_sync_now : !h_sync_now;
        vs1 <= control[4] ? v_sync_now : !v_sync_now;
        // the counters and the line's base
        if (!h_wraps) h <= h + 16'd1;
        else begin
          h <= '0;
          if (!v_wraps) begin
            v <= v + 16'd1;
            if (v < {4'd0, v_active} && (!doubled || v[0])) line_base <= line_base + VRAM_BITS'(pitch);
          end else begin                                         // the frame's boundary: a pending START takes effect
            v <= '0;
            if (take_start) begin pixel_start <= start; flip_ack <= flip_request_sync[1]; end
            line_base <= take_start ? start : pixel_start;
          end
        end
        // the next line's vblank: one compare a candidate (V, V + 1, 0), then a choice
        vblank <= !h_wraps ? v >= {4'd0, v_active} : !v_wraps ? {1'b0, v} + 17'd1 >= {5'd0, v_active} : v_active == 12'd0;
      end
    end
endmodule
