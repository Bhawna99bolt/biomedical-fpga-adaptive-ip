## Copyright (c) 2026 Bhawna Ahirwar | MIT License
## Target FPGA: Xilinx Artix-7 (Digilent Arty A7-35T / xc7a35ticsg324-1L)
## Clock Frequency: 100 MHz (10.000 ns period)

## 1. Primary System Clock & Timing Constraints
set_property -dict { PACKAGE_PIN E3    IOSTANDARD LVCMOS33 } [get_ports { clk }];
create_clock -add -name sys_clk_pin -period 10.00 -waveform {0 5} [get_ports { clk }];

## Generated Gated Clock Constraint (ICG Latch Output)
create_generated_clock -name gated_dsp_clk -source [get_ports { clk }] -divide_by 1 [get_pins { gated_clk_INST_0/O }];

## 2. Asynchronous Reset (Active-Low)
set_property -dict { PACKAGE_PIN C2    IOSTANDARD LVCMOS33 } [get_ports { rst_n }];
set_false_path -from [get_ports { rst_n }];

## 3. Mode Select & BIST Control Switches / Buttons
set_property -dict { PACKAGE_PIN A8    IOSTANDARD LVCMOS33 } [get_ports { mode_sel[0] }];
set_property -dict { PACKAGE_PIN C11   IOSTANDARD LVCMOS33 } [get_ports { mode_sel[1] }];
set_property -dict { PACKAGE_PIN D9    IOSTANDARD LVCMOS33 } [get_ports { bist_start }];
set_property -dict { PACKAGE_PIN B8    IOSTANDARD LVCMOS33 } [get_ports { sample_valid }];

## 4. Status, Power Telemetry & Haptic Clinical Alert LEDs / Pmod Out
set_property -dict { PACKAGE_PIN H5    IOSTANDARD LVCMOS33 } [get_ports { bist_active }];
set_property -dict { PACKAGE_PIN J5    IOSTANDARD LVCMOS33 } [get_ports { bist_done }];
set_property -dict { PACKAGE_PIN T9    IOSTANDARD LVCMOS33 } [get_ports { bist_pass }];
set_property -dict { PACKAGE_PIN T10   IOSTANDARD LVCMOS33 } [get_ports { dsp_clk_en }];
set_property -dict { PACKAGE_PIN E1    IOSTANDARD LVCMOS33 } [get_ports { event_flag }];
set_property -dict { PACKAGE_PIN G13   IOSTANDARD LVCMOS33 } [get_ports { haptic_alert_pulse }];

## 5. I/O Timing Budgets (100 MHz Target)
set_input_delay  -clock [get_clocks sys_clk_pin] -min 1.000 [get_ports { sample_valid sample_in[*] mode_sel[*] wake_thresh[*] event_thresh[*] bist_start }];
set_input_delay  -clock [get_clocks sys_clk_pin] -max 2.500 [get_ports { sample_valid sample_in[*] mode_sel[*] wake_thresh[*] event_thresh[*] bist_start }];
set_output_delay -clock [get_clocks sys_clk_pin] -min 0.500 [get_ports { bist_active bist_done bist_pass misr_signature[*] dsp_clk_en event_flag haptic_alert_pulse feature_out[*] rr_or_zc_metric[*] active_cycles[*] gated_cycles[*] }];
set_output_delay -clock [get_clocks sys_clk_pin] -max 2.500 [get_ports { bist_active bist_done bist_pass misr_signature[*] dsp_clk_en event_flag haptic_alert_pulse feature_out[*] rr_or_zc_metric[*] active_cycles[*] gated_cycles[*] }];
