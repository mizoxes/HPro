#!/bin/sh
# vivado.sh: a design's area and Fmax on HPro's FPGA, a ZU7EV, the ZCU104's
# (step4_plan.md, 2026-12-14: Zynq UltraScale+, xczu7ev-ffvc1156-2-e). Vivado
# (the free edition) builds the design alone, out of context (no I/O buffers,
# no pin limits), one clock at VIVADO_CLOCK_NS, in a non-project run. A block
# measured this way should register its inputs and outputs, so its Fmax is its
# own register-to-register paths: the clock's period less its worst slack.
# Writes WORK/TOP.util and TOP.timing, and TOP.paths: the 1000 worst paths, one
# an endpoint (the blocks they join: TOP.timing gives only the worst).
#
# usage: tools/vivado.sh WORK TOP SOURCES...
#   VIVADO_PART            the device (default the ZU7EV of speed grade -2)
#   VIVADO_CLOCK_NS        the clock constraint (default 5: tighter than
#                          reachable, so placement and routing work for speed)
#   VIVADO_THREADS         the threads placement and routing may use (default 4:
#                          the user's limit); synthesis runs in one process, as
#                          it forks a process a thread, each 4 GB more, and the
#                          whole core ran out of memory with four
#   VIVADO_MEMORY_GB       its virtual memory cap (default 12: the machine has 15)
#   VIVADO_SYNTHESIS_ONLY  set: stop after synthesis (its utilization report,
#                          $top.synth.util, gives each block's LUTs: -hierarchical;
#                          $top.synth.paths its worst paths, net by net, before
#                          placement; $top.synth.dcp is the netlist, for Vivado
#                          to go on from)
#   VIVADO_COMBINATIONAL   set: time a block that doesn't register its inputs
#                          and outputs, as if registers drove and took them (its
#                          ports' delays 0): its paths through, input to output
#                          (a block without a clk port, a clock of no port)
#   VIVADO_FLATTEN         synth_design's -flatten_hierarchy (default rebuilt;
#                          none keeps the blocks apart: less memory, no
#                          optimization across them)
#   VIVADO_GENERICS        the top's parameters, NAME=VALUE separated by spaces
#                          (e.g. "ENTRIES=20 PORTS=6")
#   VIVADO_EXPLORE         set: implementation at its strongest directives
#                          (Explore, ExtraTimingOpt, AggressiveExplore, and a
#                          physical optimization after routing too: about twice
#                          the time); unset, Vivado's defaults
work=$1; top=$2; shift 2
vivado=${VIVADO_BIN:-$HOME/Xilinx/2026.1/Vivado/bin/vivado}
clock_ns=${VIVADO_CLOCK_NS:-5}
mkdir -p "$work"
sources=""
for source in "$@"; do sources="$sources $(realpath "$source")"; done
cat > "$work/$top.tcl" <<EOF
set_param general.maxThreads 1
read_verilog -sv {$sources}
synth_design -top $top $(for g in ${VIVADO_GENERICS:-}; do printf -- '-generic %s ' "$g"; done)-part ${VIVADO_PART:-xczu7ev-ffvc1156-2-e} -mode out_of_context -flatten_hierarchy ${VIVADO_FLATTEN:-rebuilt} -include_dirs {$(realpath rtl) $(realpath rtl/core)}
if {[llength [get_ports -quiet clk]]} {
  create_clock -name clk -period $clock_ns [get_ports clk]
} else {
  create_clock -name clk -period $clock_ns
}
if {"${VIVADO_COMBINATIONAL:-}" ne ""} {
  set_input_delay 0 -clock clk [get_ports -filter {DIRECTION == IN && NAME != clk}]
  set_output_delay 0 -clock clk [all_outputs]
}
report_utilization -hierarchical -file $top.synth.util
report_timing -max_paths 20 -nworst 1 -unique_pins -input_pins -file $top.synth.paths
write_checkpoint -force $top.synth.dcp
if {"${VIVADO_SYNTHESIS_ONLY:-}" ne ""} { exit }
set_param general.maxThreads ${VIVADO_THREADS:-4}
if {"${VIVADO_EXPLORE:-}" ne ""} {
  opt_design -directive Explore
  place_design -directive ExtraTimingOpt
  phys_opt_design -directive AggressiveExplore
  route_design -directive AggressiveExplore
  phys_opt_design -directive AggressiveExplore
} else {
  opt_design
  place_design
  phys_opt_design
  route_design
}
report_utilization -file $top.util
report_timing_summary -file $top.timing
report_timing -max_paths 1000 -nworst 1 -unique_pins -file $top.paths
write_checkpoint -force $top.routed.dcp
EOF
cd "$work" || exit 1
# (made once, so no system package is needed: Vivado sets en_US.UTF-8 and aborts when it isn't installed, so
# LOCPATH finds a user copy, `localedef -i en_US -f UTF-8 ~/.local/share/locale-hpro/en_US.UTF-8`; and it loads
# libncurses.so.5 and libtinfo.so.5, links to the system's .so.6 in ~/.local/lib/vivado-compat)
(ulimit -v $(( ${VIVADO_MEMORY_GB:-12} * 1048576 )); LOCPATH=$HOME/.local/share/locale-hpro \
  LD_LIBRARY_PATH=$HOME/.local/lib/vivado-compat nice "$vivado" -mode batch -nojournal -log "$top.vivado.log" \
  -source "$top.tcl" > /dev/null 2>&1) || { echo "vivado.sh: $top failed (see $work/$top.vivado.log)"; exit 1; }
[ -n "${VIVADO_SYNTHESIS_ONLY:-}" ] && { echo "vivado.sh: $top synthesized ($work/$top.synth.util)"; exit 0; }
# the utilization table's rows ("| CLB LUTs | 1234 | ..."), the worst setup slack (WNS)
used() { awk -F'|' -v row="$1" '$2 ~ "^ *" row " *$" { gsub(/ /, "", $3); print $3; exit }' "$top.util"; }
wns=$(awk '/Design Timing Summary/ { table = 1 } table && /^ *-?[0-9]+\.[0-9]+ / { print $1; exit }' "$top.timing")
fmax=$(awk -v p="$clock_ns" -v s="$wns" 'BEGIN { if (s != "") printf "%.1f", 1000 / (p - s) }')
printf "%-24s %7s LUTs %7s registers %5s BRAM36 %5s URAM %5s DSPs %7s MHz\n" "$top" "$(used 'CLB LUTs\\*?')" \
  "$(used 'CLB Registers')" "$(used 'Block RAM Tile')" "$(used 'URAM')" "$(used 'DSPs')" "${fmax:-?}"
