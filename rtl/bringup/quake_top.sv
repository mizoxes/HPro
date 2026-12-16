// quake_top: the ZCU104's top for Quake (step4_plan.md M7b): the core on the Quake board (quake_system.sv), its
// memory the processing system's DDR4 through S_AXI_HP0_FPD (128 bits), its host side on M_AXI_HPM0_FPD, where
// xsdb reads and writes it over the board's JTAG (tools/quake_board.tcl). The processing system is the block
// design `ps` (tools/quake_board.sh: AMD's ZCU104 preset, the two ports made external, their clocks the core's).
// The clock: the board's 300 MHz through an MMCM, its VCO at 1200 MHz, divided by CLOCK_DIVIDE (8: 150 MHz),
// as first_light.sv's; the HIT's 1 MHz reference is the core clock divided (600 / CLOCK_DIVIDE clocks a half
// period: exact for the dividers of 600, 8's 75). The LEDs: 0 the core runs, 1 a heartbeat, 2 the clock is locked.
// FPGA only (Vivado's primitives and the block design): the simulation runs quake_system.
module quake_top #(
  parameter real CLOCK_DIVIDE = 8.0
) (
  input  logic       clk_300_p, clk_300_n,
  output logic [2:0] led
);
  logic clk_300, clk_feedback, clk_mmcm, clk, locked;
  IBUFDS u_input (.I(clk_300_p), .IB(clk_300_n), .O(clk_300));
  MMCME4_BASE #(.CLKIN1_PERIOD(3.333), .CLKFBOUT_MULT_F(4.0), .DIVCLK_DIVIDE(1), .CLKOUT0_DIVIDE_F(CLOCK_DIVIDE))
    u_mmcm (.CLKIN1(clk_300), .CLKFBIN(clk_feedback), .CLKFBOUT(clk_feedback), .CLKOUT0(clk_mmcm), .LOCKED(locked),
            .RST(1'b0), .PWRDWN(1'b0), .CLKFBOUTB(), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(),
            .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6());
  BUFG u_clock (.I(clk_mmcm), .O(clk));
  logic [1:0] locked_sync;                         // (the reset leaves synchronously)
  always_ff @(posedge clk) locked_sync <= {locked_sync[0], locked};
  logic reset;
  assign reset = !locked_sync[1];
  localparam int TIMER_HALF = int'(600.0 / CLOCK_DIVIDE);   // core clocks in half a microsecond
  logic [$clog2(TIMER_HALF)-1:0] timer_count;
  logic                          timer_clock;
  always_ff @(posedge clk)
    if (timer_count == $bits(timer_count)'(TIMER_HALF - 1)) {timer_count, timer_clock} <= {'0, !timer_clock};
    else timer_count <= timer_count + 1'b1;

  // the memory port (the board's master into S_AXI_HP0_FPD) and the host port (M_AXI_HPM0_FPD into the board)
  logic [31:0]  araddr, awaddr;
  logic [7:0]   arlen;
  logic [1:0]   arburst;
  logic [2:0]   arsize;
  logic         arvalid, arready, rvalid, rready, awvalid, awready, wvalid, wready, bvalid, bready;
  logic [127:0] rdata, wdata;
  logic [15:0]  wstrb;
  logic [15:0]  h_awid, h_bid, h_arid, h_rid;
  logic [39:0]  h_awaddr, h_araddr;
  logic [7:0]   h_awlen, h_arlen;
  logic         h_awvalid, h_awready, h_wvalid, h_wready, h_bvalid, h_bready;
  logic         h_arvalid, h_arready, h_rvalid, h_rready, h_rlast;
  logic [31:0]  h_wdata, h_rdata;
  ps_wrapper u_ps (
    .saxihp0_fpd_aclk(clk), .maxihpm0_fpd_aclk(clk),
    .S_AXI_HP0_FPD_0_araddr({17'd0, araddr[31:0]}), .S_AXI_HP0_FPD_0_arburst(arburst), .S_AXI_HP0_FPD_0_arcache(4'b0011),
    .S_AXI_HP0_FPD_0_arid(6'd0), .S_AXI_HP0_FPD_0_arlen(arlen), .S_AXI_HP0_FPD_0_arlock(1'b0),
    .S_AXI_HP0_FPD_0_arprot(3'b000), .S_AXI_HP0_FPD_0_arqos(4'd0), .S_AXI_HP0_FPD_0_arsize(arsize),
    .S_AXI_HP0_FPD_0_aruser(1'b0), .S_AXI_HP0_FPD_0_arvalid(arvalid), .S_AXI_HP0_FPD_0_arready(arready),
    .S_AXI_HP0_FPD_0_rdata(rdata), .S_AXI_HP0_FPD_0_rid(), .S_AXI_HP0_FPD_0_rlast(), .S_AXI_HP0_FPD_0_rresp(),
    .S_AXI_HP0_FPD_0_rvalid(rvalid), .S_AXI_HP0_FPD_0_rready(rready),
    .S_AXI_HP0_FPD_0_awaddr({17'd0, awaddr[31:0]}), .S_AXI_HP0_FPD_0_awburst(2'b01), .S_AXI_HP0_FPD_0_awcache(4'b0011),
    .S_AXI_HP0_FPD_0_awid(6'd0), .S_AXI_HP0_FPD_0_awlen(8'd0), .S_AXI_HP0_FPD_0_awlock(1'b0),
    .S_AXI_HP0_FPD_0_awprot(3'b000), .S_AXI_HP0_FPD_0_awqos(4'd0), .S_AXI_HP0_FPD_0_awsize(3'b100),
    .S_AXI_HP0_FPD_0_awuser(1'b0), .S_AXI_HP0_FPD_0_awvalid(awvalid), .S_AXI_HP0_FPD_0_awready(awready),
    .S_AXI_HP0_FPD_0_wdata(wdata), .S_AXI_HP0_FPD_0_wstrb(wstrb), .S_AXI_HP0_FPD_0_wlast(1'b1),
    .S_AXI_HP0_FPD_0_wvalid(wvalid), .S_AXI_HP0_FPD_0_wready(wready),
    .S_AXI_HP0_FPD_0_bid(), .S_AXI_HP0_FPD_0_bresp(), .S_AXI_HP0_FPD_0_bvalid(bvalid), .S_AXI_HP0_FPD_0_bready(bready),
    .M_AXI_HPM0_FPD_0_awid(h_awid), .M_AXI_HPM0_FPD_0_awaddr(h_awaddr), .M_AXI_HPM0_FPD_0_awlen(h_awlen),
    .M_AXI_HPM0_FPD_0_awsize(), .M_AXI_HPM0_FPD_0_awburst(), .M_AXI_HPM0_FPD_0_awlock(), .M_AXI_HPM0_FPD_0_awcache(),
    .M_AXI_HPM0_FPD_0_awprot(), .M_AXI_HPM0_FPD_0_awqos(), .M_AXI_HPM0_FPD_0_awuser(),
    .M_AXI_HPM0_FPD_0_awvalid(h_awvalid), .M_AXI_HPM0_FPD_0_awready(h_awready),
    .M_AXI_HPM0_FPD_0_wdata(h_wdata), .M_AXI_HPM0_FPD_0_wstrb(), .M_AXI_HPM0_FPD_0_wlast(),
    .M_AXI_HPM0_FPD_0_wvalid(h_wvalid), .M_AXI_HPM0_FPD_0_wready(h_wready),
    .M_AXI_HPM0_FPD_0_bid(h_bid), .M_AXI_HPM0_FPD_0_bresp(2'b00), .M_AXI_HPM0_FPD_0_bvalid(h_bvalid),
    .M_AXI_HPM0_FPD_0_bready(h_bready),
    .M_AXI_HPM0_FPD_0_arid(h_arid), .M_AXI_HPM0_FPD_0_araddr(h_araddr), .M_AXI_HPM0_FPD_0_arlen(h_arlen),
    .M_AXI_HPM0_FPD_0_arsize(), .M_AXI_HPM0_FPD_0_arburst(), .M_AXI_HPM0_FPD_0_arlock(), .M_AXI_HPM0_FPD_0_arcache(),
    .M_AXI_HPM0_FPD_0_arprot(), .M_AXI_HPM0_FPD_0_arqos(), .M_AXI_HPM0_FPD_0_aruser(),
    .M_AXI_HPM0_FPD_0_arvalid(h_arvalid), .M_AXI_HPM0_FPD_0_arready(h_arready),
    .M_AXI_HPM0_FPD_0_rid(h_rid), .M_AXI_HPM0_FPD_0_rdata(h_rdata), .M_AXI_HPM0_FPD_0_rresp(2'b00),
    .M_AXI_HPM0_FPD_0_rlast(h_rlast), .M_AXI_HPM0_FPD_0_rvalid(h_rvalid), .M_AXI_HPM0_FPD_0_rready(h_rready));

  logic running;
  quake_system u_system (.clk, .reset, .timer_clock,
    .m_axi_araddr(araddr), .m_axi_arlen(arlen), .m_axi_arburst(arburst), .m_axi_arsize(arsize), .m_axi_arvalid(arvalid), .m_axi_arready(arready), .m_axi_rdata(rdata),
    .m_axi_rvalid(rvalid), .m_axi_rready(rready), .m_axi_awaddr(awaddr), .m_axi_awvalid(awvalid),
    .m_axi_awready(awready), .m_axi_wdata(wdata), .m_axi_wstrb(wstrb), .m_axi_wvalid(wvalid),
    .m_axi_wready(wready), .m_axi_bvalid(bvalid), .m_axi_bready(bready),
    .s_axi_awid(h_awid), .s_axi_awaddr(h_awaddr[17:0]), .s_axi_awlen(h_awlen), .s_axi_awvalid(h_awvalid),
    .s_axi_awready(h_awready), .s_axi_wdata(h_wdata), .s_axi_wvalid(h_wvalid), .s_axi_wready(h_wready),
    .s_axi_bid(h_bid), .s_axi_bvalid(h_bvalid), .s_axi_bready(h_bready),
    .s_axi_arid(h_arid), .s_axi_araddr(h_araddr[17:0]), .s_axi_arlen(h_arlen), .s_axi_arvalid(h_arvalid),
    .s_axi_arready(h_arready), .s_axi_rid(h_rid), .s_axi_rdata(h_rdata), .s_axi_rlast(h_rlast),
    .s_axi_rvalid(h_rvalid), .s_axi_rready(h_rready), .running);

  logic [27:0] beat;
  always_ff @(posedge clk) beat <= beat + 28'd1;
  assign led = {locked_sync[1], beat[27], running};
endmodule
