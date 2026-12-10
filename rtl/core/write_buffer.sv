// (Brought over from HSoC, commit e33f112; changed for the out-of-order
// core: a store enters as a dword and the next, as the store queue keeps it,
// in place of a line and its lanes.)
// write_buffer: the stores on their way to the bus (spec §5, D22): 8
// dword entries, first in first out. A store enters as the dwords its byte
// lanes touch (one or two, either side of a line's end). The head goes out
// as a write cycle; reads wait for the buffer to empty (reads never pass
// writes).
// A store that ends a locked sequence (D69) marks its last dword `unlock`;
// an unlocking word that writes nothing enters as a release alone (no
// bytes: the bus interface drops LOCK# on it without a cycle).
// Each entry keeps its page's PCD and PWT for its write cycle's pins.
module write_buffer (
  input  logic         clk,
  input  logic         rst,
  // a store
  input  logic         push,
  input  logic [29:0]  push_dword,         // address bits 31:2
  input  logic [7:0]   push_lanes,         // its byte lanes in that dword and the next
  input  logic [63:0]  push_data,          // its bytes at their lanes
  input  logic         push_unlock,        // (with push) its last dword ends the locked sequence
  input  logic         push_pcd, push_pwt, // (with push) its page's PCD and PWT
  input  logic         push_release,       // a release alone (no store)
  // the head, to the bus
  output logic         valid,
  output logic [29:0]  head_dword,
  output logic [3:0]   head_be,
  output logic [31:0]  head_data,
  output logic         head_unlock,
  output logic         head_pcd, head_pwt,
  output logic         second_valid,       // the entry behind the head (a write cycle back to back)
  output logic [29:0]  second_dword,
  output logic [3:0]   second_be,
  output logic [31:0]  second_data,
  output logic         second_unlock,
  output logic         second_pcd, second_pwt,
  input  logic         pop,
  output logic [3:0]   count /* verilator public_flat_rd */,              // entries in use
  // (EX's waits from these flops: set from the next count, so no compare of
  // the count sits in front of EX's go, which fans out to every EX enable)
  output logic         tight,               // more than 4 entries (a store and WB's might not fit)
  output logic         empty
);
  logic [7:0][29:0] dword_q /* verilator public_flat_rd */;
  logic [7:0][3:0]  be_q /* verilator public_flat_rd */;
  logic [7:0][31:0] data_q /* verilator public_flat_rd */;
  logic [7:0]       unlock_q, pcd_q, pwt_q;
  logic [2:0]       head, tail /* verilator public_flat_rd */;
  // the store's dwords: the first touched (d0: the dword or the next), and whether it touches both
  logic       d0;
  logic       two;
  assign d0  = push_lanes[3:0] == 4'd0;
  assign two = push_lanes[3:0] != 4'd0 && push_lanes[7:4] != 4'd0;
  logic [3:0] pushed;
  assign pushed = push ? (two ? 4'd2 : 4'd1) : push_release ? 4'd1 : 4'd0;
  assign valid      = count != 4'd0;
  assign head_dword = dword_q[head];
  assign head_be    = be_q[head];
  assign head_data  = data_q[head];
  assign head_unlock = unlock_q[head];
  assign second_unlock = unlock_q[3'(head + 3'd1)];
  assign head_pcd   = pcd_q[head];               assign head_pwt   = pwt_q[head];
  assign second_pcd = pcd_q[3'(head + 3'd1)];    assign second_pwt = pwt_q[3'(head + 3'd1)];
  assign second_valid = count >= 4'd2;
  assign second_dword = dword_q[3'(head + 3'd1)];
  assign second_be    = be_q[3'(head + 3'd1)];
  assign second_data  = data_q[3'(head + 3'd1)];
  always_ff @(posedge clk) begin
    if (rst) begin
      head <= 3'd0; tail <= 3'd0; count <= 4'd0; tight <= 1'b0; empty <= 1'b1;
    end else begin
      if (push) begin
        dword_q[tail] <= push_dword + 30'(d0);
        be_q[tail]    <= push_lanes[4 * d0 +: 4];
        data_q[tail]  <= push_data[32 * d0 +: 32];
        unlock_q[tail] <= push_unlock && !two;
        pcd_q[tail] <= push_pcd; pwt_q[tail] <= push_pwt;
        if (two) begin
          dword_q[3'(tail + 3'd1)] <= push_dword + 30'd1;
          be_q[3'(tail + 3'd1)]    <= push_lanes[7:4];
          data_q[3'(tail + 3'd1)]  <= push_data[63:32];
          unlock_q[3'(tail + 3'd1)] <= push_unlock;
          pcd_q[3'(tail + 3'd1)] <= push_pcd; pwt_q[3'(tail + 3'd1)] <= push_pwt;
        end
      end else if (push_release) begin
        be_q[tail] <= 4'd0;
        unlock_q[tail] <= 1'b1;
      end
      tail <= tail + pushed[2:0];
      if (pop) head <= head + 3'd1;
      count <= count + pushed - {3'd0, pop};
      tight <= count + pushed - {3'd0, pop} > 4'd4;
      empty <= count + pushed - {3'd0, pop} == 4'd0;
    end
  end
`ifndef SYNTHESIS
  always_ff @(posedge clk)
    if (!rst && count + pushed - {3'd0, pop} > 4'd8) $error("write_buffer: overflow");
  always_ff @(posedge clk)
    if (!rst && (tight != (count > 4'd4) || empty != (count == 4'd0))) $error("write_buffer: the flags disagree with the count");
`endif
endmodule
