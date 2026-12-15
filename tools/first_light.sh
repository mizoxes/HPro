#!/bin/sh
# first_light.sh: the first light's bitstream for the ZCU104 (step4_plan.md:
# rtl/bringup/first_light.sv, its pins rtl/bringup/zcu104.xdc): Vivado in a
# non-project run makes the JTAG-to-AXI IP, synthesizes, places and routes
# (the strongest directives, as tools/vivado.sh's VIVADO_EXPLORE), and writes
# WORK/first_light.bit, with its timing (first_light.timing: the core's clock
# must meet it) and utilization.
#
# usage: tools/first_light.sh WORK
#   FIRST_LIGHT_DIVIDE   the MMCM's divide of its 1200 MHz VCO (default 8: 150 MHz)
#   VIVADO_THREADS, VIVADO_MEMORY_GB as tools/vivado.sh's
work=$1
vivado=${VIVADO_BIN:-$HOME/Xilinx/2026.1/Vivado/bin/vivado}
divide=${FIRST_LIGHT_DIVIDE:-8}
mkdir -p "$work"
sources="$(realpath rtl/core/hpro_pkg.sv) $(realpath rtl/core/line_pkg.sv)"
for source in $(ls rtl/core/*.sv | grep -v -e hpro_pkg -e line_pkg) rtl/lib/block_ram.sv rtl/lib/multiplier.sv \
              rtl/lib/multiport_ram.sv rtl/bringup/test_board.sv rtl/bringup/test_system.sv rtl/bringup/first_light.sv; do
  sources="$sources $(realpath "$source")"
done
cat > "$work/first_light.tcl" <<TCL
set_param general.maxThreads 1
create_project -in_memory -part xczu7ev-ffvc1156-2-e
create_ip -name jtag_axi -vendor xilinx.com -library ip -module_name jtag_axi_0 -dir ip
set_property -dict {CONFIG.PROTOCOL 0 CONFIG.M_AXI_DATA_WIDTH 32 CONFIG.M_AXI_ADDR_WIDTH 32} [get_ips jtag_axi_0]
generate_target all [get_ips jtag_axi_0]
synth_ip [get_ips jtag_axi_0]
read_verilog -sv {$sources}
read_xdc $(realpath rtl/bringup/zcu104.xdc)
synth_design -top first_light -part xczu7ev-ffvc1156-2-e -generic CLOCK_DIVIDE=$divide.0 \
  -include_dirs {$(realpath rtl) $(realpath rtl/core)}
set_param general.maxThreads ${VIVADO_THREADS:-4}
opt_design -directive Explore
place_design -directive ExtraTimingOpt
phys_opt_design -directive AggressiveExplore
route_design -directive AggressiveExplore
phys_opt_design -directive AggressiveExplore
report_utilization -file first_light.util
report_timing_summary -file first_light.timing
write_checkpoint -force first_light.routed.dcp
write_bitstream -force first_light.bit
catch { write_debug_probes -force first_light.ltx }   ;# (the JTAG-to-AXI core's probes, for the hardware manager)
TCL
cd "$work" && mkdir -p ip || exit 1
(ulimit -v $(( ${VIVADO_MEMORY_GB:-12} * 1048576 )); LOCPATH=$HOME/.local/share/locale-hpro \
  LD_LIBRARY_PATH=$HOME/.local/lib/vivado-compat nice "$vivado" -mode batch -nojournal -log first_light.vivado.log \
  -source first_light.tcl > /dev/null 2>&1) || { echo "first_light.sh: failed (see $work/first_light.vivado.log)"; exit 1; }
wns=$(awk '/Design Timing Summary/ { table = 1 } table && /^ *-?[0-9]+\.[0-9]+ / { print $1; exit }' first_light.timing)
echo "first_light.sh: $work/first_light.bit (the core's clock 1200/$divide MHz, worst slack ${wns:-?} ns)"
