// x87_image: the micro-ops of the x87's images (step4_plan.md M5d4), FNSTENV,
// FLDENV, FNSAVE and FRSTOR, for the decoder's sequencer: four a clock, the
// clock's `step` choosing them. An image is a header of seven words, CW,
// SW, TW, FIP, FCS with FOP, FDP, FDS (dwords, the upper halves of CW, SW,
// TW and FDS ones, the host's; words with 66h, the opcode left out), and for
// FNSAVE and FRSTOR the registers, ST(0) to ST(7), ten bytes each, after it
// (at 28, or 14).
// A store takes each header word into a temporary, then stores it: CW from
// the control register (its upper half ORed in), the rest made as they
// commit (KIND_X87_STATE), two at a time (the temporary and the second), so
// each pair's wait for its commit is one; the registers as the model's
// dwords (a fault keeps the stores before it, D84): two registers' twenty
// bytes as five, ST(2q)'s significand's two as they are, then two cut from
// its sign and exponent's word and ST(2q + 1)'s significand, and one from
// ST(2q + 1)'s upper six bytes (X87_JOIN's cuts, into the x87 temporary).
// FNSTENV then masks every exception (the host's), and FNSAVE initializes,
// as FNINIT (its effect, x87_decode).
// A load is checked first, whole (its offset; PROTECTION_IMAGE, its first
// unit checked, its reach the units before the first whose check fails; a
// touch of their pages, then the later unit's fault: a unit that would fault,
// by its segment or its page, raises the event before any of it applies, in
// the model's order as it reads it all first: M6e); it then loads CW as
// FLDCW does; the rest of the
// header into the temporary, each word applied to the state as its load
// commits (its x87_state); the registers into the fixed names, name i
// ST(i)'s (FRSTOR's status word gives slot TOP + i that name): their 80
// bytes as eight-byte windows from a dword at the image's address (the
// windows at 28, or 12, on: the 16-bit image's last a word, the two bytes of
// ST(7) it holds), each register spliced from the two it lies in
// (X87_JOIN), a window going into the name of the register it begins, else
// the x87 temporary; or, in the long form (an image not 4-aligned: its
// windows take the assist, the first window first, before the header, so
// nothing of it has retired then), each register as FLD m80's long form
// loads it. Combinational.
module x87_image
  import hpro_pkg::*;
(
  input  logic [4:0]  step,
  input  logic        registers,      // FNSAVE, FRSTOR (else FNSTENV, FLDENV)
  input  logic        stores,         // FNSTENV, FNSAVE (else FLDENV, FRSTOR)
  input  logic        operand16,      // 66h: the 16-bit image
  input  logic        long_form,      // the assist's: FRSTOR's registers in dwords
  input  uop_t        modrm_address,  // the ModRM's address: its segment, base, index, scale and displacement
  input  x87_stack_t  stack,          // the stack before (FNSAVE's ST(i))
  output uop_t [UOPS_PER_INSTRUCTION-1:0] uops,
  output logic [2:0]  count,
  output logic        more
);
  localparam register_t NO_REGISTER = '0;
  localparam register_t TEMPORARY_REGISTER = full_register(TEMPORARY);
  localparam register_t TEMPORARY2_REGISTER = full_register(TEMPORARY2);
  localparam register_t X87_TEMPORARY_REGISTER = full_register(X87_TEMPORARY);
  localparam register_t CONTROL_REGISTER = full_register(CONTROL);
  function automatic register_t name_register(input logic [2:0] name);
    name_register = full_register(X87_NAME + int'(name));
  endfunction
  // the instruction, as every micro-op of it is made from it (the functions below read only their arguments:
  // Yosys, which counts FO4, cannot fold a call that reaches one reading the module's signals)
  typedef struct packed {
    logic       registers, stores, words, long_form;   // (words: 66h's 16-bit image)
    uop_t       address;
    x87_stack_t x87_stack;
  } image_t;
  image_t image;
  assign image = '{registers: registers, stores: stores, words: operand16, long_form: long_form,
                   address: modrm_address, x87_stack: stack};

  // the image's layout: header word w's offset and size; register r's, its pieces 0 to 2 (the significand's
  // low and high dwords, the sign and exponent's word); FRSTOR's windows (eight bytes each, the first's offset),
  // register r's first window and its offset in it (0, 2, 4 or 6 bytes)
  function automatic logic [1:0] word_size(input logic words);
    word_size = words ? 2'd1 : 2'd2;
  endfunction
  function automatic logic [31:0] word_at(input int w, input logic words);
    word_at = 32'(words ? 2 * w : 4 * w);
  endfunction
  function automatic logic [31:0] piece_at(input int r, input int piece, input logic words);
    piece_at = 32'(words ? 14 : 28) + 32'(10 * r + 4 * piece);
  endfunction
  function automatic int windows(input logic words);
    windows = words ? 11 : 10;
  endfunction
  function automatic int windows_at(input logic words);
    windows_at = words ? 12 : 28;
  endfunction
  function automatic int window_of(input int r, input logic words);
    window_of = ((words ? 2 : 0) + 10 * r) / 8;
  endfunction
  function automatic int offset_in_window(input int r, input logic words);
    offset_in_window = ((words ? 2 : 0) + 10 * r) % 8;
  endfunction
  // the register window j goes into: the name of the register it begins, else the x87 temporary
  function automatic register_t window_register(input int j, input logic words);
    window_register = X87_TEMPORARY_REGISTER;
    for (int r = 0; r < 8; r++) if (window_of(r, words) == j) window_register = name_register(3'(r));
  endfunction

  // the micro-ops they are made of
  function automatic uop_t access(input uop_t at, input kind_t kind, input logic [31:0] offset,
                                  input logic [1:0] size);
    access = at;
    access.kind = kind;
    access.immediate = at.immediate + offset;
    access.size = size;
  endfunction
  function automatic uop_t store_data(input uop_t store_address, input register_t a, input register_t b,
                                      input x87_format_t format);
    store_data = store_address;
    store_data.kind = KIND_STORE_DATA;
    store_data.source_a = a;
    store_data.source_b = b;
    store_data.scale = 2'd0;
    store_data.x87_format = format;
  endfunction
  function automatic uop_t load(input uop_t at, input logic [31:0] offset, input logic [1:0] size,
                                input register_t destination, input x87_format_t format);
    load = access(at, KIND_LOAD, offset, size);
    load.destination = destination;
    load.x87_format = format;
  endfunction
  function automatic uop_t made(input x87_state_t word, input register_t destination);
    made = '0;
    made.kind = KIND_X87_STATE;
    made.size = 2'd2;
    made.destination = destination;
    made.x87_state = word;
  endfunction
  function automatic uop_t x87_operation(input x87_function_t which, input register_t destination,
                                         input register_t a, input register_t b, input logic [31:0] immediate);
    x87_operation = '0;
    x87_operation.kind = KIND_X87;
    x87_operation.function_code = 4'(which);
    x87_operation.size = 2'd2;
    x87_operation.destination = destination;
    x87_operation.source_a = a;
    x87_operation.source_b = b;
    x87_operation.immediate = immediate;
  endfunction

  // CW's dword into the temporary: the control register, its upper half ones (KIND_ALU's OR); the control
  // word's change after the stores (FNSTENV's masks, ORed in; FNSAVE's FNINIT, moved)
  function automatic uop_t control(input register_t destination, input logic [31:0] ored, input logic moved);
    control = '0;
    control.kind = moved ? KIND_MOVE : KIND_ALU;
    control.function_code = moved ? 4'd0 : 4'd1;      // (KIND_ALU's OR)
    control.size = 2'd2;
    control.destination = destination;
    control.source_a = moved ? NO_REGISTER : CONTROL_REGISTER;
    control.use_immediate = 1'b1;
    control.immediate = ored;
  endfunction

  // a store's nth micro-op: CW into the temporary, its address and data (0 to 2); header words 2p + 1 and 2p + 2
  // made into the temporary and the second, then their addresses and datas (3 + 6p on); registers 2q and
  // 2q + 1's twelve (21 + 12q on: their dwords' addresses and datas, the cuts before the third and the fifth);
  // the control word's change
  localparam int STORED_HEADER = 21;
  localparam int STORED = STORED_HEADER + 48 + 1;    // (FNSAVE's, the most)
  function automatic uop_t stored(input int n, input image_t of);
    if (n < 3) begin
      stored = n == 0 ? control(TEMPORARY_REGISTER, 32'hFFFF_0000, 1'b0)
                      : access(of.address, KIND_STORE_ADDRESS, 32'd0, word_size(of.words));
      if (n == 2) stored = store_data(stored, NO_REGISTER, TEMPORARY_REGISTER, X87_FORMAT_NONE);
    end else if (n < STORED_HEADER) begin
      automatic int p = (n - 3) / 6, part = (n - 3) % 6;
      automatic logic second = part == 1 || part >= 4;
      automatic int w = 2 * p + 1 + int'(second);
      automatic register_t temporary = second ? TEMPORARY2_REGISTER : TEMPORARY_REGISTER;
      stored = part < 2 ? made(x87_state_t'(w), temporary)
                        : access(of.address, KIND_STORE_ADDRESS, word_at(w, of.words), word_size(of.words));
      if (part == 3 || part == 5) stored = store_data(stored, NO_REGISTER, temporary, X87_FORMAT_NONE);
    end else if (of.registers && n < STORED_HEADER + 48) begin
      automatic int q = (n - STORED_HEADER) / 12, part = (n - STORED_HEADER) % 12;
      automatic register_t even = name_register(of.x87_stack.names[of.x87_stack.top + 3'(2 * q)]);
      automatic register_t odd = name_register(of.x87_stack.names[of.x87_stack.top + 3'(2 * q + 1)]);
      automatic int k = part - int'(part > 4) - int'(part > 9), d = k / 2;   // (the store's micro-op, its dword)
      if (part == 4 || part == 9)        // the cut: ST(2q)'s bytes 8 to 15 on (byte 2 × 4), or ST(2q + 1)'s 6 on
        stored = x87_operation(X87_JOIN, X87_TEMPORARY_REGISTER, part == 4 ? even : odd, odd,
                               32'(1 << JOIN_CUTS | (part == 4 ? 4 : 3) << 5));
      else begin
        stored = access(of.address, KIND_STORE_ADDRESS, piece_at(2 * q, 0, of.words) + 32'(4 * d), 2'd2);
        if (k % 2 == 1)
          stored = store_data(stored, d < 2 ? even : X87_TEMPORARY_REGISTER, CONTROL_REGISTER,
                              d % 2 == 0 ? X87_FORMAT_SIGNIFICAND_LOW : X87_FORMAT_SIGNIFICAND_HIGH);
      end
    end else stored = control(CONTROL_REGISTER, of.registers ? 32'h037F : 32'h003F, of.registers);
  endfunction

  // FRSTOR's registers: in the image of `words`, each window loaded, and each register spliced once its second
  // window is (its first's register, the second's), in this order (evaluated as the design is built, for each
  // size of image)
  localparam int SPLICES = 11 + 8;     // (the 16-bit image's: eleven windows, eight registers)
  typedef struct packed {
    logic       joins;                 // a register spliced (else a window loaded)
    logic [3:0] index;                 // ... the register, or the window
  } splice_t;
  typedef splice_t [SPLICES-1:0] splices_t;
  function automatic splices_t splices(input logic words);
    automatic int position = 0;
    splices = '0;
    for (int j = 0; j < windows(words); j++) begin
      splices[position++] = '{joins: 1'b0, index: 4'(j)};
      for (int r = 0; r < 8; r++) if (window_of(r, words) + 1 == j) splices[position++] = '{joins: 1'b1, index: 4'(r)};
    end
  endfunction
  localparam splices_t SPLICES_32 = splices(1'b0), SPLICES_16 = splices(1'b1);
  function automatic uop_t spliced(input splice_t splice, input logic words, input uop_t at);
    automatic int j = int'(splice.index), r = int'(splice.index);
    if (!splice.joins)
      spliced = load(at, 32'(windows_at(words) + 8 * j), words && j == windows(words) - 1 ? 2'd1 : 2'd3,
                     window_register(j, words), X87_FORMAT_SIGNIFICAND);
    else
      spliced = x87_operation(X87_JOIN, name_register(3'(r)), name_register(3'(r)),
                              window_register(window_of(r, words) + 1, words),
                              32'(1 << JOIN_SPLICES | offset_in_window(r, words) / 2 << 1));
  endfunction
  // ... the mth, in the image of `of`
  function automatic uop_t spliced_of(input int m, input image_t of);
    spliced_of = m >= windows(of.words) + 8 ? '0
               : of.words ? spliced(SPLICES_16[m], 1'b1, of.address) : spliced(SPLICES_32[m], 1'b0, of.address);
  endfunction
  localparam int LOADED_HEADER = 7;
  // the header's wth: CW, then the rest into the temporary, the status word FRSTOR's (STATE_STATUS_RESTORED)
  function automatic uop_t header(input int w, input image_t of);
    if (w == 0) header = load(of.address, 32'd0, 2'd1, CONTROL_REGISTER, X87_FORMAT_CONTROL_WORD);
    else begin
      header = load(of.address, word_at(w, of.words), word_size(of.words), TEMPORARY_REGISTER, X87_FORMAT_NONE);
      header.x87_state = of.registers && w == 1 ? STATE_STATUS_RESTORED : x87_state_t'(w);
    end
  endfunction
  // the image's check: its offset into the temporary, its reach (PROTECTION_IMAGE) into the second, the touch
  localparam int CHECKS = 3;
  function automatic logic [6:0] last_byte(input image_t of);   // the image's, from its first
    last_byte = of.registers ? (of.words ? 7'd93 : 7'd107) : (of.words ? 7'd13 : 7'd27);
  endfunction
  function automatic uop_t checked(input int n, input image_t of);
    checked = '0;
    if (n == 0) begin
      checked.kind = KIND_LEA;
      checked.size = 2'd2;
      checked.destination = TEMPORARY_REGISTER;
      checked.source_a = of.address.source_a;
      checked.source_b = of.address.source_b;
      checked.scale = of.address.scale;
      checked.immediate = of.address.immediate;
    end else if (n == 2) begin
      checked.kind = KIND_LOAD;
      checked.function_code[LOAD_TOUCHES] = 1'b1;
      checked.size = 2'd2;
      checked.source_a = TEMPORARY_REGISTER;
      checked.source_b = TEMPORARY2_REGISTER;
      checked.segment = of.address.segment;
      checked.immediate = 32'(last_byte(of));
    end else begin
      checked.kind = KIND_PROTECTION;
      checked.function_code = 4'(PROTECTION_IMAGE);
      checked.size = 2'd2;
      checked.source_a = TEMPORARY_REGISTER;
      checked.segment = of.address.segment;
      checked.immediate = image_check_t'{dwords: !of.words, extent: last_byte(of), default: '0};
      checked.destination = TEMPORARY2_REGISTER;
    end
  endfunction
  // a load's nth micro-op after its checks: FRSTOR's first window (0), the header (1 to 7), the rest of its
  // registers'; else the header (0 to 6), then in the long form register r's four (7 + 4r on): the
  // significand's low dword into the temporary, its high one merged into the x87 temporary, the sign and
  // exponent's word into name r, joined
  localparam int LOADED = CHECKS + LOADED_HEADER + 32;   // (the long form's, the most)
  function automatic uop_t loaded(input int n, input image_t of);
    if (of.registers && !of.long_form)
      loaded = n == 0 ? spliced_of(0, of) : n <= LOADED_HEADER ? header(n - 1, of) : spliced_of(n - LOADED_HEADER, of);
    else if (n < LOADED_HEADER) loaded = header(n, of);
    else begin
      automatic int r = (n - LOADED_HEADER) / 4, part = (n - LOADED_HEADER) % 4;
      case (part)
        0: loaded = load(of.address, piece_at(r, 0, of.words), 2'd2, TEMPORARY_REGISTER, X87_FORMAT_NONE);
        1: begin
          loaded = load(of.address, piece_at(r, 1, of.words), 2'd2, X87_TEMPORARY_REGISTER, X87_FORMAT_SIGNIFICAND);
          loaded.function_code[LOAD_MERGES] = 1'b1;
        end
        2: loaded = load(of.address, piece_at(r, 2, of.words), 2'd1, name_register(3'(r)), X87_FORMAT_SIGN_EXPONENT);
        default: loaded = x87_operation(X87_JOIN, name_register(3'(r)), X87_TEMPORARY_REGISTER, name_register(3'(r)),
                                        32'd0);
      endcase
    end
  endfunction

  // every micro-op, each made at its fixed place (so each is a few fields, not a function of a place computed
  // as the instruction decodes); the clock's: the next four of the image's
  uop_t stored_uops [STORED];
  uop_t loaded_uops [LOADED];
  always_comb begin
    for (int n = 0; n < STORED; n++) stored_uops[n] = stored(n, image);
    for (int n = 0; n < LOADED; n++) loaded_uops[n] = n < CHECKS ? checked(n, image) : loaded(n - CHECKS, image);
  end
  int total, first;
  assign total = stores ? STORED_HEADER + 1 + (registers ? 48 : 0)
               : CHECKS + LOADED_HEADER + (!registers ? 0 : long_form ? 32 : windows(operand16) + 8);
  assign first = 4 * int'(step);
  always_comb
    for (int k = 0; k < UOPS_PER_INSTRUCTION; k++)
      uops[k] = stores ? (first + k < STORED ? stored_uops[first + k] : '0)
                       : (first + k < LOADED ? loaded_uops[first + k] : '0);
  assign count = total - first < 4 ? 3'(total - first) : 3'd4;
  assign more = total - first > 4;
endmodule
