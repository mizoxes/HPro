// hpro_pkg: the types the out-of-order core's blocks share (spec §4): the
// ROB tag that names every in-flight result, and the micro-op as the
// decoder makes it and the queues hold it, and an instruction's form: the
// roles of the micro-ops it is split into (opcode_form.sv).
package hpro_pkg;

  localparam int ROB_ENTRIES = 32;
  localparam int RETURNS = 8;            // the return stack's entries (spec §4)
  localparam int CODE_LINES = 32;        // the code lines in flight listed (code_lines.sv, M4d2)
  typedef logic [$clog2(CODE_LINES):0] code_position_t;   // a place in that list, with its wrap bit
  localparam int ROB_INDEX   = $clog2(ROB_ENTRIES);
  localparam int INTEGER_PORTS = 2;      // the integer units: port 0 with the shifter
  localparam int PRODUCERS = INTEGER_PORTS + 1;   // the bypass's: the integer ports, then the load port (its
                                                  // result a clock after its write stage, as theirs)
  localparam int INTEGER_ENTRIES = 12;   // the integer queue (8 let a load's consumers fill it: 8 SCAS 10.7
                                         // clocks, the P6's 9)
  localparam int MEMORY_ENTRIES = 16;    // the memory queue (a load waits there for older stores' addresses: 8
                                         // held a load and a store a clock to one access a clock together)
  localparam int REGISTERS = 64;         // renamed registers (register_t's numbers), in two domains: the integer
                                         // one, 32-bit values (the GPRs, the temporaries, the x87 control word,
                                         // the system registers), and the x87 one above it, x87_word_t's (its
                                         // value names, its temporary and its flows')
  localparam int TEMPORARY = 8;          // the register a value passes through between an instruction's micro-ops
  localparam int TEMPORARY2 = 9;         // a second, where two values pass at once (BT* m, r's address beside the
                                         // value, SHLD m, r, CL's count)
  localparam int CONTROL = 10;           // the x87 control word (FLDCW's load writes it; x87 operations that round
                                         // read it as their third source)
  // the system registers (M6a): renamed as the control word is, so an instruction that reads one (MOV r, CRn,
  // SGDT, a descriptor's load) takes it from its writer in order. The hardware that reads CR0 or CR3 itself
  // takes the committed value; a write that changes how memory is reached (CR3 under paging, CR0's memory bits)
  // or whether the x87 is there (CR0's MP, EM, TS: the decoders' #NM, M6g) refetches what follows it (rob.sv),
  // and no other serializes
  localparam int CR0 = 11, CR2 = 12, CR3 = 13;
  localparam int CR0_MP = 1, CR0_EM = 2, CR0_TS = 3, CR0_PG = 31;
  localparam logic [31:0] CR0_MEMORY = 32'hE001_0000;   // PG, CD, NW, WP: how memory is reached
  localparam logic [31:0] CR0_X87 = 32'h0000_000E;      // MP, EM, TS: whether the x87 is there
  localparam int GDT_BASE = 14, GDT_LIMIT = 15;   // GDTR (the limit a word, zero-extended)
  localparam int IDT_BASE = 16, IDT_LIMIT = 17;   // IDTR
  // the segment registers' selectors (M6b), 18 to 23 in segment_t's order: renamed, so MOV r, Sreg and PUSH
  // Sreg read them from their writer in order. Their hidden parts (base, limit, attributes) are kept as
  // they commit (core.sv's descriptors)
  localparam int SELECTOR = 18;
  localparam int TEMPORARY3 = 24;        // a third, for a segment load's selector beside its descriptor's dwords
  localparam int TASK_SELECTOR = 25;     // TR's selector (M6b4), renamed as the segments' are (STR reads it); its
                                         // hidden part kept as it commits (core.sv's task_descriptor)
  localparam int TEMPORARY4 = 26;        // a fourth and a fifth, for a ring change's values (IRET's offset, CS,
  localparam int TEMPORARY5 = 27;        // EFLAGS, outer ESP and SS at once: step4_plan.md M6c4)
  // the debug registers (step4_plan.md M6f): DR0-DR3, DR6, DR7 (MOV's DR4 and DR5 name DR6 and DR7), renamed as
  // the system registers are. The hardware reads the committed DR0-DR3 and DR7 (the breakpoints, GD), so a
  // write to one of them refetches what follows (rob.sv); the core writes DR6's status, and clears DR7's GD, as
  // it takes a #DB (core.sv)
  localparam int DR0 = 28, DR6 = 32, DR7 = 33;   // (DR0 to DR3: 28 to 31)
  localparam int DR6_BD = 13, DR6_BS = 14;       // DR6's status: B0-B3 at 3:0, BD (GD's), BS (single step's)
  localparam int DR7_GD = 13;
  // DR0-DR3 and DR7 as the hardware compares them (core.sv makes it from the committed registers; the model's
  // breakpoints, mem.c): each breakpoint's enable (L or G), kind (R/W: 00 an instruction's first byte, 01 a
  // data write, 11 a data read or write, 10 none) and range (LEN 00, 01, 11: one, two, four bytes, the address
  // aligned by masking; 10 taken as four)
  typedef struct packed {
    logic [3:0]       enabled;
    logic [3:0]       executes;          // R/W 00
    logic [3:0]       writes;            // R/W 01 or 11
    logic [3:0]       reads;             // R/W 11
    logic [3:0][31:0] address;           // DRn aligned by its length
    logic [3:0][3:0]  lanes;             // its bytes in its dword
  } breakpoints_t;
  function automatic breakpoints_t breakpoints_of(input logic [3:0][31:0] dr, input logic [31:0] dr7);
    for (int n = 0; n < 4; n++) begin
      automatic logic [1:0] kind = dr7[16 + 4 * n +: 2], length = dr7[18 + 4 * n +: 2];
      automatic logic [1:0] low = length == 2'd0 ? dr[n][1:0] : length == 2'd1 ? {dr[n][1], 1'b0} : 2'd0;
      breakpoints_of.enabled[n] = dr7[2 * n +: 2] != 2'd0;
      breakpoints_of.executes[n] = kind == 2'd0;
      breakpoints_of.writes[n] = kind[0];
      breakpoints_of.reads[n] = kind == 2'd3;
      breakpoints_of.address[n] = {dr[n][31:2], low};
      breakpoints_of.lanes[n] = (length == 2'd0 ? 4'b0001 : length == 2'd1 ? 4'b0011 : 4'b1111) << low;
    end
  endfunction
  // the breakpoints (B0-B3, enabled or not) an access through a segment matches: its 2^size bytes at a linear
  // address (eight only 4-aligned: two dwords at most), a write's or a read's
  function automatic logic [3:0] data_matches(input breakpoints_t b, input logic [31:0] linear, input logic [1:0] size,
                                              input logic write);
    automatic logic [7:0] lanes = 8'(8'hFF >> (8 - (1 << size))) << linear[1:0];
    for (int n = 0; n < 4; n++)
      data_matches[n] = (write ? b.writes[n] : b.reads[n])
                     && (linear[31:2] == b.address[n][31:2] && (lanes[3:0] & b.lanes[n]) != '0
                         || linear[31:2] != '1 && linear[31:2] + 30'd1 == b.address[n][31:2]
                            && (lanes[7:4] & b.lanes[n]) != '0);
  endfunction
  // ... and the instruction breakpoints an instruction's first byte matches
  function automatic logic [3:0] code_matches(input breakpoints_t b, input logic [31:0] linear);
    for (int n = 0; n < 4; n++) code_matches[n] = b.executes[n] && linear == b.address[n];
  endfunction
  localparam int TR3 = 34;               // the test registers TR3-TR7, 34 to 38: they hold what is written
  localparam int X87_NAME = 39;          // the x87's eight value names, 39 to 46 (the stack's slots hold names:
                                         // x87_stack_t)
  localparam int X87_TEMPORARY = 47;     // a memory operand on its way to an x87 operation
  localparam int X87_FLOW = 48;          // the x87 flows' temporaries, 48 to 63 (step4_plan.md M8)
  localparam int X87_WORDS = REGISTERS - X87_NAME;   // the x87 domain's registers (its file's words)
  localparam int UOPS_PER_INSTRUCTION = 4;   // the most a decoder gives a clock (an instruction past four takes
                                             // more clocks, alone: the sequencer's)
  localparam int STORE_ENTRIES = 16;     // the store queue
  localparam int LOAD_ENTRIES = 16;      // the load queue (a load holds one until it retires: 12 held 8 CMPS,
                                         // a load a clock, to 17.25 clocks, the P6's 17)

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
  typedef enum logic [4:0] {
    KIND_ALU,       // the ALU group (function: ADD OR ADC SBB AND SUB XOR CMP); TEST is AND without a result
    KIND_INC_DEC,   // INC (function 0) or DEC (1): the ALU's add or subtract of the immediate 1, CF kept
    KIND_NOT,       // NOT: no flags
    KIND_NEG,       // NEG: 0 - the operand, which is source b (and a, the merge base)
    KIND_MOVE,      // the second operand, sized, into the destination (MOVE_PAIRED)
    KIND_SHIFT,     // the shifter (function: ROL ROR RCL RCR SHL SHR SAL SAR SHLD SHRD; a double shift's below)
    KIND_LEA,       // an address's offset: base + index << scale + displacement
    KIND_CONVERT,   // source b reshaped (convert_t)
    KIND_FLAGS,     // the flags (flags_function_t)
    KIND_SETCC,     // the condition (function: a Jcc's) as a byte
    KIND_SELECT,    // operand b if the condition (function: a Jcc's) holds, else a (CMPXCHG's two writes)
    KIND_BIT,       // the bit unit (bit_function_t): BT* on a at bit b (modulo the size); BSF, BSR of b, a kept
                    // for a source of 0
    KIND_BRANCH,    // a relative jump: conditional (the condition in function) or not
    KIND_LOOP,      // a relative jump on ECX (source a) and ZF (loop_t)
    KIND_JUMP,      // an indirect jump: to source a in fetch's frame (EIP plus `fetch_base`), or a far transfer's
                    // to a plus b (JUMP_FAR), or to a (JUMP_ALWAYS); the immediate: the target predicted
    KIND_NOP,
    KIND_MULTIPLY,  // a multiplier's product of a and b at the size (MULTIPLY_SIGNED, MULTIPLY_HIGH), 4 clocks
    KIND_PROTECTION,  // a protection instruction's piece (protection_function_t: LAR, LSL, VERR, VERW, ARPL, LTR),
                      // 4 clocks (integer_check.sv)
    KIND_EVENT,     // an event raised (b's, the immediate's event_t; with EVENT_ON_OVERFLOW only when OF: INTO's),
                    // taken at retirement (rob.sv)
    KIND_SYSTEM,    // a value of the processor's (system_function_t), 4 clocks (integer_check.sv): CPUID's for the leaf in
                    // a, the time-stamp counter
    KIND_DIVIDE,    // the divider's quotient of EDX:EAX (source a, the third source) by b, on port 1; or, with
                    // DIVIDE_REMAINDER, the remainder it holds (DIVIDE_SIGNED)
    KIND_LOAD,            // the destination from memory at the address, at the size: zero-extended, or, into a
                          // register narrower than a dword, merged into its old value (reads_destination); function
                          // (load_function_t, with LOAD_MERGES): or a port's (IN), or EAX to a port (OUT)
    KIND_STORE_ADDRESS,   // a store's address and size into its store queue entry
    KIND_STORE_DATA,      // a store's data (source b, else the immediate) into its store queue entry
    KIND_X87,             // the x87 port's (function: x87_function_t)
    KIND_X87_FLOW,        // the x87 port's fixed-point micro-ops, the microcoded x87's (function: x87_flow_t)
    KIND_X87_STATE        // an x87 state word into the destination (its x87_state: FNSTSW's, an image's), made as it
                          // commits: done at allocation, it retires first in its clock and wakes its consumers as it
                          // commits
  } kind_t;
  typedef enum logic [3:0] {CONVERT_CBW, CONVERT_CWDE, CONVERT_CWD, CONVERT_CDQ, CONVERT_ZERO8, CONVERT_ZERO16,
                            CONVERT_SIGN8, CONVERT_SIGN16, CONVERT_BSWAP} convert_t;
  // The decoded flags, EFLAGS's DF, IF, TF, IOPL, RF and ID, are not renamed: the decoders keep them in order and
  // put them in the micro-ops that need them, as PUSHF's immediate. CLD, STD, CLI, STI, POPF, IRET and a
  // delivery carry them in their value's image to the architectural flags at commit. POPF carries the
  // decoders' in its immediate: when the popped ones differ, it redirects to the next instruction, so the
  // decoders start again from the committed ones. (DF steps the strings; IF lets INTR in at retirement; TF
  // single-steps (M6f: a trap after each instruction that starts with it, core.sv; a REP string one element a
  // batch); IOPL is IN's, OUT's, CLI's and STI's privilege; RF, which POPF and IRET load and every other
  // instruction (and a REP's batch) clears as it ends, is in an event's frame and holds an instruction
  // breakpoint off (M6f); ID is CPUID's detection, the i486's.)
  localparam int DF = 10, IF = 9, TF = 8, IOPL = 12, RF = 16, ID = 21;   // their bits in the image (IOPL two)
  typedef struct packed {
    logic       resume;                  // RF
    logic       identification;          // ID
    logic [1:0] privilege;               // IOPL
    logic       interrupts;              // IF
    logic       trap;                    // TF
    logic       direction;               // DF
  } decoded_flags_t;
  function automatic logic [31:0] image_of(decoded_flags_t f);
    return 32'(f.resume) << RF | 32'(f.identification) << ID | 32'(f.privilege) << IOPL | 32'(f.interrupts) << IF
         | 32'(f.trap) << TF | 32'(f.direction) << DF;
  endfunction
  function automatic decoded_flags_t decoded_of(logic [31:0] image);
    return '{resume: image[RF], identification: image[ID], privilege: image[IOPL+1:IOPL], interrupts: image[IF],
             trap: image[TF], direction: image[DF]};
  endfunction
  typedef enum logic [3:0] {FLAGS_CLC, FLAGS_STC, FLAGS_CMC, FLAGS_LAHF, FLAGS_SAHF,
                            FLAGS_DECODED,                        // CLD, STD, CLI, STI: the decoded flags after
                                                                  // (the immediate's image)
                            FLAGS_PUSHF,                          // the flags image (the decoded flags from the
                                                                  // immediate)
                            FLAGS_WITH_COUNT,                     // the flags at bits 13:8 above a's low byte
                                                                  // (SHLD, SHRD by CL: the shift's count, flags)
                            FLAGS_POPF,                           // the decoders' decoded flags in the immediate
                            FLAGS_LOAD,                           // IRET's: POPF's but for the redirect (its far
                                                                  // jump's)
                            FLAGS_HANDLER                         // a delivery's: the decoded flags of a (the
                                                                  // pushed image) on to commit, TF and RF cleared,
                                                                  // and IF unless b's bit 24 (the selector from its
                                                                  // gate, the gate's type above it: a trap gate's)
                           } flags_function_t;
  typedef enum logic [3:0] {BIT_TEST, BIT_SET, BIT_RESET, BIT_COMPLEMENT, BIT_SCAN_FORWARD, BIT_SCAN_REVERSE
                           } bit_function_t;                      // (HSoC's bit unit's operations)
  typedef enum logic [3:0] {SYSTEM_CPUID_EAX, SYSTEM_CPUID_EBX, SYSTEM_CPUID_ECX, SYSTEM_CPUID_EDX,
                            SYSTEM_TSC_LOW,                       // the counter's low half
                            SYSTEM_TSC_HIGH,                      // its high half, a the low half read before (one
                                                                  // less if the low half has wrapped since)
                            SYSTEM_STRING_SETUP,                  // a REP string's batch from ECX (string_batch_t)
                            SYSTEM_STRING_CHECK,                  // ... and a redirect to the instruction itself
                                                                  // when it isn't the one predicted (immediate)
                            SYSTEM_CR0,                           // CR0 as MOV CR0, r writes it: a's bits it has
                                                                  // (PG, CD, NW, WP, TS, EM, MP), PE, ET, NE set
                            SYSTEM_MASK,                          // a's bits b keeps (the immediate: MOV's to CR3,
                                                                  // DR6, DR7: those the model keeps)
                            SYSTEM_CLTS,                          // CR0 (a) with TS clear
                            SYSTEM_DESCRIPTOR_OFFSET,             // a selector's (a) offset in the GDT (FFF8h)
                            SYSTEM_DESCRIPTOR_ACCESSED,           // a high dword (a) with its accessed bit set
                            SYSTEM_DESCRIPTOR_BASE,               // a descriptor's base from its low (a) and high (b)
                                                                  // dwords
                            SYSTEM_CODE_SELECTOR,                 // CS's selector after a far JMP or CALL: a's with
                                                                  // the RPL of b's (CS's: the CPL)
                            SYSTEM_HANDLER_SELECTOR               // ... after a delivery inward: a's (a gate's dword
                                                                  // at byte 2, its type kept above) with the DPL
                                                                  // of b's (its descriptor's high dword) as RPL
                           } system_function_t;
  // KIND_PROTECTION's (step4_plan.md M6b4): a probe's (LAR, LSL, VERR, VERW) reads its descriptor at the offset
  // PROTECTION_OFFSET gives (0 for a selector that names none), checks it against the level PROTECTION_LEVEL and
  // PROTECTION_REACH give, and writes ZF (KIND_SELECT then writes LAR's and LSL's register only with ZF set)
  typedef enum logic [3:0] {PROTECTION_OFFSET,  // a selector's (a) offset in the GDT, 0 when it names no descriptor
                                                // there (null, TI set, past the limit: b, GDT_LIMIT)
                            PROTECTION_LEVEL,   // the level a descriptor must allow: max(a's RPL, b's: CS's, the CPL)
                            PROTECTION_REACH,   // ... or 4, none, when the offset (b) is 0
                            PROTECTION_LAR,     // ZF: the descriptor (a: its high dword) is LAR's at the level (b);
                                                // the value: its attributes (a & 00F0FF00h)
                            PROTECTION_LSL,     // ZF: ... LSL's
                            PROTECTION_VERR,    // ZF: ... readable at the level
                            PROTECTION_VERW,    // ZF: ... writable at the level
                            PROTECTION_LIMIT,   // a descriptor's limit from its low (a) and high (b) dwords, G applied
                            PROTECTION_ARPL,    // a with b's RPL when a's is lower, and ZF so; else a, ZF clear
                            PROTECTION_BUSY,    // a TSS descriptor's high dword (a) with its busy bit set (LTR)
                            PROTECTION_GATE,    // a delivery's gate checked (step4_plan.md M6c2b): its dword at
                                                // byte 2 (a: the type, DPL and P above the selector) against the
                                                // IDT's limit (b) and CPL, for the immediate's gate_check_t; it
                                                // raises #GP or #NP (its value the event_t)
                            PROTECTION_IMAGE,   // an image read unit by unit (an x87 image loaded, FLDENV's,
                                                // FRSTOR's: M6c3c; POPA's pops: M6e) checked before any of it
                                                // applies: its units at offset a (the immediate's image_check_t),
                                                // through the micro-op's segment. It raises #GP(0), or #SS(0)
                                                // through SS, when the first fails; its value the bytes, less
                                                // one, of the units before the first that fails (all of them
                                                // when none does): the reach of the touch after it, which
                                                // raises the same for a later unit once the pages within the
                                                // reach are mapped (LOAD_TOUCHES: the model's order)
                            PROTECTION_STACK_LEVEL,  // a ring change's new SS (a) at the new CS's level (b's RPL;
                                                     // its TI clear): else the immediate's stack_check_t event
                                                     // with a's selector (step4_plan.md M6c4); and a's TI against
                                                     // b's: a frame's room (b: a XOR PROTECTION_ROOM's)
                            PROTECTION_TASK_STACK,   // the TSS's SS:ESP field for the level of a's RPL: its linear
                                                     // address; #TS(TR's selector, b) when TR is not present or
                                                     // the field past its limit (the immediate's stack_check_t)
                            PROTECTION_ROOM          // a delivery's frame (the immediate's stack_check_t bytes)
                                                     // below ESP a, in the stack of high dword b and low dword c
                                                     // (its destination's): 0 when it fits, else 4 (a TI)
                           } protection_function_t;
  typedef struct packed {
    logic [21:0] unused;
    logic        software;               // INT n's, INT 3's, INTO's: the gate's DPL checked against CPL
    logic        external;               // an exception's or an interrupt's: EXT set in the error code
    logic [7:0]  vector_number;
  } gate_check_t;
  typedef struct packed {
    logic [23:0] unused;
    logic        dwords;                 // its units: dwords (else words: a 16-bit image's, as the model reads it)
    logic [6:0]  extent;                 // its bytes less one
  } image_check_t;
  // an event, as a raising micro-op's value carries it to retirement (KIND_EVENT's immediate; #DE's: 0) and the
  // front end's delivery takes it: its vector and error code; a trap's pushed EIP is its instruction's next one
  typedef struct packed {
    logic [3:0]  unused;
    logic        at_boundary;            // taken at a boundary (interrupts.sv: INTR's, NMI's, a debug trap's):
                                         // its own EIP pushed, as a fault's, but with RF as it stands
    logic        software;               // INTO's (as INT n's: no EXT in its delivery's error codes)
    logic        trap;                   // (INTO's)
    logic        has_code;
    logic [7:0]  vector_number;
    logic [15:0] code;                   // (a #DB's, which has none: DR6's status, debug_status's)
  } event_t;
  // DR6 as a #DB leaves it (the model's): its B0-B3 the event's when it has any (a breakpoint's), BD and BS set
  // by it (GD's, the single step's)
  function automatic logic [31:0] debug_status(input logic [31:0] dr6, input logic [15:0] code);
    debug_status = (code[3:0] != '0 ? {dr6[31:4], code[3:0]} : dr6) | 32'(code) & (32'd1 << DR6_BD | 32'd1 << DR6_BS);
  endfunction
  localparam int EVENT_ON_OVERFLOW = 0;  // KIND_EVENT's function bit 0: only when OF is set (INTO)
  localparam logic [7:0] VECTOR_DE = 8'd0, VECTOR_DB = 8'd1, VECTOR_BP = 8'd3, VECTOR_OF = 8'd4, VECTOR_UD = 8'd6, VECTOR_NM = 8'd7,
                         VECTOR_DF = 8'd8,
                         VECTOR_TS = 8'd10, VECTOR_NP = 8'd11, VECTOR_SS = 8'd12, VECTOR_GP = 8'd13,
                         VECTOR_PF = 8'd14, VECTOR_MF = 8'd16;
  // an event's delivery through the IDT (routine.sv): INT n's and INT 3's, or the front end's after an event's
  // flush (its pseudo instruction, at the event's instruction's EIP)
  typedef struct packed {
    logic [7:0]  vector_number;
    logic        has_code;
    logic [15:0] code;
    logic        fault;                  // a fault's: the pushed EFLAGS has RF set (the model's)
    logic        software;               // INT n's, INT 3's, INTO's (else an exception's: EXT set in its codes)
    logic [31:0] eip;                    // the EIP pushed
  } delivery_t;
  // what a descriptor is loaded for, by which the load port checks it (descriptor_check.sv, step4_plan.md M6c2b)
  typedef enum logic [3:0] {USE_NONE,              // not a selector's read (a long form's re-reads at its offset)
                            USE_DATA,              // DS, ES, FS, GS
                            USE_STACK,             // SS
                            USE_TRANSFER,          // CS by a far JMP or CALL
                            USE_RETURN,            // CS by RETF or IRET (to an outer level: the assist's)
                            USE_HANDLER,           // CS by INT n's, INT 3's or INTO's delivery
                            USE_HANDLER_EXTERNAL,  // CS by an exception's or an interrupt's (EXT set)
                            USE_TASK,              // TR by LTR
                            USE_OUTER_RETURN,      // CS by RETF or IRET in the ring-change form (step4_plan.md
                                                   // M6c4): USE_RETURN's check, without the assist
                            USE_OUTER_STACK,       // SS by it: for its own RPL (PROTECTION_STACK_LEVEL checks
                                                   // that RPL is CS's)
                            USE_INNER_HANDLER,     // CS by a delivery in the ring-change form: USE_HANDLER's
                            USE_INNER_HANDLER_EXTERNAL,   // check, without the assist; ... (EXT set)
                            USE_INNER_STACK,       // SS by it, from the TSS: as USE_OUTER_STACK's, its faults #TS
                            USE_INNER_STACK_EXTERNAL,     // ... (EXT set)
                            USE_PROBE              // LAR, LSL, VERR, VERW: unchecked (PROTECTION_LAR and the rest
                                                   // judge it), none read for a null selector or one outside
                           } descriptor_use_t;
  // a ring change's stack check's (PROTECTION_STACK_LEVEL's, _TASK_STACK's, _ROOM's): the event and the frame
  typedef struct packed {
    logic [17:0] unused;
    logic [4:0]  frame_bytes;            // PROTECTION_ROOM's
    logic        external;               // EXT, in the event's code
    logic [7:0]  vector_number;          // #GP (a return's), #TS (a delivery's), #SS (the room's)
  } stack_check_t;
  // a far transfer's form after its descriptor's assist (the load's value, step4_plan.md M6c4): to another
  // level (the ring-change form: a return's outward, a delivery's inward), and which descriptors in it are read
  // as dwords, their accessed bits set (clear, or the GDT not 4-aligned: the long form's); or a delivery decoded
  // inward, as predicted, whose handler keeps the level (back to the short form)
  typedef struct packed {
    logic level_kept;
    logic stack_long;                    // the new stack's descriptor
    logic code_long;                     // the code's (CS's)
    logic ring_change;
  } transfer_form_t;
  // ... whether the instruction is decoded again in its long form (the ring-change form reads its descriptors
  // long or short itself, by stack_long and code_long)
  function automatic logic long_transfer(transfer_form_t f);
    return !f.level_kept && !f.ring_change;
  endfunction
  localparam int MULTIPLY_SIGNED = 0;    // function bit 0: IMUL (else MUL)
  localparam int MULTIPLY_HIGH = 1;      // function bit 1: the product's high half (MUL and IMUL r16/r32's eDX)
  localparam int MULTIPLY_PAIRED = 2;    // function bit 2: the low half of such a pair: the high half, next, reads
                                         // what it read, not the eAX it writes (paired below)
  localparam int MOVE_PAIRED = 0;        // function bit 0: XADD's move, paired as MUL's low half
  localparam int SHIFT_SHLD = 8, SHIFT_SHRD = 9;   // the shifter's double shifts
  localparam int DIVIDE_SIGNED = 0;      // function bit 0: IDIV (else DIV)
  localparam int DIVIDE_REMAINDER = 1;   // function bit 1: the remainder of the divide before (DIV r16/r32's eDX)
  // a branch micro-op's kind, for the predictor (the model's: perf/predict.c); none for the micro-ops that are
  // no instruction's branch (a REPE's exit). (Not an enum: Quartus takes no packed array of one, and the predictor
  // keeps arrays of these.)
  typedef logic [2:0] branch_t;
  localparam branch_t BRANCH_NONE = 3'd0, BRANCH_CONDITIONAL = 3'd1, BRANCH_JUMP = 3'd2, BRANCH_CALL = 3'd3,
                      BRANCH_RETURN = 3'd4, BRANCH_INDIRECT = 3'd5, BRANCH_INDIRECT_CALL = 3'd6;
  function automatic logic calls_kind(input branch_t b);
    calls_kind = b == BRANCH_CALL || b == BRANCH_INDIRECT_CALL;
  endfunction
  // the BTB (btb.sv): an entry (empty: kind BRANCH_NONE), kept in the block holding the branch's first byte
  localparam int BTB_SETS = 64, BTB_WAYS = 8;   // (a block's branches share a set: fetch reads them at once)
  localparam int BTB_TAG = $clog2(BTB_SETS) + 4;   // the tag's lowest address bit
  typedef logic [$clog2(BTB_WAYS)-1:0] btb_way_t;
  // gshare (gshare.sv): the global history's bits, one for each conditional fetch knows (a BTB entry), taken or
  // not; 2^GSHARE_HISTORY counters in rows of 16
  localparam int GSHARE_HISTORY = 16;
  localparam int GSHARE_ROWS = 2 ** (GSHARE_HISTORY - 4), GSHARE_ROW = GSHARE_HISTORY - 4;
  typedef logic [GSHARE_HISTORY-1:0] history_t;
  typedef struct packed {
    branch_t      kind;
    logic         crosses;               // the branch ends in the next block
    logic [3:0]   last;                  // its last byte in the block it ends in
    logic [31:BTB_TAG] tag;
    logic [31:0]  target;
  } btb_entry_t;
  // what fetch found for a branch, carried to retirement to train the BTB and gshare: its entry (in the block of
  // its first byte, ending at its last) and the entry's way; the history its block's gshare row was read with, and
  // its counter there
  typedef struct packed {
    logic       hit;
    btb_way_t   way;
    history_t   history;
    logic [1:0] counter;
  } btb_note_t;
  // what fetch predicted for an instruction: it turned at its end (to target, by an entry of that kind), and its
  // entry
  typedef struct packed {
    logic        jumped;
    logic [31:0] target;
    branch_t     kind;
    btb_note_t   note;
  } fetched_t;
  // the front end's state in program order (front_end.sv): gshare's history and the return stack's top as the
  // instructions before leave them (their branches as predicted), the decoded flags, and the code lines' tail
  // just after the instruction's last block's place (code_lines.sv: a resteer drops the lines listed after it,
  // and retirement moves the list's head to just before it). A branch's micro-op carries it from before its
  // instruction, so that fetch can start again after the branch when it executes (front_after)
  typedef struct packed {
    history_t                   history;
    logic [$clog2(RETURNS)-1:0] return_top;
    decoded_flags_t             flags;
    code_position_t             code_tail;
  } front_state_t;
  typedef enum logic [3:0] {LOOP_NE, LOOP_E, LOOP_ANY, LOOP_JECXZ} loop_t;   // (LOOPNE E0, LOOPE E1, LOOP E2, JECXZ E3)

  // an instruction's form: its micro-ops' roles, in order (the decoder builds each role's micro-op; the fetch
  // queue counts them). Past four, the decoder gives them over two clocks, four in the first; a routine's
  // micro-ops are routine.sv's, over as many clocks as it takes. Every check comes before the first write to
  // the machine (step4_plan.md M6c2): the loads, then a store's address, then the rest; its data last.
  typedef enum logic [2:0] {ROLE_LOAD, ROLE_PRE, ROLE_OPERATION, ROLE_POST, ROLE_STORE_ADDRESS, ROLE_STORE_DATA,
                            ROLE_ADJUST, ROLE_BRANCH} role_t;
  typedef enum logic [5:0] {
    FORM_OPERATION,          // the operation (an unknown instruction's: its #UD)
    FORM_LOAD,               // a load into its register, a narrow one merged (MOV r, m; IN; OUT)
    FORM_LOAD_OPERATION,     // a load into the temporary, the operation on it
    FORM_READ_MODIFY_WRITE,  // ... and the result stored back (the store's address before the operation)
    FORM_STORE,              // a store (MOV m, r/imm)
    FORM_OPERATION_STORE,    // the store's address, the operation into the temporary, stored (SETcc m)
    FORM_PUSH,               // the store below ESP, ESP's adjustment
    FORM_OPERATION_PUSH,     // PUSHF: the store's address below ESP, the operation into the temporary, its data,
                             // ESP's adjustment
    FORM_POP_OPERATION,      // POPF: the load at ESP into the temporary, ESP's adjustment, the operation on it
    FORM_LOAD_PUSH,          // PUSH m: the load into the temporary first
    FORM_POP,                // the load at ESP, ESP's adjustment
    FORM_POP_STORE,          // POP m: the load at ESP, the store's address (formed with ESP after the pop), ESP's
                             // adjustment, the store's data
    FORM_OPERATION_POST,     // MUL, DIV r16/r32: the operation into eAX, the second into eDX
    FORM_LOAD_OPERATION_POST,// ... their memory forms: the load into the temporary first
    FORM_PRE_OPERATION,      // SHLD, SHRD r, r, CL: the count and flags first; XADD r, r: the move, paired
    FORM_PRE_OPERATION_POST, // XCHG r, r: the temporary takes one, the one the other, the other the temporary;
                             // CMPXCHG r, r: the compare, then each write; XADD r8, r8 in one register
    FORM_LEAVE,              // the load at EBP into the temporary, ESP from EBP past it, EBP from the temporary
    FORM_TABLE,              // XLAT: the index from AL, the load into AL
    FORM_OUT,                // OUT: eAX into the temporary, then the port write, which takes it at the head
    FORM_LOOP,               // ECX's decrement, the jump on it
    FORM_CALL,               // the return address pushed, the jump
    FORM_RETURN,             // the return address loaded, ESP's adjustment, the jump
    FORM_LOAD_BRANCH,        // JMP m: the target loaded, the jump
    FORM_PREFIX,             // a prefix before the one its instruction counts: no micro-op (the decoders pass it on)
    FORM_LOAD_PRE_OPERATION_STORE,      // XADD m, r; SHLD, SHRD m, r, CL (the count into the second temporary):
                                        // the load, the store's address, ..., the store's data
    FORM_LOAD_PRE_OPERATION_POST_STORE, // CMPXCHG m, r (the same)
    FORM_LOAD_CALL,          // CALL m: the target loaded, the return address pushed, the jump
    FORM_PRE_CALL,           // CALL ESP: ESP into the temporary first
    FORM_ROUTINE,            // PUSHA, POPA, ENTER, BT* m, r, CPUID, RDTSC, SGDT, SIDT, LGDT, LIDT: routine.sv's;
                             // the x87's images (x87_image.sv) and FPATAN (x87_flows.sv) (its count: four, so it
                             // is alone)
    FORM_EXCHANGE,           // XCHG m, r: the load into the temporary, the register stored, the temporary moved
    FORM_LOAD_PRE_OPERATION, // FLD m80: the significand loaded into the x87 temporary, the sign and exponent's
                             // word (pre) into the pushed name, joined
    FORM_TWO_STORES,         // FSTP m80: the significand's eight bytes stored, then the sign and exponent's word
                             // (pre and post: its address and data)
    FORM_OPERATION_TWO_STORES,   // FBSTP: the operation into the x87 temporary, then stored as FSTP m80's
    FORM_STRING              // MOVS, CMPS, STOS, LODS, SCAS, INS, OUTS: string_sequencer.sv's (count four: alone)
  } form_t;
  typedef struct packed {
    logic [2:0]                              count;
    logic [UOPS_PER_INSTRUCTION-1:0][2:0]    second; // [k] the (4+k)-th micro-op's role_t
    logic [UOPS_PER_INSTRUCTION-1:0][2:0]    first;  // [k] the k-th micro-op's role_t (past the count:
                                                     // don't-care; bits, as Quartus packs no enum)
  } sequence_t;
  // an instruction's shape as the fetch queue works it out once, as its block arrives, and the ring keeps it
  // with each byte (the decoder starts from it, a flop, not from the bytes)
  typedef struct packed {
    logic       known;                   // in the decoders' set (else the form is FORM_OPERATION)
    logic       known_opcode;            // the opcode in it, for some ModRM: an unknown instruction's #UD comes
                                         // after its ModRM (and displacement), else after its opcode (the model's)
    form_t      form;
    logic [2:0] count;                   // its micro-ops: the form's
  } opcode_shape_t;                      // (what the opcode, the map and 66h decide)
  typedef struct packed {
    logic          prefixed;             // a prefix of the set first
    logic          two_byte;             // the two-byte map's (0Fh before the opcode)
    opcode_shape_t opcode;
  } shape_t;
  localparam shape_t PREFIX_SHAPE = '{prefixed: 1'b0, two_byte: 1'b0,
                                      opcode: '{known: 1'b1, known_opcode: 1'b1, form: FORM_PREFIX, count: 3'd0}};

  function automatic sequence_t form_sequence(input form_t form);
    case (form)
      FORM_OPERATION:         form_sequence = '{3'd1, '0, '{ROLE_LOAD, ROLE_LOAD, ROLE_LOAD, ROLE_OPERATION}};
      FORM_LOAD:              form_sequence = '{3'd1, '0, '{ROLE_LOAD, ROLE_LOAD, ROLE_LOAD, ROLE_LOAD}};
      FORM_LOAD_OPERATION:    form_sequence = '{3'd2, '0, '{ROLE_LOAD, ROLE_LOAD, ROLE_OPERATION, ROLE_LOAD}};
      FORM_READ_MODIFY_WRITE: form_sequence = '{3'd4, '0, '{ROLE_STORE_DATA, ROLE_OPERATION, ROLE_STORE_ADDRESS, ROLE_LOAD}};
      FORM_STORE:             form_sequence = '{3'd2, '0, '{ROLE_LOAD, ROLE_LOAD, ROLE_STORE_DATA, ROLE_STORE_ADDRESS}};
      FORM_OPERATION_STORE:   form_sequence = '{3'd3, '0, '{ROLE_LOAD, ROLE_STORE_DATA, ROLE_OPERATION, ROLE_STORE_ADDRESS}};
      FORM_PUSH:              form_sequence = '{3'd3, '0, '{ROLE_LOAD, ROLE_ADJUST, ROLE_STORE_DATA, ROLE_STORE_ADDRESS}};
      FORM_OPERATION_PUSH:    form_sequence = '{3'd4, '0, '{ROLE_ADJUST, ROLE_STORE_DATA, ROLE_OPERATION, ROLE_STORE_ADDRESS}};
      FORM_POP_OPERATION:     form_sequence = '{3'd3, '0, '{ROLE_LOAD, ROLE_OPERATION, ROLE_ADJUST, ROLE_LOAD}};
      FORM_LOAD_PUSH:         form_sequence = '{3'd4, '0, '{ROLE_ADJUST, ROLE_STORE_DATA, ROLE_STORE_ADDRESS, ROLE_LOAD}};
      FORM_POP:               form_sequence = '{3'd2, '0, '{ROLE_LOAD, ROLE_LOAD, ROLE_ADJUST, ROLE_LOAD}};
      FORM_POP_STORE:         form_sequence = '{3'd4, '0, '{ROLE_STORE_DATA, ROLE_ADJUST, ROLE_STORE_ADDRESS, ROLE_LOAD}};
      FORM_OPERATION_POST:    form_sequence = '{3'd2, '0, '{ROLE_LOAD, ROLE_LOAD, ROLE_POST, ROLE_OPERATION}};
      FORM_LOAD_OPERATION_POST: form_sequence = '{3'd3, '0, '{ROLE_LOAD, ROLE_POST, ROLE_OPERATION, ROLE_LOAD}};
      FORM_PRE_OPERATION:     form_sequence = '{3'd2, '0, '{ROLE_LOAD, ROLE_LOAD, ROLE_OPERATION, ROLE_PRE}};
      FORM_PRE_OPERATION_POST: form_sequence = '{3'd3, '0, '{ROLE_LOAD, ROLE_POST, ROLE_OPERATION, ROLE_PRE}};
      FORM_LEAVE:             form_sequence = '{3'd3, '0, '{ROLE_LOAD, ROLE_POST, ROLE_ADJUST, ROLE_LOAD}};
      FORM_TABLE:             form_sequence = '{3'd2, '0, '{ROLE_LOAD, ROLE_LOAD, ROLE_LOAD, ROLE_PRE}};
      FORM_OUT:               form_sequence = '{3'd2, '0, '{ROLE_LOAD, ROLE_LOAD, ROLE_LOAD, ROLE_PRE}};
      FORM_LOOP:              form_sequence = '{3'd2, '0, '{ROLE_LOAD, ROLE_LOAD, ROLE_BRANCH, ROLE_OPERATION}};
      FORM_CALL:              form_sequence = '{3'd4, '0, '{ROLE_BRANCH, ROLE_ADJUST, ROLE_STORE_DATA, ROLE_STORE_ADDRESS}};
      FORM_RETURN:            form_sequence = '{3'd3, '0, '{ROLE_LOAD, ROLE_BRANCH, ROLE_ADJUST, ROLE_LOAD}};
      FORM_PREFIX:            form_sequence = '{3'd0, '0, '{ROLE_LOAD, ROLE_LOAD, ROLE_LOAD, ROLE_LOAD}};
      FORM_LOAD_PRE_OPERATION: form_sequence = '{3'd3, '0, '{ROLE_LOAD, ROLE_OPERATION, ROLE_PRE, ROLE_LOAD}};
      FORM_TWO_STORES:        form_sequence = '{3'd4, '0, '{ROLE_POST, ROLE_PRE, ROLE_STORE_DATA, ROLE_STORE_ADDRESS}};
      FORM_OPERATION_TWO_STORES:
        form_sequence = '{3'd5, '{ROLE_LOAD, ROLE_LOAD, ROLE_LOAD, ROLE_POST},
                                '{ROLE_PRE, ROLE_STORE_DATA, ROLE_STORE_ADDRESS, ROLE_OPERATION}};
      FORM_LOAD_PRE_OPERATION_STORE:
        form_sequence = '{3'd5, '{ROLE_LOAD, ROLE_LOAD, ROLE_LOAD, ROLE_STORE_DATA},
                                '{ROLE_OPERATION, ROLE_PRE, ROLE_STORE_ADDRESS, ROLE_LOAD}};
      FORM_LOAD_PRE_OPERATION_POST_STORE:
        form_sequence = '{3'd6, '{ROLE_LOAD, ROLE_LOAD, ROLE_STORE_DATA, ROLE_POST},
                                '{ROLE_OPERATION, ROLE_PRE, ROLE_STORE_ADDRESS, ROLE_LOAD}};
      FORM_LOAD_CALL:
        form_sequence = '{3'd5, '{ROLE_LOAD, ROLE_LOAD, ROLE_LOAD, ROLE_BRANCH},
                                '{ROLE_ADJUST, ROLE_STORE_DATA, ROLE_STORE_ADDRESS, ROLE_LOAD}};
      FORM_PRE_CALL:
        form_sequence = '{3'd5, '{ROLE_LOAD, ROLE_LOAD, ROLE_LOAD, ROLE_BRANCH},
                                '{ROLE_ADJUST, ROLE_STORE_DATA, ROLE_STORE_ADDRESS, ROLE_PRE}};
      FORM_ROUTINE:           form_sequence = '{3'd4, '0, '{ROLE_LOAD, ROLE_LOAD, ROLE_LOAD, ROLE_LOAD}};
      FORM_EXCHANGE:          form_sequence = '{3'd4, '0, '{ROLE_OPERATION, ROLE_STORE_DATA, ROLE_STORE_ADDRESS, ROLE_LOAD}};
      FORM_STRING:            form_sequence = '{3'd4, '0, '{ROLE_LOAD, ROLE_LOAD, ROLE_LOAD, ROLE_LOAD}};
      default:                form_sequence = '{3'd2, '0, '{ROLE_LOAD, ROLE_LOAD, ROLE_BRANCH, ROLE_LOAD}};   // FORM_LOAD_BRANCH
    endcase
  endfunction

  // XADD r8, r8 on the two bytes of one register (AL and AH, ...): the pair's add would merge into the
  // register as it was before the move, so it goes through the temporary (three micro-ops)
  function automatic logic byte_halves(input logic [7:0] opcode, input logic [7:0] modrm);
    byte_halves = !opcode[0] && modrm[1:0] == modrm[4:3] && modrm[2] != modrm[5];
  endfunction

  // a load's function: a memory read, or an I/O cycle at the port its address names (IN, OUT: M2c), or a
  // locked instruction's memory read (M3d2: at the head, LOCK# held until its store, the unlocking write)
  typedef enum logic [1:0] {LOAD_MEMORY, LOAD_IN, LOAD_OUT, LOAD_LOCKED} load_function_t;   // (function bits 1:0)
  localparam int LOAD_MERGES = 2;        // function bit 2: the load merges into its register (reads_destination)
  localparam int LOAD_TOUCHES = 3;       // function bit 3: a touch, no value, of an image's units from its base
                                         // to its index (PROTECTION_IMAGE's reach): the pages of its first and
                                         // last bytes checked, a page miss's at the second page's first byte;
                                         // then, its reach short of its `immediate` (the image's bytes less one),
                                         // the segment's fault of the unit after it. So the loads of POPA, FLDENV
                                         // and FRSTOR after it can't fault (x86 writes no register of an
                                         // instruction that faults)
  // an x87 load's or store data's format: none (an ordinary access); a single (m32) or a double (m64), converted
  // to or from the register format (a store's rounded by the control word, its source b; its value is source a);
  // the same as an operation's operand (_OPERAND: FADD m32 and the like), whose load raises no DE: the operation
  // does, its micro-op carrying the format (beside a NaN it raises none, as the x87); nor IE, an SNaN loaded as
  // it is (the operation raises IE, and gives a QNaN beside it over it, the host's);
  // an integer (the access's size: m16, m32 or m64), the same (FILD, FIST); FLDCW's control word (m16, its
  // defined bits kept); m80's pieces, as they are: the significand (eight bytes) and the sign and exponent (a
  // word); a load's piece is the register value's, its other bits zero. An eight-byte access not 4-aligned takes
  // the assist (its instruction fetched again, in its long form: decoder.sv), whose pieces are dwords: a load of
  // a double, an integer or a significand that merges (a dword) takes its low dword from the temporary
  // (merged_register), and a store data takes a dword of the converted double or integer or of the significand
  // (_LOW, _HIGH: x87_dword)
  typedef enum logic [3:0] {X87_FORMAT_NONE, X87_FORMAT_SINGLE, X87_FORMAT_DOUBLE, X87_FORMAT_CONTROL_WORD,
                            X87_FORMAT_SIGNIFICAND, X87_FORMAT_SIGN_EXPONENT, X87_FORMAT_DOUBLE_LOW,
                            X87_FORMAT_DOUBLE_HIGH, X87_FORMAT_SIGNIFICAND_LOW, X87_FORMAT_SIGNIFICAND_HIGH,
                            X87_FORMAT_INTEGER, X87_FORMAT_INTEGER_LOW, X87_FORMAT_INTEGER_HIGH,
                            X87_FORMAT_SINGLE_OPERAND, X87_FORMAT_DOUBLE_OPERAND,
                            X87_FORMAT_DESCRIPTOR  // (no x87 value: a segment load's descriptor, eight bytes at the
                                                   // selector's offset, the whole in the x87 value's significand,
                                                   // its base the value: load_port.sv)
                           } x87_format_t;
  // an eight-byte store's format's dword (the assist's long form)
  function automatic x87_format_t x87_dword(input x87_format_t format, input logic high);
    case (format)
      X87_FORMAT_SIGNIFICAND: x87_dword = high ? X87_FORMAT_SIGNIFICAND_HIGH : X87_FORMAT_SIGNIFICAND_LOW;
      X87_FORMAT_INTEGER:     x87_dword = high ? X87_FORMAT_INTEGER_HIGH : X87_FORMAT_INTEGER_LOW;
      default:                x87_dword = high ? X87_FORMAT_DOUBLE_HIGH : X87_FORMAT_DOUBLE_LOW;
    endcase
  endfunction
  // a fast string's copy load: eight bytes, not the x87's (its bytes go to the store after it)
  function automatic logic copies(input logic [1:0] size, input x87_format_t format);
    copies = size == 2'd3 && format == X87_FORMAT_NONE;
  endfunction
  // whether a value rounded by RC goes up, from its sign, its last bit kept, the next bit (half) and whether any
  // below that is one (more)
  function automatic logic x87_round_up(input logic [1:0] rc, input logic sign, input logic last, input logic half,
                                        input logic more);
    case (rc)
      2'd0:    x87_round_up = half && (more || last);   // to nearest, ties to even
      2'd1:    x87_round_up = (half || more) && sign;   // down
      2'd2:    x87_round_up = (half || more) && !sign;  // up
      default: x87_round_up = 1'b0;                     // toward zero
    endcase
  endfunction
  // the flags an x87 micro-op's execution raises, ORed into the status word as it commits: the exceptions
  // (the status word's bits 5:0: PE UE OE ZE DE IE) and SF (a stack fault, bit 6), C1's round-up (an
  // instruction that rounds sets C1 to it), and the condition codes a compare, FXAM, a remainder or a stack
  // fault finds, {C3, C2, C1, C0} (ORed with its decoded ones), but for C3 and C0 when they are kept (a
  // remainder's NaN result, a stack fault but a compare's: the host's); and `unchanged`, an instruction that writes nothing, its codes alone (a
  // trigonometric one out of range: C2), kept as an unmasked exception's (rob.sv)
  typedef struct packed {
    logic       unchanged;
    logic       codes_kept;
    logic       stack_fault;
    logic [3:0] condition;
    logic       round_up;
    logic [5:0] exceptions;
  } x87_raised_t;
  localparam int X87_IE = 0, X87_DE = 1, X87_ZE = 2, X87_OE = 3, X87_UE = 4, X87_PE = 5;
  localparam int JUMP_FAR = 0;           // a jump's function bit 0: a far transfer's (its target a plus b, the new
                                         // CS's base; it redirects at retirement only, step4_plan.md M6b3)
  localparam int JUMP_ALWAYS = 1;        // ... bit 1: to the linear address a, redirecting whatever was predicted
                                         // (an event's delivery, IRET: fetch and the decoded flags start again
                                         // from commit's)
  localparam int STORE_UNLOCKS = 0;      // a store address's function bit 0: the locked instruction's store
  function automatic logic is_port(input load_function_t load_function);   // IN, OUT: an I/O cycle at a port
    is_port = load_function == LOAD_IN || load_function == LOAD_OUT;
  endfunction

  // the micro-ops the memory queue holds
  function automatic logic is_memory(input kind_t kind);
    is_memory = kind == KIND_LOAD || kind == KIND_STORE_ADDRESS || kind == KIND_STORE_DATA;
  endfunction

  // the segment registers, in the encoding's order; and the linear address space, no segment's (a
  // descriptor's load, through GDTR)
  typedef enum logic [2:0] {SEGMENT_ES, SEGMENT_CS, SEGMENT_SS, SEGMENT_DS, SEGMENT_FS, SEGMENT_GS, SEGMENT_LINEAR
                           } segment_t;
  localparam int SEGMENTS = 6;
  // a segment register's hidden part: its descriptor's two dwords, as a segment load commits them (a null
  // selector's zeros); the base and the attributes are wires from them
  typedef struct packed {
    logic [31:0] high, low;
  } descriptor_t;
  function automatic logic [31:0] base_of(input descriptor_t d);
    base_of = {d.high[31:24], d.high[7:0], d.low[31:16]};
  endfunction
  // ... its limit, in bytes (G scales it by 4 K)
  function automatic logic [31:0] limit_of(input descriptor_t d);
    limit_of = d.high[23] ? {d.high[19:16], d.low[15:0], 12'hFFF} : {12'd0, d.high[19:16], d.low[15:0]};
  endfunction
  // ... whether it is expand-down data
  function automatic logic expands_down(input descriptor_t d);
    expands_down = !d.high[11] && d.high[10];
  endfunction
  localparam descriptor_t FLAT_CODE = '{high: 32'h00CF_9B00, low: 32'h0000_FFFF};   // reset's CS (spec §2)
  localparam descriptor_t FLAT_DATA = '{high: 32'h00CF_9300, low: 32'h0000_FFFF};   // ... and the others

  // the prefixes an instruction's earlier ones (FORM_PREFIX) leave for it, passed from decoder to decoder
  typedef enum logic [1:0] {REPEAT_NONE, REPEAT_NE, REPEAT_E} repeat_t;   // (none, F2h REPNE, F3h REP/REPE)
  typedef struct packed {
    logic        pending;                // a prefix came before
    logic [31:0] eip;                    // ... the first one's address: the instruction's
    logic        operand16;              // 66h
    logic        overridden;             // a segment override (the last one counts)
    segment_t    segment;                // ... its segment
    logic        lock;                   // F0h
    repeat_t     repeat_prefix;          // F2h, F3h (the last one counts)
  } prefixes_t;

  // a string instruction, as the decoder gives it to the string sequencer (string_sequencer.sv)
  typedef enum logic [2:0] {STRING_MOVS, STRING_CMPS, STRING_STOS, STRING_LODS, STRING_SCAS, STRING_INS, STRING_OUTS
                           } string_operation_t;
  typedef struct packed {
    logic              valid;            // the instruction is one, in the set
    string_operation_t operation;
    logic [1:0]        size;             // its element's: 0 byte, 1 word, 2 dword
    repeat_t           repeat_prefix;
    segment_t          segment;          // the source's (DS, or an override; the destination's is ES)
    logic              direction;        // DF: the pointers step down
    logic [31:0]       eip, next_eip;    // its address (its first prefix's), the next instruction's
    logic              refused;          // REP INS or OUTS at CPL above IOPL: #GP(0) unless ECX is 0 (M6c4)
  } string_t;
  // a REP string's batch, as its setup makes it (integer_unit.sv): at most STRING_BATCH elements, whether ECX
  // has more (the sequencer then sets up again), and whether its MOVS or STOS may move eight bytes a pair of
  // micro-ops (DF clear, the pointers aligned by 8, MOVS's two apart)
  localparam int STRING_BATCH = 4096;
  typedef struct packed {
    logic        pairs;
    logic        more;
    logic [12:0] count;
  } string_batch_t;
  // the setup's and the check's immediate: what the batch is made of, and the check's prediction
  typedef struct packed {
    logic          single;               // one element a batch (while debugging: M6f, the model's step an element)
    logic          moves_ecx;            // the setup moves ECX past the batch (MOVS, STOS, LODS, INS, OUTS, without
                                         // paging; under it, a micro-op after the elements: string_sequencer.sv)
    logic          pairs_wanted;         // MOVS or STOS, DF clear
    logic          pairs_read;           // ... MOVS: ESI's alignment counts too
    logic [1:0]    size;                 // the element's (the batch ends before its first that would fault:
    logic          direction;            // step4_plan.md M6c3a), DF
    logic          sourced;              // ESI addresses the source (MOVS, CMPS, LODS, OUTS) ...
    segment_t      source_segment;       // ... in DS or an override's segment
    logic          destined;             // EDI addresses the destination (MOVS, CMPS, STOS, SCAS, INS), in ES ...
    logic          destination_written;  // ... and writes it (MOVS, STOS, INS)
    logic          refused;              // #GP(0) unless ECX is 0 (string_t's), the batch empty
    string_batch_t predicted;            // (the check's)
  } string_setup_t;
  function automatic string_batch_t batch_of(input logic [31:0] ecx, input logic [31:0] esi, input logic [31:0] edi,
                                             input string_setup_t setup);
    batch_of.more = ecx > (setup.single ? 32'd1 : 32'(STRING_BATCH));
    batch_of.count = batch_of.more ? (setup.single ? 13'd1 : 13'(STRING_BATCH)) : ecx[12:0];
    batch_of.pairs = !setup.single && setup.pairs_wanted && ((setup.pairs_read ? esi : 32'd0) | edi) % 8 == 0
                  && !(setup.pairs_read && esi == edi);
  endfunction

  // a register operand: a renamed register and, for a byte operand, whether it is bits 15:8 (AH CH DH BH)
  typedef logic [$clog2(REGISTERS)-1:0] register_number_t;   // EAX ECX EDX EBX ESP EBP ESI EDI, the
                                                             // temporaries, ... (REGISTERS)
  typedef struct packed {
    logic             valid;
    register_number_t number;
    logic             high_byte;
  } register_t;
  function automatic register_t full_register(input int n);   // register n's whole value
    full_register = '{valid: 1'b1, number: register_number_t'(n), high_byte: 1'b0};
  endfunction
  function automatic logic is_x87_register(input register_t r);   // the x87 domain's (an x87_word_t)
    is_x87_register = r.valid && r.number >= register_number_t'(X87_NAME);
  endfunction
  // an instruction's own x87 register (its memory operand's, a flow's): no state, so a kept instruction's commits
  function automatic logic is_x87_temporary(input register_t r);
    is_x87_temporary = r.valid && r.number >= register_number_t'(X87_TEMPORARY);
  endfunction

  // ---- the x87 (step4_plan.md M5) ----
  // An 80-bit value, the register format: sign, the exponent biased by 16383, the significand with its
  // integer bit (bit 63) explicit.
  typedef struct packed {
    logic        sign;
    logic [14:0] exponent;
    logic [63:0] significand;
  } x87_value_t;
  // a flow's intermediate (step4_plan.md M8, docs/notes/m8_flows.md): a fixed point times 2^scale, and the few
  // bits a step passes on beside it
  typedef struct packed {
    logic [3:0]         notes;           // (the octant, the quadrant, a special's mark: FLOW_KEPT and the rest)
    logic signed [17:0] scale;
    logic signed [85:0] fixed;           // its lsb 2^-82 (to +-8: the flows' sums; a factor its low 84)
  } x87_scaled_t;
  // an x87 register's word (the ROB's, the bypass's, the file's): an x87 value, or a flow's intermediate, the
  // whole word (x87_scaled_t'(word))
  typedef struct packed {
    logic [$bits(x87_scaled_t)-$bits(x87_value_t)-1:0] scaled_top;   // (a value's: 0)
    x87_value_t                                         value;
  } x87_word_t;
  function automatic x87_word_t x87_word(input x87_value_t value);
    x87_word = '{scaled_top: '0, value: value};
  endfunction

  // the microcoded x87's fixed-point micro-ops (KIND_X87_FLOW's function codes: x87_flow.sv, which says what each
  // does), and their immediates' bits
  typedef enum logic [3:0] {FLOW_ADDX, FLOW_SHIFTX,                             // one clock
                            FLOW_NORMX,                                        // three (x87_flow_step.sv's)
                            FLOW_SELECTX,                                      // one
                            FLOW_STEP,                                         // a flow's own (x87_step_t): one
                                                                               // clock or three (flow_long_step)
                            FLOW_TABLEX,                                       // three (a block RAM, its output registered)
                            FLOW_MULX, FLOW_FLOATX, FLOW_REDUCEX               // three, the adder's
                           } x87_flow_t;
  // a flow's own steps (FLOW_STEP's immediate, its low five bits), each a flow's: FPATAN's, the sine's and
  // cosine's, FPTAN's, F2XM1's, the logarithms' (docs/notes/m8_flows.md)
  typedef enum logic [4:0] {STEP_ATAN_CLASS, STEP_ATAN_P, STEP_ATAN_Q, STEP_ATAN_K, STEP_ATAN_NUM, STEP_ATAN_NORM,
                            STEP_ATAN_BASE, STEP_ATAN_DONE,
                            STEP_TRIG_CLASS, STEP_TRIG_X, STEP_TRIG_T, STEP_TRIG_LEAD,
                            STEP_TAN_NORM,
                            STEP_EXP_CLASS, STEP_EXP_FIX, STEP_LEAD, STEP_EXP_T, STEP_EXP_SUM,
                            STEP_LOG_CLASS, STEP_LOG_ARGUMENT, STEP_LOG_HALVE, STEP_LOG_SUM,
                            STEP_ATAN_DEN
                           } x87_step_t;
  // a step that takes the three-clock path: it reads an x87 value's class or normal form, normalizes, or shifts
  // beside an add (x87_flow_step.sv's held operands); the others one clock
  function automatic logic flow_long_step(input x87_step_t s);
    case (s)
      STEP_ATAN_CLASS, STEP_ATAN_P, STEP_ATAN_NORM, STEP_TRIG_CLASS, STEP_TRIG_X, STEP_TRIG_LEAD, STEP_TAN_NORM,
      STEP_EXP_CLASS, STEP_EXP_FIX, STEP_LEAD, STEP_LOG_CLASS, STEP_LOG_ARGUMENT, STEP_LOG_SUM:
        flow_long_step = 1'b1;
      default: flow_long_step = 1'b0;
    endcase
  endfunction
  // a flow micro-op of three clocks (x87_flow.sv's long result), else one
  function automatic logic flow_long(input x87_flow_t operation, input logic [31:0] immediate);
    case (operation)
      FLOW_ADDX, FLOW_SHIFTX, FLOW_SELECTX: flow_long = 1'b0;
      FLOW_STEP:                            flow_long = flow_long_step(x87_step_t'(immediate[4:0]));
      default:                              flow_long = 1'b1;   // (NORMX, TABLEX, MULX, FLOATX, REDUCEX)
    endcase
  endfunction
  // TABLEX's tables (its immediate): the reciprocal seed (RECIPROCAL_TABLE), the arctangent's A_k
  // (ARCTANGENT_TABLE, k = a's bits 82:70, to 4096), the sine's and cosine's S' and C' (SINE_TABLE and
  // COSINE_TABLE, k = a rounded to 2^-9, swapped by a's note FLOW_USES_COSINE), the exponential's H, half of
  // 2^(k/512) (EXPONENTIAL_TABLE, k = a rounded to 2^-9, from -512 to 512; its note FLOW_K_ZERO), the
  // logarithms' R_k and 1 + T_k (LOG_RECIPROCAL_TABLE, LOG_TABLE, k = a - 1 rounded to 2^-9, from -128 to 256)
  typedef enum logic [2:0] {FLOW_RECIPROCAL, FLOW_ARCTANGENT, FLOW_TRIG_FIRST, FLOW_TRIG_SECOND,
                            FLOW_EXPONENTIAL, FLOW_LOG_RECIPROCAL, FLOW_LOG} flow_table_t;
  localparam int FLOW_SUBTRACTS = 0;            // ADDX: a - b
  localparam int FLOW_AT_ZERO = 0;              // NORMX: at scale 0
  localparam int FLOW_INEXACT = 0;              // FLOATX: a truncated (a bit below it), PE always, UE when denormal
  localparam int FLOW_NOTED_SIGN = 1;           // ... negated where a's note FLOW_NEGATE is set
  localparam int FLOW_QUIET_C1 = 2;             // ... its round-up not raised (FSINCOS's sine: C1 the cosine's)
  localparam int FLOW_NOTED_EXACT = 3;          // ... no bit below a where its note FLOW_EXACT is set (PE still)
  localparam int FLOW_COSINE = 5;               // TRIG_CLASS, REDUCEX: the function the cosine (else the sine)
  localparam int FLOW_BRANCHES = 6;             // TRIG_CLASS: its class answers the sequencer (x87_port's `classed`)
  localparam int FLOW_PLUS_ONE = 5;             // LOG_CLASS, LOG_ARGUMENT: FYL2XP1's log2(1 + x) (else FYL2X's)
  localparam int FLOW_STEP_AT_ZERO = 7;         // LOG_HALVE: at scale 0 (a step's immediate: its bits 4:0 the step)
  // the instructions the sequencer gives as flows (x87_flows.sv)
  typedef enum logic [2:0] {FLOWS_FPATAN, FLOWS_FSIN, FLOWS_FCOS, FLOWS_FSINCOS, FLOWS_FPTAN,
                            FLOWS_F2XM1, FLOWS_FYL2X, FLOWS_FYL2XP1} x87_flows_t;
  localparam int FLOW_COMPLEMENT = 0;           // MULX: b as 2 - b
  localparam int FLOW_HALVED = 1;               // ... both factors halved
  localparam int FLOW_CONSTANT_B = 2;           // ... b a constant (bits 7:4 which, 8 negated: flow_constant_t)
  localparam int FLOW_CONSTANT_ADDEND = 3;      // ... a constant added (bits 12:9 which, 13 negated)
  localparam int FLOW_B_WHICH = 4;
  localparam int FLOW_B_NEGATED = 8;
  localparam int FLOW_ADDEND_WHICH = 9;
  localparam int FLOW_ADDEND_NEGATED = 13;
  typedef enum logic [3:0] {FLOW_ZERO, FLOW_ONE, FLOW_ONE_HALF, FLOW_ONE_THIRD, FLOW_ONE_FIFTH, FLOW_ONE_SIXTH,
                            FLOW_ONE_24TH, FLOW_ONE_120TH, FLOW_ONE_720TH, FLOW_LN2, FLOW_HALF_PI,
                            FLOW_TWO_OVER_PI, FLOW_ONE_FOURTH, FLOW_ONE_SEVENTH, FLOW_LOG2_E
                           } flow_constant_t;
  // a word's notes: a special operand's result is its value (ATAN_CLASS's); FPATAN's octant (ATAN_P's,
  // passed on to A_k); w's sign (ATAN_NORM's, passed on to the lead); the base's (ATAN_BASE's): the lead taken
  // from it, alone; the sine's and cosine's (REDUCEX's, passed on): the cosine's formula, the result negated, a
  // reduced (|r|, else |x|); the exponential's: k 0 (TABLEX's H's); the logarithms': the lead kept in z's
  // place (LOG_HALVE's: k and E 0), FYL2XP1's small x (LOG_ARGUMENT's), the log exact (LOG_SUM's: a power of 2)
  localparam int FLOW_SPECIAL = 3;
  localparam int FLOW_SWAPPED = 0, FLOW_X_NEGATIVE = 1, FLOW_Y_NEGATIVE = 2;
  localparam int FLOW_W_NEGATIVE = 0;
  localparam int FLOW_TAKEN = 0, FLOW_ALONE = 1;
  localparam int FLOW_USES_COSINE = 0, FLOW_NEGATE = 1, FLOW_REDUCED = 2;
  localparam int FLOW_K_ZERO = 0;
  localparam int FLOW_KEPT = 0, FLOW_SMALL = 1, FLOW_EXACT = 2;
  typedef logic signed [130:0] x87_shift_t;   // REDUCEX's x and its multiples of P (to 2^65, the lsb 2^-65)
  // a value for x87_normalize, and what it gives back (the divider's, the x87 port's instance)
  typedef struct packed {
    logic [127:0]       value;
    logic signed [17:0] top_exponent;
    logic               bounded;
  } x87_to_normalize_t;
  typedef struct packed {
    logic [127:0]       normalized;
    logic signed [17:0] exponent, unbounded;
  } x87_normalized_t;
  localparam x87_value_t X87_INDEFINITE = '{1'b1, 15'h7FFF, 64'hC000_0000_0000_0000};   // the QNaN an invalid operation gives
  localparam x87_value_t X87_ONE = '{1'b0, 15'h3FFF, 64'h8000_0000_0000_0000};
  // an x87 value's class (an operand's, for the specials)
  typedef struct packed {
    logic zero, denormal, infinity, nan, signaling, unsupported;
  } x87_class_t;
  function automatic x87_class_t x87_class_of(input x87_value_t v);
    logic integer_bit, top, ones;
    integer_bit = v.significand[63];
    top = v.exponent == 15'h7FFF;
    ones = v.significand[62:0] != '0;
    x87_class_of.zero = v.exponent == '0 && v.significand == '0;
    x87_class_of.denormal = v.exponent == '0 && v.significand != '0;   // (a pseudo-denormal too: its integer bit 1)
    x87_class_of.infinity = top && integer_bit && !ones;
    x87_class_of.nan = top && integer_bit && ones;
    x87_class_of.signaling = x87_class_of.nan && !v.significand[62];
    x87_class_of.unsupported = !integer_bit && v.exponent != '0;       // an unnormal, a pseudo-NaN or -infinity
  endfunction
  // a value's significand normalized and its exponent unbiased (a denormal's leading zeros shifted out)
  typedef struct packed {
    logic [63:0]        significand;
    logic signed [17:0] exponent;
  } x87_normal_t;
  function automatic x87_normal_t x87_normal_of(input x87_value_t v);
    logic [5:0] zeros;
    zeros = '0;
    for (int i = 0; i < 64; i++) if (v.significand[i]) zeros = 6'(63 - i);
    x87_normal_of.significand = v.significand << zeros;
    x87_normal_of.exponent = 18'(v.exponent == '0 ? 15'd1 : v.exponent) - 18'sd16383 - 18'(zeros);
  endfunction
  // ---- the microcoded x87's fixed point (x87_flow.sv, x87_flow_step.sv) ----
  typedef logic signed [85:0] x87_fixed_t;   // a word's fixed point (x87_scaled_t's): its lsb 2^-82
  // value * 2^left, truncated (0 past the fixed point's ends)
  function automatic x87_fixed_t flow_shifted(input x87_fixed_t value, input logic signed [18:0] left);
    if (left >= 19'sd86 || left <= -19'sd86) flow_shifted = '0;
    else if (left >= 0) flow_shifted = value <<< left;
    else flow_shifted = value >>> -left;
  endfunction
  // a magnitude's top bit (0 for 0)
  function automatic logic [6:0] flow_top(input logic [85:0] magnitude);
    flow_top = '0;
    for (int i = 0; i < 86; i++) if (magnitude[i]) flow_top = 7'(i);
  endfunction
  // the logarithms' tables' row: k + 128, k = m - 1 rounded to 2^-9 (LOG_HALVE, TABLEX)
  function automatic logic [8:0] flow_log_row(input x87_fixed_t m);
    flow_log_row = 9'(((m - (x87_fixed_t'(1) <<< 82) + (x87_fixed_t'(1) <<< 72)) >>> 73) + 128);
  endfunction
  // a flow micro-op's operands analysed, its first clock (x87_flow.sv): what the one-clock steps read, and what
  // a long one takes, held, into its second (a and b as x87 values, x and y as words: x87_flow_step.sv)
  typedef struct packed {
    x87_class_t         a_class, b_class;
    x87_normal_t        a_normal, b_normal;
    logic [85:0]        magnitude;            // |x|
    logic [6:0]         top, y_top;           // its top bit, y's fixed point's (flow_top)
    logic               above, z_zero;        // FPATAN's order: |y| above |x| (a above b); z 0
    logic               out_of_range, tiny;   // the sine's x from 2^63 on (C2), below 2^-68 (the host's)
    logic [8:0]         point;                // the sine's k: x rounded to 2^-9 (TRIG_T, TRIG_LEAD, TABLEX)
    logic signed [10:0] power;                // the exponential's k: x rounded to 2^-9, signed (EXP_T, TABLEX)
  } x87_flow_analysis_t;
  // the result of two operands, one a NaN at least (one operand's: given twice): the NaN of the larger
  // significand (on a tie the positive), quieted
  function automatic x87_value_t x87_nan_result(input x87_value_t a, input x87_value_t b);
    automatic x87_class_t a_class = x87_class_of(a), b_class = x87_class_of(b);   // (Yosys selects no field of a call)
    x87_nan_result = !b_class.nan
                     || a_class.nan && {a.significand[62:0], !a.sign} >= {b.significand[62:0], !b.sign} ? a : b;
    x87_nan_result.significand[62] = 1'b1;
  endfunction
  // The stack in program order, as the decoders keep it: TOP, the value name each slot (physical register)
  // holds, and which slots are empty (their tag 11). ST(i) is slot TOP + i. FXCH swaps two slots' names, so no
  // value moves.
  typedef struct packed {
    logic [2:0]      top;
    logic [7:0][2:0] names;              // [slot]: a name (its register X87_NAME + name)
    logic [7:0]      empty;              // [slot]
  } x87_stack_t;
  localparam x87_stack_t X87_STACK_RESET = '{top: 3'd0, names: {3'd7, 3'd6, 3'd5, 3'd4, 3'd3, 3'd2, 3'd1, 3'd0},
                                             empty: 8'hFF};
  // the x87 port's operations (function_code)
  typedef enum logic [3:0] {X87_MOVE,              // b as it is (FLD ST(i), FST(P) ST(i))
                            X87_SIGN,              // b, its sign flipped (FCHS), or cleared (FABS: the
                                                   // immediate's bit 0)
                            X87_CONSTANT,          // the constant the immediate names (x87_constant_t), rounded
                                                   // by the control word's RC
                            X87_JOIN,              // a's significand under b's sign and exponent (FLD m80's); or,
                                                   // the immediate's bit 3 set (JOIN_SPLICES), the ten bytes from
                                                   // byte 2 × its bits 2:1 on of b's significand above a's
                                                   // (FRSTOR's registers from eight-byte windows: x87_image.sv);
                                                   // or, its bit 4 set (JOIN_CUTS), the significand the eight
                                                   // bytes from byte 2 × its bits 7:5 on of b above a (FNSAVE's
                                                   // dwords across two registers)
                            X87_ADD,               // a + b (x87_adder.sv: three clocks, rounded by PC and RC)
                            X87_SUBTRACT,          // a - b
                            X87_COMPARE,           // a against b: the condition codes (x87_compare.sv: FCOM)
                            X87_COMPARE_UNORDERED, // ... FUCOM's (a QNaN raises no IE)
                            X87_TEST,              // a against zero (FTST)
                            X87_EXAMINE,           // a's class (FXAM; the immediate's bit 0: a is empty)
                            X87_MULTIPLY,          // a × b (x87_multiplier.sv: five clocks, rounded by PC and RC)
                            X87_DIVIDER,           // x87_divider.sv's operation the immediate names
                                                   // (x87_divider_operation_t): one at a time, its clocks by its
                                                   // operands and PC
                            X87_EXPONENT,          // x87_exponent.sv's operation the immediate names
                                                   // (x87_exponent_operation_t): three clocks
                            X87_BCD,               // x87_bcd.sv's operation the immediate names
                                                   // (x87_bcd_operation_t): one at a time, as the divider's
                            X87_STACK_FAULT        // a stack fault's masked response: the indefinite, IE, SF, C1
                                                   // the immediate's bit 0 (an overflow: a push onto a full
                                                   // register), C3 C2 C0 its bit 1 (a compare's: unordered)
                           } x87_function_t;

  localparam int JOIN_SPLICES = 3;
  localparam int JOIN_CUTS = 4;
  typedef enum logic [1:0] {DIVIDER_QUOTIENT,      // a / b (FDIV)
                            DIVIDER_ROOT,          // a's root (FSQRT)
                            DIVIDER_REMAINDER,     // a's partial remainder by b, the quotient truncated (FPREM)
                            DIVIDER_REMAINDER_NEAREST   // ... the quotient rounded to nearest (FPREM1)
                           } x87_divider_operation_t;
  typedef enum logic [1:0] {EXPONENT_ROUND,        // a rounded to an integer (FRNDINT)
                            EXPONENT_SCALE,        // a × 2^(b truncated) (FSCALE)
                            EXPONENT_SIGNIFICAND,  // a's significand (FXTRACT's pushed value)
                            EXPONENT_EXPONENT      // a's exponent (FXTRACT's other)
                           } x87_exponent_operation_t;
  typedef enum logic [0:0] {BCD_LOAD,              // a's significand and b's exponent byte, 18 digits, into an
                                                   // integer under b's sign (FBLD's)
                            BCD_STORE              // a rounded to an integer, into 18 digits (FBSTP's)
                           } x87_bcd_operation_t;
  typedef enum logic [2:0] {CONSTANT_ONE, CONSTANT_L2T, CONSTANT_L2E, CONSTANT_PI, CONSTANT_LG2, CONSTANT_LN2,
                            CONSTANT_ZERO,         // (D9 E8 to EE, in order)
                            CONSTANT_TANGENT_ONE   // FPTAN's pushed value, by ST(0), source b (x87_port.sv)
                           } x87_constant_t;
  // the status word's bits: B, C3, TOP (13:11), C2, C1, C0, ES, SF, PE, UE, OE, ZE, DE, IE
  localparam int STATUS_C0 = 8, STATUS_C1 = 9, STATUS_C2 = 10, STATUS_C3 = 14;
  // a word of the x87's state, as an image's header holds them after its control word (step4_plan.md M5d4, in
  // order: word n is the nth): the status word (TOP from the stack, ES and B derived); the tag word (2 bits a
  // slot: 00 valid, 01 zero, 10 special, 11 empty; a load takes the empty bits); FIP; FCS with FOP at bits 26:16;
  // FDP; FDS; and FRSTOR's status word, which also gives the slots the names its registers are loaded into (slot
  // TOP + i, name i). A KIND_X87_STATE micro-op makes its word as it commits (as the image's dword, core.sv's
  // state_made); an image's load (FLDENV, FRSTOR) applies its value as it commits
  typedef enum logic [2:0] {STATE_NONE, STATE_STATUS, STATE_TAG, STATE_INSTRUCTION, STATE_OPCODE, STATE_DATA,
                            STATE_DATA_SELECTOR, STATE_STATUS_RESTORED} x87_state_t;
  // what an x87 instruction does to the state at retirement, carried by its last micro-op (the ROB keeps it)
  typedef enum logic [1:0] {STATUS_KEEP,
                            STATUS_CLEAR,          // FNCLEX: the exception flags, SF, ES and B cleared
                            STATUS_INITIALIZE      // FNINIT (FNSAVE's after its stores): the status word and the
                                                   // pointers cleared
                           } status_action_t;
  typedef struct packed {
    logic           valid;               // an x87 instruction's last micro-op: the rest applies
    x87_stack_t     after;               // the stack after the instruction
    logic [3:0]     condition_mask;      // the condition codes it sets, {C3, C2, C1, C0} ...
    logic [3:0]     condition;           // ... to these
    logic           pointers;            // FIP, FCS and FOP take the instruction's (any but a control instruction)
    logic [10:0]    opcode;              // ... FOP: the escape's low bits and the ModRM byte
    status_action_t action;
  } x87_effect_t;

  // the boundary after a micro-op (step4_plan.md M6d: where an external event may be taken): its
  // instruction's last micro-op's, or a REP string's batch's (a boundary within the instruction, the model
  // standing between two elements)
  typedef enum logic [2:0] {AFTER_NOTHING,         // (an instruction's end: a boundary)
                            AFTER_BATCH,           // a REP string's batch ended, another follows: a boundary
                            AFTER_SHADOW,          // the next boundary takes no event (STI from IF clear)
                            AFTER_STACK_SHADOW,    // ... nor an instruction breakpoint, and no single-step trap
                                                   // follows (MOV SS, POP SS: M6f)
                            AFTER_IRET,            // IRET: NMI no longer blocked
                            AFTER_HLT              // HLT: the core rests until an event (rename stops after it)
                           } after_t;
  // what a micro-op does to the machine as it commits, beyond its value (M6)
  typedef enum logic [2:0] {COMMIT_NOTHING,
                            COMMIT_WRITE_BACK,       // WBINVD, INVD: the data cache's walk (data_memory.sv)
                            COMMIT_DESCRIPTOR,       // a segment load's descriptor (X87_FORMAT_DESCRIPTOR's load),
                            COMMIT_DESCRIPTOR_LOW,   // or its low or high dword (a long form's loads), staged
                            COMMIT_DESCRIPTOR_HIGH,  // (core.sv)
                            COMMIT_SEGMENT,          // the selector's move: the staged descriptor into its
                                                     // segment's hidden part (a null selector's: zeros)
                            COMMIT_TASK,             // LTR's selector's move: the staged descriptor into TR's
                            COMMIT_INVLPG            // INVLPG: the page of its value, an offset in its segment, out of
                                                     // both TLBs (its instruction refetches what follows: rob.sv)
                           } commit_kind_t;
  typedef struct packed {
    commit_kind_t kind;
    segment_t     segment;               // (COMMIT_SEGMENT's)
  } commit_action_t;
  typedef struct packed {
    kind_t        kind;
    logic [3:0]   function_code;         // the operation within the kind (above)
    logic [1:0]   size;                  // 0 byte, 1 word, 2 dword; 3 eight bytes (a fast string's pair: its
                                         // store, and its copy load, whose bytes go to that store)
    register_t    destination;           // written (merged into the whole register when narrower)
    logic         writes_flags;
    logic         writes_decoded_flags;  // the decoded flags from the value's image, at commit (CLD, STD, CLI, STI,
                                         // POPF)
    register_t    source_a;              // the first operand and the base a narrow result merges into; an address's base
    register_t    source_b;              // the second operand (else the immediate); an address's index; a store's data
    logic         reads_flags;
    logic         use_immediate;         // the second operand is `immediate`
    logic [31:0]  immediate;             // an immediate, an address's displacement, a branch's target, or an
                                         // indirect jump's predicted (its fall-through when none)
    logic [1:0]   scale;                 // an address's index scale
    segment_t     segment;               // an address's segment
    logic         conditional;           // a branch: conditional (Jcc) or always (JMP)
    branch_t      branch;                // an instruction's branch: its kind
    btb_note_t    btb;                   // ... the BTB's entry for it, as fetch found it
    front_state_t front;                 // ... the front end's state before its instruction
    logic         predicted_taken;       // a branch (KIND_BRANCH, KIND_LOOP): fetch went on at its target
    logic [3:0]   length;                // its instruction's length (the next instruction's offset from `eip`)
    logic [3:0]   fetched;               // ... its bytes the model has fetched by it, checked against CS's limit as
                                         // it retires (0: none checked; step4_plan.md M6c2c)
    logic [31:0]  eip;                   // the instruction's first byte (the ROB keeps it)
    logic         last;                  // the instruction's last micro-op
    logic         exits;                 // ... or, when it redirects, its last (a REPE's or REPNE's exit)
    commit_action_t commit_action;       // what it does to the machine as it commits
    after_t       after;                 // the boundary after it (after_t)
    logic         assists;               // its instruction takes the assist (its first micro-op: a stack
                                         // fault's, x87_decode.sv)
    logic         fetch_misses;          // its instruction's bytes reach a page fetch couldn't map (a faulted
                                         // block, M6e): a page miss at its last byte `fetched`, the first faulted
    x87_format_t  x87_format;            // an x87 load's or store data's format (x87_format_t)
    descriptor_use_t descriptor_use;     // a descriptor's load: what for (its index the selector, masked)
    logic         data_pointer;          // an x87 instruction's memory micro-op (not a control one's): FDP
                                         // takes its operand's offset as it commits, FDS its segment's selector
    x87_state_t   x87_state;             // an x87 state micro-op's word, or an image's load's (x87_state_t)
    x87_effect_t  x87;                   // an x87 instruction's effect at retirement (its last micro-op's)
    logic         waits;                 // its instruction waits (an x87 one but a control one, or WAIT: its
                                         // first micro-op): #MF as it retires while ES is set (rob.sv: M6g)
  } uop_t;

  // a micro-op with no work for a port (NOP, FXCH, FINCSTP ...; an x87 state word comes at commit): done as it is
  // allocated
  function automatic logic done_at_allocation(input uop_t uop);
    done_at_allocation = uop.kind == KIND_NOP || uop.kind == KIND_X87_STATE;
  endfunction
  // a flow's class step: a special operand's result and the instruction's flags (ATAN_CLASS, TRIG_CLASS,
  // EXP_CLASS, LOG_CLASS)
  function automatic logic flow_classes(input uop_t uop);
    flow_classes = uop.kind == KIND_X87_FLOW && uop.function_code == 4'(FLOW_STEP)
                && (uop.immediate[4:0] == 5'(STEP_ATAN_CLASS) || uop.immediate[4:0] == 5'(STEP_TRIG_CLASS)
                    || uop.immediate[4:0] == 5'(STEP_EXP_CLASS) || uop.immediate[4:0] == 5'(STEP_LOG_CLASS));
  endfunction
  // a micro-op whose port writes the flags it raises (x87_raised_t) into the ROB: the x87 port's, a converted
  // load's or store data's (the other entries' flags are stale, not read)
  function automatic logic raises_x87(input uop_t uop);
    raises_x87 = uop.kind == KIND_X87 || uop.x87_format != X87_FORMAT_NONE
              || uop.kind == KIND_X87_FLOW && (uop.function_code == 4'(FLOW_FLOATX) || flow_classes(uop));
  endfunction
  // an x87 micro-op's latency: the clocks from its grant to its consumer's (the adder's 3, a long flow
  // micro-op's 3, the multiplier's 5, else 1); a long one's (more than 1) consumers are woken by the port, three
  // clocks before it writes. The iterative units' (x87_iterative: the divider's, the BCD unit's) are known only
  // in the port: they claim their writes there
  function automatic logic [2:0] x87_latency(input uop_t uop);
    if (uop.kind == KIND_X87_FLOW)
      x87_latency = flow_long(x87_flow_t'(uop.function_code), uop.immediate) ? 3'd3 : 3'd1;
    else if (uop.kind != KIND_X87) x87_latency = 3'd1;
    else
      case (uop.function_code)
        4'(X87_ADD), 4'(X87_SUBTRACT), 4'(X87_EXPONENT): x87_latency = 3'd3;
        4'(X87_MULTIPLY):              x87_latency = 3'd5;
        default:                       x87_latency = 3'd1;
      endcase
  endfunction
  function automatic logic x87_iterative(input uop_t uop);
    x87_iterative = uop.kind == KIND_X87
                 && (uop.function_code == 4'(X87_DIVIDER) || uop.function_code == 4'(X87_BCD));
  endfunction
  function automatic logic x87_long(input uop_t uop);
    x87_long = x87_latency(uop) != 3'd1 || x87_iterative(uop);
  endfunction
  // an x87 micro-op that reads the control word (its third source): one that rounds; TRIG_CLASS (UM: a denormal's
  // sine wrapped)
  function automatic logic reads_control(input uop_t uop);
    reads_control = uop.kind == KIND_X87 && (uop.function_code == 4'(X87_CONSTANT) || x87_long(uop))
                 || uop.kind == KIND_X87_FLOW && (uop.function_code == 4'(FLOW_FLOATX)
                                                  || uop.function_code == 4'(FLOW_STEP)
                                                     && uop.immediate[4:0] == 5'(STEP_TRIG_CLASS));
  endfunction
  // a descriptor's load (X87_FORMAT_DESCRIPTOR's, or a checked one's), which reads the GDT's limit (its third
  // source: step4_plan.md M6c2b), for its selector's test (load_port.sv: none read outside the GDT)
  function automatic logic reads_gdt_limit(input uop_t uop);
    reads_gdt_limit = uop.kind == KIND_LOAD && (uop.x87_format == X87_FORMAT_DESCRIPTOR || uop.descriptor_use != USE_NONE);
  endfunction

  // the front end's state after a micro-op from the state before it: a branch's, taken or not (a conditional fetch
  // knows moves the history, a call pushes, a return pops)
  function automatic front_state_t front_after(input front_state_t front, input uop_t uop, input logic taken);
    front_after = front;
    if (uop.branch == BRANCH_CONDITIONAL && uop.btb.hit) front_after.history = {front.history[GSHARE_HISTORY-2:0], taken};
    if (calls_kind(uop.branch)) front_after.return_top = front.return_top + 1'b1;
    else if (uop.branch == BRANCH_RETURN) front_after.return_top = front.return_top - 1'b1;
  endfunction

  // A micro-op that reads its destination's old value takes it as its third source (rename's third slot, the
  // flags' for every other micro-op: these read no flags): a narrow load and a narrow multiply merge their
  // result into it (so a narrow load writes its register in its own latency, as the Pentium Pro's does, D21,
  // without a merge micro-op; the decoder marks it: MOV r8, m merges, MOVZX r32, m8 zero-extends), and a
  // divide's is the dividend's low half and the quotient's merge base; a double shift's is the operand it
  // shifts (a is the one the bits come from, b the count, as an immediate or, by CL, with the flags a count of
  // 0 keeps: FLAGS_WITH_COUNT's); LEA r16's is its merge base.
  function automatic logic double_shift(input uop_t uop);
    double_shift = uop.kind == KIND_SHIFT && (uop.function_code == 4'(SHIFT_SHLD) || uop.function_code == 4'(SHIFT_SHRD));
  endfunction
  // An integer micro-op whose narrow result merges into the third source, not a's register: a double shift;
  // LEA r16 (a is the address's base).
  function automatic logic merges_into_third(input uop_t uop);
    merges_into_third = double_shift(uop) || uop.kind == KIND_LEA && uop.size != 2'd2;
  endfunction
  // the register a micro-op that reads_destination reads: its destination, but an x87 load's low dword's (the
  // temporary: x87_format_t). (Spelled out: Verilator 5.032 faults on full_register in this ternary.)
  function automatic register_t merged_register(input uop_t uop);
    merged_register = uop.x87_format != X87_FORMAT_NONE ? '{valid: 1'b1,
                                                        number: register_number_t'(TEMPORARY), high_byte: 1'b0}
                                                      : uop.destination;
  endfunction
  // a REP string's setup or check (string_sequencer.sv: it makes a batch)
  function automatic logic sets_up_batch(input uop_t uop);
    sets_up_batch = uop.kind == KIND_SYSTEM && (uop.function_code == 4'(SYSTEM_STRING_SETUP)
                                                || uop.function_code == 4'(SYSTEM_STRING_CHECK));
  endfunction
  // ... or an image's check: each reads segments' hidden parts as committed
  function automatic logic reads_hidden_parts(input uop_t uop);
    reads_hidden_parts = sets_up_batch(uop)
                      || uop.kind == KIND_PROTECTION && (uop.function_code == 4'(PROTECTION_IMAGE)
                                                         || uop.function_code == 4'(PROTECTION_TASK_STACK));
  endfunction
  function automatic logic reads_destination(input uop_t uop);
    reads_destination = uop.kind == KIND_LOAD && uop.function_code[LOAD_MERGES]
                     || sets_up_batch(uop)
                     || uop.kind == KIND_MULTIPLY && uop.size != 2'd2
                     || uop.kind == KIND_DIVIDE && !uop.function_code[DIVIDE_REMAINDER]
                     || uop.kind == KIND_PROTECTION && uop.function_code == 4'(PROTECTION_ROOM)
                     || merges_into_third(uop);
  endfunction
  // the first micro-op of a pair renamed in one clock, the second's sources found beside it (as it read them):
  // MUL's low half, XADD's move
  function automatic logic paired(input uop_t uop);
    paired = uop.kind == KIND_MULTIPLY && uop.function_code[MULTIPLY_PAIRED]
          || uop.kind == KIND_MOVE && uop.function_code[MOVE_PAIRED];
  endfunction
  // a micro-op whose result takes more than a clock: a multiply's 4, a divide's 11 to 35 (its remainder is
  // one-clock: it takes what the divider holds)
  // KIND_SYSTEM's and KIND_PROTECTION's micro-ops: an integer port's checks (integer_check.sv), long but rare
  function automatic logic checks_late(input uop_t uop);
    checks_late = uop.kind == KIND_SYSTEM || uop.kind == KIND_PROTECTION;
  endfunction
  // a multiply or a check: written in its grant's sixth clock (integer_port.sv)
  function automatic logic writes_sixth(input uop_t uop);
    writes_sixth = uop.kind == KIND_MULTIPLY || checks_late(uop);
  endfunction
  function automatic logic long_latency(input uop_t uop);
    long_latency = writes_sixth(uop) || uop.kind == KIND_DIVIDE && !uop.function_code[DIVIDE_REMAINDER];
  endfunction

  // ---- wakeup: this clock's producers waking their consumers ----
  // An integer micro-op wakes its consumers as it is granted, three clocks before its write stage; a long one
  // (a multiply, a check, a divide) wakes them three clocks before its write stage too, from its port (a flop, never
  // speculative: past its read stage, it can no longer be cancelled). A load wakes them early, from its address
  // stage, before its outcome: two clocks later it has its value, or it is blocked (a miss, or a store). So
  // a ready bit woken by a load, or by a micro-op granted on such a bit, is speculative: its age is the
  // clocks since that load's wakeup, 1 or 2 (one load wakes a clock). At age 2 the load's outcome is known:
  // a failure clears the bit (the load port's w_failed), else it is confirmed. The integer queue's grants come as
  // its entries granted, with every entry's tag: a consumer compares its source with the entries' tags
  // (flops, ahead of the grant), so a grant only selects among the compares. The x87 queue's grant wakes its
  // consumers so they execute as its result is written (x87_port.sv), speculatively too, as an integer grant
  // does; an x87 state word's micro-op (two a clock, the first two committing) wakes its as it commits.
  typedef logic [1:0] spec_t;                    // a ready bit's age: [0] 1, [1] 2; none when confirmed
  typedef struct packed {
    logic [INTEGER_ENTRIES-1:0] granted;         // the integer queue's entries granted this clock (not those
                                                 // the failing load cancels)
    logic [INTEGER_ENTRIES-1:0] speculative;     // ... on a ready bit of age 1
    tag_t [INTEGER_ENTRIES-1:0] entry_tag;       // its entries' tags
    logic [INTEGER_ENTRIES-1:0] entry_one_clock; // ... and whether each wakes at its grant (not a long one)
    logic                       load;            // a load's early wakeup
    tag_t                       load_tag;
    logic [INTEGER_PORTS-1:0]   long_wake;       // each integer port's long micro-op three clocks from its write
    tag_t [INTEGER_PORTS-1:0]   long_tag;        // stage
    logic                       x87;             // the x87 port's one-clock micro-op granted, so its consumers
                                                 // execute as it writes
    tag_t                       x87_tag;         // (x87_port.sv) ...
    logic                       x87_speculative; // ... granted on a ready bit of age 1
    logic                       x87_long;        // the x87 port's long micro-op (x87_long) three clocks from
    tag_t                       x87_long_tag;    // writing, so its consumers execute as it writes
    logic [1:0]                 committed;       // an x87 state word's micro-op as it commits (its value is the
    tag_t [1:0]                 committed_tag;   // file's then), the first two committing
  } wakeup_t;
  typedef struct packed {
    logic  woken;                                // a source woken this clock
    spec_t spec;                                 // ... and its age next clock
  } wake_t;
  function automatic wake_t wakes(input tag_t source, input wakeup_t w);
    wakes.woken = w.load && w.load_tag == source;
    wakes.spec = {1'b0, wakes.woken};
    for (int p = 0; p < INTEGER_PORTS; p++) if (w.long_wake[p] && w.long_tag[p] == source) wakes.woken = 1'b1;
    for (int c = 0; c < 2; c++) if (w.committed[c] && w.committed_tag[c] == source) wakes.woken = 1'b1;
    if (w.x87_long && w.x87_long_tag == source) wakes.woken = 1'b1;
    if (w.x87 && w.x87_tag == source) begin
      wakes.woken = 1'b1;
      if (w.x87_speculative) wakes.spec[1] = 1'b1;
    end
    for (int j = 0; j < INTEGER_ENTRIES; j++)
      if (w.granted[j] && w.entry_one_clock[j] && w.entry_tag[j] == source) begin
        wakes.woken = 1'b1;
        if (w.speculative[j]) wakes.spec[1] = 1'b1;
      end
  endfunction
  // a ready bit next clock, without this clock's wakeup: cleared at age 2 by a failure; else a clock older
  function automatic logic kept(input logic ready, input spec_t spec, input logic failed);
    kept = ready && !(spec[1] && failed);
  endfunction
  // a ready bit's age next clock: the wakeup's when woken, else a clock older. A clear bit's age is none and
  // a set bit takes no wakeup, so it is an OR, not a choice (off the select loop's end)
  function automatic spec_t next_spec(input wake_t now, input spec_t spec);
    next_spec = {now.spec[1] || spec[0], now.spec[0]};
  endfunction

  // ---- operand reads (every port's read stage) and bypasses (its execute or address stage) ----
  // A producer's result is made in its finishing stage and registered as its write stage (the load's: its result,
  // a clock after the load's write stage). A register operand at read: a write stage's, when its producer is
  // there, else the ROB when it is still there, else the architectural file; one whose producer is finishing as
  // it reads takes it from the write stage the clock after (its execute or address stage: `bypassed`).
  function automatic logic [31:0] register_value(input register_t r, input logic from_rob, input logic hit,
                                                 input logic [31:0] rob_value, input logic [31:0] file_value,
                                                 input logic [PRODUCERS-1:0] writing,
                                                 input logic [PRODUCERS-1:0][31:0] results);
    register_value = !r.valid ? 32'd0 : from_rob && hit ? rob_value : file_value;
    for (int f = 0; f < PRODUCERS; f++) if (writing[f]) register_value = results[f];
  endfunction
  // which producer's stage (write or finishing) holds a source's producer
  function automatic logic [PRODUCERS-1:0] producer_in(input logic from_rob, input tag_t source,
                                                       input logic [PRODUCERS-1:0] stage_valid,
                                                       input tag_t [PRODUCERS-1:0] stage_tag);
    for (int f = 0; f < PRODUCERS; f++) producer_in[f] = from_rob && stage_valid[f] && stage_tag[f] == source;
  endfunction
  // an operand after read: the write stage's result when the bypass names it (a high byte moved down)
  function automatic logic [31:0] bypassed(input logic [31:0] value, input logic [PRODUCERS-1:0] bypass,
                                           input logic high_byte, input logic [PRODUCERS-1:0][31:0] results);
    bypassed = value;
    for (int f = 0; f < PRODUCERS; f++) if (bypass[f]) bypassed = high_byte ? {24'd0, results[f][15:8]} : results[f];
  endfunction

endpackage
