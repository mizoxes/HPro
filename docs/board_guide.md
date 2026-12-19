# The ZCU104: how HPro gets onto the board and how we talk to it

A walk-through, from a cold board to Quake's frames on your screen: what is on the
chip, how a bitstream is built, how it and the programs are loaded, and every way
the computer and the running core talk. The commands are the ones we run; the
files named are the ones that do the work.

## 1. The chip: two halves

The ZCU104 carries one Zynq UltraScale+ (XCZU7EV), which is two machines on one
die:

- **The processing system (PS)**: hard silicon. Four ARM Cortex-A53 cores, two
  Cortex-R5s, a DDR4 controller with the board's 2 GB, 256 KB of on-chip memory
  (OCM), and peripherals: Ethernet (GEM0-3), USB, UARTs, SD, and the AMS (its
  temperature and voltage monitors). Nothing a bitstream does can change it.
- **The programmable logic (PL)**: the FPGA fabric (230K LUTs, block RAM,
  UltraRAM, DSPs). Our design lives here: the HPro core, its board (bus,
  memory path, L2, VRAM, the interrupt controller and timer), as
  rtl/bringup/quake_top.sv instantiates them.

The two halves meet at AXI ports, which the block design opens:

| port | direction | what we use it for |
|---|---|---|
| S_AXI_HP0_FPD (128 bits) | PL → PS | the core's memory: every line its L2 reads, every dword it writes, goes into DDR4 here |
| M_AXI_HPM0_FPD (32 bits) | PS → PL | the host window at A0000000h: the computer (and later the ARM) reads and writes the board's control block, VRAM, palette and console |

Everything is volatile: a power cycle clears the bitstream, the PS's setup and
every program, and the board starts as it left the factory. Nothing we do
writes its flash or its eFuses.

## 2. Once: the board and the cable

1. **Boot mode JTAG**: SW6, all four switches ON. The board then waits for us
   instead of booting from its SD card or flash.
2. **Cables**: the 12 V power, and the micro-USB to J164. That one USB cable is
   the JTAG (an FTDI chip on the board) and the UARTs.
3. **Power on** with SW1.
4. **JTAG into WSL.** The tools run in WSL, the USB device is Windows's. Either
   - attach it to WSL with usbipd-win (in Windows: `usbipd bind --busid X`,
     then `usbipd attach --wsl --busid X`), install Vivado's cable drivers in
     WSL once, and run `~/Xilinx/2026.1/Vivado/bin/hw_server -d` in WSL: the URL
     is `tcp:localhost:3121`. This is what we use.
   - or run Vivado Lab Edition's `hw_server` on Windows and point at it over
     TCP.

`hw_server` is the program that owns the cable; every tool (Vivado, xsdb)
connects to it as a client. Check it is up with `pgrep -af hw_server`.

Two environment variables our Vivado and xsdb need on this WSL (an old locale
and libraries Vivado 2026.1 expects):

```sh
export LOCPATH=$HOME/.local/share/locale-hpro LD_LIBRARY_PATH=$HOME/.local/lib/vivado-compat
```

## 3. Building a bitstream

```sh
tools/quake_board.sh build/vivado/quake_board
```

One Vivado process, in batch mode and in memory (no project directory: a
project's runs would start a second Vivado, and two don't fit in 16 GB). What
the script's generated Tcl does, in order:

1. **The block design `ps`**: the Zynq PS alone, configured from AMD's ZCU104
   preset (`apply_board_preset`: its DDR4 timing, its MIO pins, its clocks),
   with S_AXI_HP0_FPD (128 bits) and M_AXI_HPM0_FPD (32 bits) turned on and
   made external, both clocked by our core's clock. The host window is placed
   at A0000000h, 256 KB.
2. **Synthesis** of the block design's wrapper with every RTL file
   (rtl/core/*.sv, the board's, the chipset's HIC and HIT), top quake_top, the
   pins from rtl/bringup/zcu104.xdc (the 300 MHz clock, three LEDs). On one
   thread: synthesis's parallel parts each take gigabytes.
3. **Placement and routing** on 4 threads with the strongest directives
   (opt Explore, place ExtraTimingOpt, phys_opt and route AggressiveExplore).
4. **Reports and outputs**: quake_top.timing (the worst slack: it must be
   positive), quake_top.util (LUTs, RAMs, DSPs), quake_top.bit, and the
   hardware platform quake_top.xsa, from which `psu_init.tcl` is unzipped.

It takes about an hour, peaks near 7 GB, and is our "one heavy job": nothing
else heavy runs beside it. The clock is set by QUAKE_BOARD_DIVIDE: the MMCM's
VCO runs at 1200 MHz and is divided by 8 for 150 MHz (6 would be 200 MHz).

**psu_init.tcl** is the important by-product: the register writes that bring
the PS up the way the block design configured it. They set the PLLs and
clocks, the MIO pin functions, and above all the DDR4 controller and its PHY
training. Without it the DDR4 is dead and the core has no memory.

## 4. Deploying: what tools/quake_board.tcl does

```sh
~/Xilinx/2026.1/Vivado/bin/xsdb tools/quake_board.tcl tcp:localhost:3121 \
    build/vivado/quake_board_dc build/quake_real_time build/quake_board/board
```

**xsdb** is AMD's scriptable debugger (Tcl). It talks through hw_server to the
chip's debug access port (DAP), which can reach any address in the PS's memory
map, halt and start processors, and program the PL. The script, step by step:

1. `connect -url tcp:localhost:3121`, then `targets -set -filter {name =~
   "*PSU*"}`: the whole PS as the target (not one CPU).
2. `rst -system`: a system reset, so every run starts from the same state. This
   is what lights a red LED for a moment; it is harmless.
3. `fpga -file quake_top.bit`: programs the PL (about 12 s over JTAG). The LEDs
   come up: LED2 lit means the MMCM locked, LED1 blinks (a heartbeat: the core's
   clock is alive).
4. `source psu_init.tcl; psu_init`: the PS comes up as configured, DDR4
   included.
5. `psu_ps_pl_isolation_removal; psu_ps_pl_reset_config`: opens the gates
   between the PS and the PL (they start isolated) and releases the PL's
   resets. Before this, AXI traffic between the halves goes nowhere.
6. `targets` A53 #0, `rst -processor`: the ARM core is held. Nothing runs on
   the ARM: xsdb itself does the PS's part.
7. `memmap -addr 0xA0000000 -size 0x20000 -flags 3`: tells xsdb the host
   window is readable and writable memory. Without it, xsdb refuses to touch
   addresses it doesn't know.
8. `dow -data`: loads files straight into DDR4 over JTAG. The core's address 0
   is DDR4's 10000000h (the board adds DDR_BASE to every address the core puts
   out), so:

   | file | DDR4 | the core's address |
   |---|---|---|
   | quake.bin | 10000000h | 0 (where the core starts, out of reset in flat 32-bit protected mode, as HSoC's) |
   | args.txt (the command line, NUL-terminated) | 113FF000h | 013FF000h |
   | id1/pak0.pak | 11400000h | 01400000h |

   A detail that cost a run: args.txt must end in a NUL, not a newline, or Quake
   reads past its arguments (printf 'quake +timedemo demo1\0').
9. **Start**: `mwr` 1 into the control word (18000h): the core leaves reset
   and runs.
10. **Watch**: every 200 ms the script prints the console's new characters
    (the ring at 14000h, its count at 18014h), so a timedemo's rate appears as
    Quake prints it, until the core halts (18018h): Quake halts at its end (a
    timedemo's, Sys_Quit, Sys_Error's).
11. **Read**: `mrd -bin` copies VRAM (64 KB), the palette (1 KB) and the
    console ring to files, plus the clock and instruction counts.

Then `python3 tools/quake_board.py build/quake_board/board` turns vram.bin and
palette.bin into screen.png and prints the console.

### The host window (M_AXI_HPM0_FPD, A0000000h + offset)

| offset | what |
|---|---|
| 00000-0FFFF | VRAM, 320x200 bytes (read in the clocks the core leaves the display controller free) |
| 10000-103FF | the palette, 256 words of 00RRGGBBh |
| 14000-17FFF | the console ring, a character a word |
| 18000 | control: bit 0 run (set: the core starts, counts cleared; clear: reset) |
| 1800C | clocks since the start |
| 18010 | instructions retired |
| 18014 | console characters written |
| 18018 | bit 0: the core halted |

The board keeps no frame count: Quake's rate is its own, timedemo's (section
5); the testbenches count frames by Quake's OUT B4h, which the board ignores.

### How the core talks back

The core has no idea a computer is watching; it talks to its board through
the i486 bus, as on a PC:

- **Memory** (most addresses): a read misses its L1 and goes to the board's L2
  (1 MB in UltraRAM), which goes to DDR4 on a miss; a write goes to DDR4 (and
  the L2). KEN# tells the core which reads it may cache.
- **VRAM** (E0000000h-E000FFFFh): block RAM in the fabric, uncached, so every
  pixel write reaches it.
- **I/O ports**: HSoC's interrupt controller (20h-3Fh) and interval timer
  (40h-7Fh, a 1 MHz reference); OUT B0h a console character, OUT 144h and
  148h the palette (OUT B4h, the testbenches' frame count, ignored).

The host sees the effects in the window above.

## 5. Timing real seconds: the HIT

Quake's default binary (D12's, byte for byte) advances 1/72 s a frame whatever
the clock, so its fps is computed as 150 MHz / clocks a frame. `make
quake_real_time` (C renderer) and `make quake_asm_real_time` (id's assembly
renderer) build Quake reading time from the board's HIT, so timedemo's last
line is the real rate. Give their build directory as the QUAKE_DIR: demo1's
969 frames ran at 34.0 fps (C) and 45.4 fps
(assembly) at 150 MHz.

## 6. Live, and the temperature

- **Live**: the relay streams the display to a laptop (section 7).
- **Temperature**: the AMS's sensors, read with xsdb, change nothing:

  ```tcl
  connect -url tcp:localhost:3121
  targets -set -filter {name =~ "*PSU*"}
  set code [expr {[mrd -value 0xFFA50C00] & 0xFFFF}]          ;# the PL's (0xFFA50800: the PS's)
  puts [expr {$code * 509.3140064 / 65536 - 280.2308787}]     ;# degrees C
  ```

## 7. The network: the core's own Ethernet

(docs/arm_bridge.md has the whole design in detail: the NIC's registers and
rings, the relay step by step, the packets, and the keyboard and mouse
paths.)

The core has a network controller of its own (rtl/chipset/nic.sv), and the
ARM finally has a job: it relays frames between that controller and the
board's real Ethernet.

```
 core --(I/O 160h, packet memory F0000000h)--> NIC (fabric) <--(host window 20000h-3FFFFh)-- A53: relay.c --> GEM3 --> PHY --> RJ45
```

- **The NIC** is a shared-memory controller, as the WD8003 was: 64 KB of
  packet memory the core writes frames into (16 transmit slots of 2 KB) and
  reads frames from (16 receive slots), and two rings of slot positions in its
  registers (I/O 160h-17Fh; HIC line 6 for "a frame arrived" or "a frame
  went"). The memory is uncached, as the VRAM, so the core's writes reach it.
- **The relay** (tools/relay/relay.c) is a bare-metal program on the first
  A53, in the PS's on-chip memory (OCM). It starts GEM3, the PS's Ethernet
  controller, and the TI DP83867 PHY over MDIO. Then it loops: a frame in the
  NIC's transmit ring goes into the GEM's transmit descriptor and out; a frame
  the GEM receives goes into the NIC's receive ring. It sees the NIC through
  the same host window xsdb uses (A0020000h-A003FFFFh). The ARM runs with its
  MMU and caches off: every access goes straight to the device.
- **Built without a linker**: `tools/relay/build.sh build/relay` compiles the
  one C file with clang for the A53 (`-mcmodel=tiny`, every symbol in one
  section, so the assembler resolves every reference) and takes the object's
  code as the image, relay.bin. xsdb puts it at FFFC0000h, sets its mode word,
  points the A53's PC there and lets it go.
- **The display stream**: the relay also sends the screen 60 times a second,
  as a monitor refreshes, whatever the core is doing: the display
  controller's palette and its 320x200 pixels, read through the host window,
  as 45 UDP broadcasts to port 29050 (each 1456 bytes and a 16-byte header:
  "HPRO", the picture, the offset, the size). And it takes the laptop's keys
  and mouse from port 29051 to the board's PS/2 devices. Quake has no network
  code. Its frame rate is its console's: `timedemo demo1`.

### Running it

1. A network cable from the ZCU104's RJ45 to your computer's Ethernet port
   (a USB Ethernet adapter will do). No IP set-up is needed: the frames are
   broadcasts, and Windows gives the port a 169.254.x.x address by itself.
2. On that computer, run the viewer, with Windows's own Python, and allow it
   through the firewall when Windows asks:

   ```
   python tools\quake_stream.py --add-user NAME     (once a person: asks for the password)
   python tools\quake_stream.py
   ```

   then open http://localhost:8321/ and sign in. To let others watch, add
   them with `--add-user` and run it with `--bind 0.0.0.0`: everyone signed
   in sees the frames, and the first to press **Take control** plays (the
   others see who has it) until they release it, close the page, or go
   silent for 15 seconds. The page is plain HTTP: past a network you trust,
   put it behind a tunnel that gives HTTPS.
3. In WSL, the bitstream, the relay, and the playable Quake (the demos until
   a key brings the menu):

   ```sh
   tools/quake_board.sh build/vivado/quake_board_dc   # (an hour)
   tools/relay/build.sh build/relay
   make quake_play
   ~/Xilinx/2026.1/Vivado/bin/xsdb tools/quake_board.tcl tcp:localhost:3121 build/vivado/quake_board_dc \
       build/quake_play build/quake_board/play build/relay/relay.bin
   ```

   The script prints the relay's state after it starts and at the end: its
   stage (3: running), the PHY's identifier (2000A231 is the DP83867), the
   link and its speed, and the frames sent, received and dropped.

In simulation, `make board_nic` runs tests/board/nic.S on the board's bench,
the bench playing the relay. The core sends three frames through the NIC, the
bench sends each one back with its bytes inverted, and the core checks the
echoes, taking each one by the NIC's interrupt.

The relay's mode word is the last argument. 1 turns on the GEM's local
loopback, so its frames come straight back without the PHY, and reports the
link up: the board checks itself with no cable (the frames sent and received
should count alike). 2 reports the link up whatever the PHY says.

## 8. First light: the other bitstream

Before Quake, the core ran its random test programs on the board
(tools/first_light.sh, .tcl, .py; docs/notes/first_light.md). That design has
no PS at all: Vivado's JTAG-to-AXI IP is a master inside the fabric, and
Vivado (not xsdb) drives it, loading a program into block RAM, starting the
core and reading its registers and memory back to compare with the model's.

## 9. When it goes wrong

- **The core hangs on the board but not in simulation**: suspect what
  synthesis did, not the RTL's meaning. Simulate Vivado's netlist of one
  module at a time in Verilator against the RTL (docs/notes/board_hang.md:
  how the first hang, a signed index cast, was found).
- **The bitstream doesn't fit or misses timing**: quake_top.util and
  quake_top.timing. An array of structs became flops instead of RAM once
  (340K LUTs): RAM words are plain vectors.
- **xsdb says it can't access an address**: `memmap` it first.
- **The board stops answering**: `rst -system` and run again; a power cycle
  clears everything else.
- **WSL died overnight** (exit 137 around 05:30-06:00): Windows Update
  rebooted the host; usbipd must attach the board again.
