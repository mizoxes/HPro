// data_memory: the core's data side behind the load port and the store
// queue (spec §5): the data cache (data_cache.sv), the fill buffer for its
// misses (fill_buffer.sv), the write buffer (write_buffer.sv) and the i486
// bus interface (biu.sv, HSoC's). A committed store goes through the
// cache's write pipeline into its line (write-back, D22: a line not here is
// brought first, the store waiting), or, in a page that gave a line KEN#
// didn't make cacheable, into the write buffer and from there out as a
// write cycle; a dirty line leaving goes the same way. A missed line comes
// in as a line read, which starts only with the write buffer empty (reads
// never pass writes). The oldest load's miss is a head access
// (fill_buffer.sv): its dwords read without a line, or IN's or OUT's I/O
// cycles, held until its retry reads them here in place of the cache's
// (M2c), but for a line the cache has (D22: it may be dirty there).
// A locked instruction's read is its head access with LOCK#, released by
// its store's write (D69). A code cache miss (M4d1) is read as the bus
// interface's code read, one line at a time, after the data cache has
// written back and dropped the line if it held it dirty (so the bus has
// every byte stored into it; the read starts with the write buffer empty).
// A store written (the cache's S1) invalidates its lines in the code cache
// and in the bus interface's code read under way or its last code line
// (`store_go`: neither delivered nor installed; M4d2).
// WBINVD and INVD (step4_plan.md M6a: INVD writes back too) start a walk
// as they commit, which flushes every way of every line of the data cache
// in turn behind the instructions after them (the program sees memory as
// before; a walk under way when another commits starts over). The walk
// and a code miss share the cache's flush, one flush at a time; the walk
// takes it only while nothing waits for the bus (no code miss, the fill
// buffer free, no store asking for its line, no load missing): its
// write-backs would keep the write buffer from emptying, which a line read
// waits for. No data read starts while the walk owns the flush: its line
// leaves the cache before its dirty bytes reach the write buffer, and a
// read of it then (a locked head access, LTR's) would pass their write.
// The core's own cycles (M6d): a special cycle (HLT's halt, a shutdown's) and INTR's INTA pair, passed to the
// bus interface. Not yet: the flush and write-back special cycles, HOLD, AHOLD and EADS# (M6g).
module data_memory (
  input  logic         clk,
  input  logic         reset,
  // the load's lookup: in its address stage, its dword and the next (and whether it is the oldest load's
  // retry, which reads a held head access); in its memory stage, the two dwords and whether each one's
  // line is here, or (the oldest load's retry) whether its head access is held, whose bytes they then are
  input  logic [31:2]  read_dword,
  input  logic [31:2]  read_next_dword,
  input  logic         read_at_head,
  input  logic         read_user,          // ... its privilege (user: CPL 3, not a descriptor table's)
  output logic [63:0]  read_bytes,
  output logic [1:0]   read_hit,
  output logic [1:0]   read_mapped,        // ... and whether each dword's page is mapped for it (M6e)
  // paging (M6e): CR0.PG committed (a write of CR0 refetches what follows it)
  input  logic         paging,
  output logic         read_held,
  // a load's miss (taken when the fill buffer is idle): a line, or the oldest load's head access (its first
  // dword, function, first byte's offset, size, and OUT's EAX); an access's end (loads waiting for one
  // retry), and whether it was a line KEN# didn't make cacheable (they then wait to be the oldest)
  input  logic         miss,
  input  logic [31:2]  miss_dword,
  input  logic         miss_at_head,
  input  hpro_pkg::load_function_t miss_function,
  input  logic [1:0]   miss_offset,
  input  logic [1:0]   miss_size,
  input  logic [31:0]  miss_data,
  output logic         fill_ended,
  output logic         fill_uncached,
  // a committed store, accepted into the cache's write pipeline, and released (written) two clocks later
  input  logic         store,
  input  logic [31:2]  store_dword,
  input  logic [7:0]   store_lanes,
  input  logic [63:0]  store_data,
  input  logic         store_unlocks,      // ... a locked instruction's (the unlocking write)
  output logic         store_accepted,
  output logic         store_released,
  output logic         quiet,                // no store in the write pipeline or the write buffer
  // the code cache's misses: a line fetch wants (asked again while fetch wants it); the bus interface's last
  // code line (until its next code read starts), and a line it read to install
  input  logic         write_back,           // a WBINVD or an INVD commits: the walk (starts over)
  input  logic         code_miss,
  input  logic [31:4]  code_miss_line,
  output logic         code_last_valid,
  output logic [31:4]  code_last_line,
  output logic [127:0] code_last_bytes,
  output logic         code_install,
  output logic [31:4]  code_install_line,
  output logic [127:0] code_install_bytes,
  output logic         code_store,            // a store written: its lines (its first byte's, its last's)
  output logic [1:0][31:4] code_store_lines,
  // the bus pins (active-low pins as levels: 0 asserted)
  // the core's own cycles: a special cycle's request (its byte enables, 1 = asserted: halt 0100, shutdown 0001;
  // dropped when accepted), INTR's INTA pair's (the vector at its second cycle's ready)
  input  logic         special_request,
  input  logic [3:0]   special_bytes,
  output logic         special_accepted,
  input  logic         inta_request,
  output logic         inta_accepted,
  output logic         inta_done,
  output logic [7:0]   inta_vector,
  output logic [29:0]  bus_a,                // A31-A2
  output logic [3:0]   bus_be_n,
  output logic         bus_ads_n,
  output logic         bus_m_io, bus_d_c, bus_w_r,
  output logic         bus_blast_n,
  output logic         bus_lock_n,
  output logic         bus_pcd,              // the cycle won't be cached (a head access: KEN# whatever)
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
  logic        push_unlock;
  logic        asking, uncacheable;      // a parked store's line asked for; a fill's line uncacheable
  logic [31:4] asked_line;
  // the fill buffer's install
  logic         install, install_cancelled, install_accepted, install_ended;
  logic [31:4]  install_line;
  logic [127:0] install_bytes;
  // the load's read: the cache's, or a held head access's (found in the address stage, chosen in the memory
  // stage, which takes it from the buffer), but for a dword whose line the cache has (dirty there, maybe:
  // write-back), unless it is IN's. A held access is the oldest load's: it alone retries at the head, and stays
  // the oldest until it takes it
  logic [63:0]  cache_bytes, held_bytes, head_bytes;
  logic         held, held_port;
  always_ff @(posedge clk) read_held <= read_at_head && held;
  always_comb
    for (int k = 0; k < 2; k++)
      head_bytes[32 * k +: 32] = read_hit[k] && !held_port ? cache_bytes[32 * k +: 32] : held_bytes[32 * k +: 32];
  assign read_bytes = read_held ? head_bytes : cache_bytes;
  // a code miss: its line flushed from the data cache (asked while no head access is held: the flush may
  // take the load's port), then read; the misses meanwhile are dropped (fetch asks again). A store written
  // into the line meanwhile (dirty again in the cache) starts it again from the flush: the read under way
  // is dropped (store_go), and none starts in that store's clock
  typedef enum logic [1:0] {CODE_IDLE, CODE_FLUSH, CODE_FLUSHING, CODE_READ} code_state_t;
  code_state_t  code_state;
  logic [31:4]  code_wanted;
  logic         flush_accepted, flush_ended, wanted_stored;
  logic         code_flushes, walk_flushes;     // each asks for the cache's flush now (one under way at most)
  logic         fill_free;                      // the fill buffer takes a miss
  logic         walk_owns;                      // the flush asked for or under way is the walk's (its line and way
                                                // held until it ends, as a dirty line's leaving runs it again)
  assign wanted_stored = code_store && (code_store_lines[0] == code_wanted || code_store_lines[1] == code_wanted);
  always_ff @(posedge clk)
    if (reset) code_state <= CODE_IDLE;
    else if (code_state != CODE_IDLE && wanted_stored) code_state <= CODE_FLUSH;
    else
      case (code_state)
        CODE_IDLE: if (code_miss) begin
          code_wanted <= code_miss_line;
          code_state <= CODE_FLUSH;
        end
        CODE_FLUSH: if (code_flushes && flush_accepted) code_state <= CODE_FLUSHING;
        CODE_FLUSHING: if (flush_ended) code_state <= CODE_READ;
        default: if (code_last_valid && code_last_line == code_wanted) code_state <= CODE_IDLE;   // CODE_READ
      endcase
  // the walk: each way of each line (address bits 12:4) in turn, a flush of that way; started over at the first
  // when another WBINVD or INVD commits, once a flush of its own under way has ended
  logic        walking, walk_flushing, walk_restart;
  logic [10:0] walk_position;                   // {the line's bits 12:4, the way}
  assign code_flushes = code_state == CODE_FLUSH && !held && !walk_flushing;
  assign walk_flushes = walking && !walk_restart && !walk_flushing && !held && code_state == CODE_IDLE && fill_free
                     && !asking && !miss;
  assign walk_owns = walk_flushes || walk_flushing;
  always_ff @(posedge clk)
    if (reset) {walking, walk_flushing, walk_restart} <= '0;
    else begin
      if (walk_flushes && flush_accepted) walk_flushing <= 1'b1;
      else if (walk_flushing && flush_ended) walk_flushing <= 1'b0;
      if (write_back) {walking, walk_restart} <= 2'b11;
      else if (walk_restart) begin
        if (!walk_flushing) {walk_position, walk_restart} <= '0;
      end else if (walk_flushing && flush_ended) begin
        walk_position <= walk_position + 11'd1;
        walking <= walk_position != '1;
      end
    end

  // ---- the main TLB (tlb.sv, M6e): the load's lookup, in its memory stage, of each bank's line's page. A
  // TLB way hitting the page gives its frame as a candidate the cache's tags are compared with; the page is
  // mapped for the load when a way hits that the privilege may read (U for a user's). Without paging the
  // linear page is the one candidate. The replacement tree moves on fills alone: what the TLB holds is
  // never seen by a program (stage E's programs drop an entry after writing it, and the model keeps none)
  logic [31:0]       tlb_valid, tlb_u, tlb_w, tlb_d, tlb_pcd, tlb_pwt;
  logic [31:0][16:0] tlb_tag;
  logic [31:0][19:0] tlb_frame;
  // the plain lookup: the store address port's (its page, given with the store; M6e1's step 2)
  logic [31:12]      store_page, store_frame;
  logic              store_page_hit, store_u, store_w, store_d, store_pcd, store_pwt;
  logic [1:0]        store_hit_way;
  assign store_page = '0;
  tlb u_tlb (.clk, .rst(reset), .page(store_page), .hit(store_page_hit), .hit_way(store_hit_way),
    .frame(store_frame), .u(store_u), .w(store_w), .d(store_d), .pcd(store_pcd), .pwt(store_pwt),
    .touch(1'b0), .touch_set(3'd0), .touch_way(2'd0), .fill(1'b0), .fill_page(20'd0), .fill_frame(20'd0),
    .fill_u(1'b0), .fill_w(1'b0), .fill_d(1'b0), .fill_pcd(1'b0), .fill_pwt(1'b0), .drop(1'b0), .drop_page(20'd0),
    .flush(1'b0), .e_valid(tlb_valid), .e_tag(tlb_tag), .e_frame(tlb_frame), .e_u(tlb_u), .e_w(tlb_w),
    .e_d(tlb_d), .e_pcd(tlb_pcd), .e_pwt(tlb_pwt));
  logic [31:4]          m_read_line0, m_read_line1;
  logic                 m_read_user;
  always_ff @(posedge clk) begin
    m_read_line0 <= read_dword[31:4];
    m_read_line1 <= read_next_dword[31:4];
    m_read_user <= read_user;
  end
  logic [1:0][3:0][19:0] read_frames;
  logic [1:0][3:0]       read_frame_valid;
  logic [1:0]            bank_mapped;
  always_comb
    for (int k = 0; k < 2; k++) begin
      automatic logic [31:12] page = m_read_line0[4] == 1'(k) ? m_read_line0[31:12] : m_read_line1[31:12];
      bank_mapped[k] = !paging;
      for (int j = 0; j < 4; j++) begin
        automatic logic [4:0] entry = {page[14:12], 2'(j)};
        automatic logic hits = tlb_valid[entry] && tlb_tag[entry] == page[31:15];
        read_frames[k][j] = paging ? tlb_frame[entry] : page;
        read_frame_valid[k][j] = paging ? hits : j == 0;
        if (paging && hits && (!m_read_user || tlb_u[entry])) bank_mapped[k] = 1'b1;
      end
    end
  assign read_mapped = {bank_mapped[m_read_line1[4]], bank_mapped[m_read_line0[4]]};

  data_cache u_cache (
    .clk, .reset, .read_dword, .read_next_dword, .read_frames, .read_frame_valid, .read_bytes(cache_bytes), .read_hit,
    .store, .store_dword, .store_lanes, .store_data, .store_unlocks, .write_buffer_tight(tight), .store_accepted, .store_released,
    .store_writing(code_store), .store_writing_lines(code_store_lines), .push, .push_dword, .push_lanes, .push_data, .push_unlock, .asking, .asked_line, .asked_taken(store_miss), .uncacheable,
    .install, .install_line, .install_bytes, .install_cancelled, .install_accepted, .install_ended,
    .flush(code_flushes || walk_flushes), .flush_line(walk_owns ? {19'd0, walk_position[10:2]} : code_wanted),
    .flush_named(walk_owns), .flush_way(walk_position[1:0]), .flush_accepted, .flush_ended,
    .busy(cache_busy));

  // the parked store's line, taken by the fill buffer when it is idle and no load misses
  logic         store_miss;
  assign store_miss = asking && !miss && fill_free;
  assign quiet = !cache_busy && empty;

  // the write buffer's head and the entry behind it
  logic        head_valid, second_valid, head_unlock, second_unlock, head_pcd, head_pwt, second_pcd, second_pwt;
  logic [29:0] head_dword, second_dword;
  logic [3:0]  head_be, second_be, wbuf_count;
  logic [31:0] head_data, second_data;
  write_buffer u_write_buffer (
    .clk, .rst(reset), .push, .push_dword, .push_lanes, .push_data, .push_unlock, .push_pcd(1'b0),
    .push_pwt(1'b0), .push_release(1'b0),
    .valid(head_valid), .head_dword, .head_be, .head_data, .head_unlock, .head_pcd, .head_pwt,
    .second_valid, .second_dword, .second_be, .second_data, .second_unlock, .second_pcd, .second_pwt,
    .pop, .count(wbuf_count), .tight, .empty);

  // the fill buffer and the bus interface's data read
  logic        read_request, read_uncached, read_lock, read_accepted, read_done, read_abandoned, fill_idle;
  logic [3:0]  read_be;
  logic        io_request, io_write, io_accepted, io_done;     // the head access's I/O cycle
  logic [3:0]  io_lanes;
  logic [31:0] io_data;
  logic [29:0] read_request_dword;
  logic        transfer, line_first, line_last, line_cacheable, line_abort;
  logic [29:0] transfer_dword;
  logic [31:0] transfer_data;
  fill_buffer u_fill (
    .clk, .reset, .miss(miss || store_miss), .miss_dword(miss ? miss_dword : {asked_line, 2'd0}),
    .miss_at_head(miss && miss_at_head), .miss_function(miss ? miss_function : hpro_pkg::LOAD_MEMORY), .miss_offset,
    .miss_size, .miss_data, .miss_store(!miss),
    .read_request, .read_dword(read_request_dword), .read_uncached, .read_lock, .read_be, .read_accepted, .read_done,
    .io_request, .io_write, .io_lanes, .io_data, .io_accepted, .io_done,
    .read_abandoned, .transfer, .transfer_dword, .transfer_data, .line_last, .line_cacheable,
    .idle(fill_idle), .free(fill_free),
    .push, .push_dword, .push_lanes,
    .install, .install_line, .install_bytes, .install_cancelled, .install_accepted, .install_ended,
    .held, .held_bytes, .held_port, .held_taken(read_held), .ended(fill_ended), .ended_uncached(fill_uncached),
    .uncacheable);

  // the store's line the bus interface's code line may be (one line a clock: the read under way's, else the
  // last line read)
  logic [31:4] code_line_held, store_go_line;
  assign code_line_held = code_last_valid ? code_last_line : code_wanted;
  assign store_go_line = code_store_lines[1] == code_line_held ? code_store_lines[1] : code_store_lines[0];

  // HSoC's bus interface, its other requesters idle (M6's)
  /* verilator lint_off PINCONNECTEMPTY */
  biu u_biu (
    .clk, .rst(reset),
    .wbuf_valid(head_valid), .wbuf_push(push), .wbuf_dword(head_dword), .wbuf_be(head_be), .wbuf_data(head_data),
    .wbuf_unlock(head_unlock), .wbuf_pcd(head_pcd), .wbuf_pwt(head_pwt),
    .wbuf_second_valid(second_valid), .wbuf_second_dword(second_dword), .wbuf_second_be(second_be),
    .wbuf_second_data(second_data), .wbuf_second_unlock(second_unlock), .wbuf_second_pcd(second_pcd),
    .wbuf_second_pwt(second_pwt), .wbuf_pop(pop),
    .dread_req(read_request && !walk_owns), .dread_dword(read_request_dword), .dread_be(read_be), .dread_lock(read_lock),
    .dread_pair(1'b0), .dread_uncached(read_uncached), .dread_pcd(read_uncached), .dread_pwt(1'b0), .cache_disable(1'b0),
    .dread_accept(read_accepted), .dread_done(read_done),
    .io_req(io_request), .io_write, .io_dword(read_request_dword), .io_be(io_lanes), .io_data, .io_accept(io_accepted),
    .io_done,
    .cread_req(code_state == CODE_READ && !wanted_stored), .cread_line(code_wanted), .cread_pcd(1'b0), .cread_pwt(1'b0),
    .store_go(code_store), .store_line(store_go_line), .store_cs(line_pkg::complete_line(store_go_line)), .store_paged(1'b0), .store_way_hit('0), .store_frames('0),
    .store_bit11(1'b0), .code_valid(code_last_valid), .code_line(code_last_line), .code_bytes(code_last_bytes),
    .xfer(transfer), .xfer_dword(transfer_dword), .xfer_data(transfer_data), .xfer_code(), .xfer_io(),
    .line_first, .line_last, .line_cacheable, .fb_idle(fill_idle), .install_code(code_install),
    .special_req(special_request), .unpaged_pcd(1'b0), .unpaged_pwt(1'b0), .special_be(special_bytes),
    .special_accept(special_accepted), .special_done(), .inta_req(inta_request), .inta_accept(inta_accepted), .inta_done,
    .inta_vector, .code_dropped(),
    .install_line(code_install_line), .install_bytes(code_install_bytes),
    .a(bus_a), .be_n(bus_be_n), .ads_n(bus_ads_n), .m_io(bus_m_io), .d_c(bus_d_c), .w_r(bus_w_r),
    .blast_n(bus_blast_n), .lock_n(bus_lock_n), .pcd(bus_pcd), .pwt(), .d_out(bus_d_out), .d_drive(bus_d_drive),
    .rdy_n(bus_rdy_n), .brdy_n(bus_brdy_n), .ken_n(bus_ken_n), .d_in(bus_d_in),
    .hold(1'b0), .ahold(1'b0), .boff_n(bus_boff_n), .eads_n(1'b1), .snoop_a('0),
    .hlda(), .a_float(), .eads(), .eads_line(), .line_abort, .read_abandon(read_abandoned));
  /* verilator lint_on PINCONNECTEMPTY */
endmodule
