# First light on the ZCU104

The core runs its random test programs on the board, each checked against the
model's end (step4_plan.md, first light; the book's chapter 19.6). The board
is driven over its USB JTAG through Vivado's JTAG-to-AXI master: no software on
the ARM side is needed.

## Once: the board and the JTAG cable

1. Set the board's boot mode to JTAG (SW6: all four switches ON, as the ZCU104
   user guide's table gives for JTAG boot), plug in the power and the micro-USB
   cable to J164 (JTAG and the UARTs), and switch it on (SW1).
2. The JTAG cable reaches WSL in one of two ways:
   - **Vivado Lab Edition on Windows** (a free, small install): run its
     `hw_server` on Windows; WSL's Vivado connects to it over TCP. With WSL's
     mirrored networking the URL is `localhost:3121`; otherwise the Windows
     host's address as WSL sees it (`ip route | awk '/default/ {print $3}'`),
     port 3121, with the Windows firewall letting it through.
   - **usbipd-win**: attach the board's FTDI device to WSL
     (`usbipd bind`, then `usbipd attach --wsl`), and run `hw_server` in WSL
     (Vivado's `bin/hw_server`); the URL is then `localhost:3121`. The cable
     drivers must be installed in WSL (Vivado's `install_drivers`).

## Each time

```sh
tools/first_light.sh build/vivado/first_light          # the bitstream (about an hour; one heavy job)
python3 tools/first_light.py prepare build/first_light/board 20   # programs and the model's ends
vivado -mode batch -source tools/first_light.tcl \
  -tclargs localhost:3121 build/vivado/first_light/first_light.bit build/first_light/board/runs.list
python3 tools/first_light.py compare build/first_light/board      # a line a program
```

The LEDs: GPIO_LED_0 lit while the core runs, GPIO_LED_1 a heartbeat (the
core's clock is alive), GPIO_LED_2 the clock locked. A program that doesn't
end in about two seconds is stopped and reported.

## Quake on the board (M7b)

The core on the Quake board (rtl/bringup/quake_board.sv): Quake's memory in the processing system's DDR4,
loaded over JTAG by xsdb (no software on the ARM side), the screen read back at a chosen frame.

```sh
tools/quake_board.sh build/vivado/quake_board                     # the bitstream and psu_init.tcl (one heavy job)
make quake_files                                                  # build/quake: quake.bin, args.txt, id1/pak0.pak
~/Xilinx/2026.1/Vivado/bin/xsdb tools/quake_board.tcl tcp:localhost:3121 build/vivado/quake_board build/quake 70 \
  build/quake_board/board                                         # run to frame 70, its screen saved
python3 tools/quake_board.py build/quake_board/board              # the console, and screen.png
```

Each frame's clocks print as Quake runs.

**Live, on the laptop's screen:** give FRAME as `live` and run the viewer beside it, then open
http://localhost:8320/ in a Windows browser. The core stops at each frame while xsdb reads its screen over
JTAG, so the picture comes at JTAG's pace (a frame is 64 KB; expect a few a second at best), while each frame's
clocks are still its own:

```sh
python3 tools/quake_view.py build/quake_board/live &
~/Xilinx/2026.1/Vivado/bin/xsdb tools/quake_board.tcl tcp:localhost:3121 build/vivado/quake_board build/quake live \
  build/quake_board/live
```

**Real seconds and fps from Quake itself:** `make quake_real_time` builds Quake timed by the board's HIT
(1 MHz) into build/quake_real_time; give that as QUAKE_DIR, and timedemo's closing line prints the real rate. The default binary keeps 1/72 s a frame (D12's,
byte for byte): its rate on the board is 150 MHz over its clocks a frame. In simulation the same board runs with a C++ DDR4 of a chosen latency
(`make quake_board_sim QUAKE_BOARD_FRAME=70 QUAKE_DDR_LATENCY=30`), its screen compared with tb/quake's.

The first build (2026-12-15, Vivado 2026.1, 4 threads, synthesis on one: about 6.3 GB at its peak) met 150 MHz
with 0.184 ns to spare: 144,250 LUTs (62.6%), 87 block RAM tiles, 1 UltraRAM. Not yet run: the board arrives
about 2026-12-16. The second (2026-12-16), with the HIT, the HIC and the 16 KB data cache, met 150 MHz
with 0.047 ns to spare: 146,369 LUTs (63.5%). It is kept in build/vivado/quake_board_m7b (its quake_top.bit
and psu_init.tcl: give that directory as WORK) for the board's first day, whatever later builds do; the L2
(M7c) comes in a later build.
