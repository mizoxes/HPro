// first_light: the ZCU104's top for the first light (step4_plan.md): the core
// on its test board (test_system.sv), the board's host side Vivado's
// JTAG-to-AXI master (the IP jtag_axi_0, made by tools/first_light.sh), so
// a host drives it over the board's USB JTAG (tools/first_light.tcl). The
// clock: the board's 300 MHz (CLK_300, a PL clock) through an MMCM, its VCO
// at 1200 MHz, divided by CLOCK_DIVIDE (8: 150 MHz). The LEDs: 0 the core
// runs, 1 a heartbeat (about 1 Hz at 150 MHz), 2 the clock is locked.
// FPGA only (Vivado's primitives): the simulation runs test_system.
module first_light #(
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

  logic [31:0] awaddr, araddr;
  logic [7:0]  awlen, arlen;
  logic        awvalid, awready, wvalid, wready, bvalid, bready, arvalid, arready, rvalid, rready, rlast;
  logic [31:0] wdata, rdata;
  logic [3:0]  wstrb;
  logic [1:0]  bresp, rresp;
  jtag_axi_0 u_jtag (.aclk(clk), .aresetn(!reset),
    .m_axi_awid(), .m_axi_awaddr(awaddr), .m_axi_awlen(awlen), .m_axi_awsize(), .m_axi_awburst(), .m_axi_awlock(),
    .m_axi_awcache(), .m_axi_awprot(), .m_axi_awqos(), .m_axi_awvalid(awvalid), .m_axi_awready(awready),
    .m_axi_wdata(wdata), .m_axi_wstrb(wstrb), .m_axi_wlast(), .m_axi_wvalid(wvalid), .m_axi_wready(wready),
    .m_axi_bid(1'b0), .m_axi_bresp(bresp), .m_axi_bvalid(bvalid), .m_axi_bready(bready),
    .m_axi_arid(), .m_axi_araddr(araddr), .m_axi_arlen(arlen), .m_axi_arsize(), .m_axi_arburst(), .m_axi_arlock(),
    .m_axi_arcache(), .m_axi_arprot(), .m_axi_arqos(), .m_axi_arvalid(arvalid), .m_axi_arready(arready),
    .m_axi_rid(1'b0), .m_axi_rdata(rdata), .m_axi_rresp(rresp), .m_axi_rlast(rlast), .m_axi_rvalid(rvalid),
    .m_axi_rready(rready));
  logic running;
  test_system u_system (.clk, .reset, .s_axi_awaddr(awaddr[19:0]), .s_axi_awlen(awlen), .s_axi_awvalid(awvalid),
    .s_axi_awready(awready), .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
    .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready), .s_axi_araddr(araddr[19:0]),
    .s_axi_arlen(arlen), .s_axi_arvalid(arvalid), .s_axi_arready(arready), .s_axi_rdata(rdata), .s_axi_rresp(rresp),
    .s_axi_rlast(rlast), .s_axi_rvalid(rvalid), .s_axi_rready(rready), .running);

  logic [27:0] beat;
  always_ff @(posedge clk) beat <= beat + 28'd1;
  assign led = {locked_sync[1], beat[27], running};
endmodule
