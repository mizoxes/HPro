# The ARM bridge: network, keyboard and mouse

How the core gets an Ethernet port, a keyboard and a mouse on the ZCU104,
and what the ARM does between them. Read docs/board_guide.md first: it
explains the board, xsdb and the host window this builds on.

Status (2026-12-18):

| Part | State |
|---|---|
| The NIC (`rtl/chipset/nic.sv`) | On the board: the link up at 1000 Mb/s, frames out to the laptop |
| The relay (`tools/relay/relay.c`) | On the board: forwarding the core's frames, the laptop's frames in. Its display stream and its input path are built, not yet run there |
| Quake's own stream (`tests/quake/net_board.c`, `make quake_stream`) | On the board: Quake's demos live on the laptop at about 35 fps. The bring-up build only: the relay's display stream replaces it |
| The viewer (`tools/quake_stream.py`) | On the laptop: shows the stream; sends keys and mouse (not yet run against the board) |
| The display stream (section 4) | Built: HSoC's display controller, its VRAM read through its bus port; the relay's `stream`. Checked in simulation, not yet on the board |
| The keyboard and mouse (sections 8-10) | Built: `make board_ps2` passes in simulation; Quake's driver `tests/quake/in_board.c` (`make quake_play`). Bitstream building |
| USB keyboard and mouse (section 11) | Planned |

## 1. Why the ARM is in the middle

The ZCU104's FPGA has no Ethernet port of its own. The RJ45 connector, its
PHY chip (a TI DP83867) and the Ethernet controller (GEM3) all belong to the
**processing system** (PS), the hard ARM half of the chip. The USB port is the
PS's too. So anything the core sends to the outside world, or gets from it,
has to pass through the PS.

There were three ways to do this:

1. **Have the core drive the GEM itself**, through the PS's registers. Then
   the x86 code would be tied to one board's ARM peripheral, and the core
   would need DMA into DDR, which it does not have yet.
2. **Copy the screen to the network from outside**, so the core knows
   nothing about it. That is not networking.
3. **Give the core its own network controller** in the FPGA, as a PC has a
   network card, and let a small program on one ARM core carry frames
   between that controller and the GEM. This is what the user chose
   (2026-12-17).

With option 3, the core sees an ordinary network card: registers in I/O
space, packet memory, an interrupt. The ARM program is **the cable**: it
moves bytes and has no say in what they mean. The keyboard and mouse follow
the same idea. The core sees HSoC's own PS/2 controllers, and the ARM only
feeds the wire.

The **display** is option 2 after all, and rightly so (the user's choice,
2026-12-18): a monitor is outside the core too. The display controller's
VRAM is HSoC's display controller's (rtl/chipset/dc.sv), which the ARM
reads through the controller's bus port in the clocks the core leaves it
free, and it streams that to the laptop. So the laptop shows what the core drew into the
VRAM, Quake needs no network code to be seen, and the core's frame time
carries none of the streaming. Later the same copy feeds a real monitor
through the ZCU104's DisplayPort.

```
                 FPGA fabric (the Quake board)                    |  processing system (ARM)
                                                                  |
  core --I/O 160h, F0000000h--> NIC --------- host window --------+--> relay.c on A53 #0 --> GEM3 --> PHY --> RJ45
  core <--IRQ 6 (HIC)---------- NIC  (A0020000h-A003FFFFh)        |     ^  |
  core --E0000000h, I/O 120h--> dc.sv: VRAM, palette (A0000000h) -+-----+  | (keys, mouse)
  core --I/O E0h, IRQ 5-------> kbc.sv <--CLK/DATA-- ps2_device (keyboard) <-+
  core --I/O 180h, IRQ 7------> kbc.sv <--CLK/DATA-- ps2_device (mouse)    <-+
```

## 2. The NIC (`rtl/chipset/nic.sv`)

A **shared-memory** network card, as the WD8003 (an early ISA Ethernet card)
was. There is no DMA: the core copies each frame into the card's memory, and
the card's other side, the relay, reads it from there. That keeps the core's
memory private to the core. No snooping is needed until real DMA arrives
(M6g).

### The packet memory

64 KB at **F0000000h** in the core's address space, uncached as the VRAM is
(the board drops KEN# for its page, so a write reaches the card at once). It
is two block RAMs of 32 KB:

| Core's address | What | The core | The relay |
|---|---|---|---|
| F0000000h-F0007FFFh | the 16 **transmit** slots | writes | reads |
| F0008000h-F000FFFFh | the 16 **receive** slots | reads | writes |

Each slot is 2 KB:

```
  +0   the frame's length in bytes (a dword: 14 to 1514)
  +4   the frame: destination MAC, source MAC, EtherType, payload
       (no FCS: the GEM adds it on the way out and strips it on the way in)
```

### The rings

Each direction is a ring of slot positions, counted 0 to 31; the slot is
the position's low four bits. Counting to 32 for 16 slots tells a full ring
from an empty one:

- **empty:** HEAD == TAIL;
- **full:** TAIL - HEAD == 16 (modulo 32).

Each side writes **only its own** position, so no lock is ever needed:

| Ring | Producer moves | Consumer moves |
|---|---|---|
| transmit | TAIL: the core, after filling a slot | HEAD: the relay, after sending it |
| receive | TAIL: the relay, after filling a slot | HEAD: the core, after reading it |

For example, the core sends two frames on an empty ring:

```
  TX: TAIL 0, HEAD 0            empty
  core writes slot 0, TAIL=1    the relay sees HEAD != TAIL: one frame waits
  core writes slot 1, TAIL=2
  relay sends slot 0, HEAD=1    (the GEM's descriptor, then the wire)
  relay sends slot 1, HEAD=2    empty again; STATUS.sent set, IRQ if CTRL.1
```

### The core's registers (I/O 160h-17Fh, HSoC's free ports)

| Port | Register | Bits |
|---|---|---|
| 160h | ID | "NIC", version 1: 0143494Eh |
| 164h | CTRL | 0: interrupt on a received frame; 1: on a sent one |
| 168h | STATUS | 0: a received frame waits (R); 1: a frame was sent (write 1 to clear); 2: the link is up (R); 5:4 its speed (0 10, 1 100, 2 1000 Mb/s) |
| 16Ch | TX | 4:0 TAIL (the core's); 20:16 HEAD (R) |
| 170h | RX | 4:0 HEAD (the core's); 20:16 TAIL (R) |
| 174h | MAC | the board's address, bytes 0-3 |
| 178h | MAC | bytes 4-5 |

The interrupt is **HIC line 6** (vector 26h at the reset base): a level,
`(CTRL.0 and STATUS.0) or (CTRL.1 and STATUS.1)`.

### The relay's registers (host window A0030000h)

| Address | Register | Bits |
|---|---|---|
| A0030000h | TX | 4:0 TAIL (R); 20:16 HEAD (the relay's) |
| A0030004h | RX | 4:0 HEAD (R); 20:16 TAIL (the relay's) |
| A0030008h | MAC low | the relay sets it; the core reads it |
| A003000Ch | MAC high | |
| A0030010h | LINK | 0 up; 5:4 speed (the relay sets it; it is the core's STATUS 2, 5:4) |

The relay sees the packet memory at **A0020000h** (the transmit slots, to
read) and **A0028000h** (the receive slots, to write).

**Resets.** The core's reset clears the rings, CTRL and STATUS. The MAC and
LINK, which the relay writes once, clear only at the board's reset, so the
core can be restarted without restarting the relay.

### How the board wires it (`rtl/bringup/quake_board.sv`)

- A bus cycle to page **F000xxxxh** is a LOCAL cycle, as the VRAM's. A write
  goes into the transmit RAM, and a read comes from the receive RAM one
  clock later. The receive RAM's address comes from the same place as the
  VRAM's: the cycle's first address, then the burst's next dword.
- An IN or OUT to **160h-17Fh** reaches the NIC's registers, as 20h reaches
  the HIC and 40h the HIT.
- The host window's decode (its address bits 17:14): 8-9 the transmit
  slots (read), A-B the receive slots (write), C the relay's registers.
- The NIC's interrupt is the HIC's line 6, beside the timer's lines 0-1.

## 3. The core's driver (`tests/quake/net_board.c`)

Three functions, in C, with no operating system under them:

- `NET_LinkUp()`: the ID is right and STATUS.2 is set.
- `NET_Send(frame, length)`: waits while the transmit ring is full
  (`(TAIL - HEAD) & 31 >= 16`), writes the length and the frame into slot
  `TAIL & 15` with `rep movsl`, then writes TAIL + 1.
- `NET_Receive(frame)`: if HEAD != TAIL, copies slot `HEAD & 15` out, writes
  HEAD + 1 and returns the length; else returns 0.

The stream (QUAKE_STREAM builds only: `make quake_stream`, the bring-up
build that first showed Quake on the laptop; the relay's display stream
replaces it, and it goes once that runs on the board) is `NET_StreamFrame`.
VID_Update calls it after each frame. It does nothing while the link is down, so a timed run
with no cable is not slowed. Otherwise it:
1. gives back any received frames unread (Quake listens to nothing yet);
2. copies the palette (768 bytes) and the 320x200 pixels into one 64,768-byte
   buffer;
3. sends that buffer as 45 UDP broadcasts.

## 4. The stream's packets

The relay sends them (`stream`): each time the board's frame count (the
core's OUT B4h after each frame) moves on, it reads the palette (A0010000h,
256 words of 00RRGGBBh: the board's copy, kept by the controller's own index
rules, as the controller keeps its palette inside) and the VRAM (A0000000h,
a byte a pixel) and sends the frame in pieces. The bring-up build's Quake sends the
same packets itself.

Each piece is an ordinary Ethernet + IPv4 + UDP frame, 1,514 bytes at most.
It needs no IP set-up on the laptop: it is a broadcast from a link-local
address, and any socket bound to the port receives it.

| Bytes | Field | Value |
|---|---|---|
| 0-5 | destination MAC | FF:FF:FF:FF:FF:FF (everyone) |
| 6-11 | source MAC | the board's, 02:48:50:52:4F:01 (locally administered) |
| 12-13 | EtherType | 0800h, IPv4 |
| 14-33 | IPv4 header | 20 bytes, no options; don't-fragment; TTL 64; UDP; from 169.254.77.2 to 255.255.255.255; checksum computed |
| 34-41 | UDP header | port 29050 to 29050; length; checksum 0 (none, allowed in IPv4) |
| 42-45 | magic | "HPRO" |
| 46-49 | frame | Quake's frame count since the stream began (little-endian) |
| 50-53 | offset | where this piece goes in the 64,768-byte whole |
| 54-57 | total | 64,768: the palette (256 x RGB) then the pixels |
| 58- | data | up to 1,456 bytes |

1,456 bytes of data is what fits: 1,500 (Ethernet's payload) less IP's 20,
UDP's 8 and our 16. The last piece of each frame is shorter.

**The viewer** (`tools/quake_stream.py`) runs on the laptop with Python's
standard library alone. It listens on UDP 29050 and puts each frame's pieces
together by offset, each offset counted once (a piece that comes twice is
not counted twice). A frame counts as whole when its pieces cover the total;
a newer frame number drops an older, incomplete one. Every two seconds it
prints what came: the datagrams, the stream's, those refused, the frames
made whole. It serves a page at http://localhost:8321/ that fetches the
newest whole frame, draws it through its palette on a canvas, and shows the
rate it sees.

The ports were 5050 and 5051 at first; on the user's laptop another program
held UDP 5050 (Windows refused the bind: WinError 10013), so they are 29050
and 29051, below Windows's dynamic ports.

## 5. The relay (`tools/relay/relay.c`)

A bare-metal program for **A53 core 0**: no operating system, no library,
one C file. It runs with the MMU and the data cache off, so every load and
store goes straight to the device or memory it names. The instruction cache
is on (with the MMU off, instructions are then fetched as cacheable memory):
an uncached fetch from the OCM costs about 87 ns.

Measured on the board (the CPU's cycle counter, 1.2 GHz): a read through the
host window takes about 120 ns, an OCM read 87 ns, an OCM write 16 ns. So a
1,514-byte frame crosses in about 50 us.

### Where things are

| Address | What |
|---|---|
| FFFC0000h | the program (OCM, the PS's 256 KB on-chip RAM); its first bytes are `start` |
| FFFD0000h | the GEM's 16 receive descriptors |
| FFFD0100h | the GEM's transmit descriptors: the frame's, then one marked used and last, where the GEM stops |
| FFFD0180h | dummy descriptors for the GEM's other queues (marked used: idle) |
| FFFD1000h | 16 receive buffers of 1,536 bytes |
| FFFDB000h | the transmit buffer |
| FFFEF000h | the stack's top (it grows down) |
| FFFEFF00h | **the mode word** (xsdb writes it before the start) |
| FFFEFF10h | **the status block** (the relay writes it; xsdb reads it) |
| FF0E0000h | GEM3's registers |
| FF5E005Ch | GEM3_REF_CTRL, the GEM's transmit clock |
| A0000000h, A0010000h, A0018008h | the display: the VRAM, the palette, the frame count |
| A0020000h-A003001Bh | the NIC and the PS/2 devices' registers, through the host window |

The mode word: bit 0 turns on the GEM's **local loopback**, which sends its
own frames back to itself without the PHY and reports the link up. That lets
the board check itself with no cable. Bit 1 reports the link up whatever the
PHY says.

The status block, seven dwords: the stage reached (1 started, 2 GEM up, 3
running), the PHY's identifier (2000A231h is the DP83867), the link (bit 0
up, 5:4 the speed), the counts of frames sent, received and dropped, and the
count of key and mouse datagrams.

### What it does

1. **Start.** `start` turns the instruction cache on, points SP at
   FFFEF000h and calls `main_loop`. It is naked assembly, the image's first
   bytes.
2. **The MAC address** goes into the NIC's relay registers, for the core.
3. **The GEM** (`gem_start`):
   - stopped, its interrupts masked (the relay polls);
   - configured: full duplex, FCS stripped on receive, MDC at the bus clock
     / 224, a 64-bit DMA bus, gigabit until the link says otherwise;
   - DMA set for 1,536-byte receive buffers and the full packet buffers;
   - its address set to the board's;
   - its descriptor rings set up and pointed to;
   - then receive and transmit on (and loopback, by the mode word).
4. **The PHY** (`phy_start`), over the GEM's MDIO, as the ZCU104's device
   tree sets it for Linux:
   - RGMII with both clock delays in the PHY (receive 2.25 ns, transmit
     2.75 ns);
   - its transmit FIFO depth 1;
   - the RX_CTRL strap quirk cleared;
   - auto-negotiation restarted.
5. **The loop**, forever:
   - every 65,536 turns, **the link**: PHYSTS gives up/down and the speed.
     On a change the GEM's speed bits and its clock are set to match:
     125 MHz from psu_init for 1000 Mb/s, the divisor five times larger
     (25 MHz) for 100, fifty times (2.5 MHz) for 10. The NIC's LINK
     register is updated too;
   - **transmit**: if the core's transmit ring holds a frame and the GEM is
     idle (no frame given it, or TX_STATUS says the last one's sending is
     complete), copy the frame from the NIC to the transmit buffer, give
     the frame's descriptor to the GEM, point its queue back at the first
     descriptor, start it (with a `dsb` first, so the copy is complete
     before the GEM reads), and move the NIC's HEAD on. A frame with a bad
     length, or sent while the link is down, is counted as dropped. (With
     one descriptor that wrapped to itself, the GEM sent each frame several
     times over before it saw the descriptor used: the laptop got about
     7 copies of each. The second, used descriptor stops it, as in U-Boot's
     zynq_gem);
   - **receive**: if the next GEM receive descriptor is used (a frame
     arrived), a key or mouse datagram (UDP to 29051, "HKEY" or "HMOU") has
     its bytes pushed to that PS/2 device while it has room; any other
     frame is copied into the NIC's receive slot at TAIL, TAIL moved on, or
     dropped if the core's ring is full. Either way the descriptor goes
     back to the GEM;
   - **the display**: when the board's frame count has moved on, the frame
     is streamed (section 4).

### Built without a linker

This machine's clang can compile for the A53 but has no AArch64 linker.
`tools/relay/build.sh build/relay`:
- compiles the one file with `-mcmodel=tiny`, so every reference is
  PC-relative and the assembler resolves it;
- keeps all state on the stack (a `relay_t` in `main_loop`), so there is no
  `.data` or `.bss`;
- takes the object's `.text` section as the image, `relay.bin`;
- fails if any relocation or data section is left.

### Started by xsdb (`tools/quake_board.tcl`)

With its RELAY argument, after Quake is loaded:
1. `dow -data relay.bin 0xFFFC0000` loads it into the OCM;
2. `mwr 0xFFFEFF00 MODE` writes the mode word;
3. `rwr pc 0xFFFC0000` and `con` start A53 #0, which the script already
   reset, at the image's first byte;
4. xsdb then switches to the PSU target, because a running A53 can't read
   memory for xsdb; the board's memory map is named there too;
5. it prints the status block after 500 ms and again at the end.

## 6. Running it

See docs/board_guide.md section 7 for the commands. In short:
- `tools/relay/build.sh build/relay` builds the relay;
- `make quake_play` builds Quake with the keyboard and mouse (`make
  quake_stream`: the bring-up build that sends its own frames);
- `tools/quake_board.sh` builds the bitstream;
- `quake_board.tcl URL WORK build/quake_play 0 OUT build/relay/relay.bin`
  runs it until stopped (FRAME 0), printing the relay's status every five
  seconds; mode `1` is the loopback;
- with a cable to the laptop, run the viewer there with Windows's Python (not
  WSL's: WSL is behind its own network and doesn't get the broadcasts):
  `python \\wsl.localhost\Ubuntu\home\axiom\HPro\tools\quake_stream.py`, and
  open http://localhost:8321/. Windows gives the Ethernet adapter a
  169.254.x.x address on its own, about a minute after the cable.

## 7. How it is checked

- **`make board_nic`** (in `make test` from the NIC's milestone) runs
  `tests/board/nic.S` on the board's simulation, with the bench playing the
  relay through the host port:
  - the core reads the NIC's ID, the link and the MAC;
  - it sends three frames of different lengths;
  - the bench sends each one back with every byte inverted;
  - the core checks each echo in the NIC's interrupt handler (line 6,
    vector 26h), then checks that STATUS's sent bit is set and clears.

  Without the bench's relay it fails ("the link not up"), as it must. It
  also writes a word into the VRAM, which the bench must read through the
  host window while the core runs, as the relay streams it.
- **`make board_ps2`** runs `tests/board/ps2.S`: both controllers set up, the
  keyboard's reset (FA AA), the mouse's reset, identify and enable (FA AA 00,
  FA 00, FA), then a key (1C F0 1C) and a mouse packet the bench pushes as
  the relay does, every byte taken by interrupt.
- **The relay's loopback mode** checks the GEM and the relay with no cable.
  With the core streaming, sent rises by 46 a frame. Received comes back in
  490-byte pieces (the GEM's loopback at gigabit), so its counts mean
  little; with a cable, the laptop's own frames arrive whole.
- **The viewer** was checked here with synthetic frames, sent over UDP and
  read back byte for byte.

## 8. The keyboard

The laptop's keys reach the core through **HSoC's own keyboard controller**,
`kbc.sv` (I/O E0h, HIC line 5), unchanged. The core sees a real PS/2
keyboard on a real controller, not a network protocol.

```
browser keydown/keyup --> quake_stream.py --UDP 29051--> GEM --> relay --> ps2_device (fabric) --CLK/DATA--> kbc.sv --IRQ 5--> core
```

**What HSoC gives us** (read, never changed; brought over as the HIC and
HIT were):
- `rtl/board/kbc.sv`, the controller itself: in `rtl/chipset/kbc.sv`,
  unchanged but for a first line naming where it came from.
- `board/sim/ps2kbd`, a PS/2 keyboard **model** in C (simulation only),
  written apart from the controller to check it. Our fabric device follows
  its behaviour:
  - its clock timing;
  - sending only after both lines are high for 50 us;
  - a frame aborted by an inhibit and sent again;
  - its answers: FF reset gives FA AA, ED gives FA and takes an argument,
    EE gives EE, F2 gives FA AB 83, a parity error gives FE, anything else FA.
- The wiring, from HSoC's `chipset.sv`: each line is the wired AND of both
  sides' pull-downs (`ps2_clock = !(kbc_clock_low || device_clock_low)`),
  and the controller's interrupt is the HIC's line 5.

**The fabric device** (`rtl/chipset/ps2_device.sv`, new: HSoC has none in
hardware) is the *device's* side of a PS/2 wire. It holds a FIFO of 16 bytes
the relay pushes. For each byte it clocks out a frame of 11 bits (a start
bit, 8 data bits LSB first, odd parity, a stop bit) at about 12.5 kHz, as a
keyboard does. It also listens: when the controller sends a command
(inhibit, request to send, bits), it clocks the bits in, ACKs, and answers
first, ahead of the FIFO. Its MOUSE parameter gives it a mouse's answers
(section 10).

**The relay** pushes each key datagram's bytes into the device (section 9).

**The viewer** catches `keydown` and `keyup` on its page and maps each
browser key code to its **set 2** scan code:
- a press sends the make code (e.g. 1Ch for A);
- a release sends F0h then the make code;
- extended keys get E0h first (the arrows, for example).

Each event is one small broadcast, posted from the page to the viewer's
server, which sends it.

**Quake's driver** (`tests/quake/in_board.c`, the port's, as id's in_dos.c
was DOS's; id's sources stay untouched):
- `IN_Init` sets both controllers' clock (TCLK 150 bus clocks a
  microsecond), turns the mouse's reports on, loads a flat GDT and an IDT
  of its own (vectors 25h and 27h the controllers', any other a halt),
  unmasks HIC lines 5 and 7 and enables interrupts;
- each controller's interrupt pops every byte waiting into a ring of 256
  (the controller holds only 8 and drops the rest, so the bytes must be
  taken as they come);
- `Sys_SendKeyEvents`, once a frame, decodes the ring's set 2 (F0h a
  release, E0h an extended key) into `Key_Event(key, down)`.

**The playable build** is `make quake_play`: the assembly build timed by the
HIT, with no argument line, so Quake plays its demos until a key brings up
the menu, where a new game starts.

Latency: the network adds about a millisecond, and the PS/2 wire about 1 ms
a byte; a key press is one to three bytes.

## 9. The PS/2 devices' registers

Two more relay registers, after LINK:

| Address | Register | Bits |
|---|---|---|
| A0030014h | KEYBOARD | write: bits 7:0 pushed into the keyboard device's FIFO; read: its free entries (0-16) |
| A0030018h | MOUSE | the same for the mouse device |

The relay pushes a datagram's bytes while the read says there is room, and
drops the rest.

## 10. The mouse

A PS/2 mouse uses the same wire as the keyboard. It sends **3-byte packets**
instead of scan codes:
1. the buttons (bit 0 left, 1 right, 2 middle), bit 3 always set, the
   movements' sign bits (4 X, 5 Y) and overflow bits;
2. X movement;
3. Y movement, up positive.

- **A second `kbc.sv`**, unchanged, is the mouse's port, as the 8042 has a
  second (aux) port: at I/O **180h-19Fh**, HIC **line 7**. HSoC has no mouse
  port, so this is an extension to its chipset, as the NIC is.
- **A second `ps2_device`**, with MOUSE set: FA AA 00 after a reset (00h is
  a standard mouse's ID), FA 00 for F2 (identify). It forwards the relay's
  bytes only after F4h (enable data reporting), as a real mouse sends
  packets only then; F5h stops them.
- **The viewer** asks the browser for pointer lock on a click, so the mouse
  moves Quake's view instead of the cursor (Esc frees it). Once a frame it
  sends the summed `movementX` and `movementY` and the buttons as one PS/2
  packet (port 29051, "HMOU"). Browser Y grows downward and PS/2 Y upward,
  so it negates Y.
- **Quake's driver** sends F4h in `IN_Init` and takes its FAh before the
  interrupts are on, so no packet starts with it. `IN_Commands` gathers
  whole packets (a first byte has bit 3 set: a stray byte is skipped until
  one does), turns button changes into `K_MOUSE1-3` events and sums the
  movement, which `IN_Move` turns into the view's yaw and pitch, as id's
  in_dos.c does. Mouse look is on from the start.

## 11. USB keyboard and mouse plugged into the board (planned)

The ZCU104's USB port belongs to the processing system (its USB controller
and PHY), not to the fabric. So a keyboard or mouse plugged in there is seen
only by the ARM, and **the ARM becomes the USB-to-PS/2 converter**:

- USB keyboards and mice send short **HID boot protocol reports**:
  - a keyboard sends 8 bytes: the modifiers, then up to six keys held;
  - a mouse sends the buttons, dx and dy.
- The ARM turns each report into PS/2 bytes and writes them into the same
  fabric keyboard and mouse:
  - for the keyboard, a key that appears in the report is a make code, and
    one that leaves it is a break code;
  - for the mouse, a report becomes a 3-byte packet.

**Nothing on the core's side changes.** The controllers, the interrupts and
Quake's drivers stay as they are; only the source of the bytes moves from
the network to USB. The cost is a USB host stack on the ARM. A bare-metal
driver for keyboards and mice only is a sizeable piece of work. The usual
route is Linux on the A53, whose USB host and input drivers exist; a small
program there reads `/dev/input` events and writes the PS/2 bytes through
the host window, as the relay does.

## 12. When it goes wrong

| What you see | Look at |
|---|---|
| Status stage stays 1 | The GEM didn't come up: GEM3's clock or reset (psu_init) |
| PHY identifier FFFFFFFFh or 0 | MDIO: the PHY's address (12 on the ZCU104) or MDC's divisor |
| Link down with a cable | Auto-negotiation; the laptop port's own link light; try mode 2 to force it |
| Sent rises, the laptop sees nothing | The laptop's firewall (allow UDP 29050); the adapter's 169.254 address (`ipconfig`); `Get-NetAdapterStatistics` (its broadcasts should climb by about 1,600 a second); the viewer's own two-second line |
| The viewer can't bind its port (WinError 10013) | Another program holds it: `netstat -ano -p udp \| findstr :29050` |
| Datagrams arrive, no frame whole | Pieces lost, or each piece many times over (the GEM resending: the relay's two descriptors) |
| Sent stays 0 while Quake runs | The core never sends: STATUS.2 (the link, as the core sees it), or the wrong build (not `quake_stream`) |
| Dropped rises in loopback | The core's receive ring full: it should give frames back each frame |
| Frames arrive torn | The viewer only shows whole frames; a missing piece drops that frame (UDP has no resend) |
