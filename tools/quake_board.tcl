# quake_board.tcl: Quake on the ZCU104 (step4_plan.md M7b), driven by xsdb over the board's JTAG: the bitstream
# (tools/quake_board.sh's), the processing system started (its psu_init: DDR4 up, the PL's ports open), Quake,
# its argument line and its pak loaded into DDR4 where the Quake board's memory starts (DDR_BASE), the core run
# to FRAME, and that frame's screen, the palette and the console saved in OUT_DIR (tools/quake_board.py makes
# them a picture). Each frame's clocks are printed as the board counts them. FRAME "live": the core stopped at
# each next frame in turn and its screen saved, until Quake halts (tools/quake_view.py shows it in a browser;
# the board's clocks stop while it waits, so each frame's count stays its own). With RELAY, the network's relay
# (tools/relay: relay.bin) runs on the first A53 from the OCM before the core starts, its mode word MODE (bit 0
# the GEM's loopback, bit 1 the link reported up), and its status is printed at the end.
#
# usage: xsdb tools/quake_board.tcl URL WORK QUAKE_DIR FRAME OUT_DIR [RELAY [MODE]]
#   URL        the hw_server (e.g. tcp:localhost:3121)
#   WORK       tools/quake_board.sh's directory (quake_top.bit, psu_init.tcl)
#   QUAKE_DIR  build/quake (quake.bin, args.txt, id1/pak0.pak; or build/quake_real_time's binary in its place)
#   FRAME      the frame to stop at and save, 0 for none (Quake runs to its end, or on until stopped), or live
#   OUT_DIR    where the screen, the palette and the console go
#   RELAY      build/relay/relay.bin (tools/relay/build.sh's), or none
#   MODE       the relay's mode word (default 0)
lassign $argv url work quake frame out relay mode
set ddr_base 0x10000000
set board 0xA0000000
set control [expr {$board + 0x18000}]

# the relay's status block (relay.c's): its stage, the PHY's identifier, the link, frames sent, received, dropped,
# and the laptop's key and mouse datagrams
proc relay_report {at} {
  lassign [mrd -value $at 7] stage phy link sent received dropped inputs
  format "stage %d, PHY %08X, link %s at %s Mb/s, %d sent, %d received, %d dropped, %d key or mouse datagrams" \
    $stage $phy [expr {$link & 1 ? "up" : "down"}] [lindex {10 100 1000 ?} [expr {$link >> 4 & 3}]] $sent $received \
    $dropped $inputs
}

connect -url $url
targets -set -nocase -filter {name =~ "*PSU*"}
rst -system
after 1000
fpga -file $work/quake_top.bit
targets -set -nocase -filter {name =~ "*PSU*"}
source $work/psu_init.tcl
psu_init
after 1000
psu_ps_pl_isolation_removal
psu_ps_pl_reset_config
targets -set -nocase -filter {name =~ "*A53*#0"}
rst -processor
memmap -addr $board -size 0x40000 -flags 3   ;# (the Quake board's map, which xsdb blocks until it is named)
dow -data $quake/quake.bin $ddr_base
dow -data $quake/args.txt [expr {$ddr_base + 0x013FF000}]
dow -data $quake/id1/pak0.pak [expr {$ddr_base + 0x01400000}]
# the relay: into the OCM, its mode word set, the first A53 (out of reset above) started at its first byte; then
# every access through the PS's own debug port, the board's map named there too (a running A53 reads nothing)
set relay_status 0xFFFEFF10
if {$relay ne ""} {
  dow -data $relay 0xFFFC0000
  mwr 0xFFFEFF00 [expr {$mode eq "" ? 0 : $mode}]
  rwr pc 0xFFFC0000
  con
  targets -set -nocase -filter {name =~ "*PSU*"}
  memmap -addr $board -size 0x40000 -flags 3
  after 500
  puts "relay: [relay_report $relay_status]"
}

# the screen and its palette into OUT_DIR, each file whole when it appears (written aside, then renamed)
proc save_screen {board out} {
  mrd -bin -file $out/palette.part [expr {$board + 0x10000}] 256
  mrd -bin -file $out/vram.part $board 16000
  file rename -force $out/palette.part $out/palette.bin
  file rename -force $out/vram.part $out/vram.bin
}
# runs the core until it pauses at the stop frame (true) or halts (false), printing each frame's clocks (and,
# with the relay, its status every 5 seconds)
proc run_to_stop {control} {
  global seen last relay relay_status
  set polls 0
  while {([mrd -value $control] & 2) == 0} {
    after 200
    if {$relay ne "" && [incr polls] % 25 == 0} { puts "relay: [relay_report $relay_status]" }
    set now [mrd -value [expr {$control + 8}]]
    if {$now != $seen} {
      set at [mrd -value [expr {$control + 0x1C}]]
      puts "frame $now: [expr {($at - $last) & 0xFFFFFFFF}] clocks"
      set seen $now
      set last $at
    }
    if {[mrd -value [expr {$control + 0x18}]] & 1} { puts "quake_board: the core halted"; return 0 }
  }
  return 1
}
set seen 0
set last 0
file mkdir $out
if {$frame eq "live"} {
  mwr [expr {$control + 4}] 1
  mwr $control 1
  while {[run_to_stop $control]} {
    save_screen $board $out
    mwr [expr {$control + 4}] [expr {[mrd -value [expr {$control + 8}]] + 1}]
    mwr $control 1   ;# (the pause ended: Quake goes on to the next frame)
  }
  exit
}
mwr [expr {$control + 4}] $frame
mwr $control 1
run_to_stop $control
save_screen $board $out
set characters [mrd -value [expr {$control + 0x14}]]
set count [expr {min($characters, 4096)}]
if {$count > 0} { mrd -bin -file $out/console.bin [expr {$board + 0x14000}] $count }
set f [open $out/console_count.txt w]; puts $f $characters; close $f
puts "quake_board: frame $frame, [mrd -value [expr {$control + 0xC}]] clocks, [mrd -value [expr {$control + 0x10}]] instructions"
if {$relay ne ""} { puts "relay: [relay_report $relay_status]" }
mwr $control 1   ;# (the pause ended: Quake goes on)
