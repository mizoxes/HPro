# vivado_registers.tcl: blocks' failing endpoints in a routed design, by the
# register they end in (its bits together): how many, the slowest path's delay
# and logic levels, and the register that path starts from. A block's work list,
# beside vivado_blocks.tcl's ranking of the blocks (step4_plan.md, 2026-12-14).
# Each block's list is written to PREFIX.BLOCK ('/' made '.').
#
# usage: vivado -mode batch -source tools/vivado_registers.tcl -tclargs ROUTED.dcp PERIOD_NS PREFIX BLOCK...
#   (with vivado.sh's LOCPATH and LD_LIBRARY_PATH, and its memory cap); a BLOCK a hierarchical
#   name, as u_x87_port/u_transcendental
set argv [lassign $argv checkpoint period prefix]
open_checkpoint $checkpoint
# a register's name without its bit index and its replica suffix
proc register_of {pin} {
  set name [get_property NAME [get_cells -of_objects $pin]]
  regsub -all {\[[0-9]+\]} $name "" name
  regsub {_rep(__[0-9]+)?$} $name "" name
  return $name
}
foreach block $argv {
  array unset count
  array unset worst
  array unset levels
  array unset from
  set paths [get_timing_paths -setup -max_paths 200000 -nworst 1 -slack_lesser_than 0 \
               -to [get_pins -of_objects [get_cells -hierarchical -filter "NAME =~ $block/*"] -filter {IS_LEAF}]]
  foreach path $paths {
    set register [register_of [get_property ENDPOINT_PIN $path]]
    set delay [expr {$period - [get_property SLACK $path]}]
    if {![info exists count($register)]} { set count($register) 0; set worst($register) 0.0 }
    incr count($register)
    if {$delay > $worst($register)} {
      set worst($register) $delay
      set levels($register) [get_property LOGIC_LEVELS $path]
      set from($register) [register_of [get_property STARTPOINT_PIN $path]]
    }
  }
  set rows {}
  foreach register [array names count] {
    lappend rows [list $worst($register) $count($register) $levels($register) $register $from($register)]
  }
  set file [open $prefix.[string map {/ .} $block] w]
  puts $file [format "%8s %6s %6s  %s" worst bits levels "register <- from"]
  foreach row [lsort -real -decreasing -index 0 $rows] {
    lassign $row w n l register start
    puts $file [format "%8.3f %6d %6d  %s <- %s" $w $n $l $register $start]
  }
  close $file
}
