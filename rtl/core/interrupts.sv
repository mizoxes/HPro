// interrupts: the events taken at a boundary (an instruction's, or a REP
// string's batch's: rob.sv), before the head instruction runs, in the
// model's order (step4_plan.md M6d, M6f): a debug trap the instruction
// before left (core.sv: single step's, data breakpoints'); NMI (an edge,
// held pending, blocked from its delivery to an IRET); INTR while IF is set;
// an instruction breakpoint at the head's first byte (core.sv: enabled, RF
// clear). NMI and INTR not in a shadow (the boundary after STI from IF
// clear, MOV SS or POP SS), nor before the end of an instruction fetched
// again after its page walk (`restarted`: the walk can't be cut, as on
// HSoC's CPU), the breakpoint not in MOV SS's or POP SS's; none while an
// exception's delivery is in flight. A debug trap's delivery
// leaves the shadows as the instruction before left them (the model clears
// them as an instruction starts, and delivers the trap before the next).
// NMI or INTR wakes the core from HLT; NMI ends a shutdown.
// A boundary is let go, never guessed at: IF while a committing micro-op
// writes it, or a head access under way (IN, OUT, an uncached or locked
// read happen once: a flush would repeat them). While an event waits at a
// usable boundary, no head access starts (`heads_held`).
// NMI and the debug events are taken at once (`taken`, `debug_taken`: the
// core's event flush, its pushed EIP the head's). INTR's vector comes from
// the INTA pair first: retirement holds at the boundary (`holding`) while
// the bus runs it, so the state the event is taken in stays the model's; at
// its second cycle's ready it is taken, whatever the pin does by then.
module interrupts (
  input  logic       clk,
  input  logic       reset,
  input  logic       intr, nmi,           // the pins
  // where the machine stands
  input  logic       boundary,            // the ROB's head is at a boundary, its instruction not flushed
  input  logic       resting,             // the core rests (HLT, or a shutdown): its ROB empty
  input  logic       shut_down,           // ... a shutdown's (INTR doesn't end it)
  input  logic       delivering,          // an exception's delivery is in flight
  input  logic       interrupts_enabled,  // IF, committed
  input  logic       flags_settling,      // ... and a micro-op committing writes it: not yet known
  input  logic       head_access,         // the head's access is on the bus, or starts this clock
  // retirement's boundaries this clock: one passed (an instruction's or a batch's end); the youngest's
  // shadowing the next (after_t's AFTER_SHADOW or AFTER_STACK_SHADOW), the latter's; an IRET's
  input  logic       passed, shadowing, stack_shadowing, returned,
  input  logic       restarted,           // the head's instruction fetched again after its page walk (core.sv)
  // the debug events (core.sv)
  input  logic       trap_pending,        // a debug trap after the instruction before
  input  logic       breakpoint,          // the head's first byte: an enabled instruction breakpoint, RF clear
  // INTA
  output logic       inta_request,
  input  logic       inta_accepted, inta_done,
  input  logic [7:0] inta_vector,
  // the event
  output logic       heads_held,          // no head access starts
  output logic       holding,             // retirement holds at the boundary
  output logic       taken,               // an external event is taken this clock: the core's event flush
  output logic [7:0] vector,              // ... its vector
  output logic       debug_taken,         // a #DB is taken this clock: the debug trap's, or ...
  output logic       breakpoint_taken     // ... the instruction breakpoint's (a fault)
);
  localparam logic [7:0] VECTOR_NMI = 8'd2;
  logic intr_pin, nmi_pin, nmi_before;        // (the pins registered; NMI's last level, for its edge)
  logic nmi_pending, nmi_blocked, shadow, stack_shadow, acknowledging, trap_delivery;
  always_ff @(posedge clk) {intr_pin, nmi_pin, nmi_before} <= {intr, nmi, nmi_pin};

  logic nmi_ready, intr_ready, at_head, waiting, usable, takes_trap, takes_nmi, takes_intr, takes_breakpoint;
  assign nmi_ready = nmi_pending && !nmi_blocked;
  assign intr_ready = intr_pin && interrupts_enabled && !flags_settling && !shut_down;
  assign at_head = boundary && !delivering && !acknowledging && !head_access;
  assign waiting = resting || boundary && !delivering && !shadow && !restarted;   // (resting: the last instruction
                                                                                  // ended it)
  assign usable = waiting && !acknowledging && (resting || !head_access);
  assign takes_trap = at_head && trap_pending;
  assign takes_nmi = usable && !trap_pending && nmi_ready;
  assign takes_intr = usable && !trap_pending && !nmi_ready && intr_ready;
  assign takes_breakpoint = at_head && !trap_pending && !stack_shadow && breakpoint
                         && !(waiting && (nmi_ready || intr_ready));
  assign heads_held = acknowledging || waiting && (nmi_ready || intr_ready)
                   || boundary && (trap_pending || breakpoint && !stack_shadow);
  assign holding = acknowledging || takes_nmi || takes_intr || takes_trap || takes_breakpoint;
  assign taken = takes_nmi || acknowledging && inta_done;
  assign vector = acknowledging ? inta_vector : VECTOR_NMI;
  assign debug_taken = takes_trap || takes_breakpoint;
  assign breakpoint_taken = takes_breakpoint;

  always_ff @(posedge clk)
    if (reset) begin
      {nmi_pending, nmi_blocked, shadow, stack_shadow, acknowledging, inta_request, trap_delivery} <= '0;
    end else begin
      nmi_pending <= nmi_pending && !takes_nmi || nmi_pin && !nmi_before;
      if (takes_nmi) nmi_blocked <= 1'b1;
      else if (returned) nmi_blocked <= 1'b0;
      if (passed && !trap_delivery) {shadow, stack_shadow} <= {shadowing, stack_shadowing};
      if (takes_trap) trap_delivery <= 1'b1;
      else if (passed) trap_delivery <= 1'b0;
      if (takes_intr) {acknowledging, inta_request} <= 2'b11;
      if (inta_accepted) inta_request <= 1'b0;
      if (inta_done) acknowledging <= 1'b0;
    end
endmodule
