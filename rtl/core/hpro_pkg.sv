// hpro_pkg: the types the out-of-order core's blocks share (spec §4): the
// ROB tag that names every in-flight result, and the micro-op as the
// decoder makes it and the integer queue holds it. Milestone M1's subset:
// register and immediate integer instructions and relative branches.
package hpro_pkg;

  localparam int ROB_ENTRIES = 32;
  localparam int ROB_INDEX   = $clog2(ROB_ENTRIES);
  localparam int INTEGER_PORTS = 2;      // the integer units: port 0 with the shifter

  // a result's name: its ROB entry and the ROB's wrap bit at allocation, so a tag still names its
  // entry's occupant only while that occupant is the one it was given to
  typedef logic [ROB_INDEX:0] tag_t;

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
    KIND_LEA,       // base + index << scale + displacement
    KIND_EXTEND,    // function: 0 CBW, 1 CWDE, 2 CWD, 3 CDQ
    KIND_FLAGS,     // function: 0 CLC, 1 STC, 2 CMC
    KIND_BRANCH,    // a relative jump: conditional (the condition in function) or not
    KIND_NOP
  } kind_t;

  // a register operand: a GPR number and, for a byte operand, whether it is bits 15:8 (AH CH DH BH)
  typedef struct packed {
    logic       valid;
    logic [2:0] number;                  // EAX ECX EDX EBX ESP EBP ESI EDI
    logic       high_byte;
  } register_t;

  typedef struct packed {
    kind_t        kind;
    logic [3:0]   function_code;         // the operation within the kind (above)
    logic [1:0]   size;                  // 0 byte, 1 word, 2 dword
    register_t    destination;           // written (merged into the whole register when narrower)
    logic         writes_flags;
    register_t    source_a;              // the first operand, and the base a narrow result merges into
    register_t    source_b;              // the second operand (else the immediate), or LEA's index
    logic         reads_flags;
    logic         use_immediate;         // the second operand is `immediate`
    logic [31:0]  immediate;             // an immediate, LEA's displacement, or a branch's target
    logic [1:0]   scale;                 // LEA's index scale
    logic         conditional;           // a branch: conditional (Jcc) or always (JMP)
    logic [31:0]  eip;                   // the instruction's first byte (the ROB keeps it)
    logic         unknown;               // outside the decoder's subset: rename stops at it
  } uop_t;

endpackage
