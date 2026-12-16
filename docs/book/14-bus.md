# 14. The bus

HPro sits on HSoC's i486 bus, pin for pin (D6), through HSoC's bus interface
(`biu.sv`), brought over unchanged. Keeping the bus means keeping HSoC's
board and chipset, and an interface already verified against its model of
the bus.

## 14.1 Three requesters, one cycle at a time

- **the write buffer's head**: a single write cycle;
- **the data read**: a missed load's dword, or a line fill when KEN# says the
  read is cacheable, or a head access's dwords, I/O cycles and locked reads;
- **fetch's code read**: always 16 bytes, installed in the code cache when
  KEN# allows.

Each request is held in flops. The cycle starts the clock after the request
is seen, so every pin comes from a flop. A cycle's last edge starts the next
one directly: a write takes two clocks, the bus's least. Reads never pass
writes.

## 14.2 The protocol

The i486 data book's chapter 7:
- **T1**: ADS# with the address, BE#, M/IO#, D/C# and W/R#. KEN# is sampled
  at each edge before the first transfer.
- **T2**: repeated until RDY# or BRDY#. BLAST# is low on a cycle's last
  transfer. With BRDY# and BLAST# high, the next dword follows in the burst
  order (first xor 4, xor 8, xor 12). RDY# ends the cycle, and a line still
  short of dwords continues with a new cycle at the next one.
- **A line is installed** when KEN# was active before its first transfer and
  before its last.
- **LOCK#** from the locked read's first clock until RDY# of the unlocking
  write. Meanwhile only writes and the locked read's own cycles start.
- **BOFF#** abandons the cycle under way:
  - a write starts again as the write buffer's head;
  - a read or an I/O cycle is dropped, and its requester asks again (behind
    the write buffer, so no younger store passes it);
  - a data line's fill is dropped.
- HOLD/HLDA, AHOLD and EADS# (snoops), the special cycles and INTA are in the
  interface, used from M6.

## 14.3 Self-modifying code's hook

A store written by the data cache (S1) also tells the bus interface
(`store_go`). A code read under way for that line, or the last code line it
keeps for an uncacheable fetch, is neither delivered nor installed
(chapter 16).

## 14.4 The board

On HSoC's board, the bus reaches its chipset: the memory controller, the
interrupt controller, the timer, the display controller, the SD card and the
keyboard controller. Programs print through a debug window of I/O ports. On
the ZCU104 (M7), memory will be the processing system's DDR4 behind its AXI
ports, and the ARM cores take the roles of disk and keyboard host (chapter 21).
In the testbench, `tb/core/bus_slave.h` serves the bus from a copy of memory.
It is cut from HSoC's, with waits, RDY# or BRDY#, KEN# and BOFF# chosen by
each run's seed.
