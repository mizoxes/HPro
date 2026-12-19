# quake_board.tcl: Quake on the ZCU104 (step4_plan.md M7b), driven by xsdb over the board's JTAG: the bitstream
# (tools/quake_board.sh's), the processing system started (its psu_init: DDR4 up, the PL's ports open), Quake,
# its argument line and its pak loaded into DDR4 where the Quake board's memory starts (DDR_BASE), and the core
# run until it halts (Quake's end: its timedemo's, Sys_Quit, Sys_Error's), its console printed as it comes (a
# timedemo's rate among it); then the screen, the palette and the console are saved in OUT_DIR
# (tools/quake_board.py makes them a picture). With RELAY, the network's relay (tools/relay: relay.bin) runs on
# the first A53 from the OCM before the core starts, its mode word MODE (bit 0 the GEM's loopback, bit 1 the
# link reported up), and its status is printed every 5 seconds and at the end.
#
# usage: xsdb tools/quake_board.tcl URL WORK QUAKE_DIR OUT_DIR [RELAY [MODE]]
#   URL        the hw_server (e.g. tcp:localhost:3121)
#   WORK       tools/quake_board.sh's directory (quake_top.bit, psu_init.tcl)
#   QUAKE_DIR  quake.bin, args.txt and id1/pak0.pak (e.g. build/quake_real_time: timedemo demo1 in real time;
#              build/quake_play: played from the laptop)
#   OUT_DIR    where the screen, the palette and the console go
#   RELAY      build/relay/relay.bin (tools/relay/build.sh's), or none
#   MODE       the relay's mode word (default 0)
lassign $argv url work quake out relay mode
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
# the console's characters FROM to COUNT (the ring keeps the last 4096), as text
proc console_text {board from count} {
  set text ""
  for {set k [expr {max($from, $count - 4096)}]} {$k < $count} {incr k $n} {
    set at [expr {$k % 4096}]
    set n [expr {min($count - $k, 4096 - $at)}]
    foreach word [mrd -value [expr {$board + 0x14000 + 4 * $at}] $n] { append text [format %c [expr {$word & 0xFF}]] }
  }
  return $text
}

file mkdir $out
mwr $control 1
set printed 0
set polls 0
set halted 0
while {!$halted} {
  after 200
  set halted [expr {[mrd -value [expr {$control + 0x18}]] & 1}]
  set count [mrd -value [expr {$control + 0x14}]]
  puts -nonewline [console_text $board $printed $count]
  flush stdout
  set printed $count
  if {$relay ne "" && [incr polls] % 25 == 0} { puts "relay: [relay_report $relay_status]" }
}
save_screen $board $out
set count [expr {min($printed, 4096)}]
if {$count > 0} { mrd -bin -file $out/console.bin [expr {$board + 0x14000}] $count }
set f [open $out/console_count.txt w]; puts $f $printed; close $f
puts "quake_board: the core halted, [mrd -value [expr {$control + 0xC}]] clocks, [mrd -value [expr {$control + 0x10}]] instructions"
if {$relay ne ""} { puts "relay: [relay_report $relay_status]" }
