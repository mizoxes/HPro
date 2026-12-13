#!/bin/sh
# timing.sh: a design's slowest register-to-register path in osu035 cells
# (spec §7). Yosys flattens the design (Kogge-Stone adders) and maps the
# flops to the library's; ABC maps the logic for delay toward a target,
# without area recovery (`map -r`, D4), then sizes and buffers it (fanout at
# most 4 a stage) and times it from the library's tables (no wires).
# Writes WORK/TOP.json (the mapped netlist, for tools/paths.py) and prints
# the slowest path in ps and FO4, and the count of undriven wires.
#
# usage: tools/timing.sh WORK TOP SOURCES...
#   TIMING_CHOICES     0: map without structural choices (default: with,
#                      dch -f)
#   TIMING_TARGET_FO4  the mapper's delay target (default 20: the bottom of
#                      D10's 20-25 FO4 budget); it only steers ABC.
#   TIMING_PARAMETERS  the top's parameters, as Yosys's hierarchy takes them
#                      ("-chparam ENTRIES 16"; default the module's own)
#   TIMING_MEMORY_GB   the most memory Yosys and ABC may take (default 8): a
#                      run past it fails, where the whole M4 core once took
#                      the 15 GB machine down (2026-12-12)
work=$1; top=$2; shift 2
ulimit -v $(( ${TIMING_MEMORY_GB:-8} * 1024 * 1024 ))
lib=$HOME/tools/osu/osu035_stdcells.lib
fo4_ps=157                                  # osu035, typical: an INVX1 driving four copies of itself
target_ps=$(( ${TIMING_TARGET_FO4:-20} * fo4_ps ))
mkdir -p "$work"
printf 'set_driving_cell INVX2\nset_load 0.054\n' > "$work/$top.constr"
# Structural choices (dch -f), HSoC's flow, so the figures compare with
# HSoC's and with D10's budget. This ABC's mapper crashed with them on the
# M2c core (2026-12-11; not on M3a's): TIMING_CHOICES=0 maps without, a
# figure that compares only with its own (the M2b core: 32.9 FO4 with
# choices, 58.9 without).
choices="dch -f; "
[ "${TIMING_CHOICES:-1}" = 0 ] && choices=""
echo "strash; ${choices}map -D $target_ps -r; cleanup; buffer -p -N 4; upsize -D $target_ps; dnsize -D $target_ps; stime -p" \
  > "$work/$top.abc"
# synth -noshare: the share pass merges equal operators across the design,
# adding selects the RTL doesn't have. Registers marked (* keep *) keep
# their flops (fanout copies aren't merged back). proc -norom keeps a case
# table as logic behind its registers, not a ROM whose address register
# memory_dff would retime onto the data.
yosys -q -l "$work/$top.timing.log" -p "read_verilog -sv -Irtl $*; hierarchy -top $top ${TIMING_PARAMETERS:-}; proc -norom; \
  select -set kept_q w:* a:keep %i %ci1:+[Q]; setattr -set keep 1 @kept_q t:\$*dff* %i; \
  synth -flatten -top $top -noshare -run begin:fine; memory_map; opt; \
  techmap -map +/techmap.v -map +/choices/kogge-stone.v; opt -fast; opt_clean; \
  dfflibmap -liberty $lib; abc -liberty $lib -constr $work/$top.constr -script $work/$top.abc; opt_clean; \
  write_json $work/$top.json" > /dev/null || { echo "timing.sh: $top failed (see $work/$top.timing.log)"; exit 1; }
delay_ps=$(tr -d '\033' < "$work/$top.timing.log" | grep -E 'Delay =' | tail -1 | grep -oE 'Delay = *[0-9.]+' | grep -oE '[0-9.]+$')
undriven=$(grep -c 'is used but has no driver' "$work/$top.timing.log")
awk -v top="$top" -v ps="$delay_ps" -v fo4="$fo4_ps" -v undriven="$undriven" 'BEGIN {
  printf "%-24s %8.0f ps %6.1f FO4%s\n", top, ps, ps / fo4,
         (undriven > 0 ? "  (" undriven " undriven wires: logic was dropped)" : "") }'
