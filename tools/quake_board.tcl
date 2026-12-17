# quake_board.tcl: Quake on the ZCU104 (step4_plan.md M7b), driven by xsdb over the board's JTAG: the bitstream
# (tools/quake_board.sh's), the processing system started (its psu_init: DDR4 up, the PL's ports open), Quake,
# its argument line and its pak loaded into DDR4 where the Quake board's memory starts (DDR_BASE), the core run
# to FRAME, and that frame's screen, the palette and the console saved in OUT_DIR (tools/quake_board.py makes
# them a picture). Each frame's clocks are printed as the board counts them. FRAME "live": the core stopped at
# each next frame in turn and its screen saved, until Quake halts (tools/quake_view.py shows it in a browser;
# the board's clocks stop while it waits, so each frame's count stays its own).
#
# usage: xsdb tools/quake_board.tcl URL WORK QUAKE_DIR FRAME OUT_DIR
#   URL        the hw_server (e.g. tcp:localhost:3121)
#   WORK       tools/quake_board.sh's directory (quake_top.bit, psu_init.tcl)
#   QUAKE_DIR  build/quake (quake.bin, args.txt, id1/pak0.pak; or build/quake_real_time's binary in its place)
lassign $argv url work quake frame out
set ddr_base 0x10000000
set board 0xA0000000
set control [expr {$board + 0x18000}]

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
memmap -addr $board -size 0x20000 -flags 3   ;# (the Quake board's map, which xsdb blocks until it is named)
dow -data $quake/quake.bin $ddr_base
dow -data $quake/args.txt [expr {$ddr_base + 0x013FF000}]
dow -data $quake/id1/pak0.pak [expr {$ddr_base + 0x01400000}]

# the screen and its palette into OUT_DIR, each file whole when it appears (written aside, then renamed)
proc save_screen {board out} {
  mrd -bin -file $out/palette.part [expr {$board + 0x10000}] 256
  mrd -bin -file $out/vram.part $board 16000
  file rename -force $out/palette.part $out/palette.bin
  file rename -force $out/vram.part $out/vram.bin
}
# runs the core until it pauses at the stop frame (true) or halts (false), printing each frame's clocks
proc run_to_stop {control} {
  global seen last
  while {([mrd -value $control] & 2) == 0} {
    after 200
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
mwr $control 1   ;# (the pause ended: Quake goes on)
