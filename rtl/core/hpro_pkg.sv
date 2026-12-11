// hpro_pkg: the types the out-of-order core's blocks share (spec §4): the
// ROB tag that names every in-flight result, and the micro-op as the
// decoder makes it and the queues hold it. Milestone M2a's subset:
// register, immediate and memory integer instructions, PUSH and POP, and
// relative branches.
package hpro_pkg;

  localparam int ROB_ENTRIES = 32;
  localparam int ROB_INDEX   = $clog2(ROB_ENTRIES);
  localparam int INTEGER_PORTS = 2;      // the integer units: port 0 with the shifter
  localparam int INTEGER_ENTRIES = 8;    // the integer queue
  localparam int REGISTERS = 9;          // renamed registers: the eight GPRs and the temporary
  localparam int TEMPORARY = 8;          // the register a value passes through between an instruction's micro-ops
  localparam int UOPS_PER_INSTRUCTION = 4;   // the most an instruction is split into (the decoders' limit)
  localparam int STORE_ENTRIES = 8;      // the store queue
  localparam int LOAD_ENTRIES = 12;      // the load queue

  // a result's name: its ROB entry and the ROB's wrap bit at allocation, so a tag still names its
  // entry's occupant only while that occupant is the one it was given to
  typedef logic [ROB_INDEX:0] tag_t;

  // a store queue position, with the wrap bit. A store keeps its own; a load keeps the position of the
  // first store younger than itself, so the stores older than it are those before that position.
  typedef logic [$clog2(STORE_ENTRIES):0] store_position_t;
  typedef logic [$clog2(LOAD_ENTRIES)-1:0] load_index_t;

  // the status flags, in the ALU's and shifter's order
  typedef logic [5:0] flags_t;           // {OF, SF, ZF, AF, PF, CF}
  localparam int CF = 0, PF = 1, AF = 2, ZF = 3, SF = 4, OF = 5;

  // what a micro-op does (its operation within the kind is `function_code`)
  typedef enum logic [3:0] {
    KIND_ALU,       // the ALU group (function: ADD OR ADC SBB AND SUB XOR CMP); TEST is AND without a result
    KIND_INC_DEC,   // INC (function 0) or DEC (1): the ALU's add or subtract of the immediate 1, CF kept
    KIND_NOT,       // NOT: no flags
    KIND_NEG,       // NEG: 0 - the operand, which is source b (and a, the merge base)
    KIND_MOVE,      // the second operand, sized, into the destination
    KIND_SHIFT,     // the shifter (function: ROL ROR RCL RCR SHL SHR SAL SAR)
    KIND_LEA,       // an address's offset: base + index << scale + displacement
    KIND_EXTEND,    // function: 0 CBW, 1 CWDE, 2 CWD, 3 CDQ
    KIND_FLAGS,     // function: 0 CLC, 1 STC, 2 CMC
    KIND_BRANCH,    // a relative jump: conditional (the condition in function) or not
    KIND_NOP,
    KIND_LOAD,            // the destination from memory at the address, at the size, zero-extended; function
                          // (load_function_t): or a port's (IN), or EAX to a port (OUT)
    KIND_STORE_ADDRESS,   // a store's address and size into its store queue entry
    KIND_STORE_DATA       // a store's data (source b, else the immediate) into its store queue entry
  } kind_t;

  // a load's function: a memory read, or an I/O cycle at the port its address names (IN, OUT: M2c)
  typedef enum logic [1:0] {LOAD_MEMORY, LOAD_IN, LOAD_OUT} load_function_t;

  // the micro-ops the memory queue holds
  function automatic logic is_memory(input kind_t kind);
    is_memory = kind == KIND_LOAD || kind == KIND_STORE_ADDRESS || kind == KIND_STORE_DATA;
  endfunction

  // the segment registers, in the encoding's order
  typedef enum logic [2:0] {SEGMENT_ES, SEGMENT_CS, SEGMENT_SS, SEGMENT_DS, SEGMENT_FS, SEGMENT_GS} segment_t;

  // a register operand: a renamed register and, for a byte operand, whether it is bits 15:8 (AH CH DH BH)
  typedef struct packed {
    logic       valid;
    logic [3:0] number;                  // EAX ECX EDX EBX ESP EBP ESI EDI, then the temporary
    logic       high_byte;
  } register_t;

  typedef struct packed {
    kind_t        kind;
    logic [3:0]   function_code;         // the operation within the kind (above)
    logic [1:0]   size;                  // 0 byte, 1 word, 2 dword
    register_t    destination;           // written (merged into the whole register when narrower)
    logic         writes_flags;
    register_t    source_a;              // the first operand and the base a narrow result merges into; an address's base
    register_t    source_b;              // the second operand (else the immediate); an address's index; a store's data
    logic         reads_flags;
    logic         use_immediate;         // the second operand is `immediate`
    logic [31:0]  immediate;             // an immediate, an address's displacement, or a branch's target
    logic [1:0]   scale;                 // an address's index scale
    segment_t     segment;               // an address's segment
    logic         conditional;           // a branch: conditional (Jcc) or always (JMP)
    logic [31:0]  eip;                   // the instruction's first byte (the ROB keeps it)
    logic         last;                  // the instruction's last micro-op
    logic         unknown;               // outside the decoder's subset: rename stops at it
  } uop_t;

  // ---- wakeup: this clock's producers waking their consumers ----
  // An integer micro-op wakes its consumers as it is granted. A load wakes them early, from its address
  // stage, before its outcome: two clocks later it has its value, or it is blocked (a miss, or a store). So
  // a ready bit woken by a load, or by a micro-op granted on such a bit, is speculative: its age is the
  // clocks since that load's wakeup, 1 or 2 (one load wakes a clock). At age 2 the load's outcome is known:
  // a failure clears the bit (the load port's w_failed), else it is confirmed. The integer queue's grants come as
  // its entries granted, with every entry's tag: a consumer compares its source with the entries' tags
  // (flops, ahead of the grant), so a grant only selects among the compares.
  typedef logic [1:0] spec_t;                    // a ready bit's age: [0] 1, [1] 2; none when confirmed
  typedef struct packed {
    logic [INTEGER_ENTRIES-1:0] granted;         // the integer queue's entries granted this clock (not those
                                                 // the failing load cancels)
    logic [INTEGER_ENTRIES-1:0] speculative;     // ... on a ready bit of age 1
    tag_t [INTEGER_ENTRIES-1:0] entry_tag;       // its entries' tags
    logic                       load;            // a load's early wakeup
    tag_t                       load_tag;
  } wakeup_t;
  typedef struct packed {
    logic  woken;                                // a source woken this clock
    spec_t spec;                                 // ... and its age next clock
  } wake_t;
  function automatic wake_t wakes(input tag_t source, input wakeup_t w);
    wakes.woken = w.load && w.load_tag == source;
    wakes.spec = {1'b0, wakes.woken};
    for (int j = 0; j < INTEGER_ENTRIES; j++)
      if (w.granted[j] && w.entry_tag[j] == source) begin
        wakes.woken = 1'b1;
        if (w.speculative[j]) wakes.spec[1] = 1'b1;
      end
  endfunction
  // a ready bit next clock, without this clock's wakeup: cleared at age 2 by a failure; else a clock older
  function automatic logic kept(input logic ready, input spec_t spec, input logic failed);
    kept = ready && !(spec[1] && failed);
  endfunction
  function automatic spec_t aged(input spec_t spec);
    aged = {spec[0], 1'b0};
  endfunction
  // a ready bit's age next clock: the wakeup's when woken, else a clock older. A clear bit's age is none and
  // a set bit takes no wakeup, so it is an OR, not a choice (off the select loop's end)
  function automatic spec_t next_spec(input wake_t now, input spec_t spec);
    next_spec = {now.spec[1] || spec[0], now.spec[0]};
  endfunction

  // ---- operand reads (every port's read stage) and bypasses (its execute or address stage) ----
  // A register operand at read: an integer write stage, or the load's, when its producer is there, else the
  // ROB when it is still there, else the architectural file.
  function automatic logic [31:0] register_value(input register_t r, input logic from_rob, input logic hit,
                                                 input logic [31:0] rob_value, input logic [31:0] file_value,
                                                 input logic [INTEGER_PORTS-1:0] writing,
                                                 input logic [INTEGER_PORTS-1:0][31:0] results,
                                                 input logic load_writing, input logic [31:0] load_value);
    register_value = !r.valid ? 32'd0 : from_rob && hit ? rob_value : file_value;
    for (int f = 0; f < INTEGER_PORTS; f++) if (writing[f]) register_value = results[f];
    if (load_writing) register_value = load_value;
  endfunction
  // whether a source's producer is the load in its write stage
  function automatic logic load_producer(input logic from_rob, input tag_t source, input logic load_valid,
                                         input tag_t load_tag);
    load_producer = from_rob && load_valid && load_tag == source;
  endfunction
  // which integer port's stage (write or execute) holds a source's producer
  function automatic logic [INTEGER_PORTS-1:0] producer_in(input logic from_rob, input tag_t source,
                                                           input logic [INTEGER_PORTS-1:0] stage_valid,
                                                           input tag_t [INTEGER_PORTS-1:0] stage_tag);
    for (int f = 0; f < INTEGER_PORTS; f++) producer_in[f] = from_rob && stage_valid[f] && stage_tag[f] == source;
  endfunction
  // an operand after read: the integer write stage's result when the bypass names it (a high byte moved down)
  function automatic logic [31:0] bypassed(input logic [31:0] value, input logic [INTEGER_PORTS-1:0] bypass,
                                           input logic high_byte, input logic [INTEGER_PORTS-1:0][31:0] results);
    bypassed = value;
    for (int f = 0; f < INTEGER_PORTS; f++) if (bypass[f]) bypassed = high_byte ? {24'd0, results[f][15:8]} : results[f];
  endfunction

endpackage
