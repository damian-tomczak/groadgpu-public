// Passive DDR-only diagnostics. None of these outputs controls DDR or PCIe.
// The ref clock must keep running if the DDR application's clock stops.
module pcie_ddr_diagnostics #(
    parameter integer CALIBRATION_TIMEOUT_REF_CYCLES = 100000000
)(
    input wire ref_clk, rst_n, app_clk, app_reset, controller_reset_n,
    input wire [4:0] status_sync,
    input wire lock_seen, calibration_seen, island_failed,
    input wire [31:0] calibration_watchdog,
    input wire calibrated, dma_fault, dma_busy,
    input wire test_busy, test_done, test_pass, test_fail,
    input wire [3:0] test_error, test_phase,
    input wire [31:0] first_bad_address, write_beats, read_beats,
    input wire [31:0] desc_addr, status_bytes,
    input wire [15:0] desc_tag, status_tag,
    input wire [3:0] status_code,
    input wire status_valid, status_ready,
    input wire desc_valid, desc_ready, desc_write,
    input wire m_valid, m_ready, m_last,
    output wire [511:0] diagnostic
);
    // These are the existing board monitor predicates, not new fault policy.
    // Keep all simultaneous causes: first_reason_mask is immutable, whereas
    // accumulated_reason_mask records later observed causes in this epoch.
    wire calibrated_before_or_now = calibration_seen || status_sync[2];
    wire [7:0] current_reason_mask = {
        2'b00,
        calibrated_before_or_now && status_sync[4],
        calibrated_before_or_now && !status_sync[2],
        calibrated_before_or_now && !controller_reset_n,
        lock_seen && !status_sync[3],
        status_sync[0],
        !calibration_seen && !status_sync[2] &&
            calibration_watchdog >= CALIBRATION_TIMEOUT_REF_CYCLES-1
    };
    wire [31:0] live_ref_status = {
        23'd0, island_failed, calibration_seen, lock_seen,
        controller_reset_n, status_sync
    };

    // APP mailbox is written once and held until board reset. In particular,
    // app_reset must NOT discard evidence while a receiver publication waits.
    // A PASS before a later failure never closes the failure mailbox. Wait for
    // BIST's published test_fail: dma_fault can precede its error_code by an
    // APP edge, and must not freeze a misleading error_code=0 first record.
    // A DMA-only failure/reset with no BIST publication leaves this invalid;
    // the independent reference-domain reason mask still reports that fault.
    reg app_fault_latched = 1'b0;
    reg app_pass_seen = 1'b0;
    reg [3:0] previous_phase = 4'd0;
    reg [223:0] app_snapshot = 224'd0;
    wire [31:0] app_meta = {
        m_last, m_ready, m_valid, desc_write, desc_ready, desc_valid,
        status_ready, status_valid, test_fail, test_pass, test_done, test_busy,
        dma_fault, dma_busy, calibrated, app_reset,
        status_code, previous_phase, test_phase, test_error
    };
    always @(posedge app_clk or negedge rst_n) begin
        if (!rst_n) begin
            app_fault_latched <= 1'b0;
            app_pass_seen <= 1'b0;
            previous_phase <= 4'd0;
            app_snapshot <= 224'd0;
        end else if (!app_reset) begin
            if (test_phase !== 4'd6)
                previous_phase <= test_phase;
            if (test_pass)
                app_pass_seen <= 1'b1;
            if (!app_fault_latched && test_fail) begin
                app_fault_latched <= 1'b1;
                app_snapshot <= {
                    desc_tag, status_tag, status_bytes, desc_addr,
                    read_beats, write_beats, first_bad_address, app_meta
                };
            end
        end
    end

    // Only persistent one-bit publication flags pass through synchronizers.
    // The 224-bit mailbox is NOT independently synchronized bit by bit: the
    // source holds it immutable, and the receiver waits an extra settle edge
    // after observing the two-stage token before copying the complete bundle.
    (* ASYNC_REG="TRUE" *) reg app_fault_meta = 1'b0;
    (* ASYNC_REG="TRUE" *) reg app_fault_sync = 1'b0;
    (* ASYNC_REG="TRUE" *) reg pass_seen_meta = 1'b0;
    (* ASYNC_REG="TRUE" *) reg pass_seen_sync = 1'b0;
    reg app_settle_pending = 1'b0;
    reg app_fault_valid_ref = 1'b0;
    reg [223:0] app_snapshot_ref = 224'd0;
    always @(posedge ref_clk or negedge rst_n) begin
        if (!rst_n) begin
            app_fault_meta <= 1'b0;
            app_fault_sync <= 1'b0;
            pass_seen_meta <= 1'b0;
            pass_seen_sync <= 1'b0;
            app_settle_pending <= 1'b0;
            app_fault_valid_ref <= 1'b0;
            app_snapshot_ref <= 224'd0;
        end else begin
            app_fault_meta <= app_fault_latched;
            app_fault_sync <= app_fault_meta;
            pass_seen_meta <= app_pass_seen;
            pass_seen_sync <= pass_seen_meta;
            if (!app_fault_valid_ref && app_fault_sync) begin
                if (app_settle_pending) begin
                    app_snapshot_ref <= app_snapshot;
                    app_fault_valid_ref <= 1'b1;
                end else begin
                    app_settle_pending <= 1'b1;
                end
            end
        end
    end

    reg [31:0] ref_tick = 32'd0;
    reg first_valid = 1'b0;
    reg [7:0] first_reason_mask = 8'd0;
    reg [7:0] accumulated_reason_mask = 8'd0;
    reg [31:0] first_ref_tick = 32'd0;
    reg [31:0] first_ref_status = 32'd0;
    reg [31:0] first_calibration_watchdog = 32'd0;
    reg first_calibration_valid = 1'b0;
    reg [31:0] first_calibration_tick = 32'd0;
    always @(posedge ref_clk or negedge rst_n) begin
        if (!rst_n) begin
            ref_tick <= 32'd0;
            first_valid <= 1'b0;
            first_reason_mask <= 8'd0;
            accumulated_reason_mask <= 8'd0;
            first_ref_tick <= 32'd0;
            first_ref_status <= 32'd0;
            first_calibration_watchdog <= 32'd0;
            first_calibration_valid <= 1'b0;
            first_calibration_tick <= 32'd0;
        end else begin
            ref_tick <= ref_tick + 1'b1;
            accumulated_reason_mask <= accumulated_reason_mask | current_reason_mask;
            if (!first_valid && (|current_reason_mask)) begin
                first_valid <= 1'b1;
                first_reason_mask <= current_reason_mask;
                first_ref_tick <= ref_tick;
                first_ref_status <= live_ref_status;
                first_calibration_watchdog <= calibration_watchdog;
            end
            if (!first_calibration_valid && status_sync[2]) begin
                first_calibration_valid <= 1'b1;
                first_calibration_tick <= ref_tick;
            end
        end
    end

    // Little-index DWORD layout. APP words are explicitly absent until the
    // held mailbox has been received. Live ref-domain words remain readable
    // even with no APP clock, no calibration or no APP failure publication.
    assign diagnostic[0*32+:32] = 32'h44445231;
    assign diagnostic[1*32+:32] = {
        8'd1, accumulated_reason_mask, first_reason_mask,
        4'd0, island_failed, pass_seen_sync, app_fault_valid_ref, first_valid
    };
    assign diagnostic[2*32+:32] = first_ref_tick;
    assign diagnostic[3*32+:32] = first_ref_status;
    assign diagnostic[4*32+:32] = first_calibration_watchdog;
    assign diagnostic[5*32+:32] = app_fault_valid_ref ? app_snapshot_ref[0*32+:32] : 32'd0;
    assign diagnostic[6*32+:32] = app_fault_valid_ref ? app_snapshot_ref[1*32+:32] : 32'd0;
    assign diagnostic[7*32+:32] = app_fault_valid_ref ? app_snapshot_ref[2*32+:32] : 32'd0;
    assign diagnostic[8*32+:32] = app_fault_valid_ref ? app_snapshot_ref[3*32+:32] : 32'd0;
    assign diagnostic[9*32+:32] = app_fault_valid_ref ? app_snapshot_ref[4*32+:32] : 32'd0;
    assign diagnostic[10*32+:32] = app_fault_valid_ref ? app_snapshot_ref[5*32+:32] : 32'd0;
    assign diagnostic[11*32+:32] = ref_tick;
    assign diagnostic[12*32+:32] = calibration_watchdog;
    assign diagnostic[13*32+:32] = live_ref_status;
    assign diagnostic[14*32+:32] = first_calibration_tick;
    assign diagnostic[15*32+:32] = app_fault_valid_ref ? app_snapshot_ref[6*32+:32] : 32'd0;

    initial begin
        if (CALIBRATION_TIMEOUT_REF_CYCLES < 1)
            $fatal(1, "Diagnostic calibration timeout must be positive");
    end
endmodule
