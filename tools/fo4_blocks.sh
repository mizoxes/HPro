#!/bin/sh
# fo4_blocks.sh: blocks of a design in FO4, each alone (tools/timing.sh), from
# one Verilog file of them all (WORK/core.v: the Makefile's blocks_fo4).
#
# usage: tools/fo4_blocks.sh WORK ENTRY...
#   an ENTRY is a block, or a block and its parameters:
#   memory_queue:ENTRIES=16, rob:READS=13,X87_READS=3
# Each entry's run is in WORK/ENTRY (its ':', '=' and ',' made '_'); a line a
# block, as timing.sh prints it, named by its entry.
work=$1; shift
for entry in "$@"; do
  block=${entry%%:*}
  parameters=""
  case $entry in
    *:*) for setting in $(echo "${entry#*:}" | tr ',' ' '); do
           parameters="$parameters -chparam ${setting%%=*} ${setting#*=}"
         done ;;
  esac
  TIMING_PARAMETERS=$parameters tools/timing.sh "$work/$(echo "$entry" | tr ':=,' '___')" "$block" "$work/core.v" \
    | sed "s/^$block /$entry /"
done
