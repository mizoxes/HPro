// nic: the network controller (step4_plan.md, the NIC: a shared-memory NIC, as the WD8003's). Its packet memory
// is the core's to write frames into and read them from, as memory (uncached, as the VRAM); a relay on the other
// side (the processing system's ARM, through the host window) sends the frames the core gives on the board's
// Ethernet and gives back the frames it receives.
//
// The packet memory (64 KB at F0000000h): 32 slots of 2 KB, the first 16 the transmit slots (the core writes,
// the relay reads), the others the receive slots (the relay writes, the core reads: a transmit slot reads as
// the receive slot 32 KB on). A slot holds the frame's length in bytes (a dword: 14 to 1514, the FCS the
// relay's), then the frame from its byte 4.
//
// The rings: each a pair of slot positions, 0 to 31 (the slot is the position's low four bits: a full ring
// holds 16, the positions 16 apart). Transmit: the core fills the slot at TAIL and moves TAIL on; the relay
// sends the slot at HEAD and moves HEAD on. Receive: the relay fills the slot at TAIL and moves TAIL on; the
// core reads the slot at HEAD and moves HEAD on. Each side writes only its own position.
//
// The core's registers (dwords at I/O 160h + offset; HSoC's free ports, its free HIC line 6):
//   00 ID (R: "NIC", version 1)
//   04 CTRL: bit 0 interrupt on a received frame, bit 1 on a sent one
//   08 STATUS: bit 0 a received frame waits (RX's HEAD and TAIL apart: R), bit 1 a frame sent (write 1 to
//      clear), bit 2 the link up (R), bits 5:4 its speed (R: 0 10, 1 100, 2 1000 Mb/s)
//   0C TX: bits 4:0 TAIL (the core's), bits 20:16 HEAD (R)
//   10 RX: bits 4:0 HEAD (the core's), bits 20:16 TAIL (R)
//   14 MAC: the board's address, bytes 0 to 3 (R)
//   18 MAC: bytes 4 and 5 (R)
// The interrupt is a registered level: (CTRL.0 and STATUS.0) or (CTRL.1 and STATUS.1).
//
// The relay's registers (dwords at the relay's offset; read and written whole):
//   00 TX: bits 4:0 TAIL (R), bits 20:16 HEAD (the relay's)
//   04 RX: bits 4:0 HEAD (R), bits 20:16 TAIL (the relay's)
//   08 MAC bytes 0 to 3, 0C bytes 4 and 5 (the relay's: the core reads them)
//   10 LINK: bit 0 up, bits 5:4 the speed (the relay's: the core reads them)
// The rings and CTRL and STATUS start again at the core's reset (`rst`); the MAC and the link, which the relay
// sets once, only at the board's (`relay_rst`).
module nic (
  input  logic        clk,
  input  logic        rst,               // the core's reset
  input  logic        relay_rst,         // the board's
  // a register access from the core
  input  logic        write,             // a register write completes this clock
  input  logic [4:0]  offset,
  input  logic [31:0] write_data,
  input  logic [3:0]  byte_enable,
  output logic [31:0] read_data,         // the register at `offset`
  output logic        irq,               // to the interrupt controller's line 6
  // the core's packet memory: a write this clock (a transmit slot's), a read's dword now, its data next clock
  input  logic        memory_write,
  input  logic [12:0] memory_write_dword,    // (in the transmit half)
  input  logic [3:0]  memory_write_bytes,
  input  logic [31:0] memory_write_data,
  input  logic [12:0] memory_read_dword,     // (in the receive half)
  output logic [31:0] memory_read_data,
  // the relay's: its registers and the packet memory, as the core's
  input  logic        relay_write,           // a register write completes this clock
  input  logic [2:0]  relay_offset,          // (dwords)
  input  logic [31:0] relay_write_data,
  output logic [31:0] relay_read_data,
  input  logic        relay_memory_write,
  input  logic [12:0] relay_memory_write_dword,  // (in the receive half)
  input  logic [31:0] relay_memory_write_data,
  input  logic [12:0] relay_memory_read_dword,   // (in the transmit half)
  output logic [31:0] relay_memory_read_data
);
  localparam logic [31:0] ID = 32'h0143_494E;        // "NIC", version 1
  localparam logic [4:0]  ID_AT = 5'h00, CTRL_AT = 5'h04, STATUS_AT = 5'h08, TX_AT = 5'h0C, RX_AT = 5'h10,
                          MAC_LOW_AT = 5'h14, MAC_HIGH_AT = 5'h18;
  localparam logic [2:0]  RELAY_TX = 3'd0, RELAY_RX = 3'd1, RELAY_MAC_LOW = 3'd2, RELAY_MAC_HIGH = 3'd3,
                          RELAY_LINK = 3'd4;

  logic [1:0]  ctrl;
  logic        sent;                     // STATUS.1
  logic [4:0]  tx_tail, tx_head, rx_head, rx_tail;
  logic [31:0] mac_low;
  logic [15:0] mac_high;
  logic [2:0]  link;                     // {speed, up}
  logic        received;
  assign received = rx_head != rx_tail;

  // the packet memory: the transmit half and the receive half, each written by one side and read by the other
  block_ram #(.WORDS(8192)) u_transmit (.clk, .read_address(relay_memory_read_dword),
    .read_data(relay_memory_read_data), .write(memory_write), .write_address(memory_write_dword),
    .write_bytes(memory_write_bytes), .write_data(memory_write_data));
  block_ram #(.WORDS(8192)) u_receive (.clk, .read_address(memory_read_dword), .read_data(memory_read_data),
    .write(relay_memory_write), .write_address(relay_memory_write_dword), .write_bytes(4'b1111),
    .write_data(relay_memory_write_data));

  always_comb
    case (offset)
      ID_AT:       read_data = ID;
      CTRL_AT:     read_data = {30'd0, ctrl};
      STATUS_AT:   read_data = {26'd0, link[2:1], 1'b0, link[0], sent, received};
      TX_AT:       read_data = {11'd0, tx_head, 11'd0, tx_tail};
      RX_AT:       read_data = {11'd0, rx_tail, 11'd0, rx_head};
      MAC_LOW_AT:  read_data = mac_low;
      MAC_HIGH_AT: read_data = {16'd0, mac_high};
      default:     read_data = '0;
    endcase
  always_comb
    case (relay_offset)
      RELAY_TX:       relay_read_data = {11'd0, tx_head, 11'd0, tx_tail};
      RELAY_RX:       relay_read_data = {11'd0, rx_tail, 11'd0, rx_head};
      RELAY_MAC_LOW:  relay_read_data = mac_low;
      RELAY_MAC_HIGH: relay_read_data = {16'd0, mac_high};
      RELAY_LINK:     relay_read_data = {26'd0, link[2:1], 3'd0, link[0]};
      default:        relay_read_data = '0;
    endcase

  // (a register's write takes its whole low byte or bytes: the core writes them as dwords)
  always_ff @(posedge clk)
    if (rst) {ctrl, sent, tx_tail, tx_head, rx_head, rx_tail, irq} <= '0;
    else begin
      if (write && byte_enable[0])
        case (offset)
          CTRL_AT:   ctrl <= write_data[1:0];
          STATUS_AT: if (write_data[1]) sent <= 1'b0;
          TX_AT:     tx_tail <= write_data[4:0];
          RX_AT:     rx_head <= write_data[4:0];
          default:   ;
        endcase
      if (relay_write && relay_offset == RELAY_TX) begin
        tx_head <= relay_write_data[20:16];
        if (relay_write_data[20:16] != tx_head) sent <= 1'b1;
      end
      if (relay_write && relay_offset == RELAY_RX) rx_tail <= relay_write_data[20:16];
      irq <= ctrl[0] && received || ctrl[1] && sent;
    end
  always_ff @(posedge clk)
    if (relay_rst) {mac_low, mac_high, link} <= '0;
    else if (relay_write)
      case (relay_offset)
        RELAY_MAC_LOW:  mac_low <= relay_write_data;
        RELAY_MAC_HIGH: mac_high <= relay_write_data[15:0];
        RELAY_LINK:     link <= {relay_write_data[5:4], relay_write_data[0]};
        default:        ;
      endcase
endmodule
