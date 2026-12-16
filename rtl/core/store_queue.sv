// store_queue: the stores between rename and memory (spec §4), in program
// order. Each is allocated at rename, takes its address and size from its
// store-address micro-op and its data from its store-data micro-op, in
// either order; it is committed when its store data retires, then sent to
// the data cache's write pipeline in order, one a clock, and freed (from the
// head) when the cache releases it, its bytes in the cache's arrays (or on
// their way to memory).
// An access is kept as its dword and the byte lanes it covers in that dword
// and the next (at most four bytes, so at most two dwords; or eight, from a
// 4-aligned address, hpro_pkg's size 3: a fast string's, whose data comes
// from its copy load, `copy`, or FST m64's).
// A load searches the stores older than it (those before its store
// position) for the youngest that overlaps it: when that store covers the
// load and has its data, the load takes the store's bytes; otherwise the load
// is blocked until the store's data arrives or, if the store already has it
// (an overlap it doesn't cover), until the store is written. No store's
// bytes go to a copy load, and an eight-byte store's go only to an
// eight-byte load (FLD m64's) that it covers: a narrower load waits for its
// write (a load waiting for its data, which a copy load gives, is freed by
// its write, as every load waiting on a store is). For speed, the
// entries' ages are compared ahead of the search (from flops) and the
// youngest is picked one-hot, with the shift from its first byte to the
// load's; the load takes the store's bytes a clock later (a second port,
// given the pick and the shift). The bytes are the same then: an entry's
// data is written once, by its store data, and an entry written to memory
// is not allocated and given new data within a clock.
// The memory queue sees, for each position, whether every store before it
// has its address, as of the clock before (stale is safe: an address once
// known stays known, and a store allocated since is younger than every load
// waiting; a position past the tail is never so).
// Fetch's block is turned away while a store with its address writes the
// block's line (M4d2), until the store is freed: its write has invalidated
// the line in the code cache by then. The block's line is physical (M6e);
// an entry's lines are once its frames are written (before that, under
// paging, its page offset alone matches: a clock's wait at most).
// Paging (step4_plan.md M6e): an entry's address is linear, and its pages'
// frames come a clock after it (the store address's done stage, which
// checks them): the first byte's and the next page's. A store goes to the
// cache physical; one crossing a page goes as two writes, its bytes in each
// page with that page's frame (it is freed at the second's release), so
// nothing past the queue sees an access across a page. Loads are searched
// linear; under paging an older store whose dword matches a load's in its
// page offset but not its page may be the same bytes through another
// mapping (the P6's 4K aliasing): the load waits until it is written.
// A flush drops every store not committed.
module store_queue
  import hpro_pkg::*;
#(
  parameter int WIDTH   = 3,                   // stores allocated a clock
  parameter int RETIRES = 3                    // stores committed a clock
) (
  input  logic                         clk,
  input  logic                         reset,
  input  logic                         flush,
  // allocation: the stores renamed this clock take the positions from `tail` on
  input  logic [$clog2(WIDTH + 1)-1:0] allocate_count,
  output store_position_t              tail,
  output logic                         room,              // WIDTH entries are free (a flop)
  // the store-address micro-op: the address and the size
  input  logic                         address_write,
  input  store_position_t              address_store,
  input  logic [31:0]                  address,
  input  logic [1:0]                   address_size,
  input  logic                         address_unlocks,   // a locked instruction's store (the unlocking write)

  input  logic                         frames_write,      // its pages' frames, a clock after its address
  input  store_position_t              frames_store,
  input  logic [1:0][31:12]            frames,            // ... its first byte's, the next page's
  input  logic                         paging,            // CR0.PG (the 4K alias's wait)
  // the store-data micro-op: the data in the low bytes
  input  logic                         data_write,
  input  store_position_t              data_store,
  input  logic [63:0]                  data,
  // a copy load's bytes, for its store
  input  logic                         copy,
  input  store_position_t              copy_store,
  input  logic [63:0]                  copy_data,
  // the stores committing this clock
  input  logic [$clog2(RETIRES + 1)-1:0] commit_count,
  // the oldest store; and for the memory queue, by position: every store before it had its address last clock
  output store_position_t              head,
  output logic [2*STORE_ENTRIES-1:0]   addressed_before,
  // a load's search: its address (with its dword's neighbours) and size, and the first store younger than it
  input  logic [31:0]                  load_address,
  input  logic [31:2]                  load_next_dword,
  input  logic [31:2]                  load_previous_dword,
  input  logic [1:0]                   load_size,
  input  x87_format_t                  load_format,       // an x87 load's format (hpro_pkg's)
  input  store_position_t              load_store,
  output logic                         forward,           // the load's bytes are a store's
  output logic [STORE_ENTRIES-1:0]     forward_store,     // ... whose: one-hot
  output logic [1:0]                   forward_shift,     // ... the bytes from its first to the load's
  // the forwarded bytes a clock later: from the store picked, at the load's first byte
  input  logic [STORE_ENTRIES-1:0]     forwarding_store,
  input  logic [1:0]                   forwarding_shift,
  output logic [63:0]                  forward_data,
  output logic                         blocked,           // the load must wait for a store
  output store_position_t              blocked_on,
  output logic                         blocked_until_written,   // ... to be written (else for its data)
  // the oldest store not sent, to the data cache: a dword's and the next's byte lanes
  output logic                         write,
  output logic [31:2]                  write_dword,
  output logic [7:0]                   write_lanes,
  output logic [63:0]                  write_data,
  output logic                         write_unlocks,
  input  logic                         write_accepted,    // it is sent this clock
  input  logic                         release_head,      // the oldest store is written: it is freed
  // fetch's block: a store with its address writes its line
  input  logic [31:4]                  code_line,         // (physical)
  output logic                         code_written
);
  localparam int INDEX = $clog2(STORE_ENTRIES);
  logic [STORE_ENTRIES-1:0]   valid, wrap, address_known, data_known, unlocks, wide;
  // (the public ones: the bench's, a faulting instruction's stores given to the model, tb/core/tb.cpp)
  logic [31:2]                dword [STORE_ENTRIES] /* verilator public_flat_rd */;
  logic [1:0]                 offset [STORE_ENTRIES] /* verilator public_flat_rd */;   // the address's byte in its dword
  logic [7:0]                 lanes [STORE_ENTRIES] /* verilator public_flat_rd */;
  logic [63:0]                store_data [STORE_ENTRIES] /* verilator public_flat_rd */;
  logic [1:0][31:12]          frame [STORE_ENTRIES] /* verilator public_flat_rd */;
  logic [STORE_ENTRIES-1:0]   crosses /* verilator public_flat_rd */;   // its bytes reach the next page (two writes)
  logic [STORE_ENTRIES-1:0]   framed;                       // its frames are written
  logic                       second_sent, second_released; // the store sending, the head: its first write's done
  store_position_t            committed /* verilator public_flat_rd */;   // past the newest committed store
  store_position_t            sending;                      // the oldest store not sent (head <= sending <= committed)

  // the lanes an access of a size covers from a byte of its dword
  function automatic logic [7:0] lanes_of(input logic [1:0] low, input logic [1:0] size);
    lanes_of = (size == 2'd0 ? 8'h01 : size == 2'd1 ? 8'h03 : size == 2'd2 ? 8'h0F : 8'hFF) << low;
  endfunction
  // a store's dword and a load's are the same (under paging: in their page offset)
  function automatic logic same_dword(input logic [31:2] store, input logic [31:2] load);
    same_dword = store[11:2] == load[11:2] && (paging || store[31:12] == load[31:12]);
  endfunction
  function automatic logic [INDEX-1:0] index(input store_position_t p);
    index = p[INDEX-1:0];
  endfunction

  // the entries in use after this clock, for next clock's room
  store_position_t tail_next, head_next;
  assign tail_next = flush ? committed + store_position_t'(commit_count) : tail + store_position_t'(allocate_count);
  assign head_next = head + store_position_t'(release_head && !(crosses[index(head)] && !second_released));
  // the entries in order from the head, and from the tail (the next allocations)
  logic [STORE_ENTRIES-1:0][INDEX-1:0] from_head;
  store_position_t [WIDTH-1:0]         allocating;
  logic [WIDTH-1:0][INDEX-1:0]         allocating_entry;
  logic [INDEX-1:0]                    address_entry, frames_entry, data_entry, copy_entry;
  always_comb begin
    for (int k = 0; k < STORE_ENTRIES; k++) from_head[k] = index(head + store_position_t'(k));
    for (int k = 0; k < WIDTH; k++) begin
      allocating[k] = tail + store_position_t'(k);
      allocating_entry[k] = index(allocating[k]);
    end
    address_entry = index(address_store);
    frames_entry = index(frames_store);
    data_entry = index(data_store);
    copy_entry = index(copy_store);
  end
  // a position's distance from another (from the head; head given, so the blocks reading it stay plain)
  function automatic store_position_t distance(input store_position_t position, input store_position_t from);
    distance = position - from;
  endfunction
  // the stores from the head with their addresses, up to the first without (or the tail)
  logic [$clog2(STORE_ENTRIES):0] addressed_now;
  always_comb begin
    addressed_now = ($clog2(STORE_ENTRIES) + 1)'(STORE_ENTRIES);
    for (int k = STORE_ENTRIES - 1; k >= 0; k--)
      if (!(valid[from_head[k]] && address_known[from_head[k]])) addressed_now = ($clog2(STORE_ENTRIES) + 1)'(k);
  end
  always_ff @(posedge clk)
    for (int p = 0; p < 2 * STORE_ENTRIES; p++)
      addressed_before[p] <= !reset && !flush && distance(store_position_t'(p), head) <= addressed_now;

  // the search: each store before the load's position that overlaps it, with its lanes in the load's two dwords
  store_position_t [STORE_ENTRIES-1:0] age;            // an entry's distance from the head
  logic [STORE_ENTRIES-1:0][STORE_ENTRIES-1:0] younger;   // [s][t]: entry t is younger than entry s
  logic [STORE_ENTRIES-1:0][7:0] in_load;        // a store's lanes, placed in the load's two dwords
  logic [STORE_ENTRIES-1:0]      older, overlaps, covers, youngest, aliased;
  logic [7:0]                    load_lanes, address_lanes;
  assign address_lanes = lanes_of(address[1:0], address_size);
  assign load_lanes = lanes_of(load_address[1:0], load_size);
  // (a copy load's own store, the one just before its position, is the element's after it: never searched, so
  // under paging no alias of it holds the load)
  store_position_t searched_end;
  assign searched_end = load_store - store_position_t'(copies(load_size, load_format));
  always_comb
    for (int s = 0; s < STORE_ENTRIES; s++) begin
      age[s] = distance({wrap[s], INDEX'(s)}, head);
      older[s] = valid[s] && age[s] < distance(searched_end, head);
      // (under paging the page offset alone places them: a match in another page is an alias)
      in_load[s] = same_dword(dword[s], load_address[31:2]) ? lanes[s]
                 : same_dword(dword[s], load_next_dword) ? {lanes[s][3:0], 4'd0}
                 : same_dword(dword[s], load_previous_dword) ? {4'd0, lanes[s][7:4]} : 8'd0;
      aliased[s] = paging && (same_dword(dword[s], load_address[31:2]) ? dword[s][31:12] != load_address[31:12]
                            : same_dword(dword[s], load_next_dword) ? dword[s][31:12] != load_next_dword[31:12]
                            : dword[s][31:12] != load_previous_dword[31:12]);
      overlaps[s] = older[s] && address_known[s] && |(in_load[s] & load_lanes);
      covers[s] = (load_lanes & ~in_load[s]) == 8'd0;
    end
  always_comb
    for (int s = 0; s < STORE_ENTRIES; s++)
      for (int t = 0; t < STORE_ENTRIES; t++) younger[s][t] = age[t] > age[s];
  // the youngest overlapping store: one that no younger one overlaps
  always_comb begin
    blocked_on = '0;
    for (int s = 0; s < STORE_ENTRIES; s++) begin
      youngest[s] = overlaps[s] && !(|(overlaps & younger[s]));
      if (youngest[s]) blocked_on = blocked_on | {wrap[s], INDEX'(s)};
    end
    forward_store = youngest;
    forward_shift = '0;
    for (int s = 0; s < STORE_ENTRIES; s++)
      if (youngest[s]) forward_shift = forward_shift | load_address[1:0] - offset[s];
    forward = |(youngest & covers & data_known & ~aliased & (load_size == 2'd3 ? wide : ~wide))
           && !copies(load_size, load_format);
    blocked = |overlaps && !forward;
    blocked_until_written = |(youngest & (data_known | aliased));
  end

  // the forwarded bytes (a covering store's bytes start at or before the load's)
  always_comb begin
    logic [63:0] picked;
    picked = '0;
    for (int s = 0; s < STORE_ENTRIES; s++) if (forwarding_store[s]) picked = picked | store_data[s];
    forward_data = picked >> {forwarding_shift, 3'd0};
  end

  // the oldest store not sent
  logic [INDEX-1:0] next_sent, oldest;
  assign next_sent = index(sending);
  assign oldest = index(head);
  // (a store crossing a page: its first page's dword, then the next page's first with the lanes past it)
  logic [63:0] placed;
  assign placed = store_data[next_sent] << {offset[next_sent], 3'd0};
  assign write = sending != committed;
  assign write_dword = second_sent ? {frame[next_sent][1], 10'd0} : {frame[next_sent][0], dword[next_sent][11:2]};
  assign write_lanes = !crosses[next_sent] ? lanes[next_sent]
                     : {4'd0, second_sent ? lanes[next_sent][7:4] : lanes[next_sent][3:0]};
  assign write_data = second_sent ? placed >> 32 : placed;
  assign write_unlocks = unlocks[next_sent] && (!crosses[next_sent] || second_sent);

  // a store's bytes in its dword's line, or in the next line (its next dword's lanes, its dword the line's last,
  // maybe the next page's first)
  always_comb begin
    code_written = 1'b0;
    for (int s = 0; s < STORE_ENTRIES; s++) begin
      automatic logic [11:4]  next_offset = dword[s][11:4] + 8'd1;
      automatic logic [31:12] first_page = framed[s] ? frame[s][0] : dword[s][31:12];
      automatic logic [31:12] next_page = framed[s] ? (next_offset == '0 ? frame[s][1] : frame[s][0])
                                                    : dword[s][31:12] + 20'(next_offset == '0);
      automatic logic         unframed = paging && !framed[s];   // (the page offset alone)
      code_written |= valid[s] && address_known[s]
                    && (lanes[s][3:0] != '0 && dword[s][11:4] == code_line[11:4]
                        && (unframed || first_page == code_line[31:12])
                        || dword[s][3:2] == 2'd3 && lanes[s][7:4] != '0 && next_offset == code_line[11:4]
                           && (unframed || next_page == code_line[31:12]));
    end
  end

  always_ff @(posedge clk) begin
    room <= reset || store_position_t'(tail_next - head_next) <= store_position_t'(STORE_ENTRIES - WIDTH);
    if (reset) begin
      valid <= '0;
      head <= '0;
      tail <= '0;
      committed <= '0;
      sending <= '0;
      second_sent <= 1'b0;
      second_released <= 1'b0;
    end else begin
      if (address_write) begin
        address_known[address_entry] <= 1'b1;
        dword[address_entry] <= address[31:2];
        offset[address_entry] <= address[1:0];
        lanes[address_entry] <= address_lanes;
        wide[address_entry] <= address_size == 2'd3;
        unlocks[address_entry] <= address_unlocks;
        crosses[address_entry] <= address[11:2] == 10'h3FF && address_lanes[7:4] != '0;
      end
      if (frames_write) {framed[frames_entry], frame[frames_entry]} <= {1'b1, frames};
      if (data_write) begin
        data_known[data_entry] <= 1'b1;
        store_data[data_entry] <= data;
      end
      if (copy) begin
        data_known[copy_entry] <= 1'b1;
        store_data[copy_entry] <= copy_data;
      end
      if (write && write_accepted) begin
        second_sent <= crosses[next_sent] && !second_sent;
        if (!crosses[next_sent] || second_sent) sending <= sending + store_position_t'(1);
      end
      if (release_head) begin
        second_released <= crosses[oldest] && !second_released;
        if (!crosses[oldest] || second_released) valid[oldest] <= 1'b0;
      end
      head <= head_next;
      committed <= committed + store_position_t'(commit_count);
      if (flush) begin
        // (every store not committed is younger than the flush)
        for (int s = 0; s < STORE_ENTRIES; s++)
          if (age[s] >= distance(committed + store_position_t'(commit_count), head)) valid[s] <= 1'b0;
        tail <= tail_next;
      end else begin
        for (int k = 0; k < WIDTH; k++)
          if (k < int'(allocate_count)) begin
            valid[allocating_entry[k]] <= 1'b1;
            wrap[allocating_entry[k]] <= allocating[k][INDEX];
            address_known[allocating_entry[k]] <= 1'b0;
            framed[allocating_entry[k]] <= 1'b0;
            data_known[allocating_entry[k]] <= 1'b0;
          end
        tail <= tail_next;
      end
    end
  end
endmodule
