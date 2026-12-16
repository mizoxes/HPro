// quake_system: the core on the Quake board (quake_board.sv), the board's memory an AXI4 master and its host
// an AXI4 slave: the FPGA's top (quake_top.sv) gives them the processing system's ports, the simulation
// (tb/quake_board/tb.cpp) a C++ DDR4 and host.
module quake_system #(
  parameter logic [31:0] DDR_BASE = 32'h1000_0000
) (
  input  logic          clk,
  input  logic          reset,
  input  logic          timer_clock,          // the HIT's 1 MHz reference
  output logic [31:0]   m_axi_araddr,
  output logic [7:0]    m_axi_arlen,
  output logic [1:0]    m_axi_arburst,
  output logic [2:0]    m_axi_arsize,
  output logic          m_axi_arvalid,
  input  logic          m_axi_arready,
  input  logic [127:0]  m_axi_rdata,
  input  logic          m_axi_rvalid,
  output logic          m_axi_rready,
  output logic [31:0]   m_axi_awaddr,
  output logic          m_axi_awvalid,
  input  logic          m_axi_awready,
  output logic [127:0]  m_axi_wdata,
  output logic [15:0]   m_axi_wstrb,
  output logic          m_axi_wvalid,
  input  logic          m_axi_wready,
  input  logic          m_axi_bvalid,
  output logic          m_axi_bready,
  input  logic [15:0]   s_axi_awid,
  input  logic [17:0]   s_axi_awaddr,
  input  logic [7:0]    s_axi_awlen,
  input  logic          s_axi_awvalid,
  output logic          s_axi_awready,
  input  logic [31:0]   s_axi_wdata,
  input  logic          s_axi_wvalid,
  output logic          s_axi_wready,
  output logic [15:0]   s_axi_bid,
  output logic          s_axi_bvalid,
  input  logic          s_axi_bready,
  input  logic [15:0]   s_axi_arid,
  input  logic [17:0]   s_axi_araddr,
  input  logic [7:0]    s_axi_arlen,
  input  logic          s_axi_arvalid,
  output logic          s_axi_arready,
  output logic [15:0]   s_axi_rid,
  output logic [31:0]   s_axi_rdata,
  output logic          s_axi_rlast,
  output logic          s_axi_rvalid,
  input  logic          s_axi_rready,
  output logic          running                    // (an LED: the core runs)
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
  logic             intr;
  core u_core (.clk, .reset(core_reset), .bus_a, .bus_be_n, .bus_ads_n, .bus_m_io, .bus_d_c, .bus_w_r, .bus_blast_n,
    .bus_lock_n, .bus_pcd, .bus_d_out, .bus_d_drive, .bus_rdy_n, .bus_brdy_n, .bus_ken_n, .bus_d_in, .bus_boff_n,
    .intr, .nmi(1'b0), .stores_written, .retired, .retired_last, .retired_eip, .registers, .flags,
    .decoded_flags, .halted, .shutdown);
  quake_board #(.DDR_BASE(DDR_BASE)) u_board (.clk, .reset, .core_reset, .bus_a, .bus_be_n, .bus_ads_n, .bus_m_io,
    .bus_d_c, .bus_w_r, .bus_blast_n, .bus_d_out, .bus_rdy_n, .bus_brdy_n, .bus_ken_n, .bus_boff_n, .bus_d_in,
    .retired, .retired_last, .halted, .timer_clock, .intr, .m_axi_araddr, .m_axi_arlen, .m_axi_arburst, .m_axi_arsize,
    .m_axi_arvalid, .m_axi_arready, .m_axi_rdata,
    .m_axi_rvalid, .m_axi_rready, .m_axi_awaddr, .m_axi_awvalid, .m_axi_awready, .m_axi_wdata, .m_axi_wstrb,
    .m_axi_wvalid, .m_axi_wready, .m_axi_bvalid, .m_axi_bready, .s_axi_awid, .s_axi_awaddr, .s_axi_awlen,
    .s_axi_awvalid, .s_axi_awready, .s_axi_wdata, .s_axi_wvalid, .s_axi_wready, .s_axi_bid, .s_axi_bvalid,
    .s_axi_bready, .s_axi_arid, .s_axi_araddr, .s_axi_arlen, .s_axi_arvalid, .s_axi_arready, .s_axi_rid,
    .s_axi_rdata, .s_axi_rlast, .s_axi_rvalid, .s_axi_rready);
  assign running = !core_reset;
endmodule
