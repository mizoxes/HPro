// load_queue: the loads between rename and retirement (spec §4), in
// program order: allocated at rename, freed as they commit. A load that is
// blocked as it reads memory waits in its entry with its address, then
// retries through the load port: one blocked by an older store
// (store_queue.sv) until the store's data arrives or the store is written,
// whichever it needs; one that missed in the data cache until a fill ends
// (its line's, or another's: then it misses again and asks for its own).
// The load is written here a clock after its search, so a store event of
// that clock counts too (kept a clock). A fill that ended then needs no
// keeping: the load asked for its line as it was written here, and the fill
// buffer, idle again, took it (that fill's end frees the load). A
// retry is chosen a clock ahead (`retry_next`, from flops), so the memory
// queue grants no load in the clock the retry takes the port.
// A flush drops every load (all are younger than the flush).
module load_queue
  import hpro_pkg::*;
#(
  parameter int WIDTH   = 3,                   // loads allocated a clock
  parameter int RETIRES = 3                    // loads committed a clock
) (
  input  logic                           clk,
  input  logic                           reset,
  input  logic                           flush,
  // allocation: the loads renamed this clock take the entries `allocated` gives, in order
  input  logic [$clog2(WIDTH + 1)-1:0]   allocate_count,
  output load_index_t [WIDTH-1:0]        allocated,
  output logic                           room,            // WIDTH entries are free (a flop)
  input  logic [$clog2(RETIRES + 1)-1:0] commit_count,
  // a load blocked as it read memory (written a clock later): what it needs to try again, and what it waits for
  input  logic                           block,
  input  load_index_t                    block_load,
  input  tag_t                           block_tag,
  input  logic [31:0]                    block_address,
  input  logic [1:0]                     block_size,
  input  store_position_t                block_store,     // its first younger store
  input  store_position_t                block_on,        // the store it waits for
  input  logic                           block_until_written,
  input  logic                           block_missed,    // ... or a line (it missed)
  // the store queue's events this clock: a store's data arrived; the oldest store was written
  input  logic                           data_arrived,
  input  store_position_t                data_store,
  input  logic                           store_written,
  input  store_position_t                written_store,
  // and the data cache's: a fill ended (a line installed at the last edge, or none)
  input  logic                           fill_ended,
  // the retry: taken this clock when retry_next was set at its start
  output logic                           retry_next,
  output load_index_t                    retry_load,
  output tag_t                           retry_tag,
  output logic [31:0]                    retry_address,
  output logic [1:0]                     retry_size,
  output store_position_t                retry_store
);
  localparam int COUNT = $clog2(LOAD_ENTRIES + 1);
  // last clock's events (the clock the blocked load searched the store queue)
  logic                    data_arrived_before, store_written_before;
  store_position_t         data_store_before, written_store_before;
  always_ff @(posedge clk) begin
    data_arrived_before <= data_arrived;
    data_store_before <= data_store;
    store_written_before <= store_written;
    written_store_before <= written_store;
  end
  logic [LOAD_ENTRIES-1:0] waiting, ready;      // blocked; free to retry
  tag_t                    tag [LOAD_ENTRIES];
  logic [31:0]             address [LOAD_ENTRIES];
  logic [1:0]              size [LOAD_ENTRIES];
  store_position_t         store [LOAD_ENTRIES], waits_on [LOAD_ENTRIES];
  logic [LOAD_ENTRIES-1:0] until_written, missed;
  load_index_t             head, tail;
  logic [COUNT-1:0]        count;

  // the entry k after i, around the ring
  function automatic load_index_t after(input load_index_t i, input int k);
    after = int'(i) + k >= LOAD_ENTRIES ? load_index_t'(int'(i) + k - LOAD_ENTRIES) : load_index_t'(int'(i) + k);
  endfunction
  always_comb for (int k = 0; k < WIDTH; k++) allocated[k] = after(tail, k);

  // whether this clock's events free a load waiting on a store
  function automatic logic freed(input store_position_t on, input logic for_write,
                                 input logic arrived, input store_position_t arrived_store,
                                 input logic written, input store_position_t written_position);
    freed = (written && written_position == on) || (!for_write && arrived && arrived_store == on);
  endfunction

  // the retry this clock: the lowest ready entry
  load_index_t chosen;
  always_comb begin
    chosen = '0;
    for (int i = LOAD_ENTRIES - 1; i >= 0; i--) if (ready[i]) chosen = load_index_t'(i);
  end
  assign retry_load = chosen;
  assign retry_tag = tag[chosen];
  assign retry_address = address[chosen];
  assign retry_size = size[chosen];
  assign retry_store = store[chosen];

  logic [LOAD_ENTRIES-1:0] ready_next;
  always_comb begin
    ready_next = ready;
    if (retry_next) ready_next[chosen] = 1'b0;
    for (int i = 0; i < LOAD_ENTRIES; i++)
      if (waiting[i] && (missed[i] ? fill_ended
                                   : freed(waits_on[i], until_written[i], data_arrived, data_store, store_written,
                                           written_store)))
        ready_next[i] = 1'b1;
    // (a load blocked whose event is now, or was in its search's clock, goes straight to ready)
    if (block && (block_missed ? fill_ended
                               : freed(block_on, block_until_written, data_arrived, data_store, store_written,
                                       written_store)
                                 || freed(block_on, block_until_written, data_arrived_before, data_store_before,
                                          store_written_before, written_store_before)))
      ready_next[block_load] = 1'b1;
  end

  always_ff @(posedge clk) begin
    room <= reset || flush || count + COUNT'(allocate_count) - COUNT'(commit_count) <= COUNT'(LOAD_ENTRIES - WIDTH);
    if (reset || flush) begin
      head <= '0;
      tail <= '0;
      count <= '0;
      waiting <= '0;
      ready <= '0;
      retry_next <= 1'b0;
    end else begin
      ready <= ready_next;
      retry_next <= |ready_next;
      for (int i = 0; i < LOAD_ENTRIES; i++) if (ready_next[i]) waiting[i] <= 1'b0;
      if (block) begin
        waiting[block_load] <= !ready_next[block_load];
        tag[block_load] <= block_tag;
        address[block_load] <= block_address;
        size[block_load] <= block_size;
        store[block_load] <= block_store;
        waits_on[block_load] <= block_on;
        until_written[block_load] <= block_until_written;
        missed[block_load] <= block_missed;
      end
      head <= after(head, int'(commit_count));
      tail <= after(tail, int'(allocate_count));
      count <= count + COUNT'(allocate_count) - COUNT'(commit_count);
    end
  end
endmodule
