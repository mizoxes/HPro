// predecode.svh: the predecode bits' layout (D35), the one source for the
// predecoder, the length decoder and the queue's READ_AT masks. (A header
// rather than a package: Yosys doesn't read package constants in port
// ranges.) `PD_BITS is the width; `PREDECODE_FIELDS declares the positions
// as localparams inside a module.
//
// Each byte is classified as everything it could be: a one-byte-map opcode,
// a 0Fh-map opcode, a ModRM, a SIB. The byte counts are stored one-hot, so
// D1's length is a 2:1 choice by 66h, one convolution and the map's choice.
`ifndef PREDECODE_SVH
`define PREDECODE_SVH
`define PD_BITS 32
// the counts' positions, for modules that index the bits directly
`define GROUP3_AT 3
`define ESCAPE_AT 1
`define IMM_32_AT 4
`define IMM_16_AT 10
`define XIMM_32_AT 18
`define XIMM_16_AT 21
`define PREDECODE_FIELDS \
  localparam int PREFIX          = 0;  /* a prefix (length 1) */ \
  localparam int ESCAPE          = 1;  /* 0Fh */ \
  localparam int MODRM           = 2;  /* one-byte map: has a ModRM */ \
  localparam int GROUP3          = 3;  /* F6, F7: the immediate only when ModRM.reg < 2 (TEST) */ \
  localparam int IMM32           = 4;  /* [4:9] one-byte map: the immediate's bytes, one-hot {0,1,2,3,4,6}, 32-bit operands */ \
  localparam int IMM16           = 10; /* [10:15] ... 16-bit operands */ \
  localparam int X_MODRM         = 16; /* 0Fh map: has a ModRM */ \
  localparam int X_REGISTER_ONLY = 17; /* 0Fh map: MOV CRn (a register form) */ \
  localparam int XIMM32          = 18; /* [18:20] 0Fh map: the immediate's bytes, one-hot {0,1,4}, 32-bit operands */ \
  localparam int XIMM16          = 21; /* [21:23] ... one-hot {0,1,2}, 16-bit operands */ \
  localparam int MS              = 24; /* [24:28] as a ModRM: its bytes with a SIB and a displacement, one-hot {1,2,3,5,6} */ \
  localparam int SIB_MOD0        = 29; /* as a ModRM: a SIB with mod 0 (a SIB of base 5 then adds a disp32) */ \
  localparam int M_REG_BELOW_2   = 30; /* as a ModRM: reg 0 or 1 (TEST) */ \
  localparam int S_BASE5         = 31; /* as a SIB: base 5 */ \
  localparam int BITS            = `PD_BITS; \
  /* the bits each head position is read as; each set is at most 16, so one */ \
  /* head copy's fanout takes two buffer levels, not three */ \
  localparam logic [BITS-1:0] READ_AT_0 = 32'h0000_FFFF; /* the one-byte opcode: bits 0-15 */ \
  localparam logic [BITS-1:0] READ_AT_1 = 32'h7FFF_0000; /* the 0Fh opcode and a ModRM: bits 16-30 */ \
  localparam logic [BITS-1:0] READ_AT_2 = 32'hFF00_0000; /* a ModRM (after 0Fh) and a SIB: bits 24-31 */ \
  localparam logic [BITS-1:0] READ_AT_3 = 32'h8000_0000; /* a SIB: bit 31 */
`endif
