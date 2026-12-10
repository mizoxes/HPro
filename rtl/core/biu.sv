// (Brought over from HSoC, commit e33f112, unchanged: step4_plan.md.)
// biu: the bus interface (spec §6, D6; bring-up step 2). The i486 bus,
// pin for pin, for three requesters, one bus cycle at a time:
//   the write buffer's head (a single write cycle);
//   WB's data read (a missed load's dword; a 64-bit operand's two dwords, an
//     8-byte read, D85; a 16-byte line fill when KEN# says the read is
//     cacheable);
//   fetch's code read (always 16 bytes; installed when KEN# says so).
// Reads never pass writes: a read starts only with the write buffer empty.
// Each requester holds its request in flops; the cycle starts the clock
// after the request is seen (T1), so every pin is from a flop, and a
// cycle's last edge starts the next one directly (back to back: a write
// takes T1 and T2, two clocks, the bus's least).
//
// The protocol (the data book's chapter 7, board/bus/bus.h):
//   T1: ADS# with the address, BE#, M/IO#, D/C#, W/R#; KEN# is sampled at
//       each edge before the first transfer;
//   T2: repeated until RDY# or BRDY#. BLAST# is low on a cycle's last
//       transfer: a write; a data read KEN# didn't make cacheable (an
//       8-byte read's second dword: the data book, 7.2.2, "eight bytes will
//       be bursted in for a 64-bit floating point non-cacheable read"); the
//       last dword of a line. BRDY# with BLAST# high: the next dword, in the
//       burst order (first ^ 4, ^ 8, ^ 12). RDY# ends the cycle: a line or an
//       8-byte read still short of dwords continues with a new cycle at the
//       next one (the data book, 7.2.2.3).
//   A line is installed when KEN# was active before its first transfer and
//       before its last.
//   I/O (WB's IN and OUT, D68): M/IO# low, one transfer, never cached, a
//       read or a write of one dword's bytes; only with the write buffer
//       empty.
//   LOCK# (D69): from the first clock of a locked read (WB's: always a
//       single read, never cached) until RDY# of the write marked unlock
//       (or a release alone, no cycle); meanwhile only writes and the locked
//       read's own cycles start (the data book, 6.3.2, 7.2.6).
//   HOLD/HLDA (D70): granted with no request under way and no lock held; the
//       bus floats until HOLD drops (the data book: after the current
//       cycle, burst or locked sequence).
//   AHOLD: the address floats the next clock and no cycle starts (a cycle
//       waits in T1 without ADS#); a cycle's transfers go on.
//   BOFF#: over RDY# and BRDY#; the bus floats the next clock, the cycle
//       under way is abandoned, and its whole request starts again after
//       BOFF#: a write starts again as the write buffer's head; a read or
//       an I/O cycle is dropped (read_abandon), and its requester asks again
//       (WB for its load's or I/O word's bytes still missing, fetch for its
//       line): so it is an ordinary request again, after the write buffer
//       empties and from WB with EX held. (Restarting it at once let a
//       younger store pass it: D70.) A data line's fill buffer is dropped.
//   EADS#: an invalidation of the line on the address pins (snoop_a), at
//       any time; the CPU's snoop sequence runs it (D70).
//   Special cycles (the data book, 7.2.11; step 3, stage D): M/IO# low, D/C# low, W/R# high, the address
//       0, one transfer, the byte enables naming it: shutdown BE0#, flush BE1#, halt BE2# (the byte address
//       2), write-back BE3#. Only with the write buffer empty (every write before it on the bus).
//   INTA (the data book, 7.2.10; stage D): a locked pair, M/IO#, D/C#, W/R# low, BE0# alone; the first at
//       byte address 4 (its data ignored), four idle clocks with LOCK# held, the second at address 0 (the
//       vector on D7-D0). Only with the write buffer empty; nothing else starts and HOLD isn't granted
//       until the second's ready. BOFF# abandons the cycle under way and restarts it, LOCK# kept.
// Not yet: BS8#/BS16#.
module biu (
  input  logic         clk,
  input  logic         rst,
  // the write buffer's head
  input  logic         wbuf_valid,
  input  logic         wbuf_push,          // (a store enters this clock, from WB: a read waits for it too;
                                           //  a code read for any store in WB, D71)
  input  logic [29:0]  wbuf_dword,         // address bits 31:2
  input  logic [3:0]   wbuf_be,            // the bytes written (1 = written)
  input  logic [31:0]  wbuf_data,
  input  logic         wbuf_unlock,
  input  logic         wbuf_pcd, wbuf_pwt,         // its page's PCD and PWT
  input  logic         wbuf_second_valid,  // the entry behind the head (the next write, back to back)
  input  logic [29:0]  wbuf_second_dword,
  input  logic [3:0]   wbuf_second_be,
  input  logic [31:0]  wbuf_second_data,
  input  logic         wbuf_second_unlock,
  input  logic         wbuf_second_pcd, wbuf_second_pwt,
  output logic         wbuf_pop,           // the head's write cycle ended at this clock's edge
  // WB's data read: one dword's bytes (it asks again for others)
  input  logic         dread_req,
  input  logic [29:0]  dread_dword,
  input  logic [3:0]   dread_be,
  input  logic         dread_lock,         // a locked read
  input  logic         dread_pair,         // an 8-byte read: dread_dword (even) and the next (a 64-bit operand, D85)
  input  logic         dread_uncached,     // a read that fills no line, KEN# whatever (its page's PCD; a page walk's read)
  input  logic         dread_pcd, dread_pwt, // its page's PCD and PWT (a walk's: its table's)
  input  logic         cache_disable,      // CR0.CD: no line is filled or installed, data or code (hits still hit)
  output logic         dread_accept,       // its cycle starts (T1 next clock)
  output logic         dread_done,         // its read ended at the last edge (with its line's install)
  // WB's I/O cycle: one dword's bytes, read or written
  input  logic         io_req,
  input  logic         io_write,
  input  logic [29:0]  io_dword,
  input  logic [3:0]   io_be,
  input  logic [31:0]  io_data,
  output logic         io_accept,
  output logic         io_done,            // its transfer at this edge
  // fetch's code read: a line
  input  logic         cread_req,
  input  logic [27:0]  cread_line,
  input  logic         cread_pcd, cread_pwt, // its page's PCD (the line is read, not installed) and PWT
  input  logic         store_go,           // a store leaves EX (self-modifying code, D67): its line, if
  input  logic [27:0]  store_line,         //   code, is neither delivered nor installed from an older read
  input  line_pkg::line_cs_t store_cs,      //   (the line carry-save: the compares)
  // with paging, a store's (not a snoop's) line through the TLB's ways (line_pkg::store_hits)
  input  logic         store_paged,
  input  logic [3:0]   store_way_hit,
  input  logic [3:0][19:0] store_frames,
  input  logic         store_bit11,
  output logic         code_valid /* verilator public_flat_rd */,         // the last code line read (until the next code cycle starts)
  output logic [27:0]  code_line /* verilator public_flat_rd */,
  output logic [127:0] code_bytes /* verilator public_flat_rd */,
  // every read transfer, at its edge (WB takes its bytes from them)
  output logic         xfer,
  output logic [29:0]  xfer_dword,
  output logic [31:0]  xfer_data,
  output logic         xfer_code,
  output logic         xfer_io,
  // a data line's first and last transfers (the fill buffer, D64), and
  // with its last, whether KEN# allows its install
  output logic         line_first, line_last, line_cacheable,
  input  logic         fb_idle,            // a data read starts only with the fill buffer idle
  // a code line to install, a clock after its last transfer
  output logic         install_code,
  // a special cycle's request (stage D: HLT's halt, a shutdown, INVD's flush, WBINVD's write-back), its byte
  // enables (1 = asserted: halt 0100, shutdown 0001, flush 0010, write-back 1000); the request drops when
// accepted (a cycle BOFF# abandons starts again by itself)
  input  logic         special_req,
  // a cycle no page maps (I/O, INTA, a special cycle): CR3's PCD and PWT with paging, else 0 (the data
  // sheet, 6.2.12)
  input  logic         unpaged_pcd, unpaged_pwt,
  input  logic [3:0]   special_be,
  output logic         special_accept,     // its cycle starts
  output logic         special_done,       // its ready at this edge
  // INTR's acknowledge: the INTA pair, and the vector at its end
  input  logic         inta_req,
  output logic         inta_accept,        // the pair starts
  output logic         inta_done,          // the second cycle's ready at this edge: inta_vector valid
  output logic [7:0]   inta_vector,
  output logic         code_dropped,       // ... or not: a store hit it while it was read (the testbench's check)
  output logic [27:0]  install_line,
  output logic [127:0] install_bytes,
  // the pins (active-low pins as levels: 0 asserted)
  output logic [29:0]  a,                  // A31-A2
  output logic [3:0]   be_n,
  output logic         ads_n,
  output logic         m_io, d_c, w_r,
  output logic         blast_n,
  output logic         lock_n,
  output logic         pcd, pwt,           // the cycle's page's PCD (forced by CR0.CD) and PWT, with ADS# (6.2.12)
  output logic [31:0]  d_out,
  output logic         d_drive,
  input  logic         rdy_n, brdy_n, ken_n,
  input  logic [31:0]  d_in,
  input  logic         hold, ahold, boff_n, eads_n,
  input  logic [27:0]  snoop_a,            // A31-A4 as another master drives them for EADS#
  output logic         hlda,
  output logic         a_float,            // the address pins float (AHOLD, HOLD, BOFF#)
  output logic         eads,               // an invalidation sampled at the last edge, and its line
  output logic [27:0]  eads_line,
  output logic         line_abort,         // a data line's fill abandoned (BOFF#): the fill buffer drops it
  output logic         read_abandon        // a read or I/O cycle dropped by BOFF#: its requester asks again
);
  typedef enum logic [2:0] {IDLE, T1, T2, HELD, BACKOFF, INTA_GAP} state_t;
  // the pins sampled at each edge (they act the next clock)
  logic hold_q, ahold_q, boff_q;

  typedef enum logic [2:0] {WRITE, DREAD, CREAD, IOREAD, IOWRITE, SPECIAL, INTA} kind_t;
  logic        inta_second;                // the INTA pair's second cycle (or the gap before it)
  logic [1:0]  gap;                        // the idle clocks between the two INTA cycles, less one
  logic        inta_held;                  // an INTA pair under way: the bus is its own
  logic        inta_locked;                // ... and its first ADS# has gone out: LOCK# until the second's ready
  logic        backoff_restart;            // BOFF# abandoned a special or INTA cycle: it starts again after
  state_t      state;
  kind_t       kind;
  logic [29:0] dword;                      // the current transfer's
  logic [1:0]  first;                      // the line's first dword (the burst order)
  logic [3:0]  got;                        // a line's dwords received
  logic        line;                       // reading a whole line (code, or KEN# active before the first transfer)
  logic        started;                    // a transfer of this request has arrived
  logic        ken_first;                  // KEN# active before the first transfer
  logic        ken_q;                      // KEN# at the last edge
  logic [3:0][31:0] buffer;                // the line's dwords
  logic [3:0]  be;
  logic [31:0] data;
  logic        poisoned;                   // a store's or snoop's line hit this read since it started: its bytes may be old
  logic        locked;                     // LOCK#: a locked read's ADS# has gone out, its unlocking write not ended
  logic        cycle_locked;               // this cycle is a locked read (its ADS# begins the sequence)
  logic        cycle_uncached /* verilator public_flat_rd */;   // this read fills no line (the bus checker's)
  logic        cycle_pcd, cycle_pwt;       // this cycle's PCD and PWT pins
  logic        pair;                       // this read is an 8-byte one: a dword pair, unless KEN# makes it a line
  logic        unlocks;                    // this write ends the locked sequence

  // this transfer is the request's last: a write; a single read; an 8-byte
  // read's second dword; a line's fourth dword
  logic [3:0] got_now, pair_dwords;
  logic       last, ready, line_now;
  // (BOFF# over RDY# and BRDY#: no transfer at an edge it is low)
  assign ready    = state == T2 && (!rdy_n || !brdy_n) && boff_n;
  // (a data read becomes a line when KEN# was active at the edge before the
  // first transfer: ken_q now)
  assign line_now = kind == CREAD || (kind == DREAD && !locked && !cycle_uncached && (started ? line : ken_q));
  assign got_now  = got | (4'd1 << dword[1:0]);
  assign pair_dwords = 4'b0011 << {first[1], 1'b0};
  assign last     = kind == WRITE || kind == IOREAD || kind == IOWRITE || kind == SPECIAL || kind == INTA
                    || (!line_now && (!pair || (got_now & pair_dwords) == pair_dwords)) || got_now == 4'hF;

  // the next request, in an idle clock or at a cycle's last edge: writes
  // first (at a write's last edge, the entry behind it); a read only with
  // the write buffer empty. (At a read's last edge no read starts: WB's and
  // fetch's requests change with it.)
  logic   ending, start, write_next, read_next;
  kind_t  start_kind;
  logic [29:0] next_wdword;
  logic [3:0]  next_wbe;
  logic [31:0] next_wdata;
  logic        next_wpcd, next_wpwt;
  logic cread_req_new;                     // (not the line just read: fetch's request may lag a clock)
  assign cread_req_new = cread_req && !(code_valid && code_line == cread_line);
  assign ending     = ready && last;
  // (a release alone, no bytes, ends the lock without a cycle: from idle)
  logic release_now;
  assign release_now = state == IDLE && wbuf_valid && wbuf_be == 4'd0;
  assign write_next = ending && kind == WRITE ? wbuf_second_valid && wbuf_second_be != 4'd0 : wbuf_valid && !release_now;
  assign read_next  = state == IDLE && !wbuf_valid && !wbuf_push
                      && (locked ? dread_req && dread_lock && fb_idle
                                 : (inta_req || special_req || io_req || (dread_req && fb_idle) || cread_req_new));
  // condition A (D71) in the ADS# clock: every committed store in memory (the
  // write buffer empty; for a code read, also no store in WB, whose drop event
  // has passed). A read chosen and then kept from ADS# (AHOLD) that no longer
  // meets it is dropped: its owner asks again
  logic ads_now, read_spoiled;
  assign ads_now      = state == T1 && !ahold_q;
  assign read_spoiled = ads_now && ((kind == DREAD && wbuf_valid) || (kind == CREAD && (wbuf_valid || wbuf_push)));
  // (no new request while HOLD is to be granted, nor under BOFF#)
  // (nothing starts while an INTA pair holds the bus: its gap, and its second cycle's ready edge)
  assign start      = (state == IDLE || ending) && (write_next || read_next) && !(hold_q && !locked && state == IDLE)
                      && boff_n && !inta_held;
  assign next_wdword = ending && kind == WRITE ? wbuf_second_dword : wbuf_dword;
  assign next_wbe    = ending && kind == WRITE ? wbuf_second_be : wbuf_be;
  assign next_wdata  = ending && kind == WRITE ? wbuf_second_data : wbuf_data;
  assign next_wpcd   = ending && kind == WRITE ? wbuf_second_pcd : wbuf_pcd;
  assign next_wpwt   = ending && kind == WRITE ? wbuf_second_pwt : wbuf_pwt;
  always_comb begin
    if (write_next)     start_kind = WRITE;
    else if (inta_req && !locked)    start_kind = INTA;
    else if (special_req && !locked) start_kind = SPECIAL;
    else if (io_req)    start_kind = io_write ? IOWRITE : IOREAD;
    else if (dread_req && fb_idle) start_kind = DREAD;
    else                start_kind = CREAD;
    // (a code read starts only with no store in WB: wbuf_push is WB's store)
  end

  // the pins
  assign a       = dword;
  assign be_n    = ~be;
  assign ads_n   = !(ads_now && !read_spoiled);
  assign hlda    = state == HELD;
  assign a_float = ahold_q || state == HELD || state == BACKOFF;
  assign m_io    = kind != IOREAD && kind != IOWRITE && kind != SPECIAL && kind != INTA;
  assign d_c     = kind != CREAD && kind != SPECIAL && kind != INTA;
  assign w_r     = kind == WRITE || kind == IOWRITE || kind == SPECIAL;
  assign blast_n = !(state == T2 && last);
  // (with the first locked cycle's ADS#: the data book, 7.2.6)
  // (LOCK# with the first locked cycle's ADS#, never before it: AHOLD may keep a cycle waiting in T1)
  assign lock_n  = !(locked || inta_locked || (ads_now && !read_spoiled && (cycle_locked || kind == INTA)));
  assign pcd     = cycle_pcd;
  assign pwt     = cycle_pwt;
  assign d_out   = data;
  assign d_drive = (kind == WRITE || kind == IOWRITE) && state == T2;

  assign dread_accept = start && start_kind == DREAD;
  assign io_accept    = start && (start_kind == IOREAD || start_kind == IOWRITE);
  assign io_done      = ready && (kind == IOREAD || kind == IOWRITE);
  assign special_accept = start && start_kind == SPECIAL;
  assign special_done   = ready && kind == SPECIAL;
  assign inta_accept    = start && start_kind == INTA;
  assign inta_done      = ready && kind == INTA && inta_second;
  assign inta_vector    = d_in[7:0];
  assign xfer_io      = kind == IOREAD;
  assign line_first     = xfer && kind == DREAD && line_now && !started;
  assign line_last      = xfer && kind == DREAD && line_now && got_now == 4'hF;
  assign line_cacheable = (started ? ken_first : ken_q) && ken_q;
  assign xfer       = ready && (kind == DREAD || kind == CREAD || kind == IOREAD);
  assign xfer_dword = dword;
  assign xfer_data  = d_in;
  assign xfer_code  = kind == CREAD;
  assign wbuf_pop   = (ready && kind == WRITE) || release_now;

  always_ff @(posedge clk) begin
    install_code <= 1'b0;
    code_dropped <= 1'b0;
    dread_done <= ready && kind == DREAD && last;
    hold_q <= hold; ahold_q <= ahold; boff_q <= !boff_n;
    eads <= !eads_n && !rst;
    eads_line <= snoop_a;
    line_abort <= 1'b0;
    read_abandon <= 1'b0;
    if (rst) begin
      state <= IDLE;
      locked <= 1'b0;
      inta_held <= 1'b0; inta_locked <= 1'b0;
      backoff_restart <= 1'b0;
      code_valid <= 1'b0;
      ken_q <= 1'b0;
    end else begin
      ken_q <= !ken_n;
      if (release_now || (ready && kind == WRITE && unlocks)) locked <= 1'b0;
      case (state)
        IDLE: if (hold_q && !locked && !inta_held && !start) state <= HELD;
        HELD: if (!hold_q) state <= IDLE;
        // (a write starts again as the buffer's head; a read below; an INTA cycle again at once, LOCK# kept)
        BACKOFF: if (boff_n) state <= backoff_restart ? T1 : IDLE;
        // (the second cycle doesn't start under BOFF#: the gap waits it out)
        INTA_GAP: if (gap != 2'd0) gap <= gap - 2'd1; else if (boff_n) begin state <= T1; dword <= 30'd0; end
        T1: if (read_spoiled) begin
          state <= IDLE;
          read_abandon <= kind != CREAD;
          line_abort <= kind == DREAD;
        end else if (!ahold_q) begin
          state <= T2;
          if (cycle_locked) locked <= 1'b1;
          if (kind == INTA) inta_locked <= 1'b1;
        end
        default: if (ready) begin
          if (kind == DREAD || kind == CREAD) begin
            buffer[dword[1:0]] <= d_in;
            got <= got_now;
            if (!started) begin line <= line_now; ken_first <= ken_q; end
            started <= 1'b1;
          end
          if (last && kind == INTA && !inta_second) begin
            // the first INTA's ready: four idle clocks, then the second at address 0
            state <= INTA_GAP; gap <= 2'd3; inta_second <= 1'b1;
          end else if (last) begin
            state <= IDLE;
            if (kind == INTA) begin inta_held <= 1'b0; inta_locked <= 1'b0; end
            if ((kind == DREAD || kind == CREAD) && line_now) begin
              // the line: installed if KEN# was active before its first
              // transfer and before this one
              install_line <= dword[29:2];
              install_code <= kind == CREAD && (started ? ken_first : ken_q) && ken_q && !poisoned && !cycle_uncached
                              && !(store_go && line_pkg::store_hits(dword[29:2], store_cs, store_paged, store_way_hit, store_frames, store_bit11));
              code_dropped <= kind == CREAD && (poisoned || (store_go && line_pkg::store_hits(dword[29:2], store_cs, store_paged, store_way_hit, store_frames, store_bit11)));
            end
            if (kind == CREAD) begin
              code_valid <= !poisoned && !(store_go && line_pkg::store_hits(dword[29:2], store_cs, store_paged, store_way_hit, store_frames, store_bit11));
              code_line <= dword[29:2];
            end
          end else begin
            // the next dword in the burst order: a burst goes on (BRDY#), or a
            // new cycle starts at it (RDY#)
            dword[1:0] <= first ^ (dword[1:0] == first ? 2'd1 : dword[1:0] == (first ^ 2'd1) ? 2'd2 : 2'd3);
            be <= 4'hF;
            if (!rdy_n) state <= T1;
          end
        end
      endcase
      // BOFF#: the cycle under way abandoned (its request starts again)
      if (!boff_n && state != HELD && state != INTA_GAP) begin
        state <= BACKOFF;
        if (state == T1 || state == T2) backoff_restart <= kind == SPECIAL || kind == INTA;
        else if (state != BACKOFF) backoff_restart <= 1'b0;
        read_abandon <= (state == T1 || state == T2) && (kind == DREAD || kind == CREAD || kind == IOREAD || kind == IOWRITE);
        line_abort <= kind == DREAD && (state == T1 || state == T2);
      end
      // a store to the code line read or being read
      if (store_go && code_valid && line_pkg::store_hits(code_line, store_cs, store_paged, store_way_hit, store_frames, store_bit11)) code_valid <= 1'b0;
      if (store_go && state != IDLE && kind == CREAD && line_pkg::store_hits(dword[29:2], store_cs, store_paged, store_way_hit, store_frames, store_bit11)) poisoned <= 1'b1;
      // a new cycle (from idle, or back to back at a last edge)
      if (start) begin
        state <= T1;
        kind <= start_kind;
        cycle_locked <= 1'b0;
        cycle_uncached <= 1'b0;
        // (the pins: CR3's for a cycle no page maps, a memory cycle's page's below; CD forces PCD, 5.6)
        cycle_pcd <= unpaged_pcd || cache_disable;
        cycle_pwt <= unpaged_pwt;
        pair <= 1'b0;
        got <= 4'd0;
        started <= 1'b0;
        line <= 1'b0;
        poisoned <= 1'b0;                                   // (a new request: a line continued after RDY# doesn't start here)
        case (start_kind)
          WRITE: begin
            dword <= next_wdword; be <= next_wbe; data <= next_wdata;
            unlocks <= ending && kind == WRITE ? wbuf_second_unlock : wbuf_unlock;
            cycle_pcd <= next_wpcd || cache_disable; cycle_pwt <= next_wpwt;
          end
          DREAD: begin
            dword <= dread_dword; be <= dread_be; first <= dread_dword[1:0];
            cycle_locked <= dread_lock;
            cycle_uncached <= dread_uncached || cache_disable;
            cycle_pcd <= dread_pcd || cache_disable; cycle_pwt <= dread_pwt;
            pair <= dread_pair;
          end
          IOREAD, IOWRITE: begin dword <= io_dword; be <= io_be; data <= io_data; end
          SPECIAL: begin dword <= 30'd0; be <= special_be; end
          INTA: begin dword <= 30'd1; be <= 4'b0001; inta_second <= 1'b0; inta_held <= 1'b1; end
          default: begin
            dword <= {cread_line, 2'b00}; be <= 4'hF; first <= 2'b00;
            code_valid <= 1'b0;
            cycle_uncached <= cread_pcd || cache_disable;  // (PCD, CD: the line is read, not installed: KEN# off's way)
            cycle_pcd <= cread_pcd || cache_disable; cycle_pwt <= cread_pwt;
          end
        endcase
      end
    end
  end
  // the line's bytes: the buffer with this edge's dword (registered with
  // the install and the code line)
  always_ff @(posedge clk)
    if (ready && last && (kind == DREAD || kind == CREAD)) begin
      for (int k = 0; k < 4; k++) install_bytes[32 * k +: 32] <= (2'(k) == dword[1:0]) ? d_in : buffer[k];
      if (kind == CREAD)
        for (int k = 0; k < 4; k++) code_bytes[32 * k +: 32] <= (2'(k) == dword[1:0]) ? d_in : buffer[k];
    end
endmodule
