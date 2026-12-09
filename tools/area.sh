#!/bin/sh
# area.sh: the transistor estimate (tools/area.py): Yosys maps the design
# hierarchically to generic gates, every sram a black box counted by its
# parameters. usage: tools/area.sh WORK TOP SOURCES...
work=$1; top=$2; shift 2
mkdir -p "$work"
yosys -q -l "$work/$top.area.log" -p "read_verilog -sv -Irtl -DAREA $*; hierarchy -top $top; synth -top $top -noshare; \
  write_json $work/$top.area.json" > /dev/null || { echo "area.sh: $top failed (see $work/$top.area.log)"; exit 1; }
python3 tools/area.py "$work/$top.area.json" "$top"
