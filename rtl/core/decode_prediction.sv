// decode_prediction: a decoded instruction's branch predicted (spec §4), the
// clock after its decode (front_end.sv's second decode stage), as the
// model's decoder predicts (perf/predict.c). What fetch predicted holds when
// fetch turned at a branch of the entry's kind (and a direct one's target);
// else it is stale, and the decoder's prediction stands (the entry to be
// cleared). Without a turn, a conditional branch with an entry is predicted
// not taken (its gshare counter said so: the model predicts by the counter
// when there is an entry), and the rest statically: a direct jump or call
// taken, a Jcc, LOOP or JECXZ taken when it goes back, a return to the
// return stack's top; another indirect jump's target is its fall-through
// (none predicted). A turn the decoder predicts (or a stale one) redirects
// fetch: `turns`, in the instruction's last clock (its branch's), to
// `turn_target` (a decode redirect). A direct branch's micro-op (Jcc, JMP
// and CALL rel, LOOP, JECXZ) is given its target here (the decoder leaves
// it out); an indirect one's, its prediction. Combinational.
module decode_prediction
  import hpro_pkg::*;
(
  input  uop_t [UOPS_PER_INSTRUCTION-1:0] uops,   // the instruction's micro-ops this clock (its decoder's)
  input  logic             last,         // its last clock
  input  branch_t          branch,       // its branch (none: no branch)
  input  logic [31:0]      direct_target,   // ... a direct one's target
  input  logic             backward,     // ... below the instruction's first byte
  input  logic [31:0]      next_eip,     // the next instruction's address
  input  logic [31:0]      return_address,  // the return stack's top
  input  fetched_t         fetched,      // what fetch predicted for it (step4_plan.md M4a3)
  output uop_t [UOPS_PER_INSTRUCTION-1:0] predicted,   // the micro-ops, the branch's with its prediction
  output logic             turns,        // fetch must go on elsewhere than it does: at turn_target
  output logic             stale,        // what fetch predicted is wrong (its entry to be cleared)
  output logic [31:0]      turn_target
);
  logic direct, trusted, by_counter, relative_taken;
  assign direct = branch == BRANCH_CONDITIONAL || branch == BRANCH_JUMP || branch == BRANCH_CALL;
  assign stale = fetched.jumped && last && (branch != fetched.kind || direct && direct_target != fetched.target);
  assign trusted = fetched.jumped && !stale;
  assign by_counter = !fetched.jumped && fetched.note.hit && branch == BRANCH_CONDITIONAL;
  assign relative_taken = trusted || !by_counter && (branch == BRANCH_JUMP || branch == BRANCH_CALL || backward);
  assign turns = stale || !fetched.jumped && last && (direct && relative_taken || branch == BRANCH_RETURN);
  assign turn_target = direct && relative_taken ? direct_target : branch == BRANCH_RETURN ? return_address
                     : next_eip;
  always_comb
    for (int k = 0; k < UOPS_PER_INSTRUCTION; k++) begin
      predicted[k] = uops[k];
      if (uops[k].branch != BRANCH_NONE) begin
        predicted[k].predicted_taken = uops[k].kind != KIND_JUMP && relative_taken;
        predicted[k].btb = fetched.note;
        predicted[k].btb.hit = fetched.note.hit && !stale;
      end
      if (uops[k].kind == KIND_JUMP)               // (its prediction: an indirect one's where fetch goes on)
        predicted[k].immediate = trusted ? fetched.target : turn_target;
      else if (uops[k].branch != BRANCH_NONE) predicted[k].immediate = direct_target;
    end
endmodule
