// test_system: the core on the first-light board (test_board.sv), the board's
// host side an AXI4 slave: the FPGA's top (first_light.sv) gives it Vivado's
// JTAG-to-AXI master, the simulation (tb/bringup/tb.cpp) a C++ host.
module test_system (
  input  logic        clk,
  input  logic        reset,
  input  logic [19:0] s_axi_awaddr,
  input  logic [7:0]  s_axi_awlen,
  input  logic        s_axi_awvalid,
  output logic        s_axi_awready,
  input  logic [31:0] s_axi_wdata,
  input  logic [3:0]  s_axi_wstrb,
  input  logic        s_axi_wvalid,
  output logic        s_axi_wready,
  output logic [1:0]  s_axi_bresp,
  output logic        s_axi_bvalid,
  input  logic        s_axi_bready,
  input  logic [19:0] s_axi_araddr,
  input  logic [7:0]  s_axi_arlen,
  input  logic        s_axi_arvalid,
  output logic        s_axi_arready,
  output logic [31:0] s_axi_rdata,
  output logic [1:0]  s_axi_rresp,
  output logic        s_axi_rlast,
  output logic        s_axi_rvalid,
  input  logic        s_axi_rready,
  output logic        running                     // (an LED: the core runs)
);
  logic             core_reset;
  logic [29:0]      bus_a;
  logic [3:0]       bus_be_n;
  logic             bus_ads_n, bus_m_io, bus_d_c, bus_w_r, bus_blast_n, bus_lock_n, bus_pcd, bus_d_drive;
  logic [31:0]      bus_d_out, bus_d_in;
  logic             bus_rdy_n, bus_brdy_n, bus_ken_n, bus_boff_n;
  logic             stores_written, halted, shutdown;
  logic [2:0]       retired, retired_last;
  logic [2:0][31:0] retired_eip;
  logic [7:0][31:0] registers;
  hpro_pkg::flags_t flags;
  hpro_pkg::decoded_flags_t decoded_flags;
  core u_core (.clk, .reset(core_reset), .bus_a, .bus_be_n, .bus_ads_n, .bus_m_io, .bus_d_c, .bus_w_r, .bus_blast_n,
    .bus_lock_n, .bus_pcd, .bus_d_out, .bus_d_drive, .bus_rdy_n, .bus_brdy_n, .bus_ken_n, .bus_d_in, .bus_boff_n,
    .intr(1'b0), .nmi(1'b0), .stores_written, .retired, .retired_last, .retired_eip, .registers, .flags,
    .decoded_flags, .halted, .shutdown);
  test_board u_board (.clk, .reset, .core_reset, .bus_a, .bus_be_n, .bus_ads_n, .bus_m_io, .bus_d_c, .bus_w_r,
    .bus_blast_n, .bus_d_out, .bus_rdy_n, .bus_brdy_n, .bus_ken_n, .bus_boff_n, .bus_d_in, .retired, .retired_last, .retired_eip,
    .registers, .flags, .stores_written, .shutdown, .s_axi_awaddr, .s_axi_awlen, .s_axi_awvalid, .s_axi_awready,
    .s_axi_wdata, .s_axi_wstrb, .s_axi_wvalid, .s_axi_wready, .s_axi_bresp, .s_axi_bvalid, .s_axi_bready,
    .s_axi_araddr, .s_axi_arlen, .s_axi_arvalid, .s_axi_arready, .s_axi_rdata, .s_axi_rresp, .s_axi_rlast,
    .s_axi_rvalid, .s_axi_rready);
  assign running = !core_reset;
endmodule
