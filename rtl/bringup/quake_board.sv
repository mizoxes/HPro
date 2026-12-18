// quake_board: the board Quake's port (tests/quake) runs on in the FPGA (step4_plan.md M7b), on the core's i486
// bus, as tb/quake serves it in simulation:
//   memory   from 0, in the processing system's DDR4 from DDR_BASE, through an AXI4 master of 128 bits (its
//            S_AXI_HP0_FPD), behind the L2 (l2_cache.sv: 1 MB of 32-byte lines): a read asks the L2 for its
//            16-byte line and serves its transfers from it in the i486 burst order with BRDY# (KEN# on: the
//            core fills the line; one transfer otherwise), the L2 asking DDR4 for its 32-byte line on a miss;
//            a write is one beat to DDR4 with its dword's strobes, and into the L2's line if it holds it, ready
//            (RDY#) once its address and data are taken: up to POSTED writes await their responses (one ID: in
//            order), and as AXI orders no read after a write, the L2 asks DDR4 for no line one of them is to;
//   DC       HSoC's display controller (rtl/chipset/dc.sv, unchanged): its VRAM E0000000h-E00FFFFFh (512 KB,
//            mirrored, uncached: KEN# off), its registers at ports 120h-15Fh, its interrupt the HIC's line 4,
//            as HSoC's; its pixel clock the board's own until a monitor needs one (DisplayPort's), its
//            scan-out unconnected;
//   KBC      HSoC's PS/2 controllers (rtl/chipset/kbc.sv), the keyboard's at ports E0h-FFh (HIC line 5, as
//            HSoC's), the mouse's at 180h-19Fh (line 7), each with a PS/2 device on its wire
//            (rtl/chipset/ps2_device.sv: the bytes the relay pushes, the laptop's keys and mouse);
//   NIC      the network controller (rtl/chipset/nic.sv): its packet memory F0000000h-F000FFFFh, uncached as
//            the VRAM, its registers at ports 160h-17Fh, its interrupt the HIC's line 6;
//   ports    HSoC's HIC (interrupt controller, 20h-3Fh) and HIT (interval timer, 40h-7Fh: its reference
//            clock `timer_clock`, 1 MHz), unchanged (rtl/chipset), the HIC's INTR the core's; OUT B0h a console
//            character (bits 7:0) into a ring of 4096; OUT B4h the frame count; an IN of any other port all
//            ones;
//   special  cycles (HLT's, a shutdown's) answered; the INTA pair (its first at address 4) answered from the
//            HIC, the vector at the second.
// A host (xsdb through the processing system's M_AXI_HPM0_FPD: tools/quake_board.tcl) loads Quake into DDR4
// while the core is held in reset, then sets `run`. It may name a frame to stop at: the OUT of that frame's
// count is held unanswered (`paused`), the core waiting on it, until the host clears the pause, so the screen
// it reads meanwhile is that frame's. Its side is an AXI4 slave, one transaction at a time, INCR bursts, its
// IDs returned, each word two clocks after it is asked (the VRAM's maybe later), at the byte addresses:
//   00000-0FFFF  the VRAM's first 64 KB (through the DC's bus port, in a clock the core leaves it free)
//   10000-103FF  the palette (00RRGGBBh: the board's copy, written as the DC's own by its index rules)
//   14000-17FFF  the console's ring, a character a word
//   20000-27FFF  the NIC's transmit slots (read)       28000-2FFFF  its receive slots (written)
//   30000-3001F  the NIC's relay registers (the relay: tools/relay/relay.c, on the processing system's A53);
//                30014 a byte for the keyboard, 30018 for the mouse (written: pushed; read: free entries)
//   18000  control: bit 0 run (set: the core starts at its reset, the counts cleared; clear: held in reset),
//          bit 1 paused (writing it 0 goes on)
//   18004  the frame to stop at (0: none)   18008  the frame count      1800C  clocks
//   18010  instructions retired             18014  the console's characters so far
//   18018  bit 0 the core halted           1801C  the clocks as the last frame ended
module quake_board #(
  parameter logic [31:0] DDR_BASE = 32'h1000_0000,  // the core's address 0 in DDR4
  parameter int          POSTED = 8                 // writes awaiting their responses, at most
) (
  input  logic             clk,
  input  logic             reset,
  // the core
  output logic             core_reset,
  input  logic [29:0]      bus_a,
  input  logic [3:0]       bus_be_n,
  input  logic             bus_ads_n, bus_m_io, bus_d_c, bus_w_r, bus_blast_n,
  input  logic [31:0]      bus_d_out,
  output logic             bus_rdy_n, bus_brdy_n, bus_ken_n, bus_boff_n,
  output logic [31:0]      bus_d_in,
  input  logic [2:0]       retired, retired_last,
  input  logic             halted,
  input  logic             timer_clock,       // the HIT's reference (asynchronous)
  output logic             intr,              // the core's INTR
  // the memory: an AXI4 master (one beat of 16 bytes a transaction, one at a time)
  output logic [31:0]      m_axi_araddr,
  output logic [7:0]       m_axi_arlen,
  output logic [1:0]       m_axi_arburst,
  output logic [2:0]       m_axi_arsize,
  output logic             m_axi_arvalid,
  input  logic             m_axi_arready,
  input  logic [127:0]     m_axi_rdata,
  input  logic             m_axi_rvalid,
  output logic             m_axi_rready,
  output logic [31:0]      m_axi_awaddr,
  output logic             m_axi_awvalid,
  input  logic             m_axi_awready,
  output logic [127:0]     m_axi_wdata,
  output logic [15:0]      m_axi_wstrb,
  output logic             m_axi_wvalid,
  input  logic             m_axi_wready,
  input  logic             m_axi_bvalid,
  output logic             m_axi_bready,
  // the host: an AXI4 slave
  input  logic [15:0]      s_axi_awid,
  input  logic [17:0]      s_axi_awaddr,
  input  logic [7:0]       s_axi_awlen,
  input  logic             s_axi_awvalid,
  output logic             s_axi_awready,
  input  logic [31:0]      s_axi_wdata,
  input  logic             s_axi_wvalid,
  output logic             s_axi_wready,
  output logic [15:0]      s_axi_bid,
  output logic             s_axi_bvalid,
  input  logic             s_axi_bready,
  input  logic [15:0]      s_axi_arid,
  input  logic [17:0]      s_axi_araddr,
  input  logic [7:0]       s_axi_arlen,
  input  logic             s_axi_arvalid,
  output logic             s_axi_arready,
  output logic [15:0]      s_axi_rid,
  output logic [31:0]      s_axi_rdata,
  output logic             s_axi_rlast,
  output logic             s_axi_rvalid,
  input  logic             s_axi_rready
);
  localparam logic [11:0] VRAM_WINDOW = 12'hE00;    // the VRAM's address bits 31:20
  localparam logic [15:0] NIC_PAGE = 16'hF000;      // the NIC's packet memory's
  localparam logic [13:0] CONSOLE_PORT = 14'h002C, FRAME_PORT = 14'h002D;   // (dword numbers: B0h, B4h,
  localparam logic [13:0] PALETTE_INDEX = 14'h0051, PALETTE_DATA = 14'h0052; // the DC's 144h, 148h)
  localparam logic [10:0] DC_PORTS = 11'h009;       // (dword bits 13:3: 120h-13Fh, and the next: 140h-15Fh)
  localparam logic [10:0] HIC_PORTS = 11'h001;      // (dword bits 13:3: 20h-3Fh)
  localparam logic [9:0]  HIT_PORTS = 10'h001;      // (dword bits 13:4: 40h-7Fh)
  localparam logic [10:0] NIC_PORTS = 11'h00B;      // (dword bits 13:3: 160h-17Fh)
  localparam logic [10:0] KEYBOARD_PORTS = 11'h007; // (dword bits 13:3: E0h-FFh)
  localparam logic [10:0] MOUSE_PORTS = 11'h00C;    // (dword bits 13:3: 180h-19Fh)
  localparam logic [2:0]  RELAY_KEYBOARD = 3'd5, RELAY_MOUSE = 3'd6;   // (the host's relay dwords 30014, 30018)
  localparam int unsigned CLOCK_MHZ = 150;          // (quake_top.sv's: the PS/2 devices' timing)

  logic        running, paused, released;           // (released: the pause ended, its OUT not yet answered)
  logic [31:0] stop_frame, frame, clocks, instructions, console_count, frame_clocks;
  assign core_reset = reset || !running;

  // ---- the core's bus: a cycle starts at ADS#; its kind decides how its transfers are answered ----
  typedef enum logic [2:0] {IDLE, LOCAL, LINE_ASK, LINE_SERVE, WRITE_ASK} cycle_t;
  cycle_t      cycle;
  logic        writing, io, special, vram, nic, ken_cycle;   // (vram, nic: the cycle's page)
  logic [29:0] dword, first, next_dword;
  logic [127:0] line;
  logic        aw_done, w_done;                     // the write's address and data taken
  // (from the memory's section, below: the write taken, its address and data both by this clock's end; the
  // L2's half for a line read)
  logic         write_taken, l2_idle, l2_read_done;
  logic [127:0] l2_read_data;
  always_comb begin
    automatic logic [1:0] d = dword[1:0], f = first[1:0];
    next_dword = {dword[29:2], d == f ? f ^ 2'd1 : d == (f ^ 2'd1) ? f ^ 2'd2 : f ^ 2'd3};
  end
  logic starting, starts_vram, starts_nic, ken, local_transfer, line_transfer, frame_out, at_stop, held;
  assign starting = running && cycle == IDLE && !bus_ads_n;
  assign starts_vram = bus_a[29:18] == VRAM_WINDOW;
  assign starts_nic = bus_a[29:14] == NIC_PAGE;
  assign ken = bus_m_io && !bus_w_r && !starts_vram && !starts_nic;
  // (the stop frame's OUT waits, unanswered, until the host ends the pause: the core stays on it)
  assign frame_out = io && writing && dword[13:0] == FRAME_PORT;
  assign at_stop = cycle == LOCAL && frame_out && stop_frame != '0 && bus_d_out == stop_frame && !released;
  assign held = cycle == LOCAL && paused || at_stop;
  assign local_transfer = cycle == LOCAL && !held;
  assign line_transfer = cycle == LINE_SERVE;
  assign bus_ken_n = !(starting ? ken : ken_cycle && cycle != IDLE);
  assign bus_brdy_n = !(line_transfer || local_transfer && !writing && !io && !special);
  assign bus_rdy_n = !(local_transfer && (writing || io || special) || write_taken);
  assign bus_boff_n = 1'b1;
  always_ff @(posedge clk)
    if (core_reset) cycle <= IDLE;
    else case (cycle)
      IDLE: if (starting) begin
        {dword, first} <= {bus_a, bus_a};
        writing <= bus_w_r;
        io <= !bus_m_io && bus_d_c;
        special <= !bus_m_io && !bus_d_c;
        vram <= starts_vram;
        nic <= starts_nic;
        ken_cycle <= ken;
        {aw_done, w_done} <= '0;
        cycle <= !bus_m_io || starts_vram || starts_nic ? LOCAL : bus_w_r ? WRITE_ASK : LINE_ASK;
      end
      LOCAL: if (local_transfer) begin
        if (!bus_blast_n || writing || io || special) cycle <= IDLE;
        dword <= next_dword;
      end
      LINE_ASK: if (l2_read_done) begin line <= l2_read_data; cycle <= LINE_SERVE; end
      LINE_SERVE: begin
        if (!bus_blast_n) cycle <= IDLE;
        dword <= next_dword;
      end
      WRITE_ASK: begin
        if (m_axi_awvalid && m_axi_awready) aw_done <= 1'b1;
        if (m_axi_wvalid && m_axi_wready) w_done <= 1'b1;
        if (write_taken) cycle <= IDLE;
      end
      default: cycle <= IDLE;
    endcase

  // ---- the memory: the cycle's line from the L2, or its dword's lane to DDR4 (and the L2) ----
  logic [21:0] line_number;                         // the core's address bits 25:4 (64 MB)
  logic [31:0] line_address;
  assign line_number = dword[23:2];
  assign line_address = DDR_BASE + {6'd0, line_number, 4'b0000};
  // the posted writes' lines, oldest first (a ring); a response ends the oldest; the L2's 32-byte line of the
  // read in hand is posted if either half is
  logic [POSTED-1:0][21:0]     posted_line;
  localparam int POSTED_BITS = $clog2(POSTED);
  logic [POSTED_BITS-1:0]      posted_oldest;
  logic [POSTED_BITS:0]        posted_count;
  logic                        posted_full, line_posted;
  always_comb begin
    line_posted = 1'b0;
    for (int k = 0; k < POSTED; k++)
      if (k < posted_count && posted_line[POSTED_BITS'(posted_oldest + k)][21:1] == line_number[21:1])
        line_posted = 1'b1;
  end
  assign posted_full = posted_count == (POSTED_BITS + 1)'(POSTED);
  assign write_taken = cycle == WRITE_ASK && (aw_done || m_axi_awvalid && m_axi_awready)
                                          && (w_done || m_axi_wvalid && m_axi_wready);
  always_ff @(posedge clk)
    if (reset) {posted_oldest, posted_count} <= '0;
    else begin
      if (write_taken) posted_line[POSTED_BITS'(posted_oldest + posted_count)] <= line_number;
      if (m_axi_bvalid) posted_oldest <= posted_oldest + 1'd1;
      posted_count <= posted_count + (POSTED_BITS + 1)'(write_taken) - (POSTED_BITS + 1)'(m_axi_bvalid);
    end
  l2_cache #(.DDR_BASE(DDR_BASE)) u_l2 (.clk, .reset(core_reset), .idle(l2_idle), .read(cycle == LINE_ASK),
    .read_line(line_number), .read_allowed(!line_posted), .read_done(l2_read_done), .read_data(l2_read_data),
    .write(write_taken), .write_dword(dword[23:0]), .write_data(bus_d_out), .write_lanes,
    .m_axi_araddr, .m_axi_arlen, .m_axi_arburst, .m_axi_arsize, .m_axi_arvalid, .m_axi_arready, .m_axi_rdata,
    .m_axi_rvalid, .m_axi_rready);
  // (a write waits for the L2 to be idle: it takes one only then; a write cycle never meets a read in it, so the
  // L2 stays idle until the write is taken)
  assign m_axi_awaddr = line_address;
  assign m_axi_awvalid = cycle == WRITE_ASK && !aw_done && !posted_full && l2_idle;
  assign m_axi_wdata = {4{bus_d_out}};
  logic [3:0] write_lanes;                          // (4 bits: inverted at 16, the strobe would cover the
  assign write_lanes = ~bus_be_n;                   // line's higher dwords too)
  assign m_axi_wstrb = {12'd0, write_lanes} << (4 * dword[1:0]);
  assign m_axi_wvalid = cycle == WRITE_ASK && !w_done && !posted_full && l2_idle;
  assign m_axi_bready = 1'b1;

  // ---- the host's side: one transaction at a time; a word a beat, asked (its region's RAM given its address:
  // the VRAM's only in a clock the core leaves the DC's bus port free), taken the clock after, then presented ----
  logic        host_writing, host_reading, host_asked, host_presenting, host_responding;
  logic        core_on_vram, host_may_ask;
  logic [31:0] host_word, region_word;              // the word presented; its region's, the clock after the ask
  logic [17:0] host_address;
  logic [7:0]  host_left;                           // beats after this one
  logic [15:0] host_id;
  logic        host_write_beat;
  assign s_axi_awready = !host_writing && !host_reading && !host_responding;
  assign s_axi_arready = !host_writing && !host_reading && !host_responding && !s_axi_awvalid;
  assign s_axi_wready = host_writing;
  assign s_axi_bvalid = host_responding;
  assign s_axi_bid = host_id;
  assign s_axi_rvalid = host_presenting;
  assign s_axi_rdata = host_word;
  assign host_may_ask = host_address[17:16] != 2'd0 || !core_on_vram;
  assign s_axi_rid = host_id;
  assign s_axi_rlast = host_presenting && host_left == '0;
  assign host_write_beat = host_writing && s_axi_wvalid;
  always_ff @(posedge clk)
    if (reset) {host_writing, host_reading, host_asked, host_presenting, host_responding} <= '0;
    else begin
      if (s_axi_awvalid && s_axi_awready)
        {host_writing, host_address, host_left, host_id} <= {1'b1, s_axi_awaddr, s_axi_awlen, s_axi_awid};
      else if (s_axi_arvalid && s_axi_arready)
        {host_reading, host_address, host_left, host_id} <= {1'b1, s_axi_araddr, s_axi_arlen, s_axi_arid};
      else if (host_write_beat) begin
        host_address <= host_address + 18'd4;
        host_left <= host_left - 8'd1;
        if (host_left == '0) {host_writing, host_responding} <= 2'b01;
      end else if (host_reading && !host_asked && !host_presenting && host_may_ask) host_asked <= 1'b1;
      else if (host_asked) {host_asked, host_presenting, host_word} <= {2'b01, region_word};
      else if (host_presenting && s_axi_rready) begin
        host_presenting <= 1'b0;
        host_address <= host_address + 18'd4;
        host_left <= host_left - 8'd1;
        if (host_left == '0) host_reading <= 1'b0;
      end
      if (host_responding && s_axi_bready) host_responding <= 1'b0;
    end

  // ---- the DC (its VRAM's bus port the core's in its cycles to it, else the host's), the host's copy of the
  // palette, the console ----
  logic        core_writes_vram, core_writes_port, core_reads_port, at_dc, at_hic, at_hit, at_nic, at_keyboard;
  logic        at_mouse, inta, dc_irq;
  logic [31:0] vram_word, dc_word, palette_word, console_word;
  logic [29:0] vram_dword;                          // the DC's bus port's dword: the core's, or the host's
  logic [7:0]  palette_index;
  assign core_writes_vram = local_transfer && writing && vram;
  assign core_writes_port = local_transfer && io && writing;
  assign at_hic = io && dword[13:3] == HIC_PORTS;
  assign at_hit = io && dword[13:4] == HIT_PORTS;
  assign at_nic = io && dword[13:3] == NIC_PORTS;
  assign at_keyboard = io && dword[13:3] == KEYBOARD_PORTS;
  assign at_mouse = io && dword[13:3] == MOUSE_PORTS;
  assign core_reads_port = local_transfer && io && !writing;
  assign at_dc = io && (dword[13:3] == DC_PORTS || dword[13:3] == DC_PORTS + 11'd1);
  assign core_on_vram = starting && starts_vram || cycle == LOCAL && vram;
  assign vram_dword = !core_on_vram ? 30'(host_address[15:2]) : starting ? bus_a : writing ? dword : next_dword;
  assign inta = special && !writing;
  /* verilator lint_off PINCONNECTEMPTY */      // (the scan-out: no monitor yet)
  dc u_dc (.clk, .rst(core_reset), .write(core_writes_port && at_dc), .read(core_reads_port && at_dc),
    .offset(6'({dword[4:0], 2'd0} - 7'h20)), .write_data(bus_d_out), .byte_enable(~bus_be_n), .read_data(dc_word),
    .irq(dc_irq), .vram_enable(1'b1), .vram_write(core_writes_vram), .vram_be(~bus_be_n),
    .vram_address({vram_dword, 2'd0}), .vram_wdata(bus_d_out), .vram_data(vram_word), .pixel_clk(clk), .red(),
    .green(), .blue(), .hsync(), .vsync(), .display_enable());
  /* verilator lint_on PINCONNECTEMPTY */
  block_ram #(.WORDS(256)) u_palette (.clk, .read_address(host_address[9:2]), .read_data(palette_word),
    .write(core_writes_port && dword[13:0] == PALETTE_DATA), .write_address(palette_index), .write_bytes(4'b0111),
    .write_data(bus_d_out));
  block_ram #(.WORDS(4096)) u_console (.clk, .read_address(host_address[13:2]), .read_data(console_word),
    .write(core_writes_port && dword[13:0] == CONSOLE_PORT), .write_address(console_count[11:0]),
    .write_bytes(4'b0001), .write_data(bus_d_out));
  // ---- HSoC's interrupt controller and timer (their registers read and written by IN and OUT) ----
  logic [31:0] hic_word, hit_word;
  logic [1:0]  timer_irq;
  logic        nic_irq, keyboard_irq, mouse_irq;
  logic [7:0]  inta_vector;
  hic u_hic (.clk, .rst(core_reset), .lines({24'd0, mouse_irq, nic_irq, keyboard_irq, dc_irq, 2'd0, timer_irq}), .write(core_writes_port && at_hic),
    .offset({dword[2:0], 2'd0}), .write_data(bus_d_out), .byte_enable(~bus_be_n), .read_data(hic_word),
    .inta1(local_transfer && inta && dword[0]), .inta2(local_transfer && inta && !dword[0]), .inta_vector, .intr);
  hit u_hit (.clk, .rst(core_reset), .tref(timer_clock), .write(core_writes_port && at_hit),
    .offset({2'd0, dword[3:0], 2'd0}), .write_data(bus_d_out), .byte_enable(~bus_be_n), .read_data(hit_word),
    .irq(timer_irq));
  // ---- the network controller: the core's side as the other devices', the relay's through the host window ----
  logic [31:0] nic_word, nic_memory_word, relay_word, relay_memory_word;
  logic        host_relay;                          // (the host writes a relay register: below)
  nic u_nic (.clk, .rst(core_reset), .relay_rst(reset), .write(core_writes_port && at_nic),
    .offset({dword[2:0], 2'd0}), .write_data(bus_d_out), .byte_enable(~bus_be_n), .read_data(nic_word),
    .irq(nic_irq), .memory_write(local_transfer && writing && nic && !dword[13]), .memory_write_dword(dword[12:0]),
    .memory_write_bytes(~bus_be_n), .memory_write_data(bus_d_out),
    .memory_read_dword(starting ? bus_a[12:0] : next_dword[12:0]), .memory_read_data(nic_memory_word),
    .relay_write(host_relay), .relay_offset(host_address[4:2]), .relay_write_data(s_axi_wdata),
    .relay_read_data(relay_word), .relay_memory_write(host_write_beat && host_address[17:15] == 3'b101),
    .relay_memory_write_dword(host_address[14:2]), .relay_memory_write_data(s_axi_wdata),
    .relay_memory_read_dword(host_address[14:2]), .relay_memory_read_data(relay_memory_word));

  // ---- the keyboard and the mouse: HSoC's controller on a PS/2 wire to a device the relay feeds, each ----
  // (each line the wired AND of both sides' pull-downs, as HSoC's chipset.sv's)
  logic [31:0] keyboard_word, mouse_word;
  logic [4:0]  keyboard_free, mouse_free;
  logic [1:0]  ps2_clock, ps2_data, controller_clock_low, controller_data_low, device_clock_low, device_data_low;
  assign ps2_clock = ~(controller_clock_low | device_clock_low);
  assign ps2_data = ~(controller_data_low | device_data_low);
  kbc u_keyboard (.clk, .rst(core_reset), .ps2_clock(ps2_clock[0]), .ps2_data(ps2_data[0]),
    .clock_low(controller_clock_low[0]), .data_low(controller_data_low[0]), .write(core_writes_port && at_keyboard),
    .read(core_reads_port && at_keyboard), .offset({dword[2:0], 2'd0}), .write_data(bus_d_out),
    .read_data(keyboard_word), .irq(keyboard_irq));
  kbc u_mouse (.clk, .rst(core_reset), .ps2_clock(ps2_clock[1]), .ps2_data(ps2_data[1]),
    .clock_low(controller_clock_low[1]), .data_low(controller_data_low[1]), .write(core_writes_port && at_mouse),
    .read(core_reads_port && at_mouse), .offset({dword[2:0], 2'd0}), .write_data(bus_d_out),
    .read_data(mouse_word), .irq(mouse_irq));
  ps2_device #(.MOUSE(1'b0), .HALF(CLOCK_MHZ * 40), .MICROSECOND(CLOCK_MHZ)) u_keyboard_device (.clk, .rst(reset),
    .clock_line(ps2_clock[0]), .data_line(ps2_data[0]), .clock_low(device_clock_low[0]),
    .data_low(device_data_low[0]), .push(host_relay && host_address[4:2] == RELAY_KEYBOARD),
    .push_byte(s_axi_wdata[7:0]), .free(keyboard_free));
  ps2_device #(.MOUSE(1'b1), .HALF(CLOCK_MHZ * 40), .MICROSECOND(CLOCK_MHZ)) u_mouse_device (.clk, .rst(reset),
    .clock_line(ps2_clock[1]), .data_line(ps2_data[1]), .clock_low(device_clock_low[1]),
    .data_low(device_data_low[1]), .push(host_relay && host_address[4:2] == RELAY_MOUSE),
    .push_byte(s_axi_wdata[7:0]), .free(mouse_free));

  always_comb begin
    bus_d_in = nic ? nic_memory_word : vram_word;
    if (line_transfer) bus_d_in = line[32 * dword[1:0] +: 32];
    if (io) bus_d_in = at_dc ? dc_word : at_hic ? hic_word : at_hit ? hit_word : at_nic ? nic_word
                     : at_keyboard ? keyboard_word : at_mouse ? mouse_word : '1;
    if (inta) bus_d_in = dword[0] ? '0 : {24'd0, inta_vector};
  end

  // ---- the control block's word (read the clock after its address, as the RAMs') ----
  logic [31:0] control_word;
  always_ff @(posedge clk)
    case (host_address[4:2])
      3'd0: control_word <= {30'd0, paused, running};
      3'd1: control_word <= stop_frame;
      3'd2: control_word <= frame;
      3'd3: control_word <= clocks;
      3'd4: control_word <= instructions;
      3'd5: control_word <= console_count;
      3'd6: control_word <= {31'd0, halted};
      default: control_word <= frame_clocks;
    endcase
  always_comb
    case (host_address[17:14])
      4'h0, 4'h1, 4'h2, 4'h3: region_word = vram_word;
      4'h4:    region_word = palette_word;
      4'h5:    region_word = console_word;
      4'h8, 4'h9: region_word = relay_memory_word;
      4'hC:    region_word = host_address[4:2] == RELAY_KEYBOARD ? {27'd0, keyboard_free}
                          : host_address[4:2] == RELAY_MOUSE ? {27'd0, mouse_free} : relay_word;
      default: region_word = control_word;
    endcase

  // ---- a run, its counts, the ports' effects ----
  logic [1:0] counted;                              // instructions retiring this clock
  always_comb begin
    counted = '0;
    for (int k = 0; k < 3; k++) counted += 2'(retired[k] && retired_last[k]);
  end
  logic host_control;                               // the host writes the control block's word
  assign host_control = host_write_beat && host_address[17:14] == 4'h6;
  assign host_relay = host_write_beat && host_address[17:14] == 4'hC;
  always_ff @(posedge clk)
    if (reset) {running, paused, released, stop_frame} <= '0;
    else begin
      if (running && !paused) begin
        clocks <= clocks + 32'd1;
        instructions <= instructions + 32'(counted);
      end
      if (core_writes_port && dword[13:0] == CONSOLE_PORT) console_count <= console_count + 32'd1;
      // (the DC's index rules: PALIDX's low byte sets it, a PALDATA read or write moves it on)
      if (core_writes_port && dword[13:0] == PALETTE_INDEX && !bus_be_n[0]) palette_index <= bus_d_out[7:0];
      if (local_transfer && io && dword[13:0] == PALETTE_DATA) palette_index <= palette_index + 8'd1;
      if (core_writes_port && frame_out) begin
        frame <= bus_d_out;
        frame_clocks <= clocks;
      end
      if (at_stop) paused <= 1'b1;
      if (local_transfer) released <= 1'b0;
      if (host_control && host_address[4:2] == 3'd0) begin
        running <= s_axi_wdata[0];
        if (paused && !s_axi_wdata[1]) {paused, released} <= 2'b01;
        if (s_axi_wdata[0] && !running)
          {clocks, instructions, frame, frame_clocks, console_count, palette_index} <= '0;
      end
      if (host_control && host_address[4:2] == 3'd1) stop_frame <= s_axi_wdata;
    end
endmodule
