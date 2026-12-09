// explore_forward: a load's search of the store queue, alone, to measure
// its ALMs and Fmax against the queue's size (step 3, the performance
// model's store_queue and forward_latency). Not a design block. A load's
// dword address and bytes, registered, are compared with every queued
// store older than the load; the youngest store that covers the load
// gives its data, one that overlaps it only partly makes the load wait.
// The queue is a ring: entries from head (oldest) to the load's position.
module explore_forward #(
  parameter int ENTRIES = 8
) (
  input  logic                       clk,
  // a store written into the queue this clock
  input  logic                       store_valid,
  input  logic [$clog2(ENTRIES)-1:0] store_index,
  input  logic [29:0]                store_address,   // dword address
  input  logic [3:0]                 store_bytes,
  input  logic [31:0]                store_data,
  input  logic [ENTRIES-1:0]         store_retired,   // entries leaving the queue
  input  logic [$clog2(ENTRIES)-1:0] head,            // the oldest entry
  // the load
  input  logic [29:0]                load_address,
  input  logic [3:0]                 load_bytes,
  input  logic [$clog2(ENTRIES)-1:0] load_position,   // the queue's tail when the load was renamed
  output logic                       forwarded,       // the data comes from a store
  output logic                       blocked,         // a store overlaps it only partly: wait
  output logic [31:0]                forward_data
);
  localparam int INDEX = $clog2(ENTRIES);

  logic                store_valid_q;
  logic [INDEX-1:0]    store_index_q, head_q, load_position_q;
  logic [29:0]         store_address_q, load_address_q;
  logic [3:0]          store_bytes_q, load_bytes_q;
  logic [31:0]         store_data_q;
  logic [ENTRIES-1:0]  store_retired_q;
  always_ff @(posedge clk) begin
    store_valid_q <= store_valid; store_index_q <= store_index; store_address_q <= store_address;
    store_bytes_q <= store_bytes; store_data_q <= store_data; store_retired_q <= store_retired;
    head_q <= head; load_address_q <= load_address; load_bytes_q <= load_bytes; load_position_q <= load_position;
  end

  logic [ENTRIES-1:0]             valid;
  logic [ENTRIES-1:0][29:0]       address;
  logic [ENTRIES-1:0][3:0]        bytes;
  logic [ENTRIES-1:0][31:0]       data;
  always_ff @(posedge clk) begin
    valid <= valid & ~store_retired_q;
    if (store_valid_q) begin
      valid[store_index_q] <= 1'b1;
      address[store_index_q] <= store_address_q;
      bytes[store_index_q] <= store_bytes_q;
      data[store_index_q] <= store_data_q;
    end
  end

  // each entry: older than the load (in the ring from head up to the load's position), overlapping, covering
  logic [ENTRIES-1:0] older, overlap, covers;
  always_comb
    for (int i = 0; i < ENTRIES; i++) begin
      logic [INDEX-1:0] age, load_age;
      age = INDEX'(i) - head_q;                       // distance from the oldest entry
      load_age = load_position_q - head_q;
      older[i] = valid[i] && age < load_age;
      overlap[i] = older[i] && address[i] == load_address_q && (bytes[i] & load_bytes_q) != 4'b0;
      covers[i] = (bytes[i] & load_bytes_q) == load_bytes_q;
    end

  // the youngest overlapping entry: the greatest age among them
  logic             found;
  logic [INDEX-1:0] youngest;
  always_comb begin
    found = 1'b0;
    youngest = '0;
    for (int distance = 0; distance < ENTRIES; distance++) begin
      logic [INDEX-1:0] i;
      i = head_q + INDEX'(distance);
      if (overlap[i]) begin found = 1'b1; youngest = i; end
    end
  end

  always_ff @(posedge clk) begin
    forwarded <= found && covers[youngest];
    blocked <= found && !covers[youngest];
    forward_data <= data[youngest];
  end
endmodule
