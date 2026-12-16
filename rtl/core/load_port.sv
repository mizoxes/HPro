// load_port: the load port after its grant (spec §4), a clock each:
//   read    the address's base and index, and a narrow load's destination
//           register (hpro_pkg's reads_destination), as an integer port
//           reads (its own result among the producers; and, as there,
//           cancelled when granted speculatively by a failure: its own
//           write stage's);
//   address the linear address (a source whose producer was in its
//           finishing stage at read takes its result from its write stage),
//           and beside it, by adders of their own, the dwords before
//           and after it (the store queue's search compares all three); the data
//           cache is asked for its dword and the next. The load wakes its
//           consumers here, early (hpro_pkg's wakeup): they are granted to
//           read as it writes, and take its value as they execute (its
//           result), or to be cancelled as they read;
//   memory  the store queue is searched: the load takes a store's bytes when
//           one older than it covers it, else the cache's; or it is blocked:
//           by a store, or by a miss (the line of the first dword it needs
//           that isn't there);
//   write   the value, at the size (a store's bytes read now), zero-extended
//           or merged into the destination's old value, or in the x87's
//           format (hpro_pkg's x87_format_t; an assist's long form's high
//           dword with the temporary's low), registered as its result (its
//           write into the ROB and the producers' bypass a clock later, as
//           an integer port's write stage); or, blocked (a failure
//           for its consumers), the load is written into its load queue entry
//           to wait (and a miss asks for its line).
// A retry from the load queue (chosen a clock ahead, so the memory queue
// granted no load) takes the port in place of a grant, with its address
// already made: it reads only the register it merges into (by tag: its
// producer is done by then) and passes the address stage by. The
// oldest load's retry (at_head) hits only on a held head access, whose bytes
// the data side gives in place of the cache's, and its miss asks for one
// (data_memory.sv: an uncached line, IN or OUT, or a locked read). IN and
// OUT (their address the port: no segment base, 16 bits), and a locked
// instruction's load (LOAD_LOCKED: its read with LOCK#, D69), never hit and
// never take a store's bytes: they are blocked at once, to wait for the
// head. (At the head every older store is written: the search finds none.)
// An eight-byte load not 4-aligned (an x87 one, or a descriptor's: a fast
// string's are aligned) is done with its instruction to take the assist
// (`w_assists`): it is fetched again in its long form, of dwords
// (decoder.sv, routine.sv). A segment load's descriptor load
// (X87_FORMAT_DESCRIPTOR, step4_plan.md M6b) takes the selector as its
// index, at its offset in the GDT (FFF8h); it takes the assist too when the
// descriptor's accessed bit is clear (its long form sets it, locked), or
// when a far return's selector leaves for an outer level, or a delivery's
// handler is at an inner one; its value then the transfer's form
// (transfer_form_t: the ring-change form's, step4_plan.md M6c4, and which
// descriptor is long); a null selector's, or one's outside the GDT (TI set,
// or past its limit), reads nothing (its value unused: a null one's hidden
// part's zeros come as the selector commits, an outside one faults; it waits
// for no line, no store and, under paging, no walk, as the model reads none)
// and never assists.
// Each access through a segment is checked (segment_check.sv: its offset by
// an adder of its own in the address stage, the compare in the memory
// stage); one that faults is done at once, never blocked (it asks for no
// line), with `w_faults` (#GP(0), SS's #SS(0): the ROB makes the event).
// A retry is never checked: a load that waits passed its check.
// Under paging (step4_plan.md M6e) a memory read whose page is not mapped
// for it in the TLB (data_memory's lookup, its retries' too) is done at once
// as well, with `w_page_misses`, its value the linear address of its first
// byte in that page (the model's CR2): at the ROB's head it stops for the
// page walk, and runs again once the walk has filled the TLB. A locked read
// checks its pages as its store's (its walk then a write's once the page is
// readable), so its lock never waits on a walk. A touch (LOAD_TOUCHES) reads
// nothing, never blocked: the pages of its first byte (its base) and its last
// (its index on: PROTECTION_IMAGE's reach) are checked, then the segment's
// fault of the unit past the reach when it falls short of the immediate
// (`m_short_reach`: the model's order, a unit's page before a later unit's
// segment).
// A descriptor's load whose purpose is checked (hpro_pkg's descriptor_use_t,
// step4_plan.md M6c2b) reads the GDT's limit as its third source; its
// selector (the index before its FFF8h mask), its purpose, and whether the
// selector is outside the GDT go with it (through the load queue for a
// retry), and its write stage checks the descriptor as its bytes arrive
// (descriptor_check.sv): a fault is its event (`w_raises`, its value the
// event_t), but for eight bytes not 4-aligned, which assist instead (their
// long form checks with a dword load of the high half).
module load_port
  import hpro_pkg::*;
(
  input  logic                           clk,
  input  logic                           reset,
  input  logic                           flush,
  // the load granted last clock, and its sources {c, b, a} (c: the register a narrow load merges into)
  input  logic                           issue_valid,
  input  uop_t                           issue_uop,
  input  tag_t                           issue_tag,
  input  logic [2:0]                     issue_in_rob,
  input  tag_t [2:0]                     issue_source,
  input  store_position_t                issue_store,      // the first store younger than it
  input  load_index_t                    issue_load,       // its load queue entry
  input  logic                           issue_speculative, // granted on a ready bit of age 1
  // a retry taking the port this clock (in place of a grant)
  input  logic                           retry,
  input  load_index_t                    retry_load,
  input  tag_t                           retry_tag,
  input  logic [31:0]                    retry_address,
  input  logic [1:0]                     retry_size,
  input  store_position_t                retry_store,
  input  logic                           retry_at_head,    // the oldest load's (a head access)
  input  load_function_t                 retry_function,
  input  x87_format_t                    retry_format,
  input  register_t                      retry_merged,     // the register it merges into (else none)
  input  logic                           retry_merged_in_rob,
  input  tag_t                           retry_merged_source,
  input  descriptor_use_t                retry_purpose,        // a descriptor's: what for, its selector, and whether
  input  logic [15:0]                    retry_selector,   // that is outside the GDT
  input  logic                           retry_outside,
  input  logic                           retry_supervisor,
  // the ROB's answers for its sources (c's tag: the grant's, or the retry's: core.sv reads the ROB with them
  // a clock ahead), the architectural file, the producers' finishing and write stages
  input  logic [2:0]                     read_hit,
  input  logic [2:0][31:0]               read_value,
  input  logic [REGISTERS-1:0][31:0]     architectural,
  input  logic [PRODUCERS-1:0]           all_finishing_valid,
  input  tag_t [PRODUCERS-1:0]           all_finishing_tag,
  input  logic [PRODUCERS-1:0]           all_w_valid,
  input  tag_t [PRODUCERS-1:0]           all_w_tag,
  input  logic [PRODUCERS-1:0][31:0]     all_w_result,
  input  logic [SEGMENTS:0][31:0]        segment_base,   // (SEGMENT_LINEAR's 0)
  input  descriptor_t [SEGMENTS-1:0]     descriptors,    // the hidden parts, as committed (the checks')
  input  breakpoints_t                   breakpoints,    // DR0-DR3 and DR7's, as committed (M6f)
  // the address stage: the early wakeup
  output logic                           a_valid,
  output tag_t                           a_tag,
  // the data cache: asked for a dword and the next in the address stage, answered in the memory stage
  output logic [31:2]                    data_read_dword,
  output logic                           data_read_writes,      // ... a locked read's: its page checked as its
                                                                // store's, so its lock never waits on a walk
  output logic                           data_read_supervisor,  // ... a linear access's: a system table's or an
                                                                // inner stack's (paged as supervisor: M6e)
  output logic [31:2]                    data_read_next_dword,
  output logic                           data_read_at_head, // the oldest load's retry
  input  logic [63:0]                    data_read_bytes,
  input  logic [1:0]                     data_read_hit,    // [0] the dword's line is there, [1] the next's
  input  logic                           data_read_held,   // the oldest load's retry: its head access is held
  input  logic [1:0]                     data_read_mapped, // each dword's page is mapped for the load (M6e)
  input  logic [1:0]                     data_read_readable,   // ... for a read (a locked load checks as a write)
  // the memory stage's search of the store queue
  output logic                           m_valid,
  output tag_t                           m_tag,
  output logic [31:0]                    m_address,
  output logic [31:2]                    m_next_dword,
  output logic [31:2]                    m_previous_dword,
  output logic [1:0]                     m_size,
  output x87_format_t                    m_format,
  output store_position_t                m_store,
  output load_index_t                    m_load,
  input  logic                           forward,          // a store's bytes
  input  logic [STORE_ENTRIES-1:0]       forward_store,    // ... whose
  input  logic [1:0]                     forward_shift,    // ... from its first byte to the load's
  // the store's bytes in the write stage, at the load's first byte
  output logic [STORE_ENTRIES-1:0]       w_forward_store,
  output logic [1:0]                     w_forward_shift,
  input  logic [63:0]                    forward_data,
  input  logic                           blocked,
  input  store_position_t                blocked_on,       // the store it waits for
  input  logic                           blocked_until_written,   // ... to be written (else for its data)
  // the write stage: a load with its value (its finishing stage, for the producers' bypass), or one blocked
  output logic                           w_valid,
  output tag_t                           w_tag,
  output logic [63:0]                    w_bytes,          // a copy load's (hpro_pkg's copies), for its store
  output x87_format_t                    w_format,
  output logic                           w_offset_write,   // an access's first pass through a segment (blocked
  output logic [35:0]                    w_offset,         // or not): the data breakpoints it matches (M6f),
                                                           // and its operand's offset (FDP's)
  output logic                           w_blocked,
  output logic                           w_failed,         // w_blocked again, for its consumers (hpro_pkg's wakeup)
  output logic [31:0]                    w_address,
  output logic [1:0]                     w_size,
  output store_position_t                w_store,
  output load_index_t                    w_load,
  output store_position_t                w_blocked_on,
  output logic                           w_until_written,
  output logic                           w_missed,         // (blocked) by a miss: it waits for a line
  output logic [31:2]                    w_missed_dword,   // ... the first dword it needs that isn't there (the
                                                           // oldest load's: its first, for its head access)
  output logic                           w_at_head,        // the oldest load's retry
  output load_function_t                 w_function,       // a memory read, IN, OUT or a locked read
  output register_t                      w_merged,         // the register it merges into, its producer (for a
  output logic                           w_merged_in_rob,  // retry)
  output tag_t                           w_merged_source,
  output descriptor_use_t                w_purpose,            // (a descriptor's, for a retry)
  output logic [15:0]                    w_selector,
  output logic                           w_outside,
  output logic                           w_supervisor,     // ... a linear access's: supervisor (M6e)
  // its result, the write stage's outcome registered: into the ROB, and the producers' write stage (PRODUCERS)
  output logic                           result_valid,
  output tag_t                           result_tag,
  output logic [31:0]                    result_value,
  output logic                           result_x87,       // the x87's load (its format not none):
  output x87_value_t                     result_x87_value, // ... an x87 value (FLDCW's: in result_value)
  output x87_raised_t                    result_raised,    // ... and the flags it raises
  output logic                           result_assists,   // eight bytes not 4-aligned: the assist
  output logic                           result_faults,    // its segment's check failed (done at once)
  output logic                           result_raises,    // its descriptor's check failed (its value the event_t)
  output logic                           result_page_misses, // its page isn't mapped (its value the linear address)
  output logic                           result_supervisor,  // ... its privilege: supervisor (else CPL's)
  output logic                           result_page_writes  // ... its walk a write's
);
  // the retry, as the read stage holds it
  logic             r_retry;
  load_index_t      r_retry_load;
  tag_t             r_retry_tag;
  logic [31:0]      r_retry_address;
  logic [1:0]       r_retry_size;
  store_position_t  r_retry_store;
  logic             r_retry_at_head;
  load_function_t   r_retry_function;
  x87_format_t      r_retry_format;
  register_t        r_retry_merged;
  logic             r_retry_merged_in_rob;
  tag_t             r_retry_merged_source;
  descriptor_use_t  r_retry_purpose;
  logic [15:0]      r_retry_selector;
  logic             r_retry_outside, r_retry_supervisor;
  always_ff @(posedge clk) begin
    r_retry <= !reset && !flush && retry;
    r_retry_load <= retry_load;
    r_retry_tag <= retry_tag;
    r_retry_address <= retry_address;
    r_retry_size <= retry_size;
    r_retry_store <= retry_store;
    r_retry_at_head <= retry_at_head;
    r_retry_function <= retry_function;
    r_retry_format <= retry_format;
    r_retry_merged <= retry_merged;
    r_retry_merged_in_rob <= retry_merged_in_rob;
    r_retry_merged_source <= retry_merged_source;
    r_retry_purpose <= retry_purpose;
    r_retry_selector <= retry_selector;
    r_retry_outside <= retry_outside;
    r_retry_supervisor <= retry_supervisor;
  end

  // the third source: the register a narrow load merges into, the grant's (its destination) or the retry's; or a
  // checked descriptor's GDT limit
  register_t merged, third;
  logic      merged_in_rob;
  tag_t      merged_source;
  assign merged = r_retry ? r_retry_merged : reads_destination(issue_uop) ? merged_register(issue_uop) : '0;
  assign third = !r_retry && reads_gdt_limit(issue_uop) ? full_register(GDT_LIMIT) : merged;
  assign merged_in_rob = r_retry ? r_retry_merged_in_rob : issue_in_rob[2];
  assign merged_source = r_retry ? r_retry_merged_source : issue_source[2];

  // read, into the address stage
  logic             a_retry, a_at_head;
  load_function_t   a_function;
  x87_format_t      a_format;
  uop_t             a_uop;
  logic [31:0]      a_segment_base;                // (a port's: none)
  logic             a_checked;                     // through a segment (not a port's, the linear space's, a retry's)
  segment_t         a_segment;
  logic [31:0]      a_base, a_index;
  logic [31:0]      a_address, a_next, a_previous;   // a retry's address as it was, and 4 after and before it
  logic [31:0]      a_displacement;                // with the segment's base (address_unit.sv), and for the
  logic [31:0]      a_displacement_next, a_displacement_previous;   // dwords after and before
  logic             issue_touches, a_touches;                       // a touch (LOAD_TOUCHES)
  assign issue_touches = issue_uop.function_code[LOAD_TOUCHES];
  logic [1:0]       a_size;
  logic [2:0][PRODUCERS-1:0]     a_bypass;         // [source][from producer]
  register_t        a_merged;
  logic             a_merged_in_rob;
  tag_t             a_merged_source;
  logic [31:0]      a_merge_base;                  // the merged register's old value (a descriptor's: the GDT limit)
  descriptor_use_t  a_purpose;
  logic             a_descriptor;                  // a descriptor's load, not a retry: its index the selector
  logic [15:0]      a_retry_selector;
  logic             a_retry_outside;
  logic             a_supervisor;
  store_position_t  a_store;
  load_index_t      a_load;
  logic [31:0]      read_segment_base;
  assign read_segment_base = !is_port(load_function_t'(issue_uop.function_code[1:0])) ? segment_base[issue_uop.segment]
                                                                                       : 32'd0;
  always_ff @(posedge clk) begin
    a_valid <= !reset && !flush && ((issue_valid && !(issue_speculative && w_blocked)) || r_retry);
    a_retry <= r_retry;
    a_at_head <= r_retry && r_retry_at_head;
    a_tag <= r_retry ? r_retry_tag : issue_tag;
    a_uop <= issue_uop;
    a_function <= r_retry ? r_retry_function : load_function_t'(issue_uop.function_code[1:0]);
    a_format <= r_retry ? r_retry_format : issue_uop.x87_format;
    a_segment_base <= read_segment_base;
    a_checked <= !r_retry && !is_port(load_function_t'(issue_uop.function_code[1:0]))
              && issue_uop.segment != SEGMENT_LINEAR;
    a_segment <= issue_uop.segment;
    a_size <= r_retry ? r_retry_size : issue_uop.size;
    a_address <= r_retry_address;
    a_next <= r_retry_address + 32'd4;
    a_previous <= r_retry_address - 32'd4;
    // (a touch's first byte at its base, its last its index on)
    a_displacement <= read_segment_base + (issue_touches ? 32'd0 : issue_uop.immediate);
    a_displacement_next <= read_segment_base + (issue_touches ? 32'd0 : issue_uop.immediate + 32'd4);
    a_displacement_previous <= read_segment_base + issue_uop.immediate - 32'd4;
    a_store <= r_retry ? r_retry_store : issue_store;
    a_load <= r_retry ? r_retry_load : issue_load;
    a_base <= register_value(issue_uop.source_a, issue_in_rob[0], read_hit[0], read_value[0],
                             architectural[issue_uop.source_a.number],
                             producer_in(issue_in_rob[0], issue_source[0], all_w_valid, all_w_tag), all_w_result);
    a_index <= register_value(issue_uop.source_b, issue_in_rob[1], read_hit[1], read_value[1],
                              architectural[issue_uop.source_b.number],
                              producer_in(issue_in_rob[1], issue_source[1], all_w_valid, all_w_tag), all_w_result);
    for (int j = 0; j < 2; j++) a_bypass[j] <= producer_in(issue_in_rob[j], issue_source[j], all_finishing_valid, all_finishing_tag);
    a_bypass[2] <= producer_in(merged_in_rob, merged_source, all_finishing_valid, all_finishing_tag);
    a_merged <= merged;
    a_merged_in_rob <= merged_in_rob;
    a_merged_source <= merged_source;
    a_merge_base <= register_value(third, merged_in_rob, read_hit[2], read_value[2], architectural[third.number],
                                   producer_in(merged_in_rob, merged_source, all_w_valid, all_w_tag), all_w_result);
    a_purpose <= r_retry ? r_retry_purpose : issue_uop.descriptor_use;
    a_descriptor <= !r_retry && (issue_uop.x87_format == X87_FORMAT_DESCRIPTOR || issue_uop.descriptor_use != USE_NONE);
    a_retry_selector <= r_retry_selector;
    a_retry_outside <= r_retry_outside;
    a_supervisor <= r_retry ? r_retry_supervisor : issue_uop.segment == SEGMENT_LINEAR;
  end

  // address
  logic [31:0] base, index, linear, linear_next, linear_previous, address, offset;
  assign base = bypassed(a_base, a_bypass[0], 1'b0, all_w_result);
  logic [31:0] index_read;               // (a descriptor's: the selector)
  logic [31:0] third_value;             // (a descriptor's: GDT_LIMIT)
  assign third_value = bypassed(a_merge_base, a_bypass[2], 1'b0, all_w_result);
  logic        outside, unread;          // (a descriptor's: its selector outside the GDT; none read, as the model
                                         // reads none for a null selector or one outside: no line, no walk)
  assign index_read = bypassed(a_index, a_bypass[1], 1'b0, all_w_result);
  assign outside = index_read[2] || {16'd0, index_read[15:3], 3'b111} > third_value;
  assign unread = a_descriptor && (index_read[15:2] == '0 || outside);
  assign index = a_descriptor ? index_read & 32'hFFF8 : index_read;
  address_unit u_address (.base, .index(a_touches ? 32'd0 : index), .scale(a_uop.scale), .displacement(a_displacement),
                          .address(linear));   // (a touch's first byte at its base)
  address_unit u_offset (.base, .index, .scale(a_uop.scale), .displacement(a_touches ? 32'd0 : a_uop.immediate),
                         .address(offset));
  address_unit u_next (.base, .index, .scale(a_uop.scale), .displacement(a_displacement_next),
                       .address(linear_next));
  address_unit u_previous (.base, .index, .scale(a_uop.scale), .displacement(a_displacement_previous),
                           .address(linear_previous));
  assign address = a_retry ? a_address : linear;
  assign data_read_dword = address[31:2];
  assign data_read_next_dword = a_retry ? a_next[31:2] : linear_next[31:2];
  assign data_read_at_head = a_at_head;
  assign data_read_supervisor = a_supervisor;
  assign data_read_writes = a_function == LOAD_LOCKED;
  logic m_at_head, m_touches, m_unread;
  logic m_short_reach;                   // a touch's reach short of its image: a later unit's segment fault
  assign a_touches = !a_retry && a_uop.function_code[LOAD_TOUCHES];
  load_function_t m_function;
  logic [31:0]    m_segment_base;
  logic           m_checked;
  segment_t       m_segment;
  logic [31:0]    m_offset;
  register_t      m_merged;
  logic           m_merged_in_rob;
  tag_t           m_merged_source;
  logic [31:0]    m_merge_base;
  descriptor_use_t m_purpose;
  logic [15:0]    m_selector;
  logic           m_outside, m_supervisor;
  always_ff @(posedge clk) begin
    m_valid <= !reset && !flush && a_valid;
    m_tag <= a_tag;
    m_address <= address;
    m_touches <= a_touches;
    m_short_reach <= a_touches && index_read != a_uop.immediate;
    m_unread <= unread;
    m_next_dword <= data_read_next_dword;
    m_previous_dword <= a_retry ? a_previous[31:2] : linear_previous[31:2];
    m_size <= unread ? 2'd2 : a_size;
    m_store <= a_store;
    m_load <= a_load;
    m_at_head <= a_at_head;
    m_function <= a_function;
    m_format <= a_format;
    m_segment_base <= a_segment_base;
    m_checked <= a_checked;
    m_segment <= a_segment;
    m_offset <= offset;
    m_merged <= a_merged;
    m_merged_in_rob <= a_merged_in_rob;
    m_merged_source <= a_merged_source;
    m_merge_base <= third_value;
    m_purpose <= a_purpose;
    m_selector <= a_retry ? a_retry_selector : index_read[15:0];
    m_outside <= a_retry ? a_retry_outside : outside;
    m_supervisor <= a_supervisor;
  end

  // memory: the segment's check; a miss when a dword the load needs isn't in the cache and no store covers
  // the load; the oldest load's retry, when its head access isn't held; IN, OUT and a locked load, else
  logic faults, needs_next, missed, stopped, page_misses;
  logic segment_faults, second_faults;
  segment_check u_check (.descriptor(descriptors[m_segment == SEGMENT_LINEAR ? SEGMENT_ES : m_segment]),
                         .offset(m_offset), .size(m_size), .write(1'b0), .faults(segment_faults), .second_faults);
  logic pages_missing;
  assign pages_missing = !(data_read_mapped[0] && (data_read_mapped[1] || !needs_next));
  assign faults = m_checked && !m_touches && (segment_faults || second_faults) || m_short_reach && !pages_missing;
  assign needs_next = m_touches || m_size == 2'd3 || (m_size == 2'd2 ? m_address[1:0] != 2'd0 : m_size == 2'd1 && m_address[1:0] == 2'd3);
  assign missed = m_at_head ? !data_read_held
                            : m_function != LOAD_MEMORY || !forward && !(data_read_hit[0] && (data_read_hit[1] || !needs_next));
  assign page_misses = !faults && !m_unread && (m_function == LOAD_MEMORY || m_function == LOAD_LOCKED) && pages_missing;
  assign stopped = (blocked || missed) && !faults && !page_misses && !m_touches && !m_unread;   // (neither reads)
  // ... into the write stage
  logic        w_faults;
  logic        w_page_misses, w_page_writes;   // (its walk a write's: the page readable, a locked load's)
  logic [31:0] w_page_linear;
  logic        w_forward;
  logic [63:0] w_memory;                         // the cache's two dwords
  logic [31:0] w_merge_base;
  logic        w_checked;                        // through a segment, its first pass: its offset and matches
  logic [3:0]  w_matches;
  logic [31:0] w_segment_base;
  // (the failure fans out to every queue and port: a flop of its own, so w_blocked stays by the search)
  (* dont_merge *) logic failed;
  assign w_failed = failed;
  always_ff @(posedge clk) begin
    w_valid <= !reset && !flush && m_valid && !stopped;
    w_blocked <= !reset && !flush && m_valid && stopped;
    failed <= !reset && !flush && m_valid && stopped;
    w_faults <= faults;
    w_page_misses <= page_misses;
    w_page_linear <= data_read_mapped[0] ? {m_next_dword[31:12], 12'd0} : m_address;   // (the next page's first)
    w_page_writes <= data_read_mapped[0] ? data_read_readable[1] : data_read_readable[0];
    w_missed <= !blocked && (m_function == LOAD_MEMORY || m_at_head);   // (IN, OUT, locked: first the head)
    w_missed_dword <= data_read_hit[0] && !m_at_head ? m_next_dword : m_address[31:2];
    w_at_head <= m_at_head;
    w_function <= m_function;
    w_format <= m_format;
    w_checked <= !reset && !flush && m_valid && m_checked;
    w_matches <= m_touches ? 4'd0 : data_matches(breakpoints, m_address, m_size, 1'b0);
    w_segment_base <= m_segment_base;
    w_forward <= forward;
    w_forward_store <= forward_store;
    w_forward_shift <= forward_shift;
    w_memory <= data_read_bytes;
    w_tag <= m_tag;
    w_address <= !is_port(m_function) ? m_address : {16'd0, m_address[15:0]};
    w_size <= m_size;
    w_store <= m_store;
    w_load <= m_load;
    w_blocked_on <= blocked_on;
    w_until_written <= blocked_until_written;
    w_merged <= m_merged;
    w_merged_in_rob <= m_merged_in_rob;
    w_merged_source <= m_merged_source;
    w_merge_base <= m_merge_base;
    w_purpose <= m_purpose;
    w_selector <= m_selector;
    w_outside <= m_outside;
    w_supervisor <= m_supervisor;
  end

  // write: the value, merged into the old value of the register it goes into (none: zero-extended); a byte
  // into AH-BH at bits 15:8; FLDCW's control word, its defined bits kept (the host's x87 keeps these)
  assign w_bytes = w_memory;
  logic [31:0] w_value;
  x87_value_t  w_x87_value;              // an x87 load's (FLDCW's: in w_value)
  x87_raised_t w_raised;                 // ... and the flags it raises
  logic        w_assists;                // eight bytes not 4-aligned: the assist
  logic        w_raises;                 // its descriptor's check failed (w_value: the event_t)
  logic [63:0] loaded;
  assign loaded = w_forward ? forward_data : w_memory >> {w_address[1:0], 3'd0};
  // a CS descriptor (the short form's eight bytes, or a long form's high dword) for another level: a far
  // return's whose RPL is above CPL, a delivery's handler (not conforming) whose DPL is below it; the assist,
  // for the ring-change form (step4_plan.md M6c4: the other stack); a descriptor's assist's value, the
  // transfer's form (a handler's level unknown while its eight bytes are not 4-aligned: its long form's check)
  logic           descriptor_read, returns, handles, stacks, changes_ring, long_descriptor, changes_level;
  logic           keeps_level;          // a delivery decoded inward (as predicted) whose handler keeps the level
  logic [1:0]     cpl;
  logic [31:0]    high;                  // the descriptor's high dword
  transfer_form_t form;
  assign descriptor_read = w_format == X87_FORMAT_DESCRIPTOR || w_purpose != USE_NONE;
  assign high = w_format == X87_FORMAT_DESCRIPTOR ? loaded[63:32] : loaded[31:0];
  assign cpl = architectural[SELECTOR + int'(SEGMENT_CS)][1:0];
  assign returns = w_purpose == USE_RETURN || w_purpose == USE_OUTER_RETURN;
  assign handles = w_purpose == USE_HANDLER || w_purpose == USE_HANDLER_EXTERNAL || w_purpose == USE_INNER_HANDLER
                || w_purpose == USE_INNER_HANDLER_EXTERNAL;
  assign stacks = w_purpose == USE_OUTER_STACK || w_purpose == USE_INNER_STACK
               || w_purpose == USE_INNER_STACK_EXTERNAL;
  assign changes_ring = returns && w_selector[1:0] > cpl || stacks
                     || handles && !high[10] && high[14:13] < cpl
                        && !(w_size == 2'd3 && w_address[1:0] != 2'd0);   // (its type's C, its DPL)
  assign long_descriptor = w_address[1:0] != 2'd0 || !high[8];
  assign changes_level = changes_ring
                      && (w_purpose == USE_RETURN || w_purpose == USE_HANDLER || w_purpose == USE_HANDLER_EXTERNAL);
  assign keeps_level = (w_purpose == USE_INNER_HANDLER || w_purpose == USE_INNER_HANDLER_EXTERNAL) && !changes_ring
                    && !(w_size == 2'd3 && w_address[1:0] != 2'd0);
  assign form = '{level_kept: keeps_level, stack_long: long_descriptor && (stacks || w_address[1:0] != 2'd0),
                  code_long: long_descriptor && !stacks,
                  ring_change: changes_ring};   // (a GDT not 4-aligned: both long, from CS's assist)
  always_comb
    if (w_page_misses) w_value = w_page_linear;
    else case (w_size)
      2'd0:    w_value = w_merged.high_byte ? {w_merge_base[31:16], loaded[7:0], w_merge_base[7:0]}
                                            : {w_merge_base[31:8], loaded[7:0]};
      2'd1:    w_value = w_format == X87_FORMAT_CONTROL_WORD ? {16'd0, loaded[15:0] & 16'h1F3F | 16'h0040}
                                    : {w_merge_base[31:16], loaded[15:0]};
      default: w_value = w_raises ? 32'(raised)
                       : w_assists ? (descriptor_read ? 32'(form) : 32'd0)   // (an assist's: the transfer's form)
                       : w_format == X87_FORMAT_DESCRIPTOR ? base_of(loaded) : loaded[31:0];   // (a descriptor's
                                                                                                // base)
    endcase
  // a descriptor's check (its high dword: the eight bytes' upper half, or a long form's dword), but for eight
  // bytes not 4-aligned (their bytes not all read: the assist's)
  logic   descriptor_faults;
  event_t raised;
  descriptor_check u_descriptor (.purpose(w_purpose), .selector(w_selector), .outside(w_outside), .high, .cpl,
                                 .faults(descriptor_faults), .raised);
  assign w_raises = descriptor_faults && !(w_size == 2'd3 && w_address[1:0] != 2'd0);
  assign w_offset_write = w_checked;
  assign w_offset = {w_matches, w_address - w_segment_base};

  // an x87 load (a single, size 2, or a double, size 3) into the register format, exactly: a normal number's
  // exponent rebiased, its integer bit made explicit; a denormal normalized (DE), by its fraction's leading
  // zeros; an infinity or NaN given the register's top exponent, an SNaN quieted (IE; an operation's operand's
  // as it is, hpro_pkg's x87_format_t). An integer (a word, dword or qword, by the size; a merged one a qword):
  // x87_load_integer.sv
  logic        double, operand, sign, exponent_zero, exponent_ones;   // (operand: an operation's, *_OPERAND)
  logic [10:0] exponent;
  logic [63:0] fraction;                 // the fraction's bits from the top
  logic [5:0]  zeros;                    // ... its leading zeros (a denormal's)
  logic [14:0] bias;                     // the register format's exponent for the format's exponent field of 0
  logic [63:0] x87_loaded;               // (an assist's high dword: its low dword the merged temporary)
  assign x87_loaded = w_merged.valid ? {loaded[31:0], w_merge_base} : loaded;
  assign w_assists = w_size == 2'd3 && (w_address[1:0] != 2'd0 || w_format == X87_FORMAT_DESCRIPTOR && !loaded[40])
                  || changes_level || keeps_level;
  assign double = w_format == X87_FORMAT_DOUBLE || w_format == X87_FORMAT_DOUBLE_OPERAND;
  assign operand = w_format == X87_FORMAT_SINGLE_OPERAND || w_format == X87_FORMAT_DOUBLE_OPERAND;
  assign sign = double ? x87_loaded[63] : x87_loaded[31];
  assign exponent = double ? x87_loaded[62:52] : {3'd0, x87_loaded[30:23]};
  assign fraction = double ? {x87_loaded[51:0], 12'd0} : {x87_loaded[22:0], 41'd0};
  assign exponent_zero = exponent == '0;
  assign exponent_ones = double ? exponent == 11'h7FF : exponent[7:0] == 8'hFF;
  assign bias = double ? 15'd15360 : 15'd16256;   // 16383 - 1023, 16383 - 127
  always_comb begin
    zeros = 6'd63;
    for (int b = 0; b < 64; b++) if (fraction[b]) zeros = 6'(63 - b);
  end
  logic [63:0] integer_loaded;              // (sign-extended)
  x87_value_t  integer_value;
  assign integer_loaded = w_size == 2'd1 && !w_merged.valid ? 64'(signed'(loaded[15:0]))
                        : w_size == 2'd2 && !w_merged.valid ? 64'(signed'(loaded[31:0])) : x87_loaded;
  x87_load_integer u_integer (.integer_value(integer_loaded), .value(integer_value));
  always_comb begin
    w_raised = '0;
    if (exponent_ones) begin                          // (an operation's SNaN as it is: the operation's to raise IE
      w_x87_value = '{sign, 15'h7FFF, {1'b1, fraction[63:1]}};   // for and to choose by, a QNaN over it)
      if (fraction != '0 && !operand) begin
        w_x87_value.significand[62] = 1'b1;
        w_raised.exceptions[X87_IE] = !fraction[63];
      end
    end else if (exponent_zero) begin
      w_x87_value = '{sign, 15'd0, 64'd0};
      if (fraction != '0) begin
        w_x87_value = '{sign, bias - 15'(zeros), fraction << zeros};
        w_raised.exceptions[X87_DE] = 1'b1;
      end
    end else w_x87_value = '{sign, bias + 15'(exponent), {1'b1, fraction[63:1]}};
    // m80's pieces as they are, raising none (the host's FLD m80); FLDCW's raises none
    case (w_format)
      X87_FORMAT_INTEGER:       w_x87_value = integer_value;
      X87_FORMAT_SIGNIFICAND, X87_FORMAT_DESCRIPTOR: w_x87_value = '{1'b0, 15'd0, x87_loaded};
      X87_FORMAT_SIGN_EXPONENT: w_x87_value = '{loaded[15], loaded[14:0], 64'd0};
      default: ;
    endcase
    if (operand) w_raised.exceptions[X87_DE] = 1'b0;     // (the operation's to raise)
    else if (w_format != X87_FORMAT_SINGLE && w_format != X87_FORMAT_DOUBLE) w_raised = '0;
  end

  // the result: the write stage's outcome, a clock later
  always_ff @(posedge clk) begin
    result_valid <= !reset && !flush && w_valid;
    result_tag <= w_tag;
    result_value <= w_value;
    result_x87 <= w_format != X87_FORMAT_NONE;
    result_x87_value <= w_x87_value;
    result_raised <= w_raised;
    result_assists <= w_assists && !w_page_misses;   // (its bytes are none of its page's)
    result_faults <= w_faults;
    result_raises <= w_raises && !w_page_misses;
    result_page_misses <= w_page_misses;
    result_supervisor <= w_supervisor;
    result_page_writes <= w_page_writes;
  end
endmodule
