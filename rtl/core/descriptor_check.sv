// descriptor_check: whether a descriptor's load faults, by what it is for
// (HSoC's model's load_segment, stack_segment, code_segment and load_tr;
// step4_plan.md M6c2b), and the event if so. In the model's order: a null
// selector (refused but for a data segment: #GP(0), a handler's #GP(EXT));
// one outside the GDT (TI set, or past its limit: #GP(selector)); the
// descriptor's type and privilege (#GP(selector)); its presence (#NP, SS's
// #SS). The error code is the selector without its RPL, with EXT for an
// exception's or interrupt's handler. A ring change's (step4_plan.md M6c4):
// an outward return's CS as a return's, an inward delivery's as a handler's;
// its SS for the level of its own RPL (that the level is CS's,
// PROTECTION_STACK_LEVEL's), a delivery's (from the TSS) raising #TS where
// the others raise #GP. Combinational.
module descriptor_check
  import hpro_pkg::*;
(
  input  descriptor_use_t purpose,
  input  logic [15:0]     selector,
  input  logic            outside,       // TI set, or past the GDT's limit
  input  logic [31:0]     high,          // the descriptor's high dword
  input  logic [1:0]      cpl,
  output logic            faults,
  output event_t          raised
);
  logic       external, null_selector, system, code, conforming, readable, writable_data, present, big;
  logic [1:0] rpl, dpl, level;
  logic       allowed;                   // its type and privilege, for the purpose
  logic       inner_stack;
  assign external = purpose == USE_HANDLER_EXTERNAL || purpose == USE_INNER_HANDLER_EXTERNAL
                 || purpose == USE_INNER_STACK_EXTERNAL;
  assign inner_stack = purpose == USE_INNER_STACK || purpose == USE_INNER_STACK_EXTERNAL;
  assign null_selector = selector[15:2] == '0;
  assign rpl = selector[1:0];
  assign system = !high[12];
  assign code = !system && high[11];
  assign conforming = code && high[10];
  assign readable = !system && (!high[11] || high[9]);
  assign writable_data = !system && !high[11] && high[9];
  assign dpl = high[14:13];
  assign present = high[15];
  assign big = high[22];
  assign level = cpl > rpl ? cpl : rpl;
  always_comb
    case (purpose)
      USE_DATA:     allowed = readable && (conforming || dpl >= level);
      USE_STACK:    allowed = rpl == cpl && dpl == cpl && writable_data && big;
      USE_TRANSFER: allowed = code && big && (conforming ? dpl <= cpl : rpl <= cpl && dpl == cpl);
      USE_RETURN, USE_OUTER_RETURN:
                    allowed = rpl >= cpl && code && big && (conforming ? dpl <= rpl : dpl == rpl);
      USE_OUTER_STACK, USE_INNER_STACK, USE_INNER_STACK_EXTERNAL:
                    allowed = dpl == rpl && writable_data && big;
      USE_TASK:     allowed = system && high[11:8] == 4'd9;   // (an available 32-bit TSS)
      default:      allowed = code && big && dpl <= cpl;     // (a handler's)
    endcase
  logic [15:0] code_number;
  assign code_number = {selector[15:2], 1'b0, external};
  always_comb begin
    faults = 1'b1;
    raised = '{vector_number: inner_stack ? VECTOR_TS : VECTOR_GP, has_code: 1'b1, code: code_number, default: '0};
    if (purpose == USE_NONE || purpose == USE_PROBE || null_selector && purpose == USE_DATA) faults = 1'b0;
    else if (null_selector) raised.code = {15'd0, external};
    else if (outside || !allowed) ;
    else if (!present) raised.vector_number = purpose == USE_STACK || purpose == USE_OUTER_STACK || inner_stack
                                            ? VECTOR_SS : VECTOR_NP;
    else faults = 1'b0;
  end
endmodule
