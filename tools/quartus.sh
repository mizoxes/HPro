#!/bin/sh
# quartus.sh: a design's ALMs and Fmax on HPro's FPGA (D4: the
# authority for area and frequency; tools/timing.sh's FO4 is the quick
# relative check). Quartus Prime Lite builds the design alone in a project
# of its own: the 5CEFA9F23C7 (Cyclone V E A9, 113,560 ALMs, speed grade 7;
# the GX C9 and GT D9 are the same die, so any of their boards fits it alike),
# every port but the clock a virtual pin (no I/O cells, no pin limits), one
# clock at QUARTUS_CLOCK_NS. A block measured this way should register its
# inputs and outputs, so its Fmax is its own register-to-register paths.
# Fmax is the slowest of the slow timing models (100 C and -40 C at 1.1 V).
#
# usage: tools/quartus.sh WORK TOP SOURCES...
#   QUARTUS_CLOCK_NS  the clock constraint (default 5: tighter than reachable,
#                     so the fitter works for speed)
#   QUARTUS_SEED      the fitter's seed (default 1)
#   QUARTUS_PROCESSORS the threads Quartus may use (default 4: the user's limit).
#                     The fitter places differently on another count, like
#                     another seed (the M2b core with the speculative wakeup:
#                     80.6 MHz on 1, 82.6 on 4; the fit 8.5 min, 4.3 min):
#                     compare builds on the same count
#   QUARTUS_PARAMETERS the top's parameters, "NAME=VALUE ..." (default none)
#   QUARTUS_MODE      Quartus's optimization mode (default Quartus's own,
#                     BALANCED; e.g. "AGGRESSIVE AREA", "HIGH PERFORMANCE EFFORT")
#   QUARTUS_SYNTHESIS_ONLY  set: stop after synthesis (quartus_map: its report,
#                     $top.map.rpt, gives each block's ALUTs and registers)
work=$1; top=$2; shift 2
bin=${QUARTUS_BIN:-$HOME/intelFPGA_lite/25.1std/quartus/bin}
clock_ns=${QUARTUS_CLOCK_NS:-5}
mkdir -p "$work"
rm -f "$work/$top.quartus.log"
files=""
for source in "$@"; do files="$files
set_global_assignment -name SYSTEMVERILOG_FILE $(realpath "$source")"; done
for parameter in ${QUARTUS_PARAMETERS:-}; do files="$files
set_parameter -name ${parameter%%=*} ${parameter#*=}"; done
cat > "$work/$top.tcl" <<EOF
project_new -overwrite $top
set_global_assignment -name FAMILY "Cyclone V"
set_global_assignment -name DEVICE 5CEFA9F23C7
set_global_assignment -name TOP_LEVEL_ENTITY $top
set_global_assignment -name SEARCH_PATH $(realpath rtl)
set_global_assignment -name SDC_FILE $top.sdc
set_global_assignment -name SEED ${QUARTUS_SEED:-1}
set_global_assignment -name NUM_PARALLEL_PROCESSORS ${QUARTUS_PROCESSORS:-4}
${QUARTUS_MODE:+set_global_assignment -name OPTIMIZATION_MODE \"$QUARTUS_MODE\"}
set_instance_assignment -name VIRTUAL_PIN ON -to *
set_instance_assignment -name VIRTUAL_PIN OFF -to clk$files
project_close
EOF
printf 'create_clock -name clk -period %s [get_ports clk]\nderive_clock_uncertainty\n' "$clock_ns" > "$work/$top.sdc"
cd "$work" || exit 1
steps='quartus_map quartus_fit quartus_sta'
[ -n "${QUARTUS_SYNTHESIS_ONLY:-}" ] && steps=quartus_map
$bin/quartus_sh -t $top.tcl >> "$top.quartus.log" 2>&1 ||
  { echo "quartus.sh: $top failed at quartus_sh (see $work/$top.quartus.log)"; exit 1; }
for step in $steps; do
  $bin/$step $top >> "$top.quartus.log" 2>&1 ||
    { echo "quartus.sh: $top failed at $step (see $work/$top.quartus.log)"; exit 1; }
done
[ -n "${QUARTUS_SYNTHESIS_ONLY:-}" ] && { echo "quartus.sh: $top synthesized ($work/$top.map.rpt)"; exit 0; }
alms=$(grep -m1 'Logic utilization (in ALMs)' output_files/$top.fit.summary 2>/dev/null | sed 's/.*: *//; s/ .*//')
[ -n "$alms" ] || alms=$(grep -m1 'Logic utilization (in ALMs)' $top.fit.summary | sed 's/.*: *//; s/ .*//')
regs=$(grep -m1 'Total registers' $top.fit.summary output_files/$top.fit.summary 2>/dev/null | sed 's/.*: *//')
# each slow model's Fmax Summary table: "; 123.45 MHz ; 123.45 MHz ; clk ; ..."; the lowest restricted Fmax
fmax=$(awk '/^; Slow 1100mV .* Model Fmax Summary/ { table = 1 } table && /MHz/ { gsub(/[; ]+/, " "); print $3; table = 0 }' \
  $top.sta.rpt output_files/$top.sta.rpt 2>/dev/null | sort -n | head -1)
printf "%-24s %-22s %6s ALMs %6s registers %8s MHz (slowest model, seed %s)\n" "$top" "${QUARTUS_PARAMETERS:-}" \
  "$alms" "$regs" "${fmax:-?}" "${QUARTUS_SEED:-1}"
