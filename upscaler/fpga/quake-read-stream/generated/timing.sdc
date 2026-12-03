//Copyright (C)2014-2022 GOWIN Semiconductor Corporation.
//All rights reserved.
//File Title: Timing Constraints file
//GOWIN Version: 1.9.9 Beta1-1
//Created Time: 2022-12-15 10:24:07
create_clock -name div_clk -period 10 -waveform {0 5} [get_pins {uut_div2/CLKOUT}]
//create_clock -name cfg_clk -period 10 -waveform {0 5} [get_pins {uut_div7/CLKOUT}]
//create_clock -name div_clk -period 20 -waveform {0 10} [get_pins {uut_div2/CLKOUT}]
//create_clock -name cfg_clk -period 20 -waveform {0 10} [get_pins {uut_div7/CLKOUT}]
//set_clock_groups -exclusive -group [get_clocks {div_clk}] -group [get_clocks {cfg_clk}]

# GAO clocks: manufacturer precedent is FIFO_HS/src/FIFO_HS.sdc:2-3;
# jesd204b_demo/src/top.sdc:3,6 also separates external TCK asynchronously.
# TCK is external USB-JTAG; div_clk comes from the board oscillator/PLL.
# 100 MHz is a diagnostic STA assumption, NOT a measured runtime ceiling.
# Actual GAO TCK and duty cycle remain unverified; timing is conditional.
# Scope only these asynchronous domains; keep all same-clock timing checks.

// Appended to the BYTE-EXACT 123A PCIe SDC. No timing qualification is claimed.
// Original PCIe uut_div2/CLKOUT and GAO hierarchy remain at their old paths.
create_clock -name ddr_board_ref -period 20 -waveform {0 10} [get_ports {sys_clk_p}]
create_generated_clock -name ddr_mem -source [get_ports {sys_clk_p}] -master_clock ddr_board_ref -divide_by 1 -multiply_by 8 [get_pins {u_ddr_island/u_ddr_pll/PLL_inst/CLKOUT2}]
create_generated_clock -name ddr_user -source [get_pins {u_ddr_island/u_ddr_pll/PLL_inst/CLKOUT2}] -master_clock ddr_mem -divide_by 4 -multiply_by 1 [get_pins {u_ddr_island/u_ddr3/gw3_top/u_ddr_phy_top/fclkdiv/CLKOUT}]

// This service includes PCIe/board and board/DDR word crossings.
// do not copy vendor blanket asynchronous groups for related DDR PHY/app clocks.
// Keep those paths visible until actual mapped reports justify any exception.
// The two-FF LED status observation and local reset boundaries still require
// mapped selector/CDC/RDC review. Source preparation does not waive them.
report_timing -setup -from [get_clocks {ddr_user}] -to [get_clocks {ddr_user}] -max_paths 25 -max_common_paths 25
report_timing -hold -from [get_clocks {ddr_user}] -to [get_clocks {ddr_user}] -max_paths 25 -max_common_paths 25
report_timing -setup -from [get_clocks {div_clk}] -to [get_clocks {div_clk}] -max_paths 25 -max_common_paths 25
report_timing -hold -from [get_clocks {div_clk}] -to [get_clocks {div_clk}] -max_paths 25 -max_common_paths 25
report_timing -setup -max_paths 25 -max_common_paths 25
report_timing -hold -max_paths 25 -max_common_paths 25
report_timing -recovery -max_paths 25 -max_common_paths 25
report_timing -removal -max_paths 25 -max_common_paths 25

// Passive publication and GAO core1; retain all inherited DDR PHY paths.
report_timing -setup -from [get_clocks {ddr_board_ref}] -to [get_clocks {ddr_board_ref}] -max_paths 25 -max_common_paths 25
report_timing -hold -from [get_clocks {ddr_board_ref}] -to [get_clocks {ddr_board_ref}] -max_paths 25 -max_common_paths 25

// Passive first-mismatch publication only; retain all inherited timing paths.

// Pair-address terminal publication only; retain all inherited timing paths.

// TAAU50MHz + word CDC: fast falling-edge Gray bounds are5ns.
// SUG940-2.0.5E p70: precise Gray max-delay only; no false paths or asynchronous groups.
// There is no undocumented bus-skew command. Measure all bits and raw skew after routing.
// A missing selector, incorrect clock, or >=10ns raw skew is unqualified, never a PASS.
report_timing -setup -mod_ins {u_ddr_island/u_service} -max_paths 25 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_service} -max_paths 25 -max_common_paths 1
report_timing -setup -mod_ins {u_ddr_island/u_service/u_backend/engine} -max_paths 25 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_service/u_backend/engine} -max_paths 25 -max_common_paths 1
report_timing -setup -from [get_clocks {ddr_board_ref}] -to [get_clocks {ddr_board_ref}] -max_paths 25 -max_common_paths 25
report_timing -hold -from [get_clocks {ddr_board_ref}] -to [get_clocks {ddr_board_ref}] -max_paths 25 -max_common_paths 25

// Mailbox controls are REPORT ONLY until actual first-sync mapped pins are confirmed.
// Bank/RAM/read-register physical endpoints and all-bit ownership/hold coverage remain pending.
// Empty/missing mapped selectors or incomplete RAM coverage are UNQUALIFIED, not PASS.
// PENDING mapped-pin confirmation: u_ddr_island/u_service/u_packet/u_mailbox/gen_falling_control.request_falling_s0/Q -> u_ddr_island/u_service/u_packet/u_mailbox/request_m1_s0/D, intended10ns bound; REPORT ONLY.
report_timing -setup -from [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/gen_falling_control.request_falling_s0/Q}] -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/request_m1_s0/D}] -max_paths 8 -max_common_paths 1
report_timing -hold -from [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/gen_falling_control.request_falling_s0/Q}] -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/request_m1_s0/D}] -max_paths 8 -max_common_paths 1
// PENDING mapped-pin confirmation: u_ddr_island/u_service/u_packet/u_mailbox/request_ack_s1/Q -> u_ddr_island/u_service/u_packet/u_mailbox/ack_p1_s0/D, intended10ns bound; REPORT ONLY.
report_timing -setup -from [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/request_ack_s1/Q}] -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/ack_p1_s0/D}] -max_paths 8 -max_common_paths 1
report_timing -hold -from [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/request_ack_s1/Q}] -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/ack_p1_s0/D}] -max_paths 8 -max_common_paths 1
// PENDING mapped-pin confirmation: u_ddr_island/u_service/u_packet/u_mailbox/reply_toggle_s2/Q -> u_ddr_island/u_service/u_packet/u_mailbox/reply_p1_s0/D, intended10ns bound; REPORT ONLY.
report_timing -setup -from [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/reply_toggle_s2/Q}] -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/reply_p1_s0/D}] -max_paths 8 -max_common_paths 1
report_timing -hold -from [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/reply_toggle_s2/Q}] -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/reply_p1_s0/D}] -max_paths 8 -max_common_paths 1
// PENDING mapped-pin confirmation: u_ddr_island/u_service/u_packet/u_mailbox/gen_falling_control.fault_falling_s0/Q -> u_ddr_island/u_service/u_packet/u_mailbox/fault_m1_s0/D, intended10ns bound; REPORT ONLY.
report_timing -setup -from [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/gen_falling_control.fault_falling_s0/Q}] -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/fault_m1_s0/D}] -max_paths 8 -max_common_paths 1
report_timing -hold -from [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/gen_falling_control.fault_falling_s0/Q}] -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/fault_m1_s0/D}] -max_paths 8 -max_common_paths 1
report_timing -setup -mod_ins {u_ddr_island/u_service/u_packet/u_mailbox} -max_paths 100 -max_common_paths 25
report_timing -hold -mod_ins {u_ddr_island/u_service/u_packet/u_mailbox} -max_paths 100 -max_common_paths 25
report_timing -setup -mod_ins {u_ddr_island/u_service/u_backend} -max_paths 100 -max_common_paths 25
report_timing -hold -mod_ins {u_ddr_island/u_service/u_backend} -max_paths 100 -max_common_paths 25
report_timing -setup -from [get_clocks {div_clk}] -to [get_clocks {ddr_board_ref}] -max_paths 100 -max_common_paths 25
report_timing -hold -from [get_clocks {div_clk}] -to [get_clocks {ddr_board_ref}] -max_paths 100 -max_common_paths 25
report_timing -setup -from [get_clocks {ddr_board_ref}] -to [get_clocks {div_clk}] -max_paths 100 -max_common_paths 25
report_timing -hold -from [get_clocks {ddr_board_ref}] -to [get_clocks {div_clk}] -max_paths 100 -max_common_paths 25

// Native-v1 BRAM cache: source scope only, not all-bit signoff.

// Row-stream adapter: source scopes only, not all-bit signoff.
report_timing -setup -mod_ins {u_ddr_island/u_service/u_backend/engine} -max_paths 100 -max_common_paths 25
report_timing -hold -mod_ins {u_ddr_island/u_service/u_backend/engine} -max_paths 100 -max_common_paths 25

// Read-batch source scopes only; mapped endpoint confirmation remains required.
report_timing -setup -mod_ins {u_ddr_island/u_service/u_packet} -max_paths 100 -max_common_paths 25
report_timing -hold -mod_ins {u_ddr_island/u_service/u_packet} -max_paths 100 -max_common_paths 25
report_timing -setup -mod_ins {u_ddr_island/u_service/u_payload} -max_paths 100 -max_common_paths 25
report_timing -hold -mod_ins {u_ddr_island/u_service/u_payload} -max_paths 100 -max_common_paths 25

// Timing repair witnesses only; no timing exceptions or relaxed limits.
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_tl_tx/u_tx_buf/u_sdp/gowin_add_SDPX9B_Bram_Bram_0_4_s/CEA}] -max_paths 25 -max_common_paths 25
report_timing -setup -mod_ins {u_tl_tx/u_tx_buf} -max_paths 100 -max_common_paths 25
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_tl_tx/u_tx_buf/u_sdp/gowin_add_SDPX9B_Bram_Bram_0_4_s/CEA}] -max_paths 25 -max_common_paths 25
report_timing -hold -mod_ins {u_tl_tx/u_tx_buf} -max_paths 100 -max_common_paths 25
report_timing -recovery -mod_ins {u_ddr_island/u_reset} -max_paths 100 -max_common_paths 25
report_timing -removal -mod_ins {u_ddr_island/u_reset} -max_paths 100 -max_common_paths 25

// Falling-edge CDC boundaries and local half-cycle handoffs.
report_timing -setup -from [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/ack_p1_s0/Q}] -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/gen_falling_control.ack_falling_second_s0/D}] -max_paths 8 -max_common_paths 1
report_timing -hold -from [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/ack_p1_s0/Q}] -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/gen_falling_control.ack_falling_second_s0/D}] -max_paths 8 -max_common_paths 1
report_timing -setup -from [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/gen_falling_control.ack_falling_second_s0/Q}] -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/ack_p2_s0/D}] -max_paths 8 -max_common_paths 1
report_timing -hold -from [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/gen_falling_control.ack_falling_second_s0/Q}] -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/ack_p2_s0/D}] -max_paths 8 -max_common_paths 1
report_timing -setup -from [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/reply_p1_s0/Q}] -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/gen_falling_control.reply_falling_second_s0/D}] -max_paths 8 -max_common_paths 1
report_timing -hold -from [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/reply_p1_s0/Q}] -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/gen_falling_control.reply_falling_second_s0/D}] -max_paths 8 -max_common_paths 1
report_timing -setup -from [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/gen_falling_control.reply_falling_second_s0/Q}] -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/reply_p2_s0/D}] -max_paths 8 -max_common_paths 1
report_timing -hold -from [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/gen_falling_control.reply_falling_second_s0/Q}] -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/reply_p2_s0/D}] -max_paths 8 -max_common_paths 1

// Functional DDR health publication and reset checks; mapped coverage remains required.
report_timing -setup -to [get_regs {u_ddr_island/memory_status_falling_*}] -max_paths 128 -max_common_paths 1
report_timing -hold -to [get_regs {u_ddr_island/memory_status_falling_*}] -max_paths 128 -max_common_paths 1
report_timing -recovery -to [get_regs {u_ddr_island/memory_status_falling_*}] -max_paths 128 -max_common_paths 1
report_timing -removal -to [get_regs {u_ddr_island/memory_status_falling_*}] -max_paths 128 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/memory_status_falling_*}] -to [get_regs {u_ddr_island/status_meta_*}] -max_paths 128 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/memory_status_falling_*}] -to [get_regs {u_ddr_island/status_meta_*}] -max_paths 128 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/status_meta_*}] -to [get_regs {u_ddr_island/status_sync_*}] -max_paths 128 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/status_meta_*}] -to [get_regs {u_ddr_island/status_sync_*}] -max_paths 128 -max_common_paths 1

// Reply bank ownership and private payload prefetch; fresh mapping and routed evidence required.
report_timing -setup -mod_ins {u_ddr_island/u_service/u_packet/u_mailbox} -max_paths 2048 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_service/u_packet/u_mailbox} -max_paths 2048 -max_common_paths 1
report_timing -recovery -mod_ins {u_ddr_island/u_service/u_packet/u_mailbox} -max_paths 2048 -max_common_paths 1
report_timing -removal -mod_ins {u_ddr_island/u_service/u_packet/u_mailbox} -max_paths 2048 -max_common_paths 1
report_timing -setup -mod_ins {u_ddr_island/u_service/u_backend} -max_paths 2048 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_service/u_backend} -max_paths 2048 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/*drained_falling*}] -to [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/*drained_m1*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/*drained_falling*}] -to [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/*drained_m1*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/*drained_m1*}] -to [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/*drained_m2*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/*drained_m1*}] -to [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/*drained_m2*}] -max_paths 32 -max_common_paths 1
report_timing -setup -mod_ins {u_ddr_island/u_service/u_backend/reply_prefetch.low_words} -max_paths 128 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_service/u_backend/reply_prefetch.low_words} -max_paths 128 -max_common_paths 1
report_timing -setup -mod_ins {u_ddr_island/u_service/u_backend/reply_prefetch.high_words} -max_paths 128 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_service/u_backend/reply_prefetch.high_words} -max_paths 128 -max_common_paths 1
report_timing -setup -to [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/transaction_rows_*}] -max_paths 256 -max_common_paths 1
report_timing -hold -to [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/transaction_rows_*}] -max_paths 256 -max_common_paths 1

// Burst CDC bounds and witnesses require fresh mapped coverage.
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/descriptors/write_gray_0_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/descriptors/write_gray_m1_0*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/descriptors/gen_dest_falling_publication.read_gray_published_0*}] -to [get_regs {u_ddr_island/u_memory/u_burst/descriptors/read_gray_s1_0*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/descriptors/write_binary_1_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/descriptors/write_gray_m1_1*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/descriptors/gen_dest_falling_publication.read_gray_published_1*}] -to [get_regs {u_ddr_island/u_memory/u_burst/descriptors/read_gray_s1_1*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/writes/write_gray_0_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/write_gray_m1_0*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/writes/gen_dest_falling_publication.read_gray_published_0*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/read_gray_s1_0*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/writes/write_gray_1_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/write_gray_m1_1*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/writes/gen_dest_falling_publication.read_gray_published_1*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/read_gray_s1_1*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/writes/write_binary_2_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/write_gray_m1_2*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/writes/gen_dest_falling_publication.read_gray_published_2*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/read_gray_s1_2*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/reads/gen_source_falling_publication.write_gray_published_0*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/write_gray_m1_0*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/reads/read_gray_0_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/read_gray_s1_0*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/reads/gen_source_falling_publication.write_gray_published_1*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/write_gray_m1_1*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/reads/read_gray_1_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/read_gray_s1_1*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/reads/gen_source_falling_publication.write_gray_published_2*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/write_gray_m1_2*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/reads/read_binary_2_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/read_gray_s1_2*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/completions/gen_source_falling_publication.write_gray_published_0*}] -to [get_regs {u_ddr_island/u_memory/u_burst/completions/write_gray_m1_0*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/completions/read_gray_0_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/completions/read_gray_s1_0*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/completions/gen_source_falling_publication.write_gray_published_1*}] -to [get_regs {u_ddr_island/u_memory/u_burst/completions/write_gray_m1_1*}] 5.000
set_max_delay -from [get_regs {u_ddr_island/u_memory/u_burst/completions/read_binary_1_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/completions/read_gray_s1_1*}] 5.000
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/descriptors/write_gray_0_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/descriptors/write_gray_m1_0*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/descriptors/write_gray_0_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/descriptors/write_gray_m1_0*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/descriptors/gen_dest_falling_publication.read_gray_published_0*}] -to [get_regs {u_ddr_island/u_memory/u_burst/descriptors/read_gray_s1_0*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/descriptors/gen_dest_falling_publication.read_gray_published_0*}] -to [get_regs {u_ddr_island/u_memory/u_burst/descriptors/read_gray_s1_0*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/descriptors/write_binary_1_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/descriptors/write_gray_m1_1*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/descriptors/write_binary_1_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/descriptors/write_gray_m1_1*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/descriptors/gen_dest_falling_publication.read_gray_published_1*}] -to [get_regs {u_ddr_island/u_memory/u_burst/descriptors/read_gray_s1_1*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/descriptors/gen_dest_falling_publication.read_gray_published_1*}] -to [get_regs {u_ddr_island/u_memory/u_burst/descriptors/read_gray_s1_1*}] -max_paths 32 -max_common_paths 1
report_timing -setup -mod_ins {u_ddr_island/u_memory/u_burst/descriptors} -max_paths 2048 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_memory/u_burst/descriptors} -max_paths 2048 -max_common_paths 1
report_timing -recovery -mod_ins {u_ddr_island/u_memory/u_burst/descriptors} -max_paths 2048 -max_common_paths 1
report_timing -removal -mod_ins {u_ddr_island/u_memory/u_burst/descriptors} -max_paths 2048 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/writes/write_gray_0_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/write_gray_m1_0*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/writes/write_gray_0_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/write_gray_m1_0*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/writes/gen_dest_falling_publication.read_gray_published_0*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/read_gray_s1_0*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/writes/gen_dest_falling_publication.read_gray_published_0*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/read_gray_s1_0*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/writes/write_gray_1_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/write_gray_m1_1*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/writes/write_gray_1_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/write_gray_m1_1*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/writes/gen_dest_falling_publication.read_gray_published_1*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/read_gray_s1_1*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/writes/gen_dest_falling_publication.read_gray_published_1*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/read_gray_s1_1*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/writes/write_binary_2_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/write_gray_m1_2*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/writes/write_binary_2_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/write_gray_m1_2*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/writes/gen_dest_falling_publication.read_gray_published_2*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/read_gray_s1_2*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/writes/gen_dest_falling_publication.read_gray_published_2*}] -to [get_regs {u_ddr_island/u_memory/u_burst/writes/read_gray_s1_2*}] -max_paths 32 -max_common_paths 1
report_timing -setup -mod_ins {u_ddr_island/u_memory/u_burst/writes} -max_paths 2048 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_memory/u_burst/writes} -max_paths 2048 -max_common_paths 1
report_timing -recovery -mod_ins {u_ddr_island/u_memory/u_burst/writes} -max_paths 2048 -max_common_paths 1
report_timing -removal -mod_ins {u_ddr_island/u_memory/u_burst/writes} -max_paths 2048 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/reads/gen_source_falling_publication.write_gray_published_0*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/write_gray_m1_0*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/reads/gen_source_falling_publication.write_gray_published_0*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/write_gray_m1_0*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/reads/read_gray_0_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/read_gray_s1_0*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/reads/read_gray_0_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/read_gray_s1_0*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/reads/gen_source_falling_publication.write_gray_published_1*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/write_gray_m1_1*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/reads/gen_source_falling_publication.write_gray_published_1*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/write_gray_m1_1*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/reads/read_gray_1_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/read_gray_s1_1*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/reads/read_gray_1_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/read_gray_s1_1*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/reads/gen_source_falling_publication.write_gray_published_2*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/write_gray_m1_2*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/reads/gen_source_falling_publication.write_gray_published_2*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/write_gray_m1_2*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/reads/read_binary_2_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/read_gray_s1_2*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/reads/read_binary_2_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/reads/read_gray_s1_2*}] -max_paths 32 -max_common_paths 1
report_timing -setup -mod_ins {u_ddr_island/u_memory/u_burst/reads} -max_paths 2048 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_memory/u_burst/reads} -max_paths 2048 -max_common_paths 1
report_timing -recovery -mod_ins {u_ddr_island/u_memory/u_burst/reads} -max_paths 2048 -max_common_paths 1
report_timing -removal -mod_ins {u_ddr_island/u_memory/u_burst/reads} -max_paths 2048 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/completions/gen_source_falling_publication.write_gray_published_0*}] -to [get_regs {u_ddr_island/u_memory/u_burst/completions/write_gray_m1_0*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/completions/gen_source_falling_publication.write_gray_published_0*}] -to [get_regs {u_ddr_island/u_memory/u_burst/completions/write_gray_m1_0*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/completions/read_gray_0_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/completions/read_gray_s1_0*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/completions/read_gray_0_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/completions/read_gray_s1_0*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/completions/gen_source_falling_publication.write_gray_published_1*}] -to [get_regs {u_ddr_island/u_memory/u_burst/completions/write_gray_m1_1*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/completions/gen_source_falling_publication.write_gray_published_1*}] -to [get_regs {u_ddr_island/u_memory/u_burst/completions/write_gray_m1_1*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/completions/read_binary_1_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/completions/read_gray_s1_1*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/completions/read_binary_1_s*}] -to [get_regs {u_ddr_island/u_memory/u_burst/completions/read_gray_s1_1*}] -max_paths 32 -max_common_paths 1
report_timing -setup -mod_ins {u_ddr_island/u_memory/u_burst/completions} -max_paths 2048 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_memory/u_burst/completions} -max_paths 2048 -max_common_paths 1
report_timing -recovery -mod_ins {u_ddr_island/u_memory/u_burst/completions} -max_paths 2048 -max_common_paths 1
report_timing -removal -mod_ins {u_ddr_island/u_memory/u_burst/completions} -max_paths 2048 -max_common_paths 1
report_timing -setup -mod_ins {u_ddr_island/u_memory} -max_paths 2048 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_memory} -max_paths 2048 -max_common_paths 1
report_timing -recovery -mod_ins {u_ddr_island/u_memory} -max_paths 2048 -max_common_paths 1
report_timing -removal -mod_ins {u_ddr_island/u_memory} -max_paths 2048 -max_common_paths 1
report_timing -setup -mod_ins {u_ddr_island/u_memory/u_arbiter} -max_paths 2048 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_memory/u_arbiter} -max_paths 2048 -max_common_paths 1
report_timing -recovery -mod_ins {u_ddr_island/u_memory/u_arbiter} -max_paths 2048 -max_common_paths 1
report_timing -removal -mod_ins {u_ddr_island/u_memory/u_arbiter} -max_paths 2048 -max_common_paths 1
report_timing -setup -mod_ins {u_ddr_island/u_memory/u_burst/memory} -max_paths 2048 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_memory/u_burst/memory} -max_paths 2048 -max_common_paths 1
report_timing -recovery -mod_ins {u_ddr_island/u_memory/u_burst/memory} -max_paths 2048 -max_common_paths 1
report_timing -removal -mod_ins {u_ddr_island/u_memory/u_burst/memory} -max_paths 2048 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/gen_falling_status.fault_published*}] -to [get_regs {u_ddr_island/u_memory/u_burst/fault_s1*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/gen_falling_status.fault_published*}] -to [get_regs {u_ddr_island/u_memory/u_burst/fault_s1*}] -max_paths 32 -max_common_paths 1
report_timing -setup -from [get_regs {u_ddr_island/u_memory/u_burst/gen_falling_status.calib_published*}] -to [get_regs {u_ddr_island/u_memory/u_burst/calib_s1*}] -max_paths 32 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_memory/u_burst/gen_falling_status.calib_published*}] -to [get_regs {u_ddr_island/u_memory/u_burst/calib_s1*}] -max_paths 32 -max_common_paths 1
report_timing -recovery -to [get_regs {u_ddr_island/u_memory/u_burst/gen_falling_status.*}] -max_paths 32 -max_common_paths 1
report_timing -removal -to [get_regs {u_ddr_island/u_memory/u_burst/gen_falling_status.*}] -max_paths 32 -max_common_paths 1

// Direct-output metadata and owner-state evidence. Resolve selectors after routing.
report_timing -setup -from [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/reply_metadata*}] -to [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/available_*}] -max_paths 64 -max_common_paths 1
report_timing -hold -from [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/reply_metadata*}] -to [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/available_*}] -max_paths 64 -max_common_paths 1
report_timing -setup -to [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/raw_*}] -max_paths 128 -max_common_paths 1
report_timing -hold -to [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/raw_*}] -max_paths 128 -max_common_paths 1
report_timing -recovery -to [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/raw_*}] -max_paths 128 -max_common_paths 1
report_timing -removal -to [get_regs {u_ddr_island/u_service/u_packet/u_mailbox/raw_*}] -max_paths 128 -max_common_paths 1

// Opt-in stream receivers require independent routed evidence.
report_timing -setup -mod_ins {u_ddr_island/u_read_stream} -max_paths 2048 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_read_stream} -max_paths 2048 -max_common_paths 1
report_timing -recovery -mod_ins {u_ddr_island/u_read_stream} -max_paths 2048 -max_common_paths 1
report_timing -removal -mod_ins {u_ddr_island/u_read_stream} -max_paths 2048 -max_common_paths 1
report_timing -setup -mod_ins {u_ddr_island/u_read_stream/u_stream} -max_paths 2048 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_read_stream/u_stream} -max_paths 2048 -max_common_paths 1
report_timing -recovery -mod_ins {u_ddr_island/u_read_stream/u_stream} -max_paths 2048 -max_common_paths 1
report_timing -removal -mod_ins {u_ddr_island/u_read_stream/u_stream} -max_paths 2048 -max_common_paths 1
report_timing -setup -mod_ins {u_ddr_island/u_read_stream/u_memory_owner} -max_paths 2048 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_read_stream/u_memory_owner} -max_paths 2048 -max_common_paths 1
report_timing -recovery -mod_ins {u_ddr_island/u_read_stream/u_memory_owner} -max_paths 2048 -max_common_paths 1
report_timing -removal -mod_ins {u_ddr_island/u_read_stream/u_memory_owner} -max_paths 2048 -max_common_paths 1
report_timing -setup -mod_ins {u_ddr_island/u_service/u_backend/host_memory_burst.host_adapter} -max_paths 2048 -max_common_paths 1
report_timing -hold -mod_ins {u_ddr_island/u_service/u_backend/host_memory_burst.host_adapter} -max_paths 2048 -max_common_paths 1
report_timing -recovery -mod_ins {u_ddr_island/u_service/u_backend/host_memory_burst.host_adapter} -max_paths 2048 -max_common_paths 1
report_timing -removal -mod_ins {u_ddr_island/u_service/u_backend/host_memory_burst.host_adapter} -max_paths 2048 -max_common_paths 1
report_timing -setup -mod_ins {u_native_h2c_completion} -max_paths 2048 -max_common_paths 1
report_timing -hold -mod_ins {u_native_h2c_completion} -max_paths 2048 -max_common_paths 1
report_timing -recovery -mod_ins {u_native_h2c_completion} -max_paths 2048 -max_common_paths 1
report_timing -removal -mod_ins {u_native_h2c_completion} -max_paths 2048 -max_common_paths 1
report_timing -setup -mod_ins {chn_loop_i[0].u_tlp_rq} -max_paths 2048 -max_common_paths 1
report_timing -hold -mod_ins {chn_loop_i[0].u_tlp_rq} -max_paths 2048 -max_common_paths 1
report_timing -recovery -mod_ins {chn_loop_i[0].u_tlp_rq} -max_paths 2048 -max_common_paths 1
report_timing -removal -mod_ins {chn_loop_i[0].u_tlp_rq} -max_paths 2048 -max_common_paths 1
report_timing -setup -mod_ins {chn_loop_i[0].u_tlp_cpld_dec} -max_paths 2048 -max_common_paths 1
report_timing -hold -mod_ins {chn_loop_i[0].u_tlp_cpld_dec} -max_paths 2048 -max_common_paths 1
report_timing -recovery -mod_ins {chn_loop_i[0].u_tlp_cpld_dec} -max_paths 2048 -max_common_paths 1
report_timing -removal -mod_ins {chn_loop_i[0].u_tlp_cpld_dec} -max_paths 2048 -max_common_paths 1
report_timing -setup -to [get_pins {u_ddr_island/u_service/u_backend/host_memory_burst.host_adapter/wide_payload.data_*/D}] -max_paths 2048 -max_common_paths 1
report_timing -setup -to [get_pins {u_ddr_island/u_service/u_backend/host_memory_burst.host_adapter/wide_payload.data_*/CE}] -max_paths 2048 -max_common_paths 1
report_timing -setup -to [get_pins {u_ddr_island/u_read_stream/u_stream/completion_*/D}] -max_paths 2048 -max_common_paths 1
report_timing -setup -from [get_pins {u_ddr_island/u_read_stream/u_stream/completion_*/Q}] -to [get_pins {u_ddr_island/u_read_stream/u_stream/done_bytes_*/D u_ddr_island/u_read_stream/u_stream/done_error_*/D}] -max_paths 2048 -max_common_paths 1
report_timing -setup -to [get_pins {u_native_h2c_completion/fault*/CE}] -max_paths 2048 -max_common_paths 1
report_timing -hold -to [get_pins {u_ddr_island/u_service/u_backend/host_memory_burst.host_adapter/wide_payload.data_*/D}] -max_paths 2048 -max_common_paths 1
report_timing -hold -to [get_pins {u_ddr_island/u_service/u_backend/host_memory_burst.host_adapter/wide_payload.data_*/CE}] -max_paths 2048 -max_common_paths 1
report_timing -hold -to [get_pins {u_ddr_island/u_read_stream/u_stream/completion_*/D}] -max_paths 2048 -max_common_paths 1
report_timing -hold -from [get_pins {u_ddr_island/u_read_stream/u_stream/completion_*/Q}] -to [get_pins {u_ddr_island/u_read_stream/u_stream/done_bytes_*/D u_ddr_island/u_read_stream/u_stream/done_error_*/D}] -max_paths 2048 -max_common_paths 1
report_timing -hold -to [get_pins {u_native_h2c_completion/fault*/CE}] -max_paths 2048 -max_common_paths 1
report_timing -setup -to [get_pins {u_ddr_island/u_read_stream/u_stream/done_s1*/D}] -max_paths 2048 -max_common_paths 1
report_timing -setup -to [get_pins {u_ddr_island/u_read_stream/u_stream/release_s1*/D}] -max_paths 2048 -max_common_paths 1
report_timing -setup -to [get_pins {u_ddr_island/u_read_stream/u_stream/p_completed*/D u_ddr_island/u_read_stream/u_stream/p_completed*/CE u_ddr_island/u_read_stream/u_stream/p_error*/D u_ddr_island/u_read_stream/u_stream/p_error*/CE u_ddr_island/u_read_stream/u_stream/done_toggle*/D u_ddr_island/u_read_stream/u_stream/done_toggle*/CE u_ddr_island/u_read_stream/u_stream/p_fault*/D u_ddr_island/u_read_stream/u_stream/p_fault*/CE u_ddr_island/u_read_stream/u_stream/completion_failure_pending*/D u_ddr_island/u_read_stream/u_stream/completion_failure_pending*/CE u_ddr_island/u_read_stream/u_stream/completion_success_pending*/D u_ddr_island/u_read_stream/u_stream/completion_success_pending*/CE u_ddr_island/u_read_stream/u_stream/completion_notified*/D u_ddr_island/u_read_stream/u_stream/completion_notified*/CE u_ddr_island/u_read_stream/u_stream/observed_error*/D u_ddr_island/u_read_stream/u_stream/observed_error*/CE}] -max_paths 2048 -max_common_paths 1
report_timing -setup -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/next_pull_row*/D u_ddr_island/u_service/u_packet/u_mailbox/next_pull_row*/CE u_ddr_island/u_service/u_packet/u_mailbox/pull_rows*/D u_ddr_island/u_service/u_packet/u_mailbox/pull_rows*/CE}] -max_paths 2048 -max_common_paths 1
report_timing -setup -to [get_pins {u_ddr_island/u_service/u_backend/host_memory_burst.host_adapter/address*/D u_ddr_island/u_service/u_backend/host_memory_burst.host_adapter/address*/CE}] -max_paths 2048 -max_common_paths 1
report_timing -hold -to [get_pins {u_ddr_island/u_read_stream/u_stream/done_s1*/D}] -max_paths 2048 -max_common_paths 1
report_timing -hold -to [get_pins {u_ddr_island/u_read_stream/u_stream/release_s1*/D}] -max_paths 2048 -max_common_paths 1
report_timing -hold -to [get_pins {u_ddr_island/u_read_stream/u_stream/p_completed*/D u_ddr_island/u_read_stream/u_stream/p_completed*/CE u_ddr_island/u_read_stream/u_stream/p_error*/D u_ddr_island/u_read_stream/u_stream/p_error*/CE u_ddr_island/u_read_stream/u_stream/done_toggle*/D u_ddr_island/u_read_stream/u_stream/done_toggle*/CE u_ddr_island/u_read_stream/u_stream/p_fault*/D u_ddr_island/u_read_stream/u_stream/p_fault*/CE u_ddr_island/u_read_stream/u_stream/completion_failure_pending*/D u_ddr_island/u_read_stream/u_stream/completion_failure_pending*/CE u_ddr_island/u_read_stream/u_stream/completion_success_pending*/D u_ddr_island/u_read_stream/u_stream/completion_success_pending*/CE u_ddr_island/u_read_stream/u_stream/completion_notified*/D u_ddr_island/u_read_stream/u_stream/completion_notified*/CE u_ddr_island/u_read_stream/u_stream/observed_error*/D u_ddr_island/u_read_stream/u_stream/observed_error*/CE}] -max_paths 2048 -max_common_paths 1
report_timing -hold -to [get_pins {u_ddr_island/u_service/u_packet/u_mailbox/next_pull_row*/D u_ddr_island/u_service/u_packet/u_mailbox/next_pull_row*/CE u_ddr_island/u_service/u_packet/u_mailbox/pull_rows*/D u_ddr_island/u_service/u_packet/u_mailbox/pull_rows*/CE}] -max_paths 2048 -max_common_paths 1
report_timing -hold -to [get_pins {u_ddr_island/u_service/u_backend/host_memory_burst.host_adapter/address*/D u_ddr_island/u_service/u_backend/host_memory_burst.host_adapter/address*/CE}] -max_paths 2048 -max_common_paths 1
report_timing -setup -mod_ins {u_native_tx_elastic} -max_paths 2048 -max_common_paths 1
report_timing -hold -mod_ins {u_native_tx_elastic} -max_paths 2048 -max_common_paths 1
report_timing -recovery -mod_ins {u_native_tx_elastic} -max_paths 2048 -max_common_paths 1
report_timing -removal -mod_ins {u_native_tx_elastic} -max_paths 2048 -max_common_paths 1
report_timing -setup -to [get_pins {u_native_tx_elastic/slot0*/D u_native_tx_elastic/slot1*/D}] -max_paths 2048 -max_common_paths 1
report_timing -setup -to [get_pins {u_native_tx_elastic/mux_link_up*/D u_native_tx_elastic/mux_link_up*/CE u_native_tx_elastic/mux_link_up*/RESET}] -max_paths 2048 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_tx_elastic/read_pointer*/D u_native_tx_elastic/read_pointer*/CE u_native_tx_elastic/used*/D u_native_tx_elastic/used*/CE}] -max_paths 2048 -max_common_paths 1
report_timing -hold -to [get_pins {u_native_tx_elastic/slot0*/D u_native_tx_elastic/slot1*/D}] -max_paths 2048 -max_common_paths 1
report_timing -hold -to [get_pins {u_native_tx_elastic/mux_link_up*/D u_native_tx_elastic/mux_link_up*/CE u_native_tx_elastic/mux_link_up*/RESET}] -max_paths 2048 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_tx_elastic/read_pointer*/D u_native_tx_elastic/read_pointer*/CE u_native_tx_elastic/used*/D u_native_tx_elastic/used*/CE}] -max_paths 2048 -max_common_paths 1
report_timing -setup -to [get_pins {u_tl_tx/np_sel*/D u_tl_tx/p_sel*/D u_tl_tx/port_sel*/D u_tl_tx/tx_np_grant_r*/D u_tl_tx/tx_p_grant_r*/D u_tl_tx/tx_wr_fsm*/D}] -max_paths 2048 -max_common_paths 1
report_timing -setup -to [get_pins {u_tl_tx/np_sel*/CE u_tl_tx/p_sel*/CE u_tl_tx/port_sel*/CE u_tl_tx/tx_np_grant_r*/CE u_tl_tx/tx_p_grant_r*/CE u_tl_tx/tx_wr_fsm*/CE}] -max_paths 2048 -max_common_paths 1
report_timing -hold -to [get_pins {u_tl_tx/np_sel*/D u_tl_tx/p_sel*/D u_tl_tx/port_sel*/D u_tl_tx/tx_np_grant_r*/D u_tl_tx/tx_p_grant_r*/D u_tl_tx/tx_wr_fsm*/D}] -max_paths 2048 -max_common_paths 1
report_timing -hold -to [get_pins {u_tl_tx/np_sel*/CE u_tl_tx/p_sel*/CE u_tl_tx/port_sel*/CE u_tl_tx/tx_np_grant_r*/CE u_tl_tx/tx_p_grant_r*/CE u_tl_tx/tx_wr_fsm*/CE}] -max_paths 2048 -max_common_paths 1
report_timing -recovery -to [get_pins {u_tl_tx/np_sel*/CLEAR u_tl_tx/p_sel*/CLEAR u_tl_tx/port_sel*/CLEAR u_tl_tx/tx_np_grant_r*/CLEAR u_tl_tx/tx_p_grant_r*/CLEAR u_tl_tx/tx_wr_fsm*/CLEAR}] -max_paths 2048 -max_common_paths 1
report_timing -removal -to [get_pins {u_tl_tx/np_sel*/CLEAR u_tl_tx/p_sel*/CLEAR u_tl_tx/port_sel*/CLEAR u_tl_tx/tx_np_grant_r*/CLEAR u_tl_tx/tx_p_grant_r*/CLEAR u_tl_tx/tx_wr_fsm*/CLEAR}] -max_paths 2048 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_cmd_if/reg_rd_data_31_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_cmd_if/reg_rd_data_31_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/drain_cycles_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/drain_cycles_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/drain_cycles_0_s0/CE}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/drain_cycles_0_s0/CE}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/drain_cycles_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/drain_cycles_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/drain_cycles_1_s0/CE}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/drain_cycles_1_s0/CE}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/drain_cycles_2_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/drain_cycles_2_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/drain_cycles_2_s0/CE}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/drain_cycles_2_s0/CE}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/ingress_unowned_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/ingress_unowned_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/pending_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/pending_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/pending_s0/CE}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/pending_s0/CE}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/request_valid_stage_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_WAIT0}] -to [get_pins {u_native_h2c_completion/request_valid_stage_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[63]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[63]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[63]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[63]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[63]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[63]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[63]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[63]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[63]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[63]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[63]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[63]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[63]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[63]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[48]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[48]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[48]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[48]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[48]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[48]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[48]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[48]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[48]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[48]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[48]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[48]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[48]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[48]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[49]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[49]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[49]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[49]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[49]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[49]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[49]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[49]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[49]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[49]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[49]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[49]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[49]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[49]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[50]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[50]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[50]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[50]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[50]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[50]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[50]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[50]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[50]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[50]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[50]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[50]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[50]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[50]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[51]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[51]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[51]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[51]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[51]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[51]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[51]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[51]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[51]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[51]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[51]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[51]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[51]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[51]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[52]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[52]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[52]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[52]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[52]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[52]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[52]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[52]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[52]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[52]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[52]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[52]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[52]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[52]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[53]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[53]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[53]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[53]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[53]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[53]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[53]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[53]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[53]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[53]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[53]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[53]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[53]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[53]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[54]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[54]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[54]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[54]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[54]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[54]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[54]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[54]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[54]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[54]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[54]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[54]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[54]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[54]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[55]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[55]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[55]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[55]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[55]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[55]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[55]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[55]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[55]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[55]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[55]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[55]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[55]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[55]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[56]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[56]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[56]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[56]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[56]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[56]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[56]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[56]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[56]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[56]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[56]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[56]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[56]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[56]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[57]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[57]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[57]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[57]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[57]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[57]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[57]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[57]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[57]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[57]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[57]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[57]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[57]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[57]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[58]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[58]}] -to [get_pins {u_tl_tx/np_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[58]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[58]}] -to [get_pins {u_tl_tx/p_sel_3_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[58]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[58]}] -to [get_pins {u_tl_tx/port_sel_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[58]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[58]}] -to [get_pins {u_tl_tx/port_sel_1_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[58]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[58]}] -to [get_pins {u_tl_tx/tx_np_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[58]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[58]}] -to [get_pins {u_tl_tx/tx_p_grant_r_0_s6/D}] -max_paths 1 -max_common_paths 1
report_timing -setup -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[58]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
report_timing -hold -from [get_pins {u_pcie_ctrl/gtr12_pmac_inst/TL_TX_CREDITS0[58]}] -to [get_pins {u_tl_tx/tx_wr_fsm_0_s0/D}] -max_paths 1 -max_common_paths 1
