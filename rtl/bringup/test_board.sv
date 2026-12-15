// test_board: the board the core's test programs run on in the FPGA (first
// light, step4_plan.md: the order from 2026-12-15), as tb/core's bus slave
// serves them in simulation (bus_slave.h at seed 0: no waits, every read
// transfer BRDY#, no BOFF#): 256 KB of memory and the 64 K I/O ports, an
// I/O read adding one to each port byte it reads (as the model's IN does);
// a special cycle (HLT's, a shutdown's) answered and nothing more.
// KEN# is a control bit: off, every access is a bus cycle, so memory at the
// end is exact; on, reads fill lines (stores then may stay in the data cache,
// so only the registers and the ports compare).
//
// A host (JTAG, through Vivado's JTAG-to-AXI master) loads the program while
// the core is held in reset, writes the end's address (its `jmp $`) and sets
// `run`; the core starts at the reset vector and runs until an instruction
// at the end retires and every store is written, then is held in reset
// again, its registers and flags kept, with the clocks and instructions it
// took. The host then reads memory, the ports and the state back, against
// the model's (tools/first_light.py). Memory and the ports are the core's
// while it runs, the host's while it is held. The host's side is an AXI4
// slave, one transaction at a time, INCR bursts, at the byte addresses:
//   00000-3FFFF  memory            40000-4FFFF  the ports
//   50000  control: bit 0 run (cleared as the end is reached; the host clearing
//          it stops the run), bit 1 KEN#
//   50004  the end's address       50008  status: bit 0 ended, 1 shut down
//   5000C  clocks                  50010  instructions retired
//   50014  the flags ({OF, SF, ZF, AF, PF, CF})
//   50020-5003C  EAX, ECX, EDX, EBX, ESP, EBP, ESI, EDI
module test_board (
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
  input  logic [2:0][31:0] retired_eip,
  input  logic [7:0][31:0] registers,
  input  logic [5:0]       flags,
  input  logic             stores_written, shutdown,
  // the host: an AXI4 slave
  input  logic [19:0]      s_axi_awaddr,
  input  logic [7:0]       s_axi_awlen,
  input  logic             s_axi_awvalid,
  output logic             s_axi_awready,
  input  logic [31:0]      s_axi_wdata,
  input  logic [3:0]       s_axi_wstrb,
  input  logic             s_axi_wvalid,
  output logic             s_axi_wready,
  output logic [1:0]       s_axi_bresp,
  output logic             s_axi_bvalid,
  input  logic             s_axi_bready,
  input  logic [19:0]      s_axi_araddr,
  input  logic [7:0]       s_axi_arlen,
  input  logic             s_axi_arvalid,
  output logic             s_axi_arready,
  output logic [31:0]      s_axi_rdata,
  output logic [1:0]       s_axi_rresp,
  output logic             s_axi_rlast,
  output logic             s_axi_rvalid,
  input  logic             s_axi_rready
);
  localparam int MEMORY_WORDS = 65536, PORT_WORDS = 16384;

  // ---- control and status ----
  logic             running, cacheable, ended, shut_down;
  logic [31:0]      end_address, clocks, instructions;
  logic [7:0][31:0] final_registers;
  logic [5:0]       final_flags;
  logic             reached;                        // an instruction at the end retired (this run)
  logic             end_retiring;
  always_comb begin
    end_retiring = 1'b0;
    for (int k = 0; k < 3; k++) if (retired[k] && retired_eip[k] == end_address) end_retiring = 1'b1;
  end
  assign core_reset = reset || !running;

  // ---- the core's bus: a cycle starts at ADS# (T1); each transfer is the next clock on, ready at once ----
  logic        active, writing, io, special;        // a cycle under way: a write; an I/O cycle; a special one
  logic [29:0] dword, first;                        // the transfer's dword; the burst's first
  logic        ken_cycle;
  logic [29:0] next_dword;                          // the burst's next dword, in the i486 order
  always_comb begin
    automatic logic [1:0] d = dword[1:0], f = first[1:0];
    next_dword = {dword[29:2], d == f ? f ^ 2'd1 : d == (f ^ 2'd1) ? f ^ 2'd2 : f ^ 2'd3};
  end
  logic starting, transferring, ken;
  assign starting = running && !bus_ads_n;
  assign transferring = running && active;
  assign ken = cacheable && bus_m_io && !bus_w_r;
  assign bus_ken_n = !(starting ? ken : transferring && ken_cycle);
  assign bus_brdy_n = !(transferring && !writing && !io && !special);
  assign bus_rdy_n = !(transferring && (writing || io || special));
  assign bus_boff_n = 1'b1;
  always_ff @(posedge clk)
    if (core_reset) active <= 1'b0;
    else if (starting) begin
      active <= 1'b1;
      {dword, first} <= {bus_a, bus_a};
      writing <= bus_w_r;
      io <= !bus_m_io && bus_d_c;
      special <= !bus_m_io && !bus_d_c;
      ken_cycle <= ken;
    end else if (transferring) begin
      if (!bus_blast_n || writing || io || special) active <= 1'b0;
      dword <= next_dword;
    end

  // ---- the host's side: one transaction at a time; a word a beat, read the clock after its address ----
  logic        host_writing, host_reading, host_presenting, host_responding;
  logic [19:0] host_address;
  logic [7:0]  host_left;                           // beats after this one
  logic [1:0]  host_region;                         // 0 memory, 1 the ports, 2 control (the address's)
  assign host_region = host_address[19:18] == 2'd0 ? 2'd0 : host_address[16] ? 2'd2 : 2'd1;
  assign s_axi_awready = !host_writing && !host_reading && !host_responding;
  assign s_axi_arready = !host_writing && !host_reading && !host_responding && !s_axi_awvalid;
  assign s_axi_wready = host_writing;
  assign s_axi_bresp = 2'b00;
  assign s_axi_bvalid = host_responding;
  assign s_axi_rresp = 2'b00;
  assign s_axi_rvalid = host_presenting;
  assign s_axi_rlast = host_presenting && host_left == '0;
  logic host_write_beat;
  assign host_write_beat = host_writing && s_axi_wvalid;
  always_ff @(posedge clk)
    if (reset) {host_writing, host_reading, host_presenting, host_responding} <= '0;
    else begin
      if (s_axi_awvalid && s_axi_awready) begin
        {host_writing, host_address, host_left} <= {1'b1, s_axi_awaddr, s_axi_awlen};
      end else if (s_axi_arvalid && s_axi_arready) begin
        {host_reading, host_address, host_left} <= {1'b1, s_axi_araddr, s_axi_arlen};
      end else if (host_write_beat) begin
        host_address <= host_address + 20'd4;
        host_left <= host_left - 8'd1;
        if (host_left == '0) {host_writing, host_responding} <= 2'b01;
      end else if (host_reading && !host_presenting) host_presenting <= 1'b1;   // (the word read: next clock)
      else if (host_presenting && s_axi_rready) begin
        host_presenting <= 1'b0;
        host_address <= host_address + 20'd4;
        host_left <= host_left - 8'd1;
        if (host_left == '0) host_reading <= 1'b0;
      end
      if (host_responding && s_axi_bready) host_responding <= 1'b0;
    end

  // ---- memory and the ports: the core's while it runs, the host's while it is held ----
  logic [31:0] memory_word, port_word;
  logic        memory_write, port_write;
  logic [15:0] memory_read_address, memory_write_address;
  logic [13:0] port_read_address, port_write_address;
  logic [3:0]  memory_bytes, port_bytes;
  logic [31:0] memory_data, port_data;
  logic [31:0] port_incremented;                    // the port word read, each byte one more
  for (genvar b = 0; b < 4; b++) begin : g_increment
    assign port_incremented[8*b +: 8] = port_word[8*b +: 8] + 8'd1;
  end
  always_comb begin
    if (running) begin
      memory_read_address = 16'(starting ? bus_a : next_dword);
      port_read_address = 14'(bus_a);
      memory_write = transferring && writing && !io && !special;
      port_write = transferring && io;               // (a read: its bytes one more)
      memory_write_address = 16'(dword);
      port_write_address = 14'(dword);
      memory_bytes = ~bus_be_n;
      port_bytes = ~bus_be_n;
      memory_data = bus_d_out;
      port_data = writing ? bus_d_out : port_incremented;
    end else begin
      memory_read_address = host_address[17:2];
      port_read_address = host_address[15:2];
      memory_write = host_write_beat && host_region == 2'd0;
      port_write = host_write_beat && host_region == 2'd1;
      memory_write_address = host_address[17:2];
      port_write_address = host_address[15:2];
      memory_bytes = s_axi_wstrb;
      port_bytes = s_axi_wstrb;
      memory_data = s_axi_wdata;
      port_data = s_axi_wdata;
    end
  end
  block_ram #(.WORDS(MEMORY_WORDS)) u_memory (.clk, .read_address(memory_read_address), .read_data(memory_word),
    .write(memory_write), .write_address(memory_write_address), .write_bytes(memory_bytes),
    .write_data(memory_data));
  block_ram #(.WORDS(PORT_WORDS)) u_ports (.clk, .read_address(port_read_address), .read_data(port_word),
    .write(port_write), .write_address(port_write_address), .write_bytes(port_bytes), .write_data(port_data));
  assign bus_d_in = io ? port_word : memory_word;

  // ---- the control block's word (read the clock after its address, as the RAMs') ----
  logic [31:0] control_word;
  always_ff @(posedge clk)
    case (host_address[5:2])
      4'h0:    control_word <= {30'd0, cacheable, running};
      4'h1:    control_word <= end_address;
      4'h2:    control_word <= {30'd0, shut_down, ended};
      4'h3:    control_word <= clocks;
      4'h4:    control_word <= instructions;
      4'h5:    control_word <= {26'd0, final_flags};
      4'h8, 4'h9, 4'hA, 4'hB, 4'hC, 4'hD, 4'hE, 4'hF: control_word <= final_registers[host_address[4:2]];
      default: control_word <= '0;
    endcase
  assign s_axi_rdata = host_region == 2'd0 ? memory_word : host_region == 2'd1 ? port_word : control_word;

  // ---- a run: started by the host, ended at the end's retirement with every store written ----
  logic [1:0] counted;                              // instructions retiring this clock
  always_comb begin
    counted = '0;
    for (int k = 0; k < 3; k++) counted += 2'(retired[k] && retired_last[k]);
  end
  logic host_control;                               // the host writes the control block's word
  assign host_control = host_write_beat && host_region == 2'd2;
  always_ff @(posedge clk)
    if (reset) {running, cacheable, ended, shut_down, reached, end_address} <= '0;
    else begin
      if (running) begin
        clocks <= clocks + 32'd1;
        instructions <= instructions + 32'(counted);
        if (end_retiring) reached <= 1'b1;
        if ((reached || end_retiring) && stores_written || shutdown) begin
          running <= 1'b0;
          {ended, shut_down} <= {!shutdown, shutdown};
          final_registers <= registers;
          final_flags <= flags;
        end
      end
      if (host_control && host_address[5:2] == 4'h0) begin
        if (!running) begin
          {cacheable, running} <= s_axi_wdata[1:0];
          if (s_axi_wdata[0]) {ended, shut_down, reached, clocks, instructions} <= '0;
        end else if (!s_axi_wdata[0]) begin            // (stopped: its registers as they stand)
          running <= 1'b0;
          final_registers <= registers;
          final_flags <= flags;
        end
      end
      if (host_control && host_address[5:2] == 4'h1 && !running) end_address <= s_axi_wdata;
    end
endmodule
