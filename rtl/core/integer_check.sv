// integer_check: an integer port's checks (step4_plan.md, 2026-12-14: the 200
// MHz work), the micro-ops whose work is long but rare, KIND_SYSTEM's and
// KIND_PROTECTION's: a REP string's setup or check (its batch for the
// sequencer), the protection checks that raise an event, the probes, CPUID,
// the counter, a control register's or a descriptor's piece. They take a
// multiply's timing (hpro_pkg's long_latency: written the grant's sixth
// clock, its consumers woken three clocks before), so their work leaves the
// one-clock micro-ops' execute stage, where the bypass feeds it: their
// operands, as execute takes them, are registered (c1), checked (c2: each
// check, room and value beside the others), and chosen (c3: the batch, the
// result merged at the size, the flags, a redirect, an event), the write
// stage's next.
//   A string's batch comes from ECX (the third source), ESI and EDI (a, b),
// for the sequencer. A check whose batch isn't the one predicted redirects
// to the instruction itself, to run again, ECX kept (one predicted without
// pairs is right: the sequencer then moves an element at a time); else ECX
// moves past the batch (when the setup moves it: string_setup_t; under paging
// a micro-op after the elements does). The batch ends before its first
// element whose segment check would fail (step4_plan.md M6c3a: a fault then
// comes only at a batch's first element, the registers moved for the batches
// before); when that is its first, it is that element alone, and ECX stays
// (the element raises the event). Under paging (M6e) it
// ends, too, before the first element beyond its first's pages, the first
// byte's and (when the first crosses) the next: so a page miss comes only at
// a batch's first element, nothing of the batch moved.
//   CPUID's values are HSoC's (its model's exec.c).
module integer_check
  import hpro_pkg::*;
(
  input  logic          clk,
  // the micro-op in its execute stage, its operands as execute takes them (integer_unit.sv's)
  input  uop_t          uop,
  input  logic [31:0]   a, b, base, c,
  input  flags_t        flags_in,
  input  logic [63:0]   tsc,               // the time-stamp counter (clocks since reset)
  input  logic [1:0]    cpl,               // the committed CS selector's RPL (PROTECTION_GATE's)
  input  logic          paging,            // CR0.PG, committed (a string's batch ends at its first's pages)
  input  descriptor_t   source_part,       // the committed hidden parts the checks read (a REP string's source
  input  descriptor_t   destination_part,  // segment's and ES's, an image's segment's: integer_port.sv)
  input  descriptor_t   task_part,         // ... TR's (PROTECTION_TASK_STACK's)
  // three clocks later (c3), its outcome, as integer_unit's
  output logic [31:0]   value,             // the destination's whole register
  output flags_t        flags,
  output logic          redirect,          // a string check's batch not the one predicted: to its instruction,
  output logic [31:0]   target,            // ... at its eip
  output string_batch_t string_batch,
  output logic          raises             // an event (its value the event_t), taken at retirement
);
  // ---- c1: the operands ----
  uop_t        u;
  logic [31:0] u_a, u_b, u_base, u_c;
  flags_t      u_flags;
  logic [63:0] u_tsc;
  logic [1:0]  u_cpl;
  descriptor_t u_source_part, u_destination_part, u_task_part;
  always_ff @(posedge clk)
    {u, u_a, u_b, u_base, u_c, u_flags, u_tsc, u_cpl, u_source_part, u_destination_part, u_task_part}
      <= {uop, a, b, base, c, flags_in, tsc, cpl, source_part, destination_part, task_part};

  // ---- c1 to c2: each check, room and value ----
  string_setup_t setup;
  string_batch_t by_ecx;                 // the batch ECX makes
  logic          string_setup, string_refused;
  assign setup = string_setup_t'(u.immediate[$bits(string_setup_t)-1:0]);
  assign by_ecx = batch_of(u_c, u_a, u_b, setup);
  assign string_setup = sets_up_batch(u);
  // REP INS or OUTS at CPL above IOPL: #GP(0) unless ECX is 0 (the model's check, in its first element)
  assign string_refused = string_setup && setup.refused && u_c != 32'd0;
  // the two segment checks: a string's first elements', an image's first and last units' (PROTECTION_IMAGE's)
  image_check_t image_check;
  logic         image;
  logic [1:0]   unit_size;
  logic [31:0]  first_unit, last_unit;
  logic         source_faults, destination_faults, first_faults;
  logic         source_second_faults, destination_second_faults;   // (none: an element or a unit is a dword)
  assign image = u.kind == KIND_PROTECTION && u.function_code == 4'(PROTECTION_IMAGE);
  assign image_check = image_check_t'(u.immediate);
  assign unit_size = image_check.dwords ? 2'd2 : 2'd1;
  assign first_unit = u_a;
  assign last_unit = first_unit + 32'(image_check.extent) - (image_check.dwords ? 32'd3 : 32'd1);
  segment_check u_source_check (.descriptor(u_source_part), .offset(image ? first_unit : u_a),
                                .size(image ? unit_size : setup.size), .write(1'b0), .faults(source_faults),
                                .second_faults(source_second_faults));
  segment_check u_destination_check (.descriptor(u_destination_part), .offset(image ? last_unit : u_b),
                                     .size(image ? unit_size : setup.size),
                                     .write(!image && setup.destination_written), .faults(destination_faults),
                                     .second_faults(destination_second_faults));
  assign first_faults = setup.sourced && source_faults || setup.destined && destination_faults;
  // the elements from one at `offset` (its check passing) up to the segment's bound in the pointer's direction:
  // up, to the limit or an expand-down segment's top (the bound less the offset, plus one, by the size); down,
  // to 0 or past an expand-down segment's limit. (Up to 4 G's wrap only: past it the next setup counts on)
  function automatic logic [32:0] elements_within(input descriptor_t d, input logic [31:0] offset);
    logic        expand_down;
    logic [31:0] limit, top;
    expand_down = expands_down(d);
    limit = limit_of(d);
    top = expand_down ? (d.high[22] ? 32'hFFFF_FFFF : 32'h0000_FFFF) : limit;
    elements_within = !setup.direction ? ({1'b0, top} - {1'b0, offset} + 33'd1) >> setup.size
                    : ({1'b0, expand_down ? offset - limit - 32'd1 : offset} >> setup.size) + 33'd1;
  endfunction
  // under paging, the elements from one at linear `at` in its first's pages: up, those that start in its page
  // and end there (the first at least: it may cross); down, every one from it to the page's start (only the
  // first can reach the next)
  function automatic logic [32:0] elements_in_page(input logic [31:0] at);
    logic [12:0] up;
    up = (13'h1000 - 13'(at[11:0])) >> setup.size;
    elements_in_page = !paging ? '1 : !setup.direction ? (up == '0 ? 33'd1 : 33'(up)) : 33'(at[11:0] >> setup.size) + 33'd1;
  endfunction
  function automatic logic [32:0] least(input logic [32:0] x, input logic [32:0] y);
    least = x < y ? x : y;
  endfunction
  logic [32:0] source_room, destination_room;
  assign source_room = setup.sourced ? least(elements_within(u_source_part, u_a),
                                             elements_in_page(base_of(u_source_part) + u_a)) : '1;
  assign destination_room = setup.destined ? least(elements_within(u_destination_part, u_b),
                                                   elements_in_page(base_of(u_destination_part) + u_b)) : '1;

  // PROTECTION_GATE's event (the model's interrupt(), in its order): the gate past the IDT's limit (b) or not a
  // 32-bit interrupt or trap gate, #GP(vector * 8 + 2 + EXT); a software event's gate below CPL, the same
  // without EXT; a gate not present, #NP
  gate_check_t gate;
  logic [15:0] gate_code;
  logic        gate_faults;
  event_t      gate_event;
  assign gate = gate_check_t'(u.immediate);
  assign gate_code = {5'd0, gate.vector_number, 2'b01, gate.external};
  always_comb begin
    gate_faults = 1'b1;
    gate_event = '{vector_number: VECTOR_GP, has_code: 1'b1, code: gate_code, default: '0};
    if ({21'd0, gate.vector_number, 3'b111} > u_b || u_a[28:24] != 5'd14 && u_a[28:24] != 5'd15) ;
    else if (gate.software && u_cpl > u_a[30:29]) ;
    else if (!u_a[31]) gate_event.vector_number = VECTOR_NP;
    else gate_faults = 1'b0;
  end
  // PROTECTION_IMAGE's event: a unit of the image fails its check, as the model reads it unit by unit, when its
  // first or last does, or one lies across 4 G (the offset wraps, as the model's: an image across 4 G whose
  // first and last units pass is in a flat segment, every unit within, as no other bound allows both)
  logic         image_crosses, image_aligned, image_faults, image_first_faults;
  event_t       image_event;
  assign image_crosses = {1'b0, first_unit} + 33'(image_check.extent) > 33'h0_FFFF_FFFF;
  assign image_aligned = image_check.dwords ? first_unit[1:0] == 2'd0 : !first_unit[0];
  assign image_faults = source_faults || destination_faults || image_crosses && !image_aligned;
  // ... raised for the first unit alone (it fails, or lies across 4 G); its value the reach: the units within the
  // segment's bound from the first (its limit, or an expand-down segment's top), the first failing beyond them
  logic [32:0] image_bound, units_within;
  logic [6:0]  image_reach;
  assign image_first_faults = source_faults
                           || {1'b0, first_unit} + (image_check.dwords ? 33'd3 : 33'd1) > 33'h0_FFFF_FFFF;
  assign image_bound = !expands_down(u_source_part) ? {1'b0, limit_of(u_source_part)}
                     : u_source_part.high[22] ? 33'h0_FFFF_FFFF : 33'h0_0000_FFFF;
  assign units_within = (image_bound - {1'b0, first_unit} + 33'd1) >> (image_check.dwords ? 2 : 1);
  assign image_reach = !image_faults ? image_check.extent
                     : 7'(units_within) * (image_check.dwords ? 7'd4 : 7'd2) - 7'd1;
  assign image_event = '{vector_number: u.segment == SEGMENT_SS ? VECTOR_SS : VECTOR_GP, has_code: 1'b1,
                         default: '0};
  // a ring change's stack checks (step4_plan.md M6c4), each raising the immediate's event: the new SS (a) not
  // at the level (b's RPL), or a frame's room not there (b's TI, PROTECTION_ROOM's, differing), with a's
  // selector; the TSS's field for the level (a's RPL) past TR's limit, or TR not present, with TR's (b); the
  // room: a frame of the immediate's bytes below ESP (a) within the stack of high dword b, low dword c (the
  // model's: its first byte to its last, not across 4 G; an expand-down stack's above the limit)
  stack_check_t stack_check;
  logic         level_faults, task_faults, fits;
  logic [31:0]  task_field, frame_first, frame_last, stack_limit;
  event_t       stack_event;
  assign stack_check = stack_check_t'(u.immediate);
  assign level_faults = u.kind == KIND_PROTECTION && u.function_code == 4'(PROTECTION_STACK_LEVEL)
                     && u_a[2:0] != u_b[2:0];
  assign task_field = 32'd4 + {27'd0, u_a[1:0], 3'd0};
  assign task_faults = u.kind == KIND_PROTECTION && u.function_code == 4'(PROTECTION_TASK_STACK)
                    && (!u_task_part.high[15] || {1'b0, task_field} + 33'd5 > {1'b0, limit_of(u_task_part)});
  assign frame_first = u_a - 32'(stack_check.frame_bytes);
  assign frame_last = u_a - 32'd1;
  assign stack_limit = limit_of('{high: u_b, low: u_c});
  assign fits = frame_first <= frame_last
             && (expands_down('{high: u_b, low: u_c}) ? frame_first > stack_limit : frame_last <= stack_limit);
  assign stack_event = '{vector_number: stack_check.vector_number, has_code: 1'b1,
                         code: {task_faults ? u_b[15:2] : u_a[15:2], 1'b0, stack_check.external}, default: '0};

  // KIND_SYSTEM's value: CPUID's register for the leaf (leaf 0: the highest leaf, 1, and "HSoC-486-CPU" in EBX,
  // EDX, ECX; leaf 1: family 4 model 8, an FPU and the TSC; others 0), a half of the counter, or CR0, CR3, DR6
  // or DR7 as a write leaves it (the model's), or a segment load's piece (step4_plan.md M6b)
  function automatic logic [31:0] system_value(input system_function_t which,
                                               input logic [31:0] operand,   // a: CPUID's leaf, TSC_HIGH's low
                                                                             // half, a control register's value,
                                                                             // a selector, a descriptor's dword
                                               input logic [31:0] second,    // b: a descriptor's high dword, CS's
                                                                             // selector
                                               input logic [63:0] counter);
    system_value = 32'd0;
    case (which)
      SYSTEM_CPUID_EAX: system_value = operand == 32'd0 ? 32'd1 : operand == 32'd1 ? 32'h480 : 32'd0;
      SYSTEM_CPUID_EBX: system_value = operand == 32'd0 ? 32'h436F5348 : 32'd0;
      SYSTEM_CPUID_ECX: system_value = operand == 32'd0 ? 32'h5550432D : 32'd0;
      SYSTEM_CPUID_EDX: system_value = operand == 32'd0 ? 32'h3638342D : operand == 32'd1 ? 32'h11 : 32'd0;
      SYSTEM_TSC_LOW:   system_value = counter[31:0];
      SYSTEM_TSC_HIGH:  system_value = counter[63:32] - 32'(counter[31:0] < operand);
      SYSTEM_CR0:       system_value = operand & 32'hE001000E | 32'h31;   // (M6c4: NW without CD, #GP)
      SYSTEM_MASK:      system_value = operand & second;
      SYSTEM_CLTS:      system_value = operand & ~32'h8;
      SYSTEM_DESCRIPTOR_OFFSET: system_value = operand & 32'hFFF8;
      SYSTEM_DESCRIPTOR_ACCESSED: system_value = operand | 32'h100;
      SYSTEM_DESCRIPTOR_BASE: system_value = base_of('{high: second, low: operand});
      SYSTEM_CODE_SELECTOR: system_value = {16'd0, operand[15:2], second[1:0]};
      SYSTEM_HANDLER_SELECTOR: system_value = {operand[31:2], second[14:13]};
      default: ;
    endcase
  endfunction

  // KIND_PROTECTION's value, and its ZF (the model's system.c: lar_lsl, verify, load_tr; exec.c: ARPL). A probe's
  // level is 4 when its selector names no descriptor
  function automatic logic [32:0] protection(input protection_function_t which, input logic [31:0] operand,
                                             input logic [31:0] second);   // {ZF, the value}
    logic [3:0]  type_bits;
    logic        system, code, conforming, visible, reachable;
    logic [16:0] last;                   // the descriptor's last byte's offset
    logic [19:0] limit;
    type_bits = operand[11:8];
    system = !operand[12];
    code = !system && type_bits[3];
    conforming = code && type_bits[2];
    reachable = second[2:0] != 3'd4;
    visible = reachable && (conforming || {1'b0, operand[14:13]} >= second[2:0]);
    last = {1'b0, operand[15:3], 3'd7};
    limit = {second[19:16], operand[15:0]};
    protection = '0;
    case (which)
      PROTECTION_OFFSET: protection[31:0] = operand[15:2] == '0 || operand[2] || last > {1'b0, second[15:0]}
                                          ? 32'd0 : {16'd0, operand[15:3], 3'd0};
      PROTECTION_LEVEL:  protection[31:0] = {30'd0, operand[1:0] > second[1:0] ? operand[1:0] : second[1:0]};
      PROTECTION_REACH:  protection[31:0] = second == 32'd0 ? 32'd4 : operand;
      PROTECTION_LAR, PROTECTION_LSL:    // (a code or data segment, or a TSS, available or busy)
        protection = {visible && (!system || type_bits == 4'd9 || type_bits == 4'd11), operand & 32'h00F0FF00};
      PROTECTION_VERR:   protection[32] = visible && !system && (!code || type_bits[1]);
      PROTECTION_VERW:   protection[32] = visible && !system && !code && type_bits[1];
      PROTECTION_LIMIT:  protection[31:0] = second[23] ? {limit, 12'hFFF} : {12'd0, limit};
      PROTECTION_ARPL:   protection = operand[1:0] < second[1:0] ? {1'b1, operand[31:2], second[1:0]}
                                                                 : {1'b0, operand};
      PROTECTION_BUSY:   protection[31:0] = operand | 32'h200;
      default: ;
    endcase
  endfunction

  // a value that needs no batch (every one but a string's ECX), and the ZF a probe writes
  logic [31:0] checked;
  logic        checked_zf, writes_zf, checked_raises;
  always_comb begin
    checked = 32'd0;
    checked_zf = u_flags[ZF];
    writes_zf = 1'b0;
    if (u.kind == KIND_SYSTEM)
      checked = string_refused ? 32'(event_t'{vector_number: VECTOR_GP, has_code: 1'b1, default: '0})
              : system_value(system_function_t'(u.function_code), u_a, u_b, u_tsc);
    else if (u.function_code == 4'(PROTECTION_GATE)) checked = gate_event;
    else if (image) checked = image_first_faults ? image_event : 32'(image_reach);
    else if (u.function_code == 4'(PROTECTION_STACK_LEVEL)) checked = stack_event;
    else if (u.function_code == 4'(PROTECTION_TASK_STACK))
      checked = task_faults ? stack_event : base_of(u_task_part) + task_field;
    else if (u.function_code == 4'(PROTECTION_ROOM)) checked = fits ? 32'd0 : 32'd4;
    else begin
      {checked_zf, checked} = protection(protection_function_t'(u.function_code), u_a, u_b);
      writes_zf = 1'b1;
    end
  end
  assign checked_raises = u.kind == KIND_PROTECTION && u.function_code == 4'(PROTECTION_GATE) && gate_faults
                       || image && image_first_faults || level_faults || task_faults || string_refused;

  // ---- c2: the checks ----
  uop_t          v;
  logic [31:0]   v_base, v_c, v_checked;
  flags_t        v_flags;
  string_batch_t v_by_ecx;
  logic [32:0]   v_source_room, v_destination_room;
  logic          v_first_faults, v_string_setup, v_string_refused, v_checked_zf, v_writes_zf, v_raises;
  always_ff @(posedge clk) begin
    {v, v_base, v_c, v_checked, v_flags, v_by_ecx} <= {u, u_base, u_c, checked, u_flags, by_ecx};
    {v_source_room, v_destination_room} <= {source_room, destination_room};
    {v_first_faults, v_string_setup, v_string_refused} <= {first_faults, string_setup, string_refused};
    {v_checked_zf, v_writes_zf, v_raises} <= {checked_zf, writes_zf, checked_raises};
  end

  // ---- c2 to c3: the batch and the result ----
  // The batch is one of four, each made beside the others with whether it is the one predicted, then chosen:
  // ECX's; the room of the pointer whose segment (or page) ends first (each pointer's: its elements from the
  // first whose checks pass), when that is fewer; or the first element alone, when its check fails
  string_setup_t v_setup;
  assign v_setup = string_setup_t'(v.immediate[$bits(string_setup_t)-1:0]);
  typedef struct packed {
    string_batch_t batch;
    logic [31:0]   ecx;
    logic          predicted;
  } batch_choice_t;
  function automatic batch_choice_t choice(input logic [12:0] count, input logic more);
    choice.batch = '{pairs: v_by_ecx.pairs, more: more, count: count};
    choice.ecx = v_setup.moves_ecx ? v_c - 32'(count) : v_c;
    choice.predicted = count == v_setup.predicted.count && more == v_setup.predicted.more
                    && !(v_setup.predicted.pairs && !v_by_ecx.pairs);
  endfunction
  logic          source_least, room_limits;   // the source's room is the lesser; ... the lesser is below ECX's
  logic          string_mispredicted;
  batch_choice_t chosen;
  logic [31:0]   result, merged_into, chosen_value;
  flags_t        chosen_flags;
  always_comb begin
    source_least = v_source_room < v_destination_room;
    room_limits = source_least ? v_source_room < 33'(v_by_ecx.count) : v_destination_room < 33'(v_by_ecx.count);
    chosen = v_first_faults ? choice(13'(v_by_ecx.count != 13'd0), 1'b0)
           : !room_limits ? choice(v_by_ecx.count, v_by_ecx.more)
           : source_least ? choice(13'(v_source_room), 1'b1) : choice(13'(v_destination_room), 1'b1);
    string_mispredicted = v_string_setup && !v_string_refused && v.function_code == 4'(SYSTEM_STRING_CHECK)
                       && !chosen.predicted;
    result = !v_string_setup || v_string_refused ? v_checked                                  // ECX:
           : string_mispredicted || v_first_faults ? v_c : chosen.ecx;
    // the result at the micro-op's size, merged into the destination's old value (a's register; or the third
    // source: hpro_pkg's merges_into_third)
    merged_into = merges_into_third(v) ? v_c : v_base;
    case (v.size)
      2'd0: chosen_value = v.destination.high_byte ? {merged_into[31:16], result[7:0], merged_into[7:0]}
                                                   : {merged_into[31:8], result[7:0]};
      2'd1: chosen_value = {merged_into[31:16], result[15:0]};
      default: chosen_value = result;
    endcase
    chosen_flags = v_flags;
    if (v_writes_zf) chosen_flags[ZF] = v_checked_zf;
  end

  // ---- c3: the outcome ----
  always_ff @(posedge clk) begin
    value <= chosen_value;
    flags <= chosen_flags;
    redirect <= string_mispredicted;
    target <= v.eip;
    string_batch <= v_string_refused ? '0 : chosen.batch;
    raises <= v_raises;
  end
endmodule
