#!/bin/sh
# quake_board.sh: the Quake board's bitstream for the ZCU104 (step4_plan.md M7b: rtl/bringup/quake_top.sv, its
# pins rtl/bringup/zcu104.xdc). One Vivado process, in memory, as tools/first_light.sh's (a project's runs would
# keep a second process beside the first, too much for 16 GB): the block design `ps` (the processing system alone,
# AMD's ZCU104 preset, S_AXI_HP0_FPD of 128 bits and M_AXI_HPM0_FPD of 32 made external, their clocks the core's)
# synthesized with the RTL around it, then placement and routing with first_light.sh's directives. It writes
# WORK/quake_top.bit, WORK/psu_init.tcl (the processing system's start, from the exported platform:
# tools/quake_board.tcl sources it), the timing and the utilization.
#
# usage: tools/quake_board.sh WORK
#   QUAKE_BOARD_DIVIDE   the MMCM's divide of its 1200 MHz VCO (default 8: 150 MHz)
#   VIVADO_THREADS, VIVADO_MEMORY_GB as tools/vivado.sh's
work=$(realpath -m "$1")
vivado=${VIVADO_BIN:-$HOME/Xilinx/2026.1/Vivado/bin/vivado}
boards=$(dirname "$vivado")/../../data/xhub/boards/XilinxBoardStore/boards
divide=${QUAKE_BOARD_DIVIDE:-8}
mkdir -p "$work"
sources="$(realpath rtl/core/hpro_pkg.sv) $(realpath rtl/core/line_pkg.sv)"
for source in $(ls rtl/core/*.sv | grep -v -e hpro_pkg -e line_pkg) rtl/lib/block_ram.sv rtl/lib/multiplier.sv \
              rtl/lib/multiport_ram.sv rtl/lib/ultra_ram.sv rtl/chipset/hic.sv rtl/chipset/hit.sv rtl/chipset/nic.sv \
              rtl/chipset/kbc.sv rtl/chipset/ps2_device.sv rtl/chipset/dc.sv \
              rtl/bringup/l2_cache.sv rtl/bringup/quake_board.sv rtl/bringup/quake_system.sv \
              rtl/bringup/quake_top.sv; do
  sources="$sources $(realpath "$source")"
done
cat > "$work/quake_board.tcl" <<TCL
set_param board.repoPaths [list $(realpath "$boards")]
set_param general.maxThreads 1   ;# (synthesis on one thread: its parallel parts would each take memory)
create_project -in_memory -part xczu7ev-ffvc1156-2-e
set_property board_part xilinx.com:zcu104:part0:1.1 [current_project]
# the processing system alone, its two ports external
create_bd_design -dir bd ps
create_bd_cell -type ip -vlnv xilinx.com:ip:zynq_ultra_ps_e ps_e
apply_bd_automation -rule xilinx.com:bd_rule:zynq_ultra_ps_e -config {apply_board_preset 1} [get_bd_cells ps_e]
set_property -dict {CONFIG.PSU__USE__S_AXI_GP2 1 CONFIG.PSU__SAXIGP2__DATA_WIDTH 128
                    CONFIG.PSU__USE__M_AXI_GP0 1 CONFIG.PSU__MAXIGP0__DATA_WIDTH 32
                    CONFIG.PSU__USE__M_AXI_GP1 0} [get_bd_cells ps_e]
make_bd_intf_pins_external [get_bd_intf_pins ps_e/S_AXI_HP0_FPD]
make_bd_intf_pins_external [get_bd_intf_pins ps_e/M_AXI_HPM0_FPD]
make_bd_pins_external [get_bd_pins ps_e/saxihp0_fpd_aclk] [get_bd_pins ps_e/maxihpm0_fpd_aclk]
set_property name saxihp0_fpd_aclk [get_bd_ports saxihp0_fpd_aclk_0]
set_property name maxihpm0_fpd_aclk [get_bd_ports maxihpm0_fpd_aclk_0]
set_property CONFIG.ASSOCIATED_BUSIF S_AXI_HP0_FPD_0 [get_bd_ports saxihp0_fpd_aclk]
set_property CONFIG.ASSOCIATED_BUSIF M_AXI_HPM0_FPD_0 [get_bd_ports maxihpm0_fpd_aclk]
set_property CONFIG.FREQ_HZ [expr {int(1200e6 / $divide)}] [get_bd_ports saxihp0_fpd_aclk]
set_property CONFIG.FREQ_HZ [expr {int(1200e6 / $divide)}] [get_bd_ports maxihpm0_fpd_aclk]
assign_bd_address
set_property range 256K [get_bd_addr_segs {ps_e/Data/SEG_M_AXI_HPM0_FPD_0_Reg}]
set_property offset 0xA0000000 [get_bd_addr_segs {ps_e/Data/SEG_M_AXI_HPM0_FPD_0_Reg}]
validate_bd_design
save_bd_design
set_property synth_checkpoint_mode None [get_files ps.bd]
generate_target all [get_files ps.bd]
read_verilog [make_wrapper -files [get_files ps.bd] -top]
read_verilog -sv {$sources}
read_xdc $(realpath rtl/bringup/zcu104.xdc)
synth_design -top quake_top -part xczu7ev-ffvc1156-2-e -generic CLOCK_DIVIDE=$divide.0 \
  -include_dirs {$(realpath rtl) $(realpath rtl/core)}
set_param general.maxThreads ${VIVADO_THREADS:-4}
opt_design -directive Explore
place_design -directive ExtraTimingOpt
phys_opt_design -directive AggressiveExplore
route_design -directive AggressiveExplore
phys_opt_design -directive AggressiveExplore
report_utilization -file quake_top.util
report_timing_summary -file quake_top.timing
write_checkpoint -force quake_top.routed.dcp
write_bitstream -force quake_top.bit
write_hw_platform -fixed -include_bit -force quake_top.xsa
TCL
cd "$work" || exit 1
(ulimit -v $(( ${VIVADO_MEMORY_GB:-12} * 1048576 )); LOCPATH=$HOME/.local/share/locale-hpro \
  LD_LIBRARY_PATH=$HOME/.local/lib/vivado-compat nice "$vivado" -mode batch -nojournal -log quake_board.vivado.log \
  -source quake_board.tcl > /dev/null 2>&1) || { echo "quake_board.sh: failed (see $work/quake_board.vivado.log)"; exit 1; }
unzip -o -q quake_top.xsa psu_init.tcl || { echo "quake_board.sh: no psu_init.tcl in the platform"; exit 1; }
wns=$(awk '/Design Timing Summary/ { table = 1 } table && /^ *-?[0-9]+\.[0-9]+ / { print $1; exit }' quake_top.timing)
echo "quake_board.sh: $work/quake_top.bit (the core's clock 1200/$divide MHz, worst slack ${wns:-?} ns)"
