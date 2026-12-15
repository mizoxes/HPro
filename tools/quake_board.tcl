# quake_board.tcl: Quake on the ZCU104 (step4_plan.md M7b), driven by xsdb over the board's JTAG: the bitstream
# (tools/quake_board.sh's), the processing system started (its psu_init: DDR4 up, the PL's ports open), Quake,
# its argument line and its pak loaded into DDR4 where the Quake board's memory starts (DDR_BASE), the core run
# to FRAME, and that frame's screen, the palette and the console saved in OUT_DIR (tools/quake_board.py makes
# them a picture). Each frame's clocks are printed as the board counts them.
#
# usage: xsdb tools/quake_board.tcl URL WORK QUAKE_DIR FRAME OUT_DIR
#   URL        the hw_server (e.g. tcp:localhost:3121)
#   WORK       tools/quake_board.sh's directory (quake_top.bit, psu_init.tcl)
#   QUAKE_DIR  build/quake (quake.bin, args.txt, id1/pak0.pak)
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
dow -data $quake/quake.bin $ddr_base
dow -data $quake/args.txt [expr {$ddr_base + 0x013FF000}]
dow -data $quake/id1/pak0.pak [expr {$ddr_base + 0x01400000}]

mwr [expr {$control + 4}] $frame
mwr $control 1
set seen 0
set last 0
while {([mrd -value $control] & 2) == 0} {
  after 200
  set now [mrd -value [expr {$control + 8}]]
  if {$now != $seen} {
    set at [mrd -value [expr {$control + 0x1C}]]
    puts "frame $now: [expr {($at - $last) & 0xFFFFFFFF}] clocks"
    set seen $now
    set last $at
  }
  if {[mrd -value [expr {$control + 0x18}]] & 1} { puts "quake_board: the core halted"; break }
}
file mkdir $out
mrd -bin -file $out/vram.bin $board 16000
mrd -bin -file $out/palette.bin [expr {$board + 0x10000}] 256
set characters [mrd -value [expr {$control + 0x14}]]
set count [expr {min($characters, 4096)}]
if {$count > 0} { mrd -bin -file $out/console.bin [expr {$board + 0x14000}] $count }
set f [open $out/console_count.txt w]; puts $f $characters; close $f
puts "quake_board: frame $frame, [mrd -value [expr {$control + 0xC}]] clocks, [mrd -value [expr {$control + 0x10}]] instructions"
mwr $control 1   ;# (the pause ended: Quake goes on)
