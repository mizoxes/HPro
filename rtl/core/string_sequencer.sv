// string_sequencer: the sequencer's string instructions (spec §4,
// step4_plan.md M3d3): MOVS, CMPS, STOS, LODS, SCAS, INS, OUTS, as the
// first decoder gives them (string_t), four micro-ops a clock, the front
// end holding the instruction meanwhile.
//   REP's setup  a REP string first reads ECX (and ESI, EDI): its setup
//                micro-op makes the batch (string_batch_t: at most
//                STRING_BATCH elements, whether ECX has more, and whether
//                MOVS or STOS may move eight bytes a pair), which the
//                integer port that writes it passes back (`setup`), and
//                moves ECX past it (a batched form's, without paging); the
//                sequencer waits for it, as the P6's microcode reads ECX,
//                and then gives exactly that many elements: no loop branch.
//   elements     MOVS, STOS, LODS, INS and OUTS address element i at the
//                pointer plus i times the size (minus, with DF): MOVS 3
//                micro-ops (the load into the temporary, the store address
//                and data), STOS 2, LODS 1 (merged into eAX), INS 3 (IN
//                into the temporary), OUTS 2 (the load, then OUT, which
//                takes the temporary at the head); then ESI and EDI move
//                once for the batch, and under paging ECX too (after its
//                elements: a page fault at its first, which the setup can't
//                foresee, moves nothing; integer_check.sv). SCAS and CMPS update the
//                pointers in each element (SCAS 3, CMPS 5: the loads, the
//                compare into the flags), and with REP, ECX, then a Jcc on ZF
//                to the next instruction (REPE: out on ZF clear; REPNE: on ZF
//                set), but in the last element: an exit flushes what follows.
//   pairs        a batch that may (DF clear, the pointers aligned by 8, MOVS's
//                two not the same) moves eight bytes a pair of micro-ops while eight
//                bytes are left (the P6's fast strings): MOVS's store address
//                and a copy load, whose bytes go to that store (hpro_pkg's
//                size 3); STOS's store address and data (eAX repeated). The
//                elements left over go one at a time.
//   batches      a batch whose ECX has more is followed by another setup.
//   prediction   the sequencer keeps the batch a REP's setup last gave, by
//                the instruction's address (PREDICTIONS of them), and when
//                the last two agreed (and ECX had no more) gives that batch
//                at once: no setup and no wait, but a check, the first
//                micro-op, which makes the batch as the setup does and
//                compares it with the one predicted (its immediate): it then
//                moves ECX as the setup does, or else keeps ECX and redirects
//                to the instruction itself, ending none (`miss`, which
//                forgets the prediction: the instruction runs again with a
//                setup). A loop running the same REP so runs without the
//                setup's round trip. The front end also knows ECX, ESI and
//                EDI after MOV r, imm32 until another instruction writes them
//                (`known`): what they tell is predicted first.
// Without REP an instruction is one element with its pointers' moves, in one
// clock when they fit (MOVS and CMPS take two, as the P6's microcode). A
// batched element of up to four micro-ops comes whole in a clock, as many as
// fit; a stepping one of more (SCAS, CMPS with REP) over two. The last clock
// gives three at most when the next instruction goes with it (`followed`:
// the last element's first three, then the rest).
module string_sequencer
  import hpro_pkg::*;
(
  input  logic          clk,
  input  logic          reset,
  input  logic          flush,
  input  string_t       instruction,  // the first decoder's (valid: a string instruction is there)
  input  logic          advance,      // decode moves on this clock (this clock's micro-ops are taken)
  input  logic          setup,        // a setup is written this clock
  input  string_batch_t batch,        // ... its batch
  input  logic          miss,         // a check finds its predicted batch wrong
  input  logic [31:0]   miss_eip,     // ... its instruction's
  input  logic [2:0]    known,        // ECX, ESI, EDI are known before the instruction (the front end's)
  input  logic [2:0][31:0] known_value,   // ... their values
  input  logic          followed,     // the next instruction goes in the last clock (one micro-op at most)
  input  logic          paging,       // CR0.PG, committed (a write that changes it refetches: rob.sv)
  input  logic          single,       // one element a batch: TF before the instruction, or a breakpoint enabled
                                      // (M6f: every element then ends at a boundary, the model's step)
  output uop_t [UOPS_PER_INSTRUCTION-1:0] uops,
  output logic [2:0]    count,
  output logic          more          // another clock follows (the instruction stays)
);
  localparam register_t NO_REGISTER = '0;
  localparam register_t TEMPORARY_REGISTER = full_register(TEMPORARY);
  localparam register_t TEMPORARY2_REGISTER = full_register(TEMPORARY2);
  localparam register_t ECX = full_register(1);
  localparam register_t EDX = full_register(2);
  localparam register_t ESI = full_register(6);
  localparam register_t EDI = full_register(7);
  localparam register_t ACCUMULATOR = full_register(0);   // AL, AX or EAX
  localparam logic [3:0] ALU_ADD = 4'd0, ALU_CMP = 4'd7;
  localparam int KNOWN_ECX = 0, KNOWN_ESI = 1, KNOWN_EDI = 2;

  // where the instruction is: its first clock (a REP's setup; else its element), waiting for the setup's
  // value, the batch's elements, the batch's updates
  typedef enum logic [1:0] {PHASE_START, PHASE_WAIT, PHASE_ELEMENTS, PHASE_UPDATES} phase_t;
  phase_t      phase;
  logic [12:0] index;                    // the batch's next element
  logic        second_half;              // ... its micro-ops past four (an element of more than four)
  string_batch_t held;                   // the batch

  // the predictions: by the instruction's address, a batch, and whether the last two setups agreed on it
  localparam int PREDICTIONS = 8;
  typedef logic [$clog2(PREDICTIONS)-1:0] prediction_index_t;
  logic [PREDICTIONS-1:0][31:0] predicted_eip;
  string_batch_t [PREDICTIONS-1:0] predicted_batch;
  logic [PREDICTIONS-1:0]       confident;
  function automatic prediction_index_t prediction_of(input logic [31:0] eip);
    prediction_of = prediction_index_t'(eip ^ (eip >> $clog2(PREDICTIONS)));
  endfunction

  string_t     s;
  logic        repeats, steps;           // REP (any); the pointers move in each element (SCAS, CMPS; no REP)
  logic        reads_source, writes_destination;   // ESI moves; EDI moves
  string_setup_t made;                   // what its setup makes the batch of (and the check's prediction:
  string_setup_t checked;                // its immediate)
  string_batch_t from_known;             // ... the front end's registers' batch
  logic        remembered;               // the batch is remembered (confidently)
  logic        predicts;                 // a REP whose batch is predicted
  string_batch_t prediction;             // ... the batch
  logic        checking;                 // ... its first clock: the check
  string_batch_t current;                // the batch (from its first clock)
  logic [12:0] elements;                 // in the batch
  prediction_index_t mine;               // the instruction's prediction
  assign s = instruction;
  assign repeats = s.repeat_prefix != REPEAT_NONE;
  assign mine = prediction_of(s.eip);
  prediction_index_t missed;             // a missing check's
  assign missed = prediction_of(miss_eip);
  assign made = '{single: single, moves_ecx: !steps && !paging, pairs_wanted: (s.operation == STRING_MOVS || s.operation == STRING_STOS)
                                                   && !s.direction,
                  pairs_read: s.operation == STRING_MOVS, size: s.size, direction: s.direction,
                  sourced: reads_source, source_segment: s.segment, destined: writes_destination,
                  destination_written: s.operation == STRING_MOVS || s.operation == STRING_STOS
                                    || s.operation == STRING_INS,
                  refused: s.refused, predicted: '0};
  assign from_known = batch_of(known_value[KNOWN_ECX], known_value[KNOWN_ESI], known_value[KNOWN_EDI], made);
  assign remembered = confident[mine] && predicted_eip[mine] == s.eip;
  assign predicts = repeats && (known[KNOWN_ECX] || remembered);
  always_comb begin
    prediction = known[KNOWN_ECX] ? from_known : predicted_batch[mine];
    prediction.pairs = known[KNOWN_EDI] && (known[KNOWN_ESI] || !made.pairs_read) ? from_known.pairs
                     : remembered && predicted_batch[mine].pairs;
    checked = made;
    checked.predicted = prediction;
  end
  assign checking = phase == PHASE_START && predicts;
  assign current = phase == PHASE_START ? prediction : held;
  assign steps = !repeats || s.operation == STRING_SCAS || s.operation == STRING_CMPS;
  assign reads_source = s.operation == STRING_MOVS || s.operation == STRING_CMPS || s.operation == STRING_LODS
                     || s.operation == STRING_OUTS;
  assign writes_destination = s.operation == STRING_MOVS || s.operation == STRING_CMPS || s.operation == STRING_STOS
                           || s.operation == STRING_SCAS || s.operation == STRING_INS;
  assign elements = repeats ? current.count : 13'd1;

  // n elements in bytes, stepping down with DF (a shift: n is at most STRING_BATCH)
  function automatic logic [31:0] span(input logic [12:0] n);
    logic [31:0] up;
    up = 32'(n) << s.size;
    span = s.direction ? -up : up;
  endfunction

  // the micro-ops
  function automatic uop_t load(input register_t destination, input register_t base, input logic [31:0] offset,
                                input segment_t segment);
    load = '0;
    load.kind = KIND_LOAD;
    load.size = s.size;
    load.destination = destination;
    load.source_a = base;
    load.immediate = offset;
    load.segment = segment;
    load.function_code[LOAD_MERGES] = destination.number == '0 && s.size != 2'd2;   // LODS's narrow eAX
  endfunction
  function automatic uop_t port(input load_function_t which, input register_t destination);   // IN, OUT at DX
    port = '0;
    port.kind = KIND_LOAD;
    port.size = s.size;
    port.destination = destination;
    port.source_a = EDX;
    port.function_code = 4'(which);
  endfunction
  function automatic uop_t store_address(input logic [1:0] size, input logic [31:0] offset);
    store_address = '0;
    store_address.kind = KIND_STORE_ADDRESS;
    store_address.size = size;
    store_address.source_a = EDI;
    store_address.immediate = offset;
    store_address.segment = SEGMENT_ES;
  endfunction
  function automatic uop_t store_data(input logic [1:0] size, input register_t source);
    store_data = '0;
    store_data.kind = KIND_STORE_DATA;
    store_data.size = size;
    store_data.source_b = source;
    store_data.function_code = {2'b00, s.size};  // the element's size (eight bytes: the element repeated; bits,
                                                 // not a cast: Yosys's reader takes no cast of a module signal
                                                 // in a function, after sv2v)
  endfunction
  function automatic uop_t compare(input register_t a, input register_t b);
    compare = '0;
    compare.kind = KIND_ALU;
    compare.function_code = ALU_CMP;
    compare.size = s.size;
    compare.source_a = a;
    compare.source_b = b;
    compare.writes_flags = 1'b1;
  endfunction
  // a pointer or ECX moved: an add that keeps the flags (either integer port: LEA has only port 0)
  function automatic uop_t move(input register_t register, input logic [31:0] by);
    move = '0;
    move.kind = KIND_ALU;
    move.function_code = ALU_ADD;
    move.size = 2'd2;
    move.destination = register;
    move.source_a = register;
    move.immediate = by;
    move.use_immediate = 1'b1;
  endfunction
  function automatic uop_t exit_branch();        // out of a REPE or REPNE on ZF, to the next instruction
    exit_branch = '0;
    exit_branch.kind = KIND_BRANCH;
    exit_branch.conditional = 1'b1;
    exit_branch.function_code = s.repeat_prefix == REPEAT_E ? 4'h5 : 4'h4;   // (JNE, JE)
    exit_branch.reads_flags = 1'b1;
    exit_branch.immediate = s.next_eip;
    exit_branch.exits = 1'b1;                    // (taken, it ends the instruction)
  endfunction
  // the setup's or the check's micro-op, its immediate the setup given (ECX its third source: it writes it)
  function automatic uop_t setup_uop(input system_function_t which, input string_setup_t given);
    setup_uop = '0;
    setup_uop.kind = KIND_SYSTEM;
    setup_uop.function_code = 4'(which);
    setup_uop.size = 2'd2;
    setup_uop.source_a = ESI;
    setup_uop.source_b = EDI;
    setup_uop.destination = ECX;
    setup_uop.immediate = 32'(given);
  endfunction

  // (Quartus takes a function's packed array of structs by a type's name)
  typedef uop_t [2:0] three_uops_t;
  typedef uop_t [1:0] two_uops_t;
  // a batched element's micro-ops (MOVS, STOS, LODS, INS, OUTS), at its offset
  function automatic three_uops_t batched_element(input logic [31:0] offset);
    batched_element = '0;
    case (s.operation)
      STRING_MOVS: batched_element = {store_data(s.size, TEMPORARY_REGISTER), store_address(s.size, offset),
                                      load(TEMPORARY_REGISTER, ESI, offset, s.segment)};
      STRING_STOS: batched_element[1:0] = {store_data(s.size, ACCUMULATOR), store_address(s.size, offset)};
      STRING_LODS: batched_element[0] = load(ACCUMULATOR, ESI, offset, s.segment);
      STRING_INS:  batched_element = {store_data(s.size, TEMPORARY_REGISTER), store_address(s.size, offset),
                                      port(LOAD_IN, TEMPORARY_REGISTER)};
      default:     batched_element[1:0] = {port(LOAD_OUT, NO_REGISTER), load(TEMPORARY_REGISTER, ESI, offset, s.segment)};
    endcase
  endfunction
  // a pair's (MOVS, STOS: eight bytes at the offset): the store address, then the copy load (its store the one
  // before its first younger) or the store data
  function automatic two_uops_t pair(input logic [31:0] offset);
    uop_t copy;
    copy = load(NO_REGISTER, ESI, offset, s.segment);
    copy.size = 2'd3;
    pair = {s.operation == STRING_MOVS ? copy : store_data(2'd3, ACCUMULATOR), store_address(2'd3, offset)};
  endfunction
  logic [2:0] batched_size;              // its micro-ops
  always_comb
    case (s.operation)
      STRING_MOVS, STRING_INS: batched_size = 3'd3;
      STRING_LODS:             batched_size = 3'd1;
      default:                 batched_size = 3'd2;
    endcase

  // a stepping element's, in order: SCAS's and CMPS's, or (without REP) a batched one's with its pointers'
  // moves; with REP, ECX's and the exit (none in the instruction's last)
  uop_t [7:0]  stepping;
  logic [3:0]  stepping_size;
  logic        final_element;           // this element ends the instruction
  logic [3:0]  half;                    // the micro-ops of its first clock (of two)
  assign final_element = !repeats || index + 13'd1 == elements && !current.more;
  assign half = final_element && followed ? 4'd3 : 4'd4;
  always_comb begin
    uop_t [7:0] list;
    int n;
    list = '0;
    if (s.operation == STRING_SCAS) begin
      list[0] = load(TEMPORARY_REGISTER, EDI, 32'd0, SEGMENT_ES);
      list[1] = compare(ACCUMULATOR, TEMPORARY_REGISTER);
      list[2] = move(EDI, span(13'd1));
      n = 3;
    end else if (s.operation == STRING_CMPS) begin
      list[0] = load(TEMPORARY_REGISTER, ESI, 32'd0, s.segment);
      list[1] = load(TEMPORARY2_REGISTER, EDI, 32'd0, SEGMENT_ES);
      list[2] = compare(TEMPORARY_REGISTER, TEMPORARY2_REGISTER);
      list[3] = move(ESI, span(13'd1));
      list[4] = move(EDI, span(13'd1));
      n = 5;
    end else begin
      list[2:0] = batched_element(32'd0);
      n = int'(batched_size);
      if (reads_source) begin list[n] = move(ESI, span(13'd1)); n = n + 1; end
      if (writes_destination) begin list[n] = move(EDI, span(13'd1)); n = n + 1; end
    end
    if (repeats) begin
      list[n] = move(ECX, 32'hFFFF_FFFF);
      n = n + 1;
      if (!final_element) begin
        list[n] = exit_branch();
        n = n + 1;
      end
    end
    stepping = list;
    stepping_size = 4'(n);
  end

  // the elements that fit in a clock's four slots after the check's (first), at `size` micro-ops an element; and
  // the slots `given` elements fill (tables, not a divider and a multiplier: in the decode clock's path)
  function automatic logic [2:0] elements_fitting(input logic first, input logic [2:0] size);
    case (size)
      3'd1:    elements_fitting = first ? 3'd3 : 3'd4;
      3'd2:    elements_fitting = first ? 3'd1 : 3'd2;
      default: elements_fitting = 3'd1;
    endcase
  endfunction
  function automatic logic [2:0] slots(input logic [2:0] given, input logic [2:0] size);
    slots = size == 3'd1 ? given : size == 3'd2 ? given << 1 : (given << 1) + given;
  endfunction

  // this clock's micro-ops
  logic        ends;                     // the instruction's last clock
  logic [12:0] taken;                    // elements given this clock (batched)
  always_comb begin
    logic [12:0] fit, left, pairs;
    logic [1:0]  per_pair;                 // log2 of a pair's elements
    int first;                             // the elements' first slot (after a check)
    uop_t [2:0] element;
    uop_t [1:0] two;
    uops = '0;
    count = 3'd0;
    ends = 1'b0;
    taken = 13'd0;
    first = int'(checking);
    fit = 13'(elements_fitting(checking, batched_size));
    left = elements - index;
    per_pair = 2'd3 - s.size;
    pairs = current.pairs ? left >> per_pair : 13'd0;
    if (checking) uops[0] = setup_uop(SYSTEM_STRING_CHECK, checked);
    case (phase)
      PHASE_START, PHASE_ELEMENTS:
        if (phase == PHASE_START && repeats && !predicts) begin
          uops[0] = setup_uop(SYSTEM_STRING_SETUP, made);
          count = 3'd1;
        end else if (steps && checking) begin   // (the elements follow)
          count = 3'd1;
        end else if (steps) begin
          for (int k = 0; k < 4; k++)
            if (second_half || 4'(k) < half) uops[k] = stepping[second_half ? 4'(k) + half : 4'(k)];
          count = second_half ? 3'(stepping_size - half) : stepping_size > half ? 3'(half) : 3'(stepping_size);
          ends = final_element && (second_half || stepping_size <= half);
        end else if (pairs != 13'd0) begin   // (from the batch's start: at its pointers' alignment)
          if (pairs < 13'((4 - first) / 2)) fit = pairs;
          else fit = 13'((4 - first) / 2);
          taken = fit << per_pair;
          for (int e = 0; e < 2; e++)
            if (13'(e) < fit) begin
              two = pair(span(index + (13'(e) << per_pair)));
              uops[first + 2 * e] = two[0];
              uops[first + 2 * e + 1] = two[1];
            end
          count = 3'(13'(first) + 2 * fit);
        end else begin
          taken = left < fit ? left : fit;
          for (int e = 0; e < 4; e++)
            if (13'(e) < taken) begin
              element = batched_element(span(index + 13'(e)));
              for (int k = 0; k < 3; k++)
                if (3'(k) < batched_size) uops[first + e * int'(batched_size) + k] = element[k];
            end
          count = 3'(first) + slots(taken[2:0], batched_size);   // (taken: at most fit, four)
        end
      PHASE_UPDATES: begin                 // (SCAS's or CMPS's batch of none: ECX moves by 0, the last)
        count = 3'd0;
        if (reads_source && !steps) begin uops[count] = move(ESI, span(elements)); count = count + 3'd1; end
        if (writes_destination && !steps) begin uops[count] = move(EDI, span(elements)); count = count + 3'd1; end
        if (!steps && paging) begin uops[count] = move(ECX, -32'(elements)); count = count + 3'd1; end
        if (steps && elements == 13'd0) begin uops[count] = move(ECX, 32'd0); count = count + 3'd1; end
        ends = !held.more || !repeats;
      end
      default: ;                           // PHASE_WAIT: nothing until the setup's value
    endcase
    for (int k = 0; k < UOPS_PER_INSTRUCTION; k++) begin
      uops[k].eip = s.eip;
      uops[k].length = 4'(s.next_eip - s.eip);
      uops[k].fetched = uops[k].length;    // (each checks the whole instruction: a string never loads CS)
      uops[k].last = ends && 3'(k) == count - 3'd1;
      // a batch's end with another to follow (its updates', or a stepping one's last element's): a boundary
      // within the instruction, between two of the model's elements (M6d)
      if (!ends && 3'(k) == count - 3'd1 && current.more
          && (phase == PHASE_UPDATES || steps && !checking && phase != PHASE_WAIT && index + 13'd1 == elements
                                          && (second_half || stepping_size <= half)))
        uops[k].after = AFTER_BATCH;
    end
  end
  assign more = !ends;

  // the predictions learn from setups (a setup is the waiting instruction's)
  always_ff @(posedge clk) begin
    if (reset) confident <= '0;
    else if (setup && phase == PHASE_WAIT) begin
      confident[mine] <= predicted_eip[mine] == s.eip && predicted_batch[mine] == batch && !batch.more;
      predicted_eip[mine] <= s.eip;
      predicted_batch[mine] <= batch;
    end
    if (!reset && miss) confident[missed] <= 1'b0;
  end

  // the next clock's place
  always_ff @(posedge clk) begin
    if (reset || flush || !s.valid) begin
      phase <= PHASE_START;
      index <= '0;
      second_half <= 1'b0;
    end else if (phase == PHASE_WAIT) begin
      if (setup) begin
        held <= batch;
        index <= '0;
        phase <= batch.count == 13'd0 ? PHASE_UPDATES : PHASE_ELEMENTS;
      end
    end else if (advance) begin
      if (ends) begin
        phase <= PHASE_START;
        index <= '0;
        second_half <= 1'b0;
      end
      else if (checking) begin
        held <= current;
        index <= taken;
        phase <= current.count == taken ? PHASE_UPDATES : PHASE_ELEMENTS;
      end
      else if (phase == PHASE_START && repeats) phase <= PHASE_WAIT;
      else if (phase == PHASE_UPDATES) phase <= PHASE_START;     // (then sets up the next batch)
      else if (steps) begin
        second_half <= stepping_size > half && !second_half;
        if (second_half || stepping_size <= half) begin
          index <= index + 13'd1;
          if (index + 13'd1 == elements) phase <= held.more ? PHASE_START : PHASE_UPDATES;
          else phase <= PHASE_ELEMENTS;
        end else phase <= PHASE_ELEMENTS;
      end else begin
        index <= index + taken;
        phase <= index + taken == elements ? PHASE_UPDATES : PHASE_ELEMENTS;
      end
    end
  end
endmodule
