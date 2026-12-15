// interrupts: the external events, INTR and NMI (step4_plan.md M6d), taken
// where the model takes them: at a boundary (an instruction's, or a REP
// string's batch's: rob.sv), before the head instruction runs, NMI first
// (an edge, held pending, blocked from its delivery to an IRET), then INTR
// while IF is set; neither in a shadow (the boundary after STI from IF
// clear, MOV SS or POP SS) nor while an exception's delivery is in flight.
// Either wakes the core from HLT; NMI ends a shutdown.
// A boundary is let go, never guessed at: IF while a committing micro-op
// writes it, or a head access under way (IN, OUT, an uncached or locked
// read happen once: a flush would repeat them). While an event waits at a
// usable boundary, no head access starts (`heads_held`).
// NMI is taken at once (`taken`: the core's event flush, its pushed EIP
// the head's). INTR's vector comes from the INTA pair first: retirement
// holds at the boundary (`holding`) while the bus runs it, so the state the
// event is taken in stays the model's; at its second cycle's ready it is
// taken, whatever the pin does by then.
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
  // shadowing the next (after_t's AFTER_SHADOW); an IRET's
  input  logic       passed, shadowing, returned,
  // INTA
  output logic       inta_request,
  input  logic       inta_accepted, inta_done,
  input  logic [7:0] inta_vector,
  // the event
  output logic       heads_held,          // no head access starts
  output logic       holding,             // retirement holds at the boundary
  output logic       taken,               // an external event is taken this clock: the core's event flush
  output logic [7:0] vector               // ... its vector
);
  localparam logic [7:0] VECTOR_NMI = 8'd2;
  logic intr_pin, nmi_pin, nmi_before;        // (the pins registered; NMI's last level, for its edge)
  logic nmi_pending, nmi_blocked, shadow, acknowledging;
  always_ff @(posedge clk) {intr_pin, nmi_pin, nmi_before} <= {intr, nmi, nmi_pin};

  logic nmi_ready, intr_ready, waiting, usable, takes_nmi, takes_intr;
  assign nmi_ready = nmi_pending && !nmi_blocked;
  assign intr_ready = intr_pin && interrupts_enabled && !flags_settling && !shut_down;
  assign waiting = resting || boundary && !delivering && !shadow;   // (resting: the last instruction ended it)
  assign usable = waiting && !acknowledging && (resting || !head_access);
  assign takes_nmi = usable && nmi_ready;
  assign takes_intr = usable && !nmi_ready && intr_ready;
  assign heads_held = acknowledging || waiting && (nmi_ready || intr_ready);
  assign holding = acknowledging || takes_nmi || takes_intr;
  assign taken = takes_nmi || acknowledging && inta_done;
  assign vector = acknowledging ? inta_vector : VECTOR_NMI;

  always_ff @(posedge clk)
    if (reset) begin
      {nmi_pending, nmi_blocked, shadow, acknowledging, inta_request} <= '0;
    end else begin
      nmi_pending <= nmi_pending && !takes_nmi || nmi_pin && !nmi_before;
      if (takes_nmi) nmi_blocked <= 1'b1;
      else if (returned) nmi_blocked <= 1'b0;
      if (passed) shadow <= shadowing;
      if (takes_intr) {acknowledging, inta_request} <= 2'b11;
      if (inta_accepted) inta_request <= 1'b0;
      if (inta_done) acknowledging <= 1'b0;
    end
endmodule
