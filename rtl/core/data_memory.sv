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
// WBINVD and INVD (step4_plan.md M6a: INVD writes back too) start a sweep
// as they commit, which flushes every way of every line of the data cache
// in turn behind the instructions after them (the program sees memory as
// before; a sweep under way when another commits starts over). The sweep
// and a code miss share the cache's flush, one flush at a time; the sweep
// takes it only while nothing waits for the bus (no code miss, the fill
// buffer free, no store asking for its line, no load missing): its
// write-backs would keep the write buffer from emptying, which a line read
// waits for; nor while a store waits to be written, or a head access or a
// page walk waits for the write buffer to empty, or a load for a line or its
// retry (a dirty line's flush takes the load's lookup: a retry then would
// miss again, its line read again; and a sweep of a cache all dirty is
// thousands of clocks, which would stall retirement through it). No data read starts while the sweep owns the flush: its line
// leaves the cache before its dirty bytes reach the write buffer, and a
// read of it then (a locked head access, LTR's) would pass their write.
// The core's own cycles (M6d): a special cycle (HLT's halt, a shutdown's) and INTR's INTA pair, passed to the
// bus interface. Not yet: the flush and write-back special cycles, HOLD, AHOLD and EADS# (M6g).
// Paging (step4_plan.md M6e): the main TLB (tlb.sv) gives the load port's lookup each bank's candidate
// frames, which the cache's tags are compared with, and whether each dword is mapped for the access (a
// store address's as a write: its frames go to its store queue entry, core.sv); a miss's dwords go to the
// fill buffer physical. A page walk (walker.sv) runs for the oldest
// instruction with the core quiet behind it: each table read is the code miss's way (the entry's line
// flushed from the cache, then read as a head access), its locked write the write buffer's unlocking entry.
module data_memory (
  input  logic         clk,
  input  logic         reset,
  // the load's lookup: in its address stage, its dword and the next (and whether it is the oldest load's
  // retry, which reads a held head access); in its memory stage, the two dwords and whether each one's
  // line is here, or (the oldest load's retry) whether its head access is held, whose bytes they then are
  input  logic [31:2]  read_dword,
  input  logic [31:2]  read_next_dword,
  input  logic         read_at_head,
  input  logic         read_user,          // ... its privilege (user: CPL 3, and not a linear access's)
  input  logic         read_writes,        // ... it checks its pages as a write's (a locked read: its store's)
  output logic [63:0]  read_bytes,
  output logic [1:0]   read_hit,
  output logic [1:0]   read_mapped,        // ... and whether each dword's page is mapped for it (M6e)
  output logic [1:0]   read_readable,      // ... for a read (where it checks as a write: its walk then a write's)
  // paging (M6e): CR0.PG and WP, CR3 as committed (a write of either refetches what follows it; one of CR3
  // empties the TLB); a page walk for the oldest instruction (held until done: the core quiet behind it, its
  // committed stores written), and its end, with #PF's error code {U, W, P} when it faults
  input  logic         paging,
  input  logic         write_protect,
  input  logic [31:0]  page_directory,
  input  logic         tlb_flush,
  input  logic         tlb_drop,             // INVLPG's page
  input  logic [31:12] tlb_drop_page,
  input  logic         walk,
  input  logic [31:0]  walk_linear,
  input  logic         walk_write,
  input  logic         walk_user,
  output logic         walk_done,
  output logic         walk_faults,
  output logic [2:0]   walk_fault_code,
  output logic         read_held,
  // a store's check (M6e), in its done stage: its first byte's page and the next (its last byte's, when it
  // crosses into it), its privilege; each page's frame, and whether it is mapped for the write
  input  logic [1:0][31:12] write_pages,
  input  logic              write_user,
  output logic [1:0][31:12] write_frames,
  output logic [1:0]        write_mapped,
  // the code TLB's refill (M6e): fetch's page looked up (combinational): an entry has it, its frame and U
  input  logic [31:12]      code_page,
  output logic              code_page_hit,
  output logic [31:12]      code_page_frame,
  output logic              code_page_u,
  // a load's miss (taken when the fill buffer is idle): a line, or the oldest load's head access (its first
  // dword, function, first byte's offset, size, and OUT's EAX); an access's end (loads waiting for one
  // retry), and whether it was a line KEN# didn't make cacheable (they then wait to be the oldest)
  input  logic         miss,
  input  logic [31:2]  miss_dword,
  input  logic         miss_at_head,
  input  logic         head_waiting,         // the oldest load's head access waits for the write buffer to empty
  input  logic         walk_waiting,         // a page walk waits for it too (the core's `walking`)
  input  logic         lines_waiting,        // a load waits for a line, or to retry once it came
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
  input  logic         write_back,           // a WBINVD or an INVD commits: the sweep (starts over)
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
  output logic         special_done,       // ... its ready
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
  logic         code_flushes, sweep_flushes;    // each asks for the cache's flush now (one under way at most)
  logic         fill_free;                      // the fill buffer takes a miss
  logic         sweep_owns;                     // the flush asked for or under way is the sweep's (its line and way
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
  // the page tables' walk's state (its walk below)
  typedef enum logic [2:0] {TABLE_IDLE, TABLE_FLUSH, TABLE_FLUSHING, TABLE_READ, TABLE_WAIT} table_state_t;
  table_state_t table_state;
  // the sweep: each way of each line (address bits 11:4) in turn, a flush of that way; started over at the first
  // when another WBINVD or INVD commits, once a flush of its own under way has ended
  logic        sweeping, sweep_flushing, sweep_restart;
  logic [9:0]  sweep_position;                  // {the line's bits 11:4, the way}
  assign code_flushes = code_state == CODE_FLUSH && !held && !sweep_flushing && table_state != TABLE_FLUSHING;
  assign sweep_flushes = sweeping && !sweep_restart && !sweep_flushing && !held && code_state == CODE_IDLE && fill_free
                      && table_state == TABLE_IDLE
                     && !asking && !miss && !store && !head_waiting && !walk_waiting
                     && !lines_waiting;
  assign sweep_owns = sweep_flushes || sweep_flushing;
  always_ff @(posedge clk)
    if (reset) {sweeping, sweep_flushing, sweep_restart} <= '0;
    else begin
      if (sweep_flushes && flush_accepted) sweep_flushing <= 1'b1;
      else if (sweep_flushing && flush_ended) sweep_flushing <= 1'b0;
      if (write_back) {sweeping, sweep_restart} <= 2'b11;
      else if (sweep_restart) begin
        if (!sweep_flushing) {sweep_position, sweep_restart} <= '0;
      end else if (sweep_flushing && flush_ended) begin
        sweep_position <= sweep_position + 10'd1;
        sweeping <= sweep_position != '1;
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
  // the walk (walker.sv): its result fills the TLB
  logic [31:12]      walk_frame;
  logic              walk_u, walk_w, walk_d, walk_pcd, walk_pwt;
  // (its plain lookup the code TLB's refill: the load's lookup and the store's check read the entries)
  logic [1:0]   plain_way;
  logic         plain_w, plain_d, plain_pcd, plain_pwt;
  tlb u_tlb (.clk, .rst(reset), .page(code_page), .hit(code_page_hit), .hit_way(plain_way), .frame(code_page_frame),
    .u(code_page_u), .w(plain_w), .d(plain_d), .pcd(plain_pcd), .pwt(plain_pwt),
    .touch(1'b0), .touch_set(3'd0), .touch_way(2'd0), .fill(walk_done && !walk_faults),
    .fill_page(walk_linear[31:12]), .fill_frame(walk_frame), .fill_u(walk_u), .fill_w(walk_w), .fill_d(walk_d),
    .fill_pcd(walk_pcd), .fill_pwt(walk_pwt), .drop(tlb_drop), .drop_page(tlb_drop_page),
    .flush(tlb_flush), .e_valid(tlb_valid), .e_tag(tlb_tag), .e_frame(tlb_frame), .e_u(tlb_u), .e_w(tlb_w),
    .e_d(tlb_d), .e_pcd(tlb_pcd), .e_pwt(tlb_pwt));
  logic [31:4]          m_read_line0, m_read_line1;
  logic                 m_read_user, m_read_writes;
  always_ff @(posedge clk) begin
    m_read_line0 <= read_dword[31:4];
    m_read_line1 <= read_next_dword[31:4];
    m_read_user <= read_user;
    m_read_writes <= read_writes;
  end
  logic [1:0][3:0][19:0] read_frames;
  logic [1:0][3:0]       read_frame_valid;
  logic [1:0][31:12]     bank_frame, w_bank_frame;   // each bank's page's frame (where mapped), for its miss
  always_comb
    for (int k = 0; k < 2; k++) begin
      automatic logic [31:12] page = m_read_line0[4] == 1'(k) ? m_read_line0[31:12] : m_read_line1[31:12];
      bank_frame[k] = paging ? '0 : page;
      for (int j = 0; j < 4; j++) begin
        automatic logic [4:0] entry = {page[14:12], 2'(j)};
        automatic logic hits = tlb_valid[entry] && tlb_tag[entry] == page[31:15];
        read_frames[k][j] = paging ? tlb_frame[entry] : page;
        read_frame_valid[k][j] = paging ? hits : j == 0;
        if (paging && hits) bank_frame[k] = bank_frame[k] | tlb_frame[entry];   // (a page hits one way at most)
      end
    end
  // each dword's page's rights (its line's: a touch's two lines may share a bank): readable when a way hits that
  // the privilege may read; mapped as well, where the load checks as a write, when the store check's rights
  // (below: W for a user's, or a supervisor's under WP, and D) hold
  always_comb
    for (int k = 0; k < 2; k++) begin
      automatic logic [31:12] page = k == 0 ? m_read_line0[31:12] : m_read_line1[31:12];
      read_readable[k] = !paging;
      read_mapped[k] = !paging;
      for (int j = 0; j < 4; j++) begin
        automatic logic [4:0] entry = {page[14:12], 2'(j)};
        if (paging && tlb_valid[entry] && tlb_tag[entry] == page[31:15] && (!m_read_user || tlb_u[entry])) begin
          read_readable[k] = 1'b1;
          read_mapped[k] = !m_read_writes || (tlb_w[entry] || !m_read_user && !write_protect) && tlb_d[entry];
        end
      end
    end
  // a store's pages, from the same entries: mapped for the write when a way hits that the privilege may write
  // (W for a user's, or a supervisor's under WP) with D set (else its walk sets D: the model's write walks again)
  always_comb
    for (int k = 0; k < 2; k++) begin
      write_mapped[k] = !paging;
      write_frames[k] = paging ? '0 : write_pages[k];
      for (int j = 0; j < 4; j++) begin
        automatic logic [4:0] entry = {write_pages[k][14:12], 2'(j)};
        automatic logic hits = paging && tlb_valid[entry] && tlb_tag[entry] == write_pages[k][31:15];
        if (hits) write_frames[k] = write_frames[k] | tlb_frame[entry];
        if (hits && (!write_user || tlb_u[entry]) && (tlb_w[entry] || !write_user && !write_protect) && tlb_d[entry])
          write_mapped[k] = 1'b1;
      end
    end
  // a load's miss comes from its write stage, a clock after this lookup (a retry's too: it looks up again), and
  // its dword is made physical with the frame of its line's bank; the next dword's too (a head access that
  // crosses into it: maybe the next page's). I/O isn't paged
  always_ff @(posedge clk) w_bank_frame <= bank_frame;
  logic [31:2] miss_physical, miss_next_physical, miss_next;
  logic        miss_port;
  assign miss_next = miss_dword + 30'd1;
  assign miss_port = miss_at_head && hpro_pkg::is_port(miss_function);
  assign miss_physical = miss_port ? miss_dword : {w_bank_frame[miss_dword[4]], miss_dword[11:2]};
  assign miss_next_physical = miss_port ? miss_next : {w_bank_frame[miss_next[4]], miss_next[11:2]};

  // ---- the page walk (walker.sv, HSoC's): each of its table reads as a code miss's line, as the cache is
  // write-back and may hold the entry dirty: the entry's line flushed from the cache (written back, dropped),
  // then read by the fill buffer as a head access (uncached; LOCK# for a locked read), its dword taken from
  // the held buffer; its locked write to the write buffer, the unlocking entry. The tables' PCD and PWT
  // go with the reads and the write
  logic         table_read, table_locked, table_taken, table_flushes, table_owns, table_miss, table_push;
  logic [31:2]  table_read_dword, table_dword, table_write_dword;
  logic [31:0]  table_write_data;
  logic         table_write, table_pcd, table_pwt;
  walker u_walker (.clk, .rst(reset), .start(walk), .linear(walk_linear), .write(walk_write), .user(walk_user),
    .wp(write_protect), .cr3_base(page_directory[31:12]), .cr3_pcd(page_directory[4]), .cr3_pwt(page_directory[3]),
    .done(walk_done), .fault(walk_faults), .fault_code(walk_fault_code), .frame(walk_frame), .u(walk_u),
    .w(walk_w), .d(walk_d), .pcd(walk_pcd), .pwt(walk_pwt),
    .rd_req(table_read), .rd_addr(table_read_dword), .rd_lock(table_locked), .rd_accept(table_read && table_state == TABLE_IDLE),
    .rd_done(table_taken), .rd_abandon(1'b0), .rd_data(held_bytes[31:0]),
    .wr_req(table_write), .wr_addr(table_write_dword), .wr_data(table_write_data), .wr_done(table_push),
    .table_pcd, .table_pwt);
  logic         locked_read;                    // ... the read under way is locked
  always_ff @(posedge clk)
    if (reset) table_state <= TABLE_IDLE;
    else
      case (table_state)
        TABLE_IDLE: if (table_read) begin
          {table_dword, locked_read} <= {table_read_dword, table_locked};
          table_state <= TABLE_FLUSH;
        end
        TABLE_FLUSH: if (table_flushes && flush_accepted) table_state <= TABLE_FLUSHING;
        TABLE_FLUSHING: if (flush_ended) table_state <= TABLE_READ;
        TABLE_READ: if (table_miss) table_state <= TABLE_WAIT;
        default: if (table_taken) table_state <= TABLE_IDLE;   // TABLE_WAIT
      endcase
  assign table_flushes = table_state == TABLE_FLUSH && !held && !sweep_flushing
                      && code_state != CODE_FLUSH && code_state != CODE_FLUSHING;
  assign table_owns = table_flushes || table_state == TABLE_FLUSHING;
  logic         store_miss;               // (the parked store's line taken: below)
  assign table_miss = table_state == TABLE_READ && fill_free && !miss && !store_miss;
  assign table_taken = table_state == TABLE_WAIT && held;
  assign table_push = table_write && !push && !tight;   // (a locked read-modify-write's write: the testbench counts it)

  data_cache u_cache (
    .clk, .reset, .read_dword, .read_next_dword, .read_frames, .read_frame_valid, .read_bytes(cache_bytes), .read_hit,
    .store, .store_dword, .store_lanes, .store_data, .store_unlocks, .write_buffer_tight(tight), .store_accepted, .store_released,
    .store_writing(code_store), .store_writing_lines(code_store_lines), .push, .push_dword, .push_lanes, .push_data, .push_unlock, .asking, .asked_line, .asked_taken(store_miss), .uncacheable,
    .install, .install_line, .install_bytes, .install_cancelled, .install_accepted, .install_ended,
    .flush(code_flushes || sweep_flushes || table_flushes),
    .flush_line(sweep_owns ? {20'd0, sweep_position[9:2]} : table_owns ? table_dword[31:4] : code_wanted),
    .flush_named(sweep_owns), .flush_way(sweep_position[1:0]), .flush_accepted, .flush_ended,
    .busy(cache_busy));

  // the parked store's line, taken by the fill buffer when it is idle and no load misses
  assign store_miss = asking && !miss && fill_free;
  assign quiet = !cache_busy && empty;

  // the write buffer's head and the entry behind it
  logic        head_valid, second_valid, head_unlock, second_unlock, head_pcd, head_pwt, second_pcd, second_pwt;
  logic [29:0] head_dword, second_dword;
  logic [3:0]  head_be, second_be, wbuf_count;
  logic [31:0] head_data, second_data;
  write_buffer u_write_buffer (
    .clk, .rst(reset), .push(push || table_push), .push_dword(push ? push_dword : table_write_dword),
    .push_lanes(push ? push_lanes : 8'h0F), .push_data(push ? push_data : {32'd0, table_write_data}),
    .push_unlock(push ? push_unlock : 1'b1), .push_pcd(!push && table_pcd), .push_pwt(!push && table_pwt),
    .push_release(1'b0),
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
    .clk, .reset, .miss(miss || store_miss || table_miss),
    .miss_dword(table_miss ? table_dword : miss ? miss_physical : {asked_line, 2'd0}),
    .miss_next_dword(table_miss ? table_dword + 30'd1 : miss ? miss_next_physical : {asked_line, 2'd1}),
    .miss_at_head(table_miss || miss && miss_at_head),
    .miss_function(table_miss ? (locked_read ? hpro_pkg::LOAD_LOCKED : hpro_pkg::LOAD_MEMORY)
                              : miss ? miss_function : hpro_pkg::LOAD_MEMORY),
    .miss_offset(table_miss ? 2'd0 : miss_offset), .miss_size(table_miss ? 2'd2 : miss_size), .miss_data,
    .miss_store(!miss && !table_miss),
    .read_request, .read_dword(read_request_dword), .read_uncached, .read_lock, .read_be, .read_accepted, .read_done,
    .io_request, .io_write, .io_lanes, .io_data, .io_accepted, .io_done,
    .read_abandoned, .transfer, .transfer_dword, .transfer_data, .line_last, .line_cacheable,
    .idle(fill_idle), .free(fill_free),
    .push, .push_dword, .push_lanes,
    .install, .install_line, .install_bytes, .install_cancelled, .install_accepted, .install_ended,
    .held, .held_bytes, .held_port, .held_taken(read_held || table_taken), .ended(fill_ended), .ended_uncached(fill_uncached),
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
    .dread_req(read_request && !sweep_owns), .dread_dword(read_request_dword), .dread_be(read_be), .dread_lock(read_lock),
    .dread_pair(1'b0), .dread_uncached(read_uncached), .dread_pcd(read_uncached), .dread_pwt(table_state == TABLE_WAIT && table_pwt), .cache_disable(1'b0),
    .dread_accept(read_accepted), .dread_done(read_done),
    .io_req(io_request), .io_write, .io_dword(read_request_dword), .io_be(io_lanes), .io_data, .io_accept(io_accepted),
    .io_done,
    .cread_req(code_state == CODE_READ && !wanted_stored), .cread_line(code_wanted), .cread_pcd(1'b0), .cread_pwt(1'b0),
    .store_go(code_store), .store_line(store_go_line), .store_cs(line_pkg::complete_line(store_go_line)), .store_paged(1'b0), .store_way_hit('0), .store_frames('0),
    .store_bit11(1'b0), .code_valid(code_last_valid), .code_line(code_last_line), .code_bytes(code_last_bytes),
    .xfer(transfer), .xfer_dword(transfer_dword), .xfer_data(transfer_data), .xfer_code(), .xfer_io(),
    .line_first, .line_last, .line_cacheable, .fb_idle(fill_idle), .install_code(code_install),
    .special_req(special_request), .unpaged_pcd(1'b0), .unpaged_pwt(1'b0), .special_be(special_bytes),
    .special_accept(special_accepted), .special_done, .inta_req(inta_request), .inta_accept(inta_accepted), .inta_done,
    .inta_vector, .code_dropped(),
    .install_line(code_install_line), .install_bytes(code_install_bytes),
    .a(bus_a), .be_n(bus_be_n), .ads_n(bus_ads_n), .m_io(bus_m_io), .d_c(bus_d_c), .w_r(bus_w_r),
    .blast_n(bus_blast_n), .lock_n(bus_lock_n), .pcd(bus_pcd), .pwt(), .d_out(bus_d_out), .d_drive(bus_d_drive),
    .rdy_n(bus_rdy_n), .brdy_n(bus_brdy_n), .ken_n(bus_ken_n), .d_in(bus_d_in),
    .hold(1'b0), .ahold(1'b0), .boff_n(bus_boff_n), .eads_n(1'b1), .snoop_a('0),
    .hlda(), .a_float(), .eads(), .eads_line(), .line_abort, .read_abandon(read_abandoned));
  /* verilator lint_on PINCONNECTEMPTY */
endmodule
