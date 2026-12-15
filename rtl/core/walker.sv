// (Brought over from HSoC, commit e33f112, unchanged; the notes it names are HSoC's: step4_plan.md M6e.)
// walker: the two-level page walk (step 3, stage E; docs/notes/paging.md; the
// model's walk(), mem.c). For a linear address, an access kind (write) and its
// privilege (user: CPL 3 and not a table access), it reads the page directory
// entry and the page table entry, checks them as the i486 (a not-present
// entry at either level: #PF with P = 0; the two levels' U/S and R/W
// combined, a supervisor write checked only with CR0.WP: #PF with P = 1),
// and sets A in both entries (and D in the PTE for a write) where a bit is
// clear, each as a locked read-modify-write (the locked read's value, with
// the bits ORed in, is written back and ends the lock). A faulting walk
// changes nothing. Its result fills the TLB: the frame, U and W combined, D
// as the walk leaves it, PCD and PWT.
// Its own bus cycles carry the PCD and PWT of the table they reach (the data
// sheet, 4.5.4): CR3's for the page directory entry, the directory entry's for
// the page table entry (table_pcd, table_pwt).
//
// The bus side is a request/answer pair for dword reads (locked or not) and a
// request for a write that ends the lock; WB's bus paths serve them.
module walker (
  input  logic         clk,
  input  logic         rst,
  input  logic         start,              // a walk for `linear` (held until done)
  input  logic [31:0]  linear,
  input  logic         write,
  input  logic         user,
  input  logic         wp,                 // CR0.WP
  input  logic [31:12] cr3_base,           // CR3's page directory base
  input  logic         cr3_pcd, cr3_pwt,   // ... and its PCD and PWT
  output logic         done,               // a clock: the walk ended (fault or result)
  output logic         fault,              // ... with #PF: the error code below (CR2 is `linear`)
  output logic [2:0]   fault_code,         // {U, W, P}
  output logic [31:12] frame,
  output logic         u, w, d, pcd, pwt,
  // the bus
  output logic         rd_req,             // a dword read at rd_addr (locked: an RMW's read)
  output logic [31:2]  rd_addr,
  output logic         rd_lock,
  input  logic         rd_accept,          // its cycle starts (no new request until its answer)
  input  logic         rd_done,            // its answer this clock
  input  logic         rd_abandon,         // ... or BOFF# dropped it: it is asked again
  input  logic [31:0]  rd_data,
  output logic         wr_req,             // the RMW's write: ends the lock
  output logic [31:2]  wr_addr,
  output logic [31:0]  wr_data,
  input  logic         wr_done,            // taken this clock
  output logic         table_pcd, table_pwt  // the PCD and PWT of the entry the read or write reaches
);
  typedef enum logic [3:0] { IDLE, PDE_RD, PTE_RD, CHECK, PDE_LK, PDE_WR, PTE_LK, PTE_WR, FIN } state_t;
  state_t      state;
  logic [31:0] pde, pte, locked;
  logic [31:2] pde_addr, pte_addr;
  assign pde_addr = {cr3_base, linear[31:22]};
  assign pte_addr = {pde[31:12], linear[21:12]};

  // the checks, once both entries are read
  logic user_ok, write_ok, rights_fault, pde_needs, pte_needs;
  assign user_ok      = pde[2] && pte[2];
  assign write_ok     = pde[1] && pte[1];
  assign rights_fault = (user && !user_ok) || (write && !write_ok && (user || wp));
  assign pde_needs    = !pde[5];
  assign pte_needs    = !pte[5] || (write && !pte[6]);

  logic asked;                             // the read is on the bus: no second request for it
  always_ff @(posedge clk)
    if (rst || rd_done || rd_abandon) asked <= 1'b0;
    else if (rd_accept) asked <= 1'b1;
  always_comb begin
    rd_req = 1'b0; rd_lock = 1'b0; rd_addr = pde_addr; wr_req = 1'b0; wr_addr = pde_addr; wr_data = 32'd0;
    case (state)
      PDE_RD: begin rd_req = 1'b1; rd_addr = pde_addr; end
      PTE_RD: begin rd_req = 1'b1; rd_addr = pte_addr; end
      PDE_LK: begin rd_req = 1'b1; rd_addr = pde_addr; rd_lock = 1'b1; end
      PDE_WR: begin wr_req = 1'b1; wr_addr = pde_addr; wr_data = locked | 32'h20; end
      PTE_LK: begin rd_req = 1'b1; rd_addr = pte_addr; rd_lock = 1'b1; end
      PTE_WR: begin wr_req = 1'b1; wr_addr = pte_addr; wr_data = locked | 32'h20 | (write ? 32'h40 : 32'h0); end
      default: ;
    endcase
    if (asked || rd_done) rd_req = 1'b0;
  end

  always_ff @(posedge clk) begin
    done <= 1'b0;
    if (rst) begin
      state <= IDLE; fault <= 1'b0;
    end else begin
      case (state)
        IDLE: if (start && !done) begin state <= PDE_RD; fault <= 1'b0; end
        PDE_RD: if (rd_done) begin
          pde <= rd_data;
          if (!rd_data[0]) begin fault <= 1'b1; fault_code <= {user, write, 1'b0}; state <= FIN; end
          else state <= PTE_RD;
        end
        PTE_RD: if (rd_done) begin
          pte <= rd_data;
          if (!rd_data[0]) begin fault <= 1'b1; fault_code <= {user, write, 1'b0}; state <= FIN; end
          else state <= CHECK;           // (the checks and the A/D decision next clock, from flops)
        end
        CHECK:
          if (rights_fault) begin fault <= 1'b1; fault_code <= {user, write, 1'b1}; state <= FIN; end
          else state <= pde_needs ? PDE_LK : pte_needs ? PTE_LK : FIN;
        PDE_LK: if (rd_done) begin locked <= rd_data; state <= PDE_WR; end
        PDE_WR: if (wr_done) state <= pte_needs ? PTE_LK : FIN;
        PTE_LK: if (rd_done) begin locked <= rd_data; state <= PTE_WR; end
        PTE_WR: if (wr_done) begin pte <= locked | 32'h20 | (write ? 32'h40 : 32'h0); state <= FIN; end
        FIN: begin state <= IDLE; done <= 1'b1; end
        default: state <= IDLE;
      endcase
    end
  end
  assign frame = pte[31:12];
  assign u = user_ok; assign w = write_ok; assign d = pte[6]; assign pcd = pte[4]; assign pwt = pte[3];
  // (the directory entry's cycles are PDE_RD, PDE_LK and PDE_WR; the table entry's come after its read)
  logic at_directory;
  assign at_directory = state == PDE_RD || state == PDE_LK || state == PDE_WR;
  assign table_pcd = at_directory ? cr3_pcd : pde[4];
  assign table_pwt = at_directory ? cr3_pwt : pde[3];
endmodule
