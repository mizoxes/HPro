// load_queue: the loads between rename and retirement (spec §4), in
// program order: allocated at rename, freed as they commit. A load that is
// blocked as it reads memory waits in its entry with its address (and,
// a narrow load, the register it merges into and that value's producer; a
// descriptor's, its selector, purpose and whether that is outside the GDT), then
// retries through the load port: one blocked by an older store
// (store_queue.sv) until the store's data is coming (its data micro-op
// granted: the retry takes the port next clock, as if the load were granted
// behind a one-clock producer, and its search finds the data written) or
// the store is written, whichever it needs (a data micro-op cancelled at
// read leaves the retry to block again); one that missed in the data cache until a fill ends
// (its line's, or another's: then it misses again and asks for its own).
// The load is written here a clock after its search, so a store event of
// that clock counts too (kept a clock), and the data on its way (granted
// last clock or the one before, its coming missed). A fill that ended then needs no
// keeping: the load asked for its line as it was written here, and the fill
// buffer, idle again, took it (that fill's end frees the load). When a
// fill ends without a line (KEN# didn't make it cacheable), the loads
// waiting on a miss wait instead to be the oldest (the ROB's head), with
// every older store written (an access at the head goes on the bus after
// them, and no store forwards to it; a copy load's own store, its bytes'
// destination, is written after it: hpro_pkg's copies); IN, OUT and a locked read wait so
// from their first block. Then their retry is a head access (at_head: data_memory.sv), and
// they wait for its end like any miss; none starts while an external event waits at the head's boundary
// (`heads_held`, step4_plan.md M6d: an access at the head happens once, so it is never flushed). A retry is chosen a clock ahead (`retry_next`, from flops), so the memory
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
  input  logic                           block_at_head,   // it was the oldest load's retry (a head access)
  input  load_function_t                 block_function,  // a memory read, IN, OUT or a locked read
  input  x87_format_t                    block_format,    // an x87 load's format
  input  register_t                      block_merged,    // the register it merges into (else none)
  input  logic                           block_merged_in_rob,
  input  tag_t                           block_merged_source,
  input  descriptor_use_t                block_purpose,       // a descriptor's (load_port.sv)
  input  logic [15:0]                    block_selector,
  input  logic                           block_outside,
  input  logic                           block_supervisor, // a system table's or an inner stack's: supervisor (M6e)
  // this clock's store events: a store's data micro-op granted, read, or arrived; the oldest store written
  input  logic                           data_coming,
  input  store_position_t                coming_store,
  input  logic                           data_reading,
  input  store_position_t                reading_store,
  input  logic                           data_arrived,
  input  store_position_t                data_store,
  input  logic                           store_written,
  input  store_position_t                written_store,
  // and the data cache's: an access ended (a line installed at the last edge, or none; or a head access
  // held), and whether it was a line KEN# didn't make cacheable
  input  logic                           fill_ended,
  input  logic                           fill_uncached,
  // the oldest micro-op (the ROB's head), and no store in the cache's write pipeline or the write buffer
  input  tag_t                           oldest_tag,
  input  logic                           stores_quiet,
  input  logic                           heads_held,       // no head access starts (above)
  output logic                           head_waiting,     // the oldest's head access waits for the stores' quiet
  output logic                           lines_waiting,    // a load waits for a line, or to retry once it came
  // the retry: taken this clock when retry_next was set at its start
  output logic                           retry_next,
  output load_index_t                    retry_load,
  output tag_t                           retry_tag,
  output logic [31:0]                    retry_address,
  output logic [1:0]                     retry_size,
  output store_position_t                retry_store,
  output logic                           retry_at_head,    // ... the oldest load's: a head access
  output load_function_t                 retry_function,
  output x87_format_t                    retry_format,
  output register_t                      retry_merged,
  output logic                           retry_merged_in_rob,
  output tag_t                           retry_merged_source,
  output descriptor_use_t                retry_purpose,
  output logic [15:0]                    retry_selector,
  output logic                           retry_outside,
  output logic                           retry_supervisor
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
  logic [LOAD_ENTRIES-1:0] at_head;              // its retries are head accesses
  logic [LOAD_ENTRIES-1:0] waits_for_head;       // ... and it waits to be the oldest
  load_function_t          load_function [LOAD_ENTRIES];   // (unpacked: Quartus packs no enum)
  x87_format_t             format [LOAD_ENTRIES];
  register_t               merged [LOAD_ENTRIES];
  logic [LOAD_ENTRIES-1:0] merged_in_rob;
  tag_t                    merged_source [LOAD_ENTRIES];
  descriptor_use_t         purpose [LOAD_ENTRIES];
  logic [15:0]             selector [LOAD_ENTRIES];
  logic [LOAD_ENTRIES-1:0] outside, supervisor;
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

  // the retry this clock: a ready head access first (the oldest load: at most one, and retirement waits on it),
  // else the lowest ready entry; so whether the retry is a head access comes from the flops alone, not through
  // the choice (it holds the interrupts' boundary, and retirement behind it, in this clock)
  load_index_t             chosen;
  logic [LOAD_ENTRIES-1:0] candidates;
  assign retry_at_head = |(ready & at_head);
  always_comb begin
    candidates = retry_at_head ? ready & at_head : ready;
    chosen = '0;
    for (int i = LOAD_ENTRIES - 1; i >= 0; i--) if (candidates[i]) chosen = load_index_t'(i);
  end
  assign retry_load = chosen;
  assign retry_tag = tag[chosen];
  assign retry_address = address[chosen];
  assign retry_size = size[chosen];
  assign retry_store = store[chosen];
  assign retry_function = load_function[chosen];
  assign retry_format = format[chosen];
  assign retry_merged = merged[chosen];
  assign retry_merged_in_rob = merged_in_rob[chosen];
  assign retry_merged_source = merged_source[chosen];
  assign retry_purpose = purpose[chosen];
  assign retry_selector = selector[chosen];
  assign retry_outside = outside[chosen];
  assign retry_supervisor = supervisor[chosen];

  // each waiting load's event: a fill's end (a miss: else, if the line came uncached, it goes to wait for the
  // head), the store's (a store), or being the oldest with every older store written
  assign lines_waiting = |(waiting & missed) || |ready;
  logic [LOAD_ENTRIES-1:0] ready_next, to_head;
  logic                    block_to_head;
  always_comb begin
    ready_next = ready;
    to_head = '0;
    head_waiting = 1'b0;
    if (retry_next) ready_next[chosen] = 1'b0;
    for (int i = 0; i < LOAD_ENTRIES; i++)
      if (waiting[i]) begin
        if (waits_for_head[i]) begin
          head_waiting = head_waiting || tag[i] == oldest_tag;
          ready_next[i] = tag[i] == oldest_tag && stores_quiet && !heads_held
                       && written_store == store[i] - store_position_t'(copies(size[i], format[i]));
        end
        else if (missed[i] && fill_ended && fill_uncached && !at_head[i]) to_head[i] = 1'b1;
        else if (missed[i] ? fill_ended
                           : freed(waits_on[i], until_written[i], data_coming, coming_store, store_written,
                                   written_store))
          ready_next[i] = 1'b1;
      end
    // (a load blocked whose event is now, or was in its search's clock, goes straight to ready)
    block_to_head = !block_at_head && (block_function != LOAD_MEMORY || block_missed && fill_ended && fill_uncached);
    if (block && !block_to_head
        && (block_missed ? fill_ended
                         : freed(block_on, block_until_written, data_coming, coming_store, store_written,
                                 written_store)
                           || freed(block_on, block_until_written, data_reading, reading_store, 1'b0, written_store)
                           || freed(block_on, block_until_written, data_arrived, data_store, 1'b0, written_store)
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
      for (int i = 0; i < LOAD_ENTRIES; i++) begin
        if (ready_next[i]) waiting[i] <= 1'b0;
        if (ready_next[i]) waits_for_head[i] <= 1'b0;
        if (to_head[i]) begin
          at_head[i] <= 1'b1;
          waits_for_head[i] <= 1'b1;
        end
      end
      if (block) begin
        waiting[block_load] <= !ready_next[block_load];
        tag[block_load] <= block_tag;
        address[block_load] <= block_address;
        size[block_load] <= block_size;
        store[block_load] <= block_store;
        waits_on[block_load] <= block_on;
        until_written[block_load] <= block_until_written;
        missed[block_load] <= block_missed;
        at_head[block_load] <= block_at_head || block_to_head;
        load_function[block_load] <= block_function;
        format[block_load] <= block_format;
        merged[block_load] <= block_merged;
        merged_in_rob[block_load] <= block_merged_in_rob;
        merged_source[block_load] <= block_merged_source;
        purpose[block_load] <= block_purpose;
        selector[block_load] <= block_selector;
        outside[block_load] <= block_outside;
        supervisor[block_load] <= block_supervisor;
        waits_for_head[block_load] <= block_to_head;
      end
      head <= after(head, int'(commit_count));
      tail <= after(tail, int'(allocate_count));
      count <= count + COUNT'(allocate_count) - COUNT'(commit_count);
    end
  end
endmodule
