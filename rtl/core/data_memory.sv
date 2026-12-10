// data_memory: the core's data side behind the load port and the store
// queue (spec §5): the data cache (data_cache.sv), the fill buffer for its
// misses (fill_buffer.sv), the write buffer (write_buffer.sv) and the i486
// bus interface (biu.sv, HSoC's). A committed store goes through the
// cache's write pipeline into the write buffer, and from there out as a
// write cycle; a missed line comes in as a line read, which starts only with
// the write buffer empty (reads never pass writes).
// Not yet: code reads (fetch has its own memory until M4), I/O, locked
// cycles, special cycles, INTA, HOLD, AHOLD and EADS# (M2c, M6).
module data_memory (
  input  logic         clk,
  input  logic         reset,
  // the load's lookup: in its address stage, its dword and the next; in its memory stage, the two dwords
  // and whether each one's line is here
  input  logic [31:2]  read_dword,
  input  logic [31:2]  read_next_dword,
  output logic [63:0]  read_bytes,
  output logic [1:0]   read_hit,
  // a load's miss (taken when the fill buffer is idle), and a fill's end (loads waiting for a line retry)
  input  logic         miss,
  input  logic [31:2]  miss_dword,
  output logic         fill_ended,
  // a committed store, accepted into the cache's write pipeline, and released (written) two clocks later
  input  logic         store,
  input  logic [31:2]  store_dword,
  input  logic [7:0]   store_lanes,
  input  logic [63:0]  store_data,
  output logic         store_accepted,
  output logic         store_released,
  output logic         quiet,                // no store in the write pipeline or the write buffer
  // the bus pins (active-low pins as levels: 0 asserted)
  output logic [29:0]  bus_a,                // A31-A2
  output logic [3:0]   bus_be_n,
  output logic         bus_ads_n,
  output logic         bus_m_io, bus_d_c, bus_w_r,
  output logic         bus_blast_n,
  output logic         bus_lock_n,
  output logic [31:0]  bus_d_out,
  output logic         bus_d_drive,
  input  logic         bus_rdy_n, bus_brdy_n, bus_ken_n,
  input  logic [31:0]  bus_d_in,
  input  logic         bus_boff_n
);
  // the cache's write pipeline and the write buffer
  logic        push, tight, empty, pop, cache_busy;
  logic [29:0] push_dword;
  logic [7:0]  push_lanes;
  logic [63:0] push_data;
  // the fill buffer's install
  logic         install, install_cancelled, install_accepted, install_ended;
  logic [31:4]  install_line;
  logic [127:0] install_bytes;
  data_cache u_cache (
    .clk, .reset, .read_dword, .read_next_dword, .read_bytes, .read_hit,
    .store, .store_dword, .store_lanes, .store_data, .write_buffer_tight(tight), .store_accepted, .store_released,
    .push, .push_dword, .push_lanes, .push_data,
    .install, .install_line, .install_bytes, .install_cancelled, .install_accepted, .install_ended,
    .busy(cache_busy));
  assign quiet = !cache_busy && empty;

  // the write buffer's head and the entry behind it
  logic        head_valid, second_valid, head_unlock, second_unlock, head_pcd, head_pwt, second_pcd, second_pwt;
  logic [29:0] head_dword, second_dword;
  logic [3:0]  head_be, second_be, wbuf_count;
  logic [31:0] head_data, second_data;
  write_buffer u_write_buffer (
    .clk, .rst(reset), .push, .push_dword, .push_lanes, .push_data, .push_unlock(1'b0), .push_pcd(1'b0),
    .push_pwt(1'b0), .push_release(1'b0),
    .valid(head_valid), .head_dword, .head_be, .head_data, .head_unlock, .head_pcd, .head_pwt,
    .second_valid, .second_dword, .second_be, .second_data, .second_unlock, .second_pcd, .second_pwt,
    .pop, .count(wbuf_count), .tight, .empty);

  // the fill buffer and the bus interface's data read
  logic        read_request, read_accepted, read_done, read_abandoned, fill_idle;
  logic [29:0] read_request_dword;
  logic        transfer, line_first, line_last, line_cacheable, line_abort;
  logic [29:0] transfer_dword;
  logic [31:0] transfer_data;
  fill_buffer u_fill (
    .clk, .reset, .miss, .miss_dword, .read_request, .read_dword(read_request_dword), .read_accepted, .read_done,
    .read_abandoned, .transfer, .transfer_dword, .transfer_data, .line_last, .line_cacheable, .idle(fill_idle),
    .push, .push_dword, .push_lanes,
    .install, .install_line, .install_bytes, .install_cancelled, .install_accepted, .install_ended,
    .ended(fill_ended));

  // HSoC's bus interface, its other requesters idle
  /* verilator lint_off PINCONNECTEMPTY */
  biu u_biu (
    .clk, .rst(reset),
    .wbuf_valid(head_valid), .wbuf_push(push), .wbuf_dword(head_dword), .wbuf_be(head_be), .wbuf_data(head_data),
    .wbuf_unlock(head_unlock), .wbuf_pcd(head_pcd), .wbuf_pwt(head_pwt),
    .wbuf_second_valid(second_valid), .wbuf_second_dword(second_dword), .wbuf_second_be(second_be),
    .wbuf_second_data(second_data), .wbuf_second_unlock(second_unlock), .wbuf_second_pcd(second_pcd),
    .wbuf_second_pwt(second_pwt), .wbuf_pop(pop),
    .dread_req(read_request), .dread_dword(read_request_dword), .dread_be(4'hF), .dread_lock(1'b0),
    .dread_pair(1'b0), .dread_uncached(1'b0), .dread_pcd(1'b0), .dread_pwt(1'b0), .cache_disable(1'b0),
    .dread_accept(read_accepted), .dread_done(read_done),
    .io_req(1'b0), .io_write(1'b0), .io_dword('0), .io_be('0), .io_data('0), .io_accept(), .io_done(),
    .cread_req(1'b0), .cread_line('0), .cread_pcd(1'b0), .cread_pwt(1'b0),
    .store_go(1'b0), .store_line('0), .store_cs('0), .store_paged(1'b0), .store_way_hit('0), .store_frames('0),
    .store_bit11(1'b0), .code_valid(), .code_line(), .code_bytes(),
    .xfer(transfer), .xfer_dword(transfer_dword), .xfer_data(transfer_data), .xfer_code(), .xfer_io(),
    .line_first, .line_last, .line_cacheable, .fb_idle(fill_idle), .install_code(),
    .special_req(1'b0), .unpaged_pcd(1'b0), .unpaged_pwt(1'b0), .special_be('0), .special_accept(),
    .special_done(), .inta_req(1'b0), .inta_accept(), .inta_done(), .inta_vector(), .code_dropped(),
    .install_line(), .install_bytes(),
    .a(bus_a), .be_n(bus_be_n), .ads_n(bus_ads_n), .m_io(bus_m_io), .d_c(bus_d_c), .w_r(bus_w_r),
    .blast_n(bus_blast_n), .lock_n(bus_lock_n), .pcd(), .pwt(), .d_out(bus_d_out), .d_drive(bus_d_drive),
    .rdy_n(bus_rdy_n), .brdy_n(bus_brdy_n), .ken_n(bus_ken_n), .d_in(bus_d_in),
    .hold(1'b0), .ahold(1'b0), .boff_n(bus_boff_n), .eads_n(1'b1), .snoop_a('0),
    .hlda(), .a_float(), .eads(), .eads_line(), .line_abort, .read_abandon(read_abandoned));
  /* verilator lint_on PINCONNECTEMPTY */
endmodule
