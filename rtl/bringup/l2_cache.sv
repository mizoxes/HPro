// l2_cache: the Quake board's second-level cache (step4_plan.md M7c), on the board's side of the core's bus,
// in front of DDR4, as a 486 motherboard's external cache: 4 ways of SETS 32-byte lines (1 MB), each way's
// lines in UltraRAM as two 128-bit halves (ultra_ram.sv), its tags (bits 25:18 of the board's 64 MB and a valid
// bit) in block RAM. The way replaced is the next of one counter for all sets.
//   a line read  the board asks for a 16-byte half (read, held until read_done): the tags and the data are
//                read at once; on a hit the half is there three clocks after the ask. On a miss the line is
//                asked of DDR4 (once read_allowed: no write to it is still on its way there) as one WRAP
//                burst of two 128-bit beats, the asked-for half first: it is served from the first beat (and
//                written into the way), the other half written from the second, the tag with it;
//   a write      write-through, no allocation: a dword the board sends on to DDR4 is written into a line
//                that holds it (two clocks: its tags read, then the hit way written); the board hands one over
//                only while the cache is idle (`idle`), and a line read waits for the writes before it;
//   reset        the tags cleared, a set a clock (`idle` low meanwhile): DDR4 may have changed under the
//                lines (the host loads it while the core is held, as the core's reset holds this one).
// DDR4 is always current, so nothing is ever written back.
module l2_cache #(
  parameter logic [31:0] DDR_BASE = 32'h1000_0000,  // the board's address 0 in DDR4
  parameter int          SETS = 8192                // 32-byte lines a way (8192: 256 KB a way, 1 MB)
) (
  input  logic          clk,
  input  logic          reset,
  output logic          idle,                       // cleared, and neither reading a line nor writing
  // a line read: the 16-byte half at read_line (byte address bits 25:4)
  input  logic          read,
  input  logic [25:4]   read_line,
  input  logic          read_allowed,               // DDR4 may be asked for its line
  output logic          read_done,                  // read_data is the half, this clock
  output logic [127:0]  read_data,
  // a write on its way to DDR4
  input  logic          write,
  input  logic [25:2]   write_dword,
  input  logic [31:0]   write_data,
  input  logic [3:0]    write_lanes,
  // DDR4: an AXI4 read master, a line a burst
  output logic [31:0]   m_axi_araddr,
  output logic [7:0]    m_axi_arlen,
  output logic [1:0]    m_axi_arburst,
  output logic [2:0]    m_axi_arsize,
  output logic          m_axi_arvalid,
  input  logic          m_axi_arready,
  input  logic [127:0]  m_axi_rdata,
  input  logic          m_axi_rvalid,
  output logic          m_axi_rready
);
  localparam int WAYS = 4, SET = $clog2(SETS), TAG = 26 - 5 - SET;
  typedef logic [SET-1:0] set_t;
  typedef struct packed { logic valid; logic [TAG-1:0] tag; } tag_t;

  typedef enum logic [2:0] {CLEARING, IDLE, LOOKUP, COMPARE, ASK, FIRST, SECOND} state_t;
  state_t state;
  set_t   clear_set;
  logic [1:0] victim;
  logic [WAYS-1:0] hit;                             // (COMPARE: each way's tag against the line's)

  // the request in hand: a line read's half, or a write's dword (a write's tags are read as it arrives)
  logic [25:4]  line;                               // (the read's)
  set_t         set;
  logic [TAG-1:0] tag;
  assign set = line[5+SET-1:5];
  assign tag = line[25:5+SET];
  logic         updating;                           // a write's second clock: its tags are out
  logic [25:2]  update_dword;
  logic [31:0]  update_data;
  logic [3:0]   update_lanes;
  set_t         update_set;
  assign update_set = update_dword[5+SET-1:5];

  // ---- the tags: a block RAM a way ----
  set_t tag_read_set;
  assign tag_read_set = write ? write_dword[5+SET-1:5] : read_line[5+SET-1:5];
  tag_t [WAYS-1:0] tags_out;
  logic tag_write;
  set_t tag_write_set;
  tag_t tag_write_value;
  always_comb begin
    tag_write = state == CLEARING || state == FIRST && m_axi_rvalid;
    tag_write_set = state == CLEARING ? clear_set : set;
    tag_write_value = state == CLEARING ? '0 : '{valid: 1'b1, tag: tag};
  end
  genvar w;
  generate
  for (w = 0; w < WAYS; w++) begin : g_tags
    logic [$bits(tag_t)-1:0] tags [SETS];   // (plain words: Vivado makes an array of structs flops, not RAM)
    always_ff @(posedge clk) begin
      if (tag_write && (state == CLEARING || victim == 2'(w))) tags[tag_write_set] <= tag_write_value;
      tags_out[w] <= tags[tag_read_set];
    end
  end
  endgenerate

  // ---- the data: an UltraRAM way of two halves a line ----
  logic [WAYS-1:0][127:0] halves_out;               // the half read at LOOKUP, at COMPARE's end
  logic [WAYS-1:0]        data_write;
  logic [SET:0]           data_write_address;
  logic [15:0]            data_write_bytes;
  logic [127:0]           data_write_value;
  logic                   update_hits;              // (updating: a way holds the write's dword ...
  logic [1:0]             update_way;               // ... this one)
  always_comb begin
    {update_hits, update_way} = '0;
    for (int k = 0; k < WAYS; k++)
      if (tags_out[k].valid && tags_out[k].tag == update_dword[25:5+SET]) {update_hits, update_way} = {1'b1, 2'(k)};
  end
  always_comb begin
    if (updating) begin
      data_write = update_hits ? WAYS'(1) << update_way : '0;
      data_write_address = {update_set, update_dword[4]};
      data_write_bytes = 16'(update_lanes) << (4 * update_dword[3:2]);
      data_write_value = {4{update_data}};
    end else begin
      data_write = (state == FIRST || state == SECOND) && m_axi_rvalid ? WAYS'(1) << victim : '0;
      data_write_address = {set, line[4] ^ (state == SECOND)};
      data_write_bytes = '1;
      data_write_value = m_axi_rdata;
    end
  end
  generate
  for (w = 0; w < WAYS; w++) begin : g_data
    // (the read is asked at IDLE with the ask, and its data is out two clocks later, at COMPARE's end)
    ultra_ram #(.WORDS(2 * SETS)) u_way (
      .clk, .read_address({read_line[5+SET-1:5], read_line[4]}), .read_data(halves_out[w]),
      .write(data_write[w]), .write_address(data_write_address), .write_bytes(data_write_bytes),
      .write_data(data_write_value));
  end
  endgenerate

  // ---- the line read's states ----
  always_comb
    for (int k = 0; k < WAYS; k++) hit[k] = tags_out[k].valid && tags_out[k].tag == tag;
  logic [127:0] hit_half;
  always_comb begin
    hit_half = '0;
    for (int k = 0; k < WAYS; k++) if (hit[k]) hit_half = halves_out[k];
  end
  logic hit_q;                                      // (COMPARE: a hit, its half out at the next clock)
  logic [127:0] hit_half_q;

  assign idle = state == IDLE && !updating;
  assign m_axi_araddr = DDR_BASE + {6'd0, line, 4'd0};
  assign m_axi_arlen = 8'd1;                        // two beats
  assign m_axi_arburst = 2'b10;                     // WRAP: the asked-for half first
  assign m_axi_arsize = 3'd4;                       // 16 bytes a beat
  assign m_axi_arvalid = state == ASK && read_allowed;
  assign m_axi_rready = state == FIRST || state == SECOND;
  always_comb begin
    read_done = state == FIRST && m_axi_rvalid || hit_q;
    read_data = hit_q ? hit_half_q : m_axi_rdata;
  end

  always_ff @(posedge clk) begin
    hit_q <= 1'b0;
    if (reset) begin
      state <= CLEARING;
      {clear_set, victim, updating} <= '0;
    end else begin
      updating <= write;
      if (write) {update_dword, update_data, update_lanes} <= {write_dword, write_data, write_lanes};
      case (state)
        CLEARING: begin
          clear_set <= clear_set + 1'b1;
          if (clear_set == set_t'(SETS - 1)) state <= IDLE;
        end
        // (not at a hit's read_done: the board still asks, as it takes the half)
        IDLE: if (read && !hit_q && !write && !updating) begin line <= read_line; state <= LOOKUP; end
        LOOKUP: state <= COMPARE;                   // (the tags are out; the data a clock later)
        COMPARE:
          if (|hit) begin
            hit_q <= 1'b1;
            hit_half_q <= hit_half;
            state <= IDLE;
          end else state <= ASK;
        ASK: if (m_axi_arvalid && m_axi_arready) state <= FIRST;
        FIRST: if (m_axi_rvalid) state <= SECOND;
        SECOND: if (m_axi_rvalid) begin state <= IDLE; victim <= victim + 1'b1; end
        default: state <= IDLE;
      endcase
    end
  end
endmodule
