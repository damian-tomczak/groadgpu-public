// Independent DDR qualification beside the byte-preserved PCIe 123A body.
// No status, reset or clock from this module feeds the PCIe design.
module pcie_ddr_island #(
    parameter logic [32:0] MEMORY_BYTES = 33'h040000000,
    parameter integer CONTIGUOUS_BYTES = 8192,
    parameter integer INCLUDE_SPARSE = 1,
    parameter integer BIST_TIMEOUT_CYCLES = 1000000,
    parameter integer CALIBRATION_TIMEOUT_REF_CYCLES = 100000000
)(
    input wire sys_clk_p, rst_n,
    output wire [511:0] diagnostic,
    output wire [511:0] mismatch_payload, mismatch_detail,
    output wire [511:0] pair_pages,
    output wire [2:0] ddr_status_led,
    output wire [14:0] ddr_addr,
    output wire [2:0] ddr_bank,
    output wire ddr_cs, ddr_ras, ddr_cas, ddr_we,
    output wire ddr_ck, ddr_ck_n, ddr_cke, ddr_odt, ddr_reset_n,
    output wire [3:0] ddr_dm,
    inout wire [31:0] ddr_dq,
    inout wire [3:0] ddr_dqs, ddr_dqs_n
);
    wire pll_lock, memory_clk, pll_stop, app_clk;
    wire controller_reset, controller_reset_n, app_reset;
    wire calibrated;
    // Preserve the manufacturer's PLL_STOP feedback. It controls the DDR
    // memory clock only; PCIe uses its original, separate PLL/divider/reset.
    Independent_DDR_PLL u_ddr_pll (
        .lock(pll_lock), .clkout0(), .clkout1(), .clkout2(memory_clk),
        .clkin(sys_clk_p), .reset(1'b0),
        .enclk0(1'b1), .enclk1(1'b1), .enclk2(pll_stop)
    );
    taau_reset_control u_reset (
        .ref_clk(sys_clk_p), .app_clk(app_clk),
        .external_reset_n(rst_n), .pll_lock(pll_lock),
        .controller_reset(controller_reset),
        .controller_reset_n(controller_reset_n), .app_reset(app_reset)
    );

    wire desc_valid, desc_ready, desc_write, s_valid, s_ready, s_last;
    wire [31:0] desc_addr, desc_bytes, s_keep;
    wire [15:0] desc_tag;
    wire [255:0] s_data;
    wire m_valid, m_ready, m_last;
    wire [255:0] m_data;
    wire [31:0] m_keep;
    wire status_valid, status_ready;
    wire [3:0] status_code;
    wire [15:0] status_tag;
    wire [31:0] status_bytes;
    wire dma_fault, dma_busy;
    wire test_busy, test_done, test_pass, test_fail;
    wire [3:0] test_error, test_phase;
    wire [31:0] first_bad_address, write_beats, read_beats;
    wire [255:0] diag_read_expected;
    wire diag_read_mismatch;
    // Explicit pair diagnostic: retained six-read terminal observation bank.
    wire [4607:0] pair_observation_records;
    wire [127:0] pair_observation_summary;
    wire pair_observation_closed;
    pcie_ddr_pair_bist #(
        .MEMORY_BYTES(MEMORY_BYTES), .TIMEOUT_CYCLES(BIST_TIMEOUT_CYCLES)
    ) u_bist (
        .clk(app_clk), .rst_n(rst_n), .app_reset(app_reset), .calib_complete(calibrated),
        .observation_records(pair_observation_records),
        .observation_summary(pair_observation_summary),
        .observation_closed(pair_observation_closed),
        .dma_fault(dma_fault), .test_busy(test_busy), .test_done(test_done),
        .test_pass(test_pass), .test_fail(test_fail), .phase(test_phase),
        .error_code(test_error), .first_bad_address(first_bad_address),
        .write_beats(write_beats), .read_beats(read_beats),
        .diag_read_expected(diag_read_expected), .diag_read_mismatch(diag_read_mismatch),
        .desc_valid(desc_valid), .desc_ready(desc_ready), .desc_write(desc_write),
        .desc_addr(desc_addr), .desc_bytes(desc_bytes), .desc_tag(desc_tag),
        .s_valid(s_valid), .s_ready(s_ready), .s_data(s_data), .s_keep(s_keep), .s_last(s_last),
        .m_valid(m_valid), .m_ready(m_ready), .m_data(m_data), .m_keep(m_keep), .m_last(m_last),
        .status_valid(status_valid), .status_ready(status_ready),
        .status_code(status_code), .status_tag(status_tag), .status_bytes(status_bytes)
    );

    wire [28:0] app_addr;
    wire [2:0] app_cmd;
    wire app_en, app_rdy, app_burst;
    wire [255:0] app_wdf_data, app_rd_data;
    wire [31:0] app_wdf_mask;
    wire app_wdf_wren, app_wdf_end, app_wdf_rdy, app_rd_data_valid, app_rd_data_end;
    frame_dma_ddr #(
        .MEMORY_BYTES(MEMORY_BYTES), .TIMEOUT_CYCLES(BIST_TIMEOUT_CYCLES)
    ) u_memory (
        .clk(app_clk), .rst(app_reset), .init_calib_complete(calibrated),
        .desc_valid(desc_valid), .desc_ready(desc_ready), .desc_write(desc_write),
        .desc_addr(desc_addr), .desc_bytes(desc_bytes), .desc_tag(desc_tag), .desc_range_error(1'b0),
        .s_valid(s_valid), .s_ready(s_ready), .s_data(s_data), .s_keep(s_keep), .s_last(s_last),
        .m_valid(m_valid), .m_ready(m_ready), .m_data(m_data), .m_keep(m_keep), .m_last(m_last),
        .status_valid(status_valid), .status_ready(status_ready),
        .status_code(status_code), .status_tag(status_tag), .status_bytes(status_bytes),
        .fault(dma_fault), .busy(dma_busy),
        .app_addr(app_addr), .app_cmd(app_cmd), .app_en(app_en), .app_rdy(app_rdy), .app_burst(app_burst),
        .app_wdf_data(app_wdf_data), .app_wdf_mask(app_wdf_mask),
        .app_wdf_wren(app_wdf_wren), .app_wdf_end(app_wdf_end), .app_wdf_rdy(app_wdf_rdy),
        .app_rd_data(app_rd_data), .app_rd_data_valid(app_rd_data_valid), .app_rd_data_end(app_rd_data_end)
    );
    D3_400 u_ddr3 (
        .clk(sys_clk_p), .memory_clk(memory_clk), .pll_lock(pll_lock),
        .pll_stop(pll_stop), .rst_n(controller_reset_n),
        .clk_out(app_clk), .ddr_rst(controller_reset), .init_calib_complete(calibrated),
        .cmd_ready(app_rdy), .cmd(app_cmd), .cmd_en(app_en), .addr(app_addr),
        .wr_data_rdy(app_wdf_rdy), .wr_data(app_wdf_data), .wr_data_en(app_wdf_wren),
        .wr_data_end(app_wdf_end), .wr_data_mask(app_wdf_mask),
        .rd_data(app_rd_data), .rd_data_valid(app_rd_data_valid), .rd_data_end(app_rd_data_end),
        .sr_req(1'b0), .ref_req(1'b0), .sr_ack(), .ref_ack(), .burst(app_burst),
        .O_ddr_addr(ddr_addr), .O_ddr_ba(ddr_bank), .O_ddr_cs_n(ddr_cs),
        .O_ddr_ras_n(ddr_ras), .O_ddr_cas_n(ddr_cas), .O_ddr_we_n(ddr_we),
        .O_ddr_clk(ddr_ck), .O_ddr_clk_n(ddr_ck_n), .O_ddr_cke(ddr_cke),
        .O_ddr_odt(ddr_odt), .O_ddr_reset_n(ddr_reset_n), .O_ddr_dqm(ddr_dm),
        .IO_ddr_dq(ddr_dq), .IO_ddr_dqs(ddr_dqs), .IO_ddr_dqs_n(ddr_dqs_n)
    );

    // Observation crosses into the always-running board clock, never PCIe.
    // Keep an epoch failure even if a local controller/PLL reset restarts BIST.
    // Thus a later successful retraining cannot silently erase an earlier fault.
    (* ASYNC_REG="TRUE" *) reg [4:0] status_meta=0, status_sync=0;
    reg lock_seen=0, calibration_seen=0, island_failed=0;
    reg [31:0] calibration_watchdog=0;
    always @(posedge sys_clk_p or negedge rst_n) begin
        if (!rst_n) begin
            status_meta<=0; status_sync<=0;
            lock_seen<=0; calibration_seen<=0; island_failed<=0;
            calibration_watchdog<=0;
        end else begin
            status_meta<={app_reset,pll_lock,calibrated&&!app_reset,test_pass,test_fail||dma_fault};
            status_sync<=status_meta;
            if (status_sync[3]) lock_seen<=1;
            if (status_sync[2]) calibration_seen<=1;
            // Calibration observed on the deadline wins over the timeout.
            if (!calibration_seen&&!status_sync[2]) begin
                if (calibration_watchdog>=CALIBRATION_TIMEOUT_REF_CYCLES-1)
                    island_failed<=1;
                else calibration_watchdog<=calibration_watchdog+1'b1;
            end
            // reference_release holds controller_reset_n low for three board
            // clocks even after a short PLL loss; do not rely on sampling the
            // raw PLL drop. app_reset similarly stretches DDR-only resets.
            if (status_sync[0] || (lock_seen&&!status_sync[3]) ||
                ((calibration_seen||status_sync[2])&&
                 (!controller_reset_n||!status_sync[2]||status_sync[4])))
                island_failed<=1;
        end
    end
    // Active-low physical LEDs: calibration, completed PASS, sticky FAIL.
    // PASS requires returned/compared data and status, not merely error==0.
    assign ddr_status_led=~{island_failed,
        status_sync[1]&&status_sync[2]&&!island_failed,status_sync[2]};

    // Observation only: this retained publication never controls DDR or PCIe.
    // It is pruned when unused; the explicit JTAG variant connects GAO core1.
    pcie_ddr_diagnostics #(
        .CALIBRATION_TIMEOUT_REF_CYCLES(CALIBRATION_TIMEOUT_REF_CYCLES)
    ) u_diagnostics (
        .ref_clk(sys_clk_p), .rst_n(rst_n), .app_clk(app_clk),
        .app_reset(app_reset), .controller_reset_n(controller_reset_n),
        .status_sync(status_sync), .lock_seen(lock_seen),
        .calibration_seen(calibration_seen), .island_failed(island_failed),
        .calibration_watchdog(calibration_watchdog), .calibrated(calibrated),
        .dma_fault(dma_fault), .dma_busy(dma_busy), .test_busy(test_busy),
        .test_done(test_done), .test_pass(test_pass), .test_fail(test_fail),
        .test_error(test_error), .test_phase(test_phase),
        .first_bad_address(first_bad_address), .write_beats(write_beats),
        .read_beats(read_beats), .desc_addr(desc_addr), .desc_tag(desc_tag),
        .status_code(status_code), .status_tag(status_tag), .status_bytes(status_bytes),
        .status_valid(status_valid), .status_ready(status_ready),
        .desc_valid(desc_valid), .desc_ready(desc_ready), .desc_write(desc_write),
        .m_valid(m_valid), .m_ready(m_ready), .m_last(m_last),
        .diagnostic(diagnostic)
    );
    // Separate immutable payload is sampled on the failing read handshake,
    // before BIST changes state and the bridge withdraws its returned data.
    pcie_ddr_mismatch_capture u_mismatch (
        .ref_clk(sys_clk_p), .rst_n(rst_n), .app_clk(app_clk),
        .app_reset(app_reset), .compare_failed(diag_read_mismatch),
        .test_fail(test_fail), .test_phase(test_phase),
        .calibrated(calibrated), .dma_fault(dma_fault),
        .observed_data(m_data), .expected_data(diag_read_expected),
        .byte_address(desc_addr), .write_beats(write_beats), .read_beats(read_beats),
        .read_keep(m_keep), .desc_tag(desc_tag),
        .read_valid(m_valid), .read_ready(m_ready), .read_last(m_last),
        .status_valid(status_valid), .status_ready(status_ready),
        .mismatch_payload(mismatch_payload), .mismatch_detail(mismatch_detail)
    );
    initial begin
        if (CALIBRATION_TIMEOUT_REF_CYCLES<1)
            $fatal(1,"DDR reference-clock calibration timeout must be positive");
    end
    // Publication is passive; it never controls the DDR or native PCIe path.
    pcie_ddr_pair_capture u_pair_capture (
        .ref_clk(sys_clk_p), .rst_n(rst_n), .app_clk(app_clk),
        .source_closed(pair_observation_closed),
        .source_records(pair_observation_records),
        .source_summary(pair_observation_summary), .pair_pages(pair_pages)
    );

endmodule
