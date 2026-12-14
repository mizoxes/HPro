# vivado_blocks.tcl: a routed design's failing endpoints, by the block they end
# in (its hierarchy two deep): how many, the slowest path's delay, and how many
# past 6, 7 and 8 ns. Every block's worst, where vivado.sh's TOP.paths gives only
# the 1000 worst endpoints (step4_plan.md, 2026-12-14: the 200 MHz work).
#
# usage: vivado -mode batch -source tools/vivado_blocks.tcl -tclargs ROUTED.dcp PERIOD_NS OUT
#   (with vivado.sh's LOCPATH and LD_LIBRARY_PATH, and its memory cap)
lassign $argv checkpoint period out
open_checkpoint $checkpoint
set paths [get_timing_paths -setup -max_paths 200000 -nworst 1 -slack_lesser_than 0]
foreach path $paths {
  set pin [get_property ENDPOINT_PIN $path]
  set parts [split [get_property PARENT [get_cells -of_objects $pin]] "/"]
  set block [join [lrange $parts 0 1] "/"]
  if {$block eq ""} { set block "(core)" }
  set delay [expr {$period - [get_property SLACK $path]}]
  if {![info exists count($block)]} {
    set count($block) 0; set worst($block) 0.0
    foreach limit {6 7 8} { set past($block,$limit) 0 }
  }
  incr count($block)
  if {$delay > $worst($block)} { set worst($block) $delay }
  foreach limit {6 7 8} { if {$delay > $limit} { incr past($block,$limit) } }
}
set rows {}
foreach block [array names count] {
  lappend rows [list $worst($block) $count($block) $past($block,6) $past($block,7) $past($block,8) $block]
}
set file [open $out w]
puts $file [format "%8s %9s %7s %7s %7s  %s" worst failing ">6ns" ">7ns" ">8ns" block]
foreach row [lsort -real -decreasing -index 0 $rows] {
  lassign $row w n p6 p7 p8 block
  puts $file [format "%8.3f %9d %7d %7d %7d  %s" $w $n $p6 $p7 $p8 $block]
}
close $file
