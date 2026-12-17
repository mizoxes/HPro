# first_light.tcl: the first light's host on the board (step4_plan.md; rtl/bringup/test_board.sv's map),
# through Vivado's hardware manager and the JTAG-to-AXI master: programs the FPGA, checks the bursts' word order
# against a pattern written and read back, then runs each program of LIST and dumps what it left, for
# tools/first_light.py to compare with the model's.
# usage: vivado -mode batch -source tools/first_light.tcl -tclargs URL BITSTREAM LIST
#   URL        the hw_server's (e.g. localhost:3121: Vivado Lab's hw_server on the Windows side)
#   LIST       a line a run: MEMORY.hex PORTS.hex END CACHED OUT_DIRECTORY (the .hex files a word a line,
#              lowest first; END the end's address in hex; CACHED 0 or 1)
#   writes in each OUT_DIRECTORY: memory.hex, ports.hex (as read back) and state.txt (status, clocks,
#   instructions, flags, eax ... edi)
lassign $argv url bitstream list
open_hw_manager
connect_hw_server -url $url
open_hw_target
set device [lindex [get_hw_devices xczu7*] 0]
current_hw_device $device
set_property PROGRAM.FILE $bitstream $device
if {[file exists [file rootname $bitstream].ltx]} { set_property PROBES.FILE [file rootname $bitstream].ltx $device }
program_hw_devices $device
refresh_hw_device $device
set axi [lindex [get_hw_axis] 0]
reset_hw_axi $axi

# a burst's words as -data takes them and DATA gives them: the last beat's first (checked below)
set reversed 1
proc to_data {words} {
  global reversed
  set hex {}
  foreach w $words { lappend hex [format %08X $w] }
  if {$reversed} { set hex [lreverse $hex] }
  return [join $hex ""]
}
proc from_data {data count} {
  global reversed
  set words {}
  for {set k 0} {$k < $count} {incr k} { lappend words [scan [string range $data [expr {8 * $k}] [expr {8 * $k + 7}]] %x] }
  if {$reversed} { set words [lreverse $words] }
  return $words
}
proc write_burst {address words} {
  global axi
  set n [llength $words]
  delete_hw_axi_txn -quiet [get_hw_axi_txns -quiet w]
  create_hw_axi_txn w $axi -type write -address [format %08X $address] -len $n -data [to_data $words]
  run_hw_axi -quiet [get_hw_axi_txns w]
}
proc read_burst {address n} {
  global axi
  delete_hw_axi_txn -quiet [get_hw_axi_txns -quiet r]
  create_hw_axi_txn r $axi -type read -address [format %08X $address] -len $n
  run_hw_axi -quiet [get_hw_axi_txns r]
  return [from_data [get_property DATA [get_hw_axi_txns r]] $n]
}
proc write_words {address words} {
  for {set at 0} {$at < [llength $words]} {incr at 256} {
    write_burst [expr {$address + 4 * $at}] [lrange $words $at [expr {$at + 255}]]
  }
}
proc read_words {address count} {
  set words {}
  for {set at 0} {$at < $count} {incr at 256} {
    lappend words {*}[read_burst [expr {$address + 4 * $at}] [expr {min(256, $count - $at)}]]
  }
  return $words
}
proc read_word {address} { return [lindex [read_burst $address 1] 0] }
proc write_word {address w} { write_burst $address [list $w] }
proc load_hex {path} {
  set f [open $path]; set words {}
  foreach line [split [read $f] "\n"] { if {$line ne ""} { lappend words [scan $line %x] } }
  close $f; return $words
}
proc save_hex {path words} {
  set f [open $path w]; foreach w $words { puts $f [format %08X $w] }; close $f
}

# the order: a pattern into memory, read back as each order would give it
set pattern {}
for {set k 0} {$k < 16} {incr k} { lappend pattern [expr {(0x11110000 * ($k + 1) + $k) & 0xFFFFFFFF}] }
write_burst 0 $pattern
if {[read_burst 0 16] ne $pattern} {
  set reversed 0
  write_burst 0 $pattern
  if {[read_burst 0 16] ne $pattern} { puts "first_light: memory doesn't read back what was written"; exit 1 }
}
puts "first_light: bursts read back (reversed $reversed)"

set lines [split [read [set f [open $list]]] "\n"]; close $f
foreach line $lines {
  if {$line eq ""} continue
  lassign $line memory ports end cached out
  write_words 0x00000 [load_hex $memory]
  write_words 0x40000 [load_hex $ports]
  write_word 0x50004 [scan $end %x]
  write_word 0x50000 [expr {$cached ? 3 : 1}]
  set waited 0
  while {[read_word 0x50000] & 1} {
    if {[incr waited] > 2000} { write_word 0x50000 0; puts "first_light: $out: no end (stopped)"; break }
  }
  file mkdir $out
  set s [open $out/state.txt w]
  puts $s [format "status %X\nclocks %u\ninstructions %u\nflags %02X" [read_word 0x50008] [read_word 0x5000C] \
                                                                       [read_word 0x50010] [read_word 0x50014]]
  foreach name {eax ecx edx ebx esp ebp esi edi} index {0 1 2 3 4 5 6 7} {
    puts $s [format "%s %08X" $name [read_word [expr {0x50020 + 4 * $index}]]]
  }
  close $s
  save_hex $out/ports.hex [read_words 0x40000 16384]
  if {!$cached} { save_hex $out/memory.hex [read_words 0x00000 65536] }
  puts "first_light: $out read back"
}
exit 0
