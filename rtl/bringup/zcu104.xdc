# The ZCU104's pins for first_light.sv (AMD's board files, XilinxBoardStore zcu104 1.1: part0_pins.xml).
# CLK_300: a 300 MHz differential clock into the PL (bank 64, 1.2 V).
set_property -dict {PACKAGE_PIN AH18 IOSTANDARD DIFF_SSTL12} [get_ports clk_300_p]
set_property -dict {PACKAGE_PIN AH17 IOSTANDARD DIFF_SSTL12} [get_ports clk_300_n]
create_clock -name clk_300 -period 3.333 [get_ports clk_300_p]
# GPIO_LED_0 to 2 (bank 88, 3.3 V)
set_property -dict {PACKAGE_PIN D5 IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN D6 IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN A5 IOSTANDARD LVCMOS33} [get_ports {led[2]}]
set_false_path -to [get_ports {led[*]}]
