// rob: the reorder buffer (spec §4): every micro-op from rename to
// retirement, in program order, with its result once it is done. Its
// entries also hold the results the architectural file doesn't have yet,
// read by tag: a tag is an entry number and the wrap bit it was given with,
// so it names its entry only while the entry is valid with that wrap bit.
// Up to WIDTH allocations and RETIRES retirements a clock; retirement stops
// after a redirect (a branch that went where fetch didn't, a POPF that
// changes the decoded flags, a string batch predicted wrong). The architectural file takes a retirement's result the
// clock after it, so the entry stays valid (readable) that clock too,
// though the head has moved past it. Completions come from the integer
// ports (a value, flags, and a redirect with its target, and whether a
// relative branch fell through), the load port (a value), and the
// store address and store data ports (done alone). Retirement says which
// retiring micro-ops are loads (their load queue entries are freed), store
// data (their stores are committed), and write the decoded flags, and which end their
// instructions (the last, or one marked `exits` that redirects: a REPE's
// exit; a REP's check that redirects to the instruction itself ends none),
// and each one's instruction's length (a refetch's next instruction; for
// the predictor, a branch's fall-through), and each branch's kind and BTB
// note. The results, the fields given at allocation and the targets are kept in block
// RAM (multiport_ram), read a clock ahead: an operand's read with the tag
// given the clock before (its micro-op's grant), retirement's with the
// entries the next head names; a word written at that edge is taken from the
// writes, kept a clock (`passed`). The bits retirement's choice reads
// (valid, done, redirect) are flops.
// A store-address micro-op found writing a code line in flight (M4d2: its
// done says so), and what changes how memory is reached (M6e: what comes
// after is translated as they leave): an INVLPG, a CR3 write under paging, a
// CR0 write that changes PG, CD, NW or WP), a write to what the
// breakpoints and GD read (M6f: DR0-DR3, DR7), a CR0 write that changes MP,
// EM or TS (the decoders' #NM, M6g), and an instruction that may change ES
// (below), make their instruction refetch:
// retirement stops after the
// instruction's last micro-op (`retire_refetch`), as after a redirect, and
// fetch starts again at the next instruction (core.sv). (A load of CS that
// changes CPL needs no refetch: a jump that always redirects follows it, a
// delivery's, IRET's or a ring change's: routine.sv.) A micro-op done
// with `assists` (an eight-byte x87 access not 4-aligned: its instruction's
// first, or FBSTP's after its conversion, which runs again; or one allocated
// so: a stack fault's, x87_decode.sv; or a segment load's descriptor load
// whose accessed bit is clear, load_port.sv) is not retired: retirement stops
// before it (`assist`), and fetch starts again at its instruction, which is
// decoded in its long form. A micro-op done raising an event (an integer
// port's: KIND_EVENT's, the divider's #DE; the load port's, a descriptor's
// check) is not retired either: retirement
// stops before it (`event`), its value (the event_t), its instruction's EIP
// and length given, and the front end delivers it (step4_plan.md M6c1). So
// is an access whose segment's check failed (`faults`: the load port's, the
// store address's): its event is #GP(0), or #SS(0) through SS, made here
// from the micro-op's segment (step4_plan.md M6c2); either comes before an
// assist the same micro-op would take. Under paging (step4_plan.md M6e) a
// load or a store address done with `page_misses` (its page not mapped for
// it: a load's value the linear address, a store's given by the core, which
// keeps the oldest; `supervisor` its privilege's, `page_writes` whether it
// is a write's), or a fetch's page miss (allocated so, decoder.sv: its
// address its last byte fetched, through CS's base), is not retired either:
// retirement stops before it (`page_walk`), and the core walks the tables
// with fetch started again at its instruction. Before all, CS's limit: a micro-op
// whose instruction's bytes fetched by it (uop_t's `fetched`, as an offset)
// end past the limit raises #GP(0), done or not (step4_plan.md M6c2c: the
// model's fetch). The limit comes a clock late (core.sv's `code_bound`), so
// retirement stops after a micro-op that loads CS and pauses the next clock.
// An x87 micro-op whose unmasked exception keeps its instruction's
// destination (step4_plan.md M5d1; the control word's masks as retirement
// leaves them, `retired_masks`, from the micro-ops writing CONTROL): IE, DE
// or ZE, a load's IE alone (its DE loads), a store's data's IE, OE or UE.
// An operation's IE, DE or ZE comes before its result (the x87's order), so
// it retires without the result's OE, UE, PE and round-up (C1), as the host
// raises none of them then; nor does the rest of a kept instruction (a
// flow's FLOATX, after its class step).
// It and the rest of its instruction retire `retire_kept` (commit writes
// none of their values but the temporaries' (is_x87_temporary: the rest of
// the instruction may read them), nor the stack's change, nor their stores), and the
// instruction refetches the next, as a code write's does; so does one that
// raises `unchanged` (a trigonometric instruction out of range: its C2
// alone). A suppressed store raises no segment fault (the model checks none):
// a store address's fault waits for the data after it when that converts.
// The x87's results (80 bits, step4_plan.md M5) are kept beside the others
// in a RAM of their own, written by the x87 port and the load port, read by
// the x87 port's operands and by retirement; and, read by retirement, the
// flags each raised (x87_raised_t), and an access's operand offset (an x87
// memory micro-op's, FDP's: its `data_pointer`) with the data breakpoints it
// matched (M6f: an access through a segment's, `watched`), written by the
// port that finds them. While debugging (M6f: TF, or a breakpoint enabled)
// retirement takes one micro-op a clock (`one_at_a_time`), so that every
// instruction starts at the head and ends alone in its clock (core.sv).
// A micro-op with no work for a port is done as it is allocated
// (hpro_pkg's done_at_allocation); an x87 state word's (KIND_X87_STATE),
// whose value commit makes from the architectural state, retires only
// first or second in its clock, after micro-ops of its own instruction (an
// image's two), so that state is whole when it commits (and its consumers
// wake: hpro_pkg's wakeup_t).
// The head is at a boundary (`boundary`, step4_plan.md M6d) when none of its
// instruction's micro-ops has retired, or the last retired ended a REP
// string's batch (AFTER_BATCH), and its fields are read: an external event
// may be taken before it.
module rob
  import hpro_pkg::*;
#(
  parameter int WIDTH   = 3,                  // allocations a clock
  parameter int RETIRES = 3,                  // retirements a clock
  parameter int PORTS   = 2,                  // integer ports reporting completions
  parameter int DONES   = 2,                  // ports reporting completions without a result
  parameter int READS   = 6,                  // operand reads by tag
  parameter int X87_READS = 2,                // x87 operand reads by tag
  parameter int X87_WRITES = 2,               // x87 results: [0] the x87 port's, [1] the load port's
  parameter int RAISE_WRITES = 3,             // raised flags: the x87 port's, the load port's, the store data port's
  parameter int OFFSET_WRITES = 2             // operand offsets: the load port's, the store address port's
) (
  input  logic                         clk,
  input  logic                         reset,
  input  logic                         flush,
  input  logic                         hold,          // no retirement this clock (a redirect is under way)
  input  logic [31:0]                  cr0,           // the committed CR0 (its memory bits: a write that changes
                                                      // them refetches)
  input  logic                         one_at_a_time, // retire one micro-op a clock (while debugging: M6f)
  // allocation (allocate[k] only with allocate[k - 1])
  input  logic [WIDTH-1:0]             allocate,
  input  register_t [WIDTH-1:0]        allocate_destination,
  input  logic [WIDTH-1:0]             allocate_writes_flags,
  input  logic [WIDTH-1:0]             allocate_writes_decoded_flags,   // the decoded flags from the value (CLD, STD, CLI, STI, POPF)
  input  logic [WIDTH-1:0][31:0]       allocate_eip,
  input  logic [WIDTH-1:0][3:0]        allocate_code_hits,     // the instruction breakpoints its first byte matches
                                                               // (M6f: compared as allocated, off retirement's path)
  input  logic [WIDTH-1:0]             allocate_last,          // the instruction's last micro-op
  input  logic [WIDTH-1:0]             allocate_exits,         // ... or its last when it redirects (uop_t)
  input  commit_action_t [WIDTH-1:0]   allocate_commit_action, // what it does as it commits (uop_t)
  input  logic [WIDTH-1:0]             allocate_load,
  input  logic [WIDTH-1:0]             allocate_store,         // a store's data
  input  branch_t [WIDTH-1:0]          allocate_branch,        // an instruction's branch (uop_t)
  input  logic [WIDTH-1:0][3:0]        allocate_length,        // ... its instruction's length
  input  logic [WIDTH-1:0][32:0]       allocate_fetched_last,  // ... its last byte fetched by it, as an offset
                                                               // (0: none checked)
  input  logic [32:0]                  code_bound,             // CS's limit, a clock late (core.sv)
  input  btb_note_t [WIDTH-1:0]        allocate_btb,           // ... the BTB's entry as fetch found it
  input  code_position_t [WIDTH-1:0]   allocate_code_tail,     // ... its tail in the code lines (front_state_t)
  input  logic [WIDTH-1:0]             allocate_done,          // done as it is allocated (no port's work)
  input  logic [WIDTH-1:0]             allocate_state_made,    // an x87 state word's (KIND_X87_STATE)
  input  x87_state_t [WIDTH-1:0]       allocate_x87_state,     // ... its word, or an image's load's (uop_t)
  input  x87_effect_t [WIDTH-1:0]      allocate_x87,           // an x87 instruction's effect (uop_t)
  input  logic [WIDTH-1:0]             allocate_data_pointer,  // FDP takes its offset (uop_t)
  input  segment_t [WIDTH-1:0]         allocate_segment,       // ... and FDS its segment's selector
  input  logic [WIDTH-1:0]             allocate_watched,       // an access through a segment: its matches written
                                                               // (M6f: a load's, not a port's or a touch's; a
                                                               // store address's)
  input  logic [WIDTH-1:0]             allocate_raises,        // its port writes the flags it raises (raises_x87)
  input  logic [WIDTH-1:0]             allocate_assists,       // it takes the assist (a stack fault's, uop_t)
  input  logic [WIDTH-1:0]             allocate_page_misses,   // its fetch's page miss (uop_t's fetch_misses)
  input  logic [WIDTH-1:0]             allocate_waits,         // its instruction waits (uop_t's): #MF ...
  input  logic                         x87_pending,            // ... while ES, as commit leaves it, is set
  input  logic [31:0]                  fetch_base,             // CS's base (a fetch's page miss's address)
  input  after_t [WIDTH-1:0]           allocate_after,         // the boundary after it (uop_t's)
  output tag_t [WIDTH-1:0]             new_tag,       // the tags the allocations take
  output logic                         room,          // WIDTH entries are free (a flop)
  // completion
  input  logic [PORTS-1:0]             complete,
  input  tag_t [PORTS-1:0]             complete_tag,
  input  logic [PORTS-1:0][31:0]       complete_value,
  input  flags_t [PORTS-1:0]           complete_flags,
  input  logic [PORTS-1:0]             complete_redirect,       // a redirect: a jump taken, a POPF changing the decoded flags
  input  logic [PORTS-1:0][31:0]       complete_target,
  input  logic [PORTS-1:0]             complete_raises,         // ... an event (its value the event_t)
  input  logic [PORTS-1:0]             complete_fell_through,   // ... a relative branch not taken: the target its
                                                                // taken one
  input  logic                         load_done,              // a load in its write stage: done now, its
  input  tag_t                         load_done_tag,          // outcome written a clock later (load_complete)
  input  logic                         load_complete,
  input  tag_t                         load_complete_tag,
  input  logic [31:0]                  load_complete_value,
  input  logic                         load_complete_assists,  // ... its instruction takes the assist
  input  logic                         load_complete_faults,   // ... its segment's check failed
  input  logic                         load_complete_raises,   // ... its descriptor's check failed (an event)
  input  logic                         load_complete_page_misses,  // ... its page isn't mapped (M6e)
  input  logic                         load_complete_supervisor,   // ... a linear access: supervisor
  input  logic                         load_complete_page_writes,  // ... its walk a write's
  input  logic [DONES-1:0]             done_complete,
  input  tag_t [DONES-1:0]             done_complete_tag,
  input  logic [DONES-1:0]             done_writes_code,       // ... its store writes a code line in flight
  input  logic [DONES-1:0]             done_assists,           // ... its instruction takes the assist
  input  logic [DONES-1:0]             done_faults,            // ... its segment's check failed
  input  logic [DONES-1:0]             done_page_misses,       // ... its page isn't mapped for its write (M6e)
  input  logic [DONES-1:0]             done_supervisor,        // ... a linear access: supervisor
  input  logic [31:0]                  store_miss_linear,      // the oldest store's page miss: its address
  input  logic [X87_WRITES-1:0]        x87_complete,           // an x87 result (the load's done by load_complete)
  input  tag_t [X87_WRITES-1:0]        x87_complete_tag,
  input  x87_word_t [X87_WRITES-1:0]   x87_complete_value,
  input  logic [RAISE_WRITES-1:0]      raise,                  // the flags a micro-op raised (raises_x87)
  input  tag_t [RAISE_WRITES-1:0]      raise_tag,
  input  x87_raised_t [RAISE_WRITES-1:0] raised,
  input  logic [OFFSET_WRITES-1:0]     offset_write,           // an access's operand offset (FDP's), and above it
  input  tag_t [OFFSET_WRITES-1:0]     offset_tag,             // the data breakpoints it matched (M6f)
  input  logic [OFFSET_WRITES-1:0][35:0] offset,
  // operand reads, a clock ahead: a hit is the value in the ROB, else it is in the architectural file
  input  tag_t [READS-1:0]             read_tag,      // the tags read next clock
  output logic [READS-1:0]             read_hit,
  output logic [READS-1:0][31:0]       read_value,
  output flags_t [READS-1:0]           read_flags,
  input  tag_t [X87_READS-1:0]         x87_read_tag,  // (x87 values: the same, a clock ahead)
  output logic [X87_READS-1:0]         x87_read_hit,
  output x87_word_t [X87_READS-1:0]    x87_read_value,
  // retirement: the oldest entries, once done, in order
  output logic [RETIRES-1:0]           retire,
  output tag_t [RETIRES-1:0]           retire_tag,
  output register_t [RETIRES-1:0]      retire_destination,
  output logic [RETIRES-1:0]           retire_writes_flags,
  output logic [RETIRES-1:0]           retire_writes_decoded_flags,
  output commit_action_t [RETIRES-1:0] retire_commit_action,
  output logic [RETIRES-1:0][31:0]     retire_value,
  output flags_t [RETIRES-1:0]         retire_flags,
  output logic [RETIRES-1:0][31:0]     retire_eip,
  output logic [RETIRES-1:0]           retire_redirect,
  output logic [RETIRES-1:0]           retire_refetch,         // an instruction's last, whose store wrote code
                                                                // or whose destination is kept
  output logic [RETIRES-1:0]           retire_kept,            // its instruction's destination is kept (M5d1)
  output logic [RETIRES-1:0][31:0]     retire_target,
  output logic [RETIRES-1:0]           retire_fell_through,
  output logic [RETIRES-1:0]           retire_last,
  output logic [RETIRES-1:0]           retire_load,
  output logic [RETIRES-1:0]           retire_store,
  output branch_t [RETIRES-1:0]        retire_branch,
  output logic [RETIRES-1:0][3:0]      retire_length,
  output btb_note_t [RETIRES-1:0]      retire_btb,
  output code_position_t [RETIRES-1:0] retire_code_tail,
  output x87_word_t [RETIRES-1:0]      retire_x87_value,
  output x87_effect_t [RETIRES-1:0]    retire_x87,
  output x87_raised_t [RETIRES-1:0]    retire_raised,
  output logic [RETIRES-1:0]           retire_data_pointer,
  output segment_t [RETIRES-1:0]       retire_segment,
  output logic [RETIRES-1:0][31:0]     retire_offset,
  output logic [RETIRES-1:0][3:0]      retire_matches,         // the data breakpoints its access matched (M6f)
  output logic [3:0]                   head_code_hits,         // the head's (retirement's choice apart)
  output logic [RETIRES-1:0]           retire_state_made,
  output x87_state_t [RETIRES-1:0]     retire_x87_state,
  output after_t [RETIRES-1:0]         retire_after,
  output logic                         boundary,               // the head is at a boundary (above)
  output logic                         assist,                 // the oldest not retiring takes the assist
  output logic [31:0]                  assist_eip,             // ... its instruction's address
  output transfer_form_t               assist_form,            // ... a far transfer's form (a load's assist:
                                                                // its value, load_port.sv), else none
  output logic                         event_raised,           // the oldest not retiring raises an event
  output event_t                       event_value,            // ... its value
  output logic [31:0]                  event_eip,              // ... its instruction's address
  output logic [31:0]                  event_next_eip,         // ... and the next's (a trap's)
  output logic                         page_walk,              // the oldest not retiring missed its page
  output logic [31:0]                  page_walk_linear,       // ... the linear address (CR2's on a #PF)
  output logic                         page_walk_supervisor,   // ... a linear access's: supervisor
  output logic                         page_walk_write,        // ... a write's
  output logic [31:0]                  page_walk_eip           // ... its instruction's address
);
  logic [ROB_ENTRIES-1:0]       valid, wrap, done, redirect, fell_through, writes_code, assists, events, faults;
  logic [ROB_ENTRIES-1:0]       page_misses, supervisor, page_writes;
  logic                         code_written;   // a micro-op retired of the instruction retiring wrote code
  logic                         code_written_next;
  logic                         keeping, keeping_next;   // ... kept its instruction's destination
  logic                         moving, moving_next;     // ... may have changed ES (#MF's: M6g)
  logic [5:0]                   retired_masks, retired_masks_next;   // the control word's exception masks
  tag_t                         head, tail;   // positions with the wrap bit
  tag_t                         head_next;    // ... head's next clock
  logic [RETIRES-1:0]           released;     // last clock's retirements, cleared now
  logic [RETIRES-1:0][ROB_INDEX-1:0] released_entry;

  // an entry's number, and whether it holds a tag's micro-op
  function automatic logic [ROB_INDEX-1:0] entry(input tag_t t);
    entry = t[ROB_INDEX-1:0];
  endfunction
  function automatic logic holds(input tag_t t, input logic [ROB_ENTRIES-1:0] v, input logic [ROB_ENTRIES-1:0] w);
    holds = v[entry(t)] && w[entry(t)] == t[ROB_INDEX];
  endfunction

  always_comb for (int k = 0; k < WIDTH; k++) new_tag[k] = tail + tag_t'(k);

  // the block RAMs: the results (the integer ports', then the load's) read by the operand reads, then by
  // retirement; the fields given at allocation, and the integer ports' targets, read by retirement
  typedef struct packed {
    logic [31:0] value;
    flags_t      flags;                       // (a load's: none, never read)
  } result_t;
  typedef struct packed {
    register_t   destination;
    logic        writes_flags, writes_decoded_flags, last, exits, load, store;
    commit_action_t commit_action;
    logic [31:0] eip;
    logic [3:0]  code_hits;
    branch_t     branch;
    logic [3:0]  length;
    logic [32:0] fetched_last;
    btb_note_t   btb;
    code_position_t code_tail;
    logic        state_made;
    x87_state_t  x87_state;
    logic        data_pointer, raises, watched, waits;
    segment_t    segment;
    x87_effect_t x87;
    after_t      after;
  } allocated_t;
  localparam int RESULT_READS = READS + RETIRES;
  logic [PORTS:0]                          result_write;
  logic [PORTS:0][ROB_INDEX-1:0]           result_entry;
  result_t [PORTS:0]                       result_written;
  logic [RESULT_READS-1:0][ROB_INDEX-1:0]  result_address;
  result_t [RESULT_READS-1:0]              result_read;
  logic [RETIRES-1:0][ROB_INDEX-1:0]       next_oldest;    // the entries next clock's head names
  allocated_t [WIDTH-1:0]                  allocated_written;
  allocated_t [RETIRES-1:0]                allocated_read;
  logic [RETIRES-1:0][31:0]                target_read;
  always_comb begin
    for (int p = 0; p < PORTS; p++) begin
      result_write[p] = complete[p];
      result_entry[p] = entry(complete_tag[p]);
      result_written[p].value = complete_value[p];
      result_written[p].flags = complete_flags[p];
    end
    result_write[PORTS] = load_complete;
    result_entry[PORTS] = entry(load_complete_tag);
    result_written[PORTS].value = load_complete_value;
    result_written[PORTS].flags = '0;
    for (int k = 0; k < RETIRES; k++) next_oldest[k] = entry(head_next + tag_t'(k));
    for (int r = 0; r < READS; r++) result_address[r] = entry(read_tag[r]);
    for (int k = 0; k < RETIRES; k++) result_address[READS + k] = next_oldest[k];
    for (int k = 0; k < WIDTH; k++) begin   // (field by field: Quartus takes no assignment pattern of variables)
      allocated_written[k].destination = allocate_destination[k];
      allocated_written[k].writes_flags = allocate_writes_flags[k];
      allocated_written[k].writes_decoded_flags = allocate_writes_decoded_flags[k];
      allocated_written[k].last = allocate_last[k];
      allocated_written[k].exits = allocate_exits[k];
      allocated_written[k].commit_action = allocate_commit_action[k];
      allocated_written[k].load = allocate_load[k];
      allocated_written[k].store = allocate_store[k];
      allocated_written[k].eip = allocate_eip[k];
      allocated_written[k].code_hits = allocate_code_hits[k];
      allocated_written[k].branch = allocate_branch[k];
      allocated_written[k].length = allocate_length[k];
      allocated_written[k].fetched_last = allocate_fetched_last[k];
      allocated_written[k].btb = allocate_btb[k];
      allocated_written[k].code_tail = allocate_code_tail[k];
      allocated_written[k].state_made = allocate_state_made[k];
      allocated_written[k].x87_state = allocate_x87_state[k];
      allocated_written[k].data_pointer = allocate_data_pointer[k];
      allocated_written[k].segment = allocate_segment[k];
      allocated_written[k].watched = allocate_watched[k];
      allocated_written[k].waits = allocate_waits[k];
      allocated_written[k].raises = allocate_raises[k];
      allocated_written[k].x87 = allocate_x87[k];
      allocated_written[k].after = allocate_after[k];
    end
  end
  // the entries written this clock
  logic [PORTS-1:0][ROB_INDEX-1:0] completing;
  logic [DONES-1:0][ROB_INDEX-1:0] finishing;
  logic [ROB_INDEX-1:0]            loading, load_finishing;   // the load's result's entry, its write stage's
  logic [WIDTH-1:0][ROB_INDEX-1:0] allocating;
  multiport_ram #(.WORDS(ROB_ENTRIES), .WIDTH($bits(result_t)), .WRITES(PORTS + 1), .READS(RESULT_READS)) u_results (
    .clk, .write(result_write), .write_address(result_entry), .write_data(result_written),
    .read_address(result_address), .read_data(result_read));
  multiport_ram #(.WORDS(ROB_ENTRIES), .WIDTH($bits(allocated_t)), .WRITES(WIDTH), .READS(RETIRES)) u_allocated (
    .clk, .write(allocate), .write_address(allocating), .write_data(allocated_written),
    .read_address(next_oldest), .read_data(allocated_read));
  multiport_ram #(.WORDS(ROB_ENTRIES), .WIDTH(32), .WRITES(PORTS), .READS(RETIRES)) u_targets (
    .clk, .write(complete), .write_address(result_entry[PORTS-1:0]), .write_data(complete_target),
    .read_address(next_oldest), .read_data(target_read));
  // the x87's results, read by the x87 port's operands, then by retirement; the flags they raised and the
  // operand offsets, by retirement
  localparam int X87_RESULT_READS = X87_READS + RETIRES;
  logic [X87_RESULT_READS-1:0][ROB_INDEX-1:0] x87_address;
  x87_word_t [X87_RESULT_READS-1:0]          x87_read;
  logic [X87_WRITES-1:0][ROB_INDEX-1:0]      x87_completing;
  logic [RAISE_WRITES-1:0][ROB_INDEX-1:0]    raise_entry;
  logic [OFFSET_WRITES-1:0][ROB_INDEX-1:0]   offset_entry;
  always_comb begin
    for (int r = 0; r < X87_READS; r++) x87_address[r] = entry(x87_read_tag[r]);
    for (int k = 0; k < RETIRES; k++) x87_address[X87_READS + k] = next_oldest[k];
    for (int w = 0; w < X87_WRITES; w++) x87_completing[w] = entry(x87_complete_tag[w]);
    for (int w = 0; w < RAISE_WRITES; w++) raise_entry[w] = entry(raise_tag[w]);
    for (int w = 0; w < OFFSET_WRITES; w++) offset_entry[w] = entry(offset_tag[w]);
  end
  current_ram #(.WORDS(ROB_ENTRIES), .WIDTH($bits(x87_word_t)), .WRITES(X87_WRITES), .READS(X87_RESULT_READS))
    u_x87 (.clk, .reset, .write(x87_complete), .write_address(x87_completing), .write_data(x87_complete_value),
           .read_address(x87_address), .read_data(x87_read));
  x87_raised_t [RETIRES-1:0] raised_read;
  current_ram #(.WORDS(ROB_ENTRIES), .WIDTH($bits(x87_raised_t)), .WRITES(RAISE_WRITES), .READS(RETIRES)) u_raised (
    .clk, .reset, .write(raise), .write_address(raise_entry), .write_data(raised),
    .read_address(next_oldest), .read_data(raised_read));
  logic [RETIRES-1:0][35:0] offset_read;
  assign head_code_hits = allocated_read[0].code_hits;
  current_ram #(.WORDS(ROB_ENTRIES), .WIDTH(36), .WRITES(OFFSET_WRITES), .READS(RETIRES)) u_offsets (
    .clk, .reset, .write(offset_write), .write_address(offset_entry), .write_data(offset),
    .read_address(next_oldest), .read_data(offset_read));

  // last clock's result writes, which the reads of their entries now missed
  logic [PORTS:0]                passed;
  logic [PORTS:0][ROB_INDEX-1:0] passed_entry;
  result_t [PORTS:0]             passed_result;
  logic [PORTS-1:0][31:0]        passed_target;
  always_ff @(posedge clk) begin
    passed <= reset ? '0 : result_write;
    passed_entry <= result_entry;
    passed_result <= result_written;
    passed_target <= complete_target;
  end
  function automatic result_t result_of(input result_t read, input logic [ROB_INDEX-1:0] e);
    result_of = read;
    for (int w = 0; w <= PORTS; w++) if (passed[w] && passed_entry[w] == e) result_of = passed_result[w];
  endfunction
  function automatic logic [31:0] target_of(input logic [31:0] read, input logic [ROB_INDEX-1:0] e);
    target_of = read;
    for (int w = 0; w < PORTS; w++) if (passed[w] && passed_entry[w] == e) target_of = passed_target[w];
  endfunction

  // operand reads: the tags given last clock
  tag_t [READS-1:0] reading;
  tag_t [X87_READS-1:0] x87_reading;
  always_ff @(posedge clk) begin
    reading <= read_tag;
    x87_reading <= x87_read_tag;
  end
  always_comb begin
    for (int r = 0; r < READS; r++) begin
      automatic result_t result = result_of(result_read[r], entry(reading[r]));
      read_hit[r] = holds(reading[r], valid, wrap);
      read_value[r] = result.value;
      read_flags[r] = result.flags;
    end
    for (int r = 0; r < X87_READS; r++) begin
      x87_read_hit[r] = holds(x87_reading[r], valid, wrap);
      x87_read_value[r] = x87_read[r];
    end
  end

  // (an entry retires no sooner than two clocks after its allocation: the fields given then are in the RAM. So
  // one done as it is allocated is marked done a clock later: born_done; and CS's limit, checked done or not,
  // skips the entries allocated the clock before: born)
  logic [WIDTH-1:0]                born, born_done;
  logic [WIDTH-1:0][ROB_INDEX-1:0] born_entry;
  function automatic logic newborn(input logic [ROB_INDEX-1:0] e);
    newborn = 1'b0;
    for (int k = 0; k < WIDTH; k++) if (born[k] && born_entry[k] == e) newborn = 1'b1;
  endfunction
  // retirement: each of the oldest entries in turn while they are done, none after a redirect, a refetch or
  // a load of CS (nor the clock after that: code_settling), and not one that takes the assist or raises an event
  logic [RETIRES-1:0][ROB_INDEX-1:0] oldest;
  logic code_settling, code_settling_next;
  logic between, between_next;                     // no micro-op of the head's instruction (batch) retired
  // a store's data's unmasked exception that suppresses it (IE, OE or UE: the x87's rule)
  function automatic logic suppresses(input x87_raised_t data_raised, input logic [5:0] masks);
    automatic logic [5:0] unmasked = data_raised.exceptions & ~masks;
    suppresses = unmasked[X87_IE] || unmasked[X87_OE] || unmasked[X87_UE];
  endfunction
  always_ff @(posedge clk) code_settling <= !reset && code_settling_next;
  always_ff @(posedge clk) between <= reset || flush || between_next;
  assign boundary = between && valid[entry(head)] && !newborn(entry(head)) && !code_settling;
  // a load's outcome is written a clock after its done (load_complete: the load's result), so a load retiring
  // the clock after its done takes it as it is written: each retiring slot's entry, that write over it (the
  // load's x87 value and raised flags: x87_complete's and raise's [1])
  logic [RETIRES-1:0]        slot_loading, slot_assists, slot_faults, slot_events, slot_page_misses, slot_supervisor;
  logic [RETIRES-1:0]        slot_page_writes;
  x87_raised_t [RETIRES-1:0] slot_raised;
  logic [RETIRES-1:0][31:0]  slot_next_eip;     // (each slot's, beside retirement's choice, not after it)
  always_comb
    for (int k = 0; k < RETIRES; k++) begin
      slot_next_eip[k] = allocated_read[k].eip + 32'(allocated_read[k].length);
      slot_loading[k] = load_complete && loading == entry(head + tag_t'(k));
      slot_assists[k] = slot_loading[k] ? load_complete_assists : assists[entry(head + tag_t'(k))];
      slot_faults[k] = slot_loading[k] ? load_complete_faults : faults[entry(head + tag_t'(k))];
      slot_events[k] = slot_loading[k] ? load_complete_raises : events[entry(head + tag_t'(k))];
      slot_page_misses[k] = slot_loading[k] ? load_complete_page_misses : page_misses[entry(head + tag_t'(k))];
      slot_supervisor[k] = slot_loading[k] ? load_complete_supervisor : supervisor[entry(head + tag_t'(k))];
      slot_page_writes[k] = slot_loading[k] ? load_complete_page_writes : page_writes[entry(head + tag_t'(k))];
      slot_raised[k] = slot_loading[k] && raise[1] ? raised[1] : raised_read[k];
    end
  function automatic logic writes(input register_t destination, input int number);
    writes = destination.valid && destination.number == register_number_t'(number);
  endfunction
  function automatic logic breakpoints_written(input register_t destination);   // DR0-DR3, DR7 (M6f)
    breakpoints_written = destination.valid && (destination.number >= register_number_t'(DR0)
                                                && destination.number < register_number_t'(DR0 + 4)
                                                || destination.number == register_number_t'(DR7));
  endfunction
  always_comb begin
    logic       going, written, keeps, translates, watches, moves, presence;
    logic [31:0] modes;                              // CR0 as the retirements before leave it (its memory bits)
    logic       ended;                               // an instruction ended before, this clock
    logic [5:0] masks, unmasked;
    logic       before_result;                       // an operation's unmasked IE, DE or ZE
    going = !hold && !code_settling;
    code_settling_next = 1'b0;
    between_next = between;
    written = code_written;
    translates = 1'b0;
    watches = 1'b0;
    modes = cr0;
    code_written_next = code_written;
    keeps = keeping;
    keeping_next = keeping;
    moves = moving;
    moving_next = moving;
    presence = 1'b0;
    masks = retired_masks;
    assist = 1'b0;
    assist_eip = '0;
    assist_form = '0;
    event_raised = 1'b0;
    event_value = '0;
    event_eip = '0;
    event_next_eip = '0;
    page_walk = 1'b0;
    page_walk_linear = '0;
    page_walk_supervisor = 1'b0;
    page_walk_write = 1'b0;
    page_walk_eip = '0;
    ended = 1'b0;
    for (int k = 0; k < RETIRES; k++) begin
      automatic result_t result;
      automatic logic past_limit, loads_code, waiting, loads_status, clears_status;
      automatic int   n = (k + 1) % RETIRES;
      automatic logic converts, suppressed, faulting, deferred;
      retire_tag[k] = head + tag_t'(k);
      oldest[k] = entry(retire_tag[k]);
      result = slot_loading[k] ? result_written[PORTS] : result_of(result_read[READS + k], oldest[k]);
      past_limit = allocated_read[k].fetched_last > code_bound && !newborn(oldest[k]);
      loads_code = allocated_read[k].commit_action.kind == COMMIT_SEGMENT
                && allocated_read[k].commit_action.segment == SEGMENT_CS;
      // #MF (M6g): an instruction that waits, while ES is set, faults as its first micro-op retires, done or not,
      // after a fetch's fault and before its own (the model's: after its bytes, before its operand)
      waiting = allocated_read[k].waits && x87_pending && !newborn(oldest[k]);
      // a store's fault and its data: an x87 store's data, the micro-op after its address, converts and raises;
      // its own unmasked exception suppresses the store, and with it the fault (the model checks no store it
      // suppresses), as one earlier in the instruction does (`keeps`); the fault waits for that data, seen done
      // in the next slot (the last slot's: a clock later)
      converts = k + 1 < RETIRES && allocated_read[n].store && allocated_read[n].raises;
      suppressed = keeps || converts && valid[oldest[n]] && done[oldest[n]] && suppresses(slot_raised[n], masks);
      faulting = slot_faults[k] && !suppressed;
      deferred = faulting && !allocated_read[k].last
              && (k + 1 == RETIRES || converts && !(valid[oldest[n]] && done[oldest[n]]));
      if (going && valid[oldest[k]] && done[oldest[k]] && slot_assists[k] && !slot_faults[k]
          && !slot_events[k] && !past_limit && !waiting) begin
        assist = 1'b1;
        assist_eip = allocated_read[k].eip;
        if (allocated_read[k].load) assist_form = transfer_form_t'(result.value);
      end
      if (going && valid[oldest[k]]
          && (past_limit || waiting || done[oldest[k]] && (slot_events[k] || faulting && !deferred))) begin
        event_raised = 1'b1;
        event_value = waiting && !past_limit ? '{vector_number: VECTOR_MF, default: '0}
                    : past_limit || faulting
                    ? '{vector_number: !past_limit && allocated_read[k].segment == SEGMENT_SS ? VECTOR_SS
                                                                                            : VECTOR_GP,
                        has_code: 1'b1, default: '0}
                    : event_t'(result.value);
        event_eip = allocated_read[k].eip;
        event_next_eip = slot_next_eip[k];
      end
      if (going && valid[oldest[k]] && done[oldest[k]] && slot_page_misses[k] && !past_limit && !waiting) begin
        page_walk = 1'b1;
        page_walk_linear = allocated_read[k].load ? result.value
                         : slot_page_writes[k] ? store_miss_linear : allocated_read[k].fetched_last[31:0] + fetch_base;
        page_walk_supervisor = slot_supervisor[k];
        page_walk_write = slot_page_writes[k];
        page_walk_eip = allocated_read[k].eip;
      end
      going = going && valid[oldest[k]] && done[oldest[k]] && !(slot_assists[k] && !slot_faults[k])
           && !slot_events[k] && !faulting && !past_limit && !waiting && !slot_page_misses[k]
           && !((ended || k > 1) && allocated_read[k].state_made);
      ended = ended || allocated_read[k].last;
      retire[k] = going;
      retire_last[k] = allocated_read[k].last || redirect[oldest[k]] && allocated_read[k].exits;
      if (going) between_next = retire_last[k] || allocated_read[k].after == AFTER_BATCH;
      written = written || writes_code[oldest[k]];
      translates = translates || allocated_read[k].commit_action.kind == COMMIT_INVLPG
                   || writes(allocated_read[k].destination, CR3) && modes[CR0_PG]
                   || writes(allocated_read[k].destination, CR0) && (result.value & CR0_MEMORY) != (modes & CR0_MEMORY);
      watches = watches || breakpoints_written(allocated_read[k].destination);
      presence = presence || writes(allocated_read[k].destination, CR0) && (result.value & CR0_X87) != (modes & CR0_X87);
      retire_raised[k] = allocated_read[k].raises ? slot_raised[k] : '0;
      unmasked = retire_raised[k].exceptions & ~masks;
      before_result = !allocated_read[k].store && !allocated_read[k].load
                   && (unmasked[X87_IE] || unmasked[X87_DE] || unmasked[X87_ZE]);
      if (before_result || keeps) begin                  // (kept: no result, so none of its flags; a flow's
        retire_raised[k].exceptions[X87_OE] = 1'b0;     // FLOATX after its class step's)
        retire_raised[k].exceptions[X87_UE] = 1'b0;
        retire_raised[k].exceptions[X87_PE] = 1'b0;
        retire_raised[k].round_up = 1'b0;
        unmasked = retire_raised[k].exceptions & ~masks;
      end
      keeps = keeps || retire_raised[k].unchanged || before_result
                    || (allocated_read[k].store ? suppresses(retire_raised[k], masks)
                    : allocated_read[k].load && unmasked[X87_IE]);
      // ES as commit leaves it is what #MF reads, so an instruction that may change it refetches what follows (as
      // rare as unmasked exceptions are): one raising an exception unmasked while ES is clear, changing the
      // masks, or writing the status word's flags (FNCLEX, FNINIT, an image's load) to another ES
      loads_status = !allocated_read[k].state_made
                  && (allocated_read[k].x87_state == STATE_STATUS || allocated_read[k].x87_state == STATE_STATUS_RESTORED);
      clears_status = allocated_read[k].x87.valid && allocated_read[k].x87.action != STATUS_KEEP;
      moves = moves || unmasked != '0 && !x87_pending
                    || writes(allocated_read[k].destination, CONTROL) && result.value[5:0] != masks
                    || clears_status && x87_pending
                    || loads_status && |(result.value[5:0] & ~masks) != x87_pending;
      retire_kept[k] = keeps;
      retire_refetch[k] = (written || keeps || translates || watches || presence || moves) && retire_last[k];
      if (going) {code_written_next, keeping_next, moving_next} = {written, keeps, moves};   // (its flush clears them)
      if (going && writes(allocated_read[k].destination, CONTROL))
        masks = result.value[5:0];
      if (going && loads_code) code_settling_next = 1'b1;
      if (going && writes(allocated_read[k].destination, CR0)) modes = result.value;
      going = going && !redirect[oldest[k]] && !retire_refetch[k] && !loads_code && !one_at_a_time;
      retire_destination[k] = allocated_read[k].destination;
      retire_writes_flags[k] = allocated_read[k].writes_flags;
      retire_writes_decoded_flags[k] = allocated_read[k].writes_decoded_flags;
      retire_commit_action[k] = allocated_read[k].commit_action;
      retire_value[k] = result.value;
      retire_flags[k] = result.flags;
      retire_eip[k] = allocated_read[k].eip;
      retire_redirect[k] = redirect[oldest[k]];
      retire_target[k] = target_of(target_read[k], oldest[k]);
      retire_fell_through[k] = fell_through[oldest[k]];
      retire_load[k] = allocated_read[k].load;
      retire_store[k] = allocated_read[k].store;
      retire_branch[k] = allocated_read[k].branch;
      retire_length[k] = allocated_read[k].length;
      retire_btb[k] = allocated_read[k].btb;
      retire_code_tail[k] = allocated_read[k].code_tail;
      retire_x87_value[k] = slot_loading[k] && x87_complete[1] ? x87_complete_value[1] : x87_read[X87_READS + k];
      retire_x87[k] = allocated_read[k].x87;
      retire_data_pointer[k] = allocated_read[k].data_pointer;
      retire_offset[k] = offset_read[k][31:0];
      retire_matches[k] = allocated_read[k].watched ? offset_read[k][35:32] : 4'd0;
      retire_segment[k] = allocated_read[k].segment;
      retire_state_made[k] = allocated_read[k].state_made;
      retire_x87_state[k] = allocated_read[k].x87_state;
      retire_after[k] = allocated_read[k].after;
    end
    retired_masks_next = masks;
  end
  // how many bits are set (of up to eight)
  function automatic tag_t count(input logic [7:0] bits);
    count = '0;
    for (int k = 0; k < 8; k++) count = count + tag_t'(bits[k]);
  endfunction

  // (the entries written this clock, declared above)
  always_comb begin
    for (int p = 0; p < PORTS; p++) completing[p] = entry(complete_tag[p]);
    for (int p = 0; p < DONES; p++) finishing[p] = entry(done_complete_tag[p]);
    loading = entry(load_complete_tag);
    load_finishing = entry(load_done_tag);
    for (int k = 0; k < WIDTH; k++) allocating[k] = entry(new_tag[k]);
  end

  // next clock's room: WIDTH free after this clock's allocations and retirements, from compares of the
  // entries in use made ahead (flops) and chosen by those counts (late)
  logic [ROB_ENTRIES:0] used_at_most;
  int                   room_limit;
  always_comb begin
    for (int n = 0; n <= ROB_ENTRIES; n++) used_at_most[n] = tag_t'(tail - head) <= tag_t'(n);
    room_limit = ROB_ENTRIES - WIDTH;
    for (int k = 0; k < WIDTH; k++) room_limit = room_limit - int'(allocate[k]);
    for (int k = 0; k < RETIRES; k++) room_limit = room_limit + int'(retire[k]);
  end

  assign head_next = reset || flush ? '0 : head + count(8'(retire));

  always_ff @(posedge clk) begin
    room <= reset || flush || used_at_most[room_limit];
    code_written <= !(reset || flush) && code_written_next;
    keeping <= !(reset || flush) && keeping_next;
    moving <= !(reset || flush) && moving_next;
    retired_masks <= reset ? 6'h3F : retired_masks_next;
    born <= reset || flush ? '0 : allocate;
    born_done <= reset || flush ? '0 : allocate & allocate_done;
    born_entry <= allocating;
    if (reset || flush) begin
      valid <= '0;
      head <= '0;
      tail <= '0;
      released <= '0;
    end else begin
      for (int p = 0; p < PORTS; p++) begin
        if (complete[p]) begin
          done[completing[p]] <= 1'b1;
          redirect[completing[p]] <= complete_redirect[p];
          events[completing[p]] <= complete_raises[p];
          fell_through[completing[p]] <= complete_fell_through[p];
        end
      end
      if (load_done) done[load_finishing] <= 1'b1;
      if (load_complete) begin
        assists[loading] <= load_complete_assists;
        faults[loading] <= load_complete_faults;
        events[loading] <= load_complete_raises;
        page_misses[loading] <= load_complete_page_misses;
        supervisor[loading] <= load_complete_supervisor;
        page_writes[loading] <= load_complete_page_writes;
      end
      if (x87_complete[0]) done[x87_completing[0]] <= 1'b1;   // (a load's: load_done)
      for (int k = 0; k < WIDTH; k++) if (born_done[k]) done[born_entry[k]] <= 1'b1;
      for (int p = 0; p < DONES; p++)
        if (done_complete[p]) begin
          done[finishing[p]] <= 1'b1;
          writes_code[finishing[p]] <= done_writes_code[p];
          assists[finishing[p]] <= done_assists[p];
          faults[finishing[p]] <= done_faults[p];
          page_misses[finishing[p]] <= done_page_misses[p];
          supervisor[finishing[p]] <= done_supervisor[p];
          page_writes[finishing[p]] <= 1'b1;                      // (a store's walk is a write's)
        end
      for (int k = 0; k < RETIRES; k++)
        if (released[k]) valid[released_entry[k]] <= 1'b0;
      released <= retire;
      released_entry <= oldest;
      head <= head_next;
      for (int k = 0; k < WIDTH; k++)
        if (allocate[k]) begin
          valid[allocating[k]] <= 1'b1;
          wrap[allocating[k]] <= new_tag[k][ROB_INDEX];
          done[allocating[k]] <= 1'b0;
          redirect[allocating[k]] <= 1'b0;
          writes_code[allocating[k]] <= 1'b0;
          assists[allocating[k]] <= allocate_assists[k];
          events[allocating[k]] <= 1'b0;
          faults[allocating[k]] <= 1'b0;
          page_misses[allocating[k]] <= allocate_page_misses[k];
          supervisor[allocating[k]] <= 1'b0;
          page_writes[allocating[k]] <= 1'b0;
        end
      tail <= tail + count(8'(allocate));
    end
  end
endmodule

