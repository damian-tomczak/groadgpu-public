`timescale 1ns / 1ps

// Recovery control stays in the XDMA clock/reset domain. All four status
// inputs must already be synchronized to clk. "drained" is an acknowledgement
// from the isolation bridge: isolation has arrived, and neither accepted nor
// offered AXI transactions remain. It must be low while isolation is inactive.
module mygpu_recovery_controller #(
    parameter integer TIMEOUT_CYCLES = 250000000,
    parameter integer MIN_HOLD_CYCLES = 64,
    parameter integer RESET_STABLE_CYCLES = 8,
    parameter integer GUARD_CYCLES = 8
) (
    input wire clk,
    input wire resetn,
    input wire request,
    input wire drained,
    input wire fault,
    input wire gpu_resetn,
    input wire tmu_resetn,
    output reg isolate,
    output reg reset_hold,
    output wire [31:0] status,
    output reg [31:0] generation,
    output reg [31:0] failure_reason,
    output reg [31:0] elapsed
);

    localparam [2:0] ST_IDLE = 3'd0;
    localparam [2:0] ST_DRAIN = 3'd1;
    localparam [2:0] ST_HOLD = 3'd2;
    localparam [2:0] ST_RELEASE = 3'd3;
    localparam [2:0] ST_GUARD = 3'd4;
    localparam [2:0] ST_DONE = 3'd5;
    localparam [2:0] ST_FAILED = 3'd6;

    // Parameters are positive cycle counts; the comparisons below count the
    // first full cycle in each phase as cycle one.
    localparam [31:0] TIMEOUT_LAST = TIMEOUT_CYCLES - 1;
    localparam [31:0] HOLD_LAST = MIN_HOLD_CYCLES - 1;
    localparam [31:0] STABLE_LAST = RESET_STABLE_CYCLES - 1;
    localparam [31:0] GUARD_LAST = GUARD_CYCLES - 1;

    reg [2:0] state;
    reg [31:0] phase_cycles;
    reg [31:0] stable_cycles;
    reg drain_seen_low;
    reg reset_started;
    reg done_latched;
    wire busy = state == ST_DRAIN || state == ST_HOLD ||
                state == ST_RELEASE || state == ST_GUARD;

    assign status = {25'd0, fault, drained, reset_hold, isolate,
                     state == ST_FAILED, done_latched, busy};

    task fail_recovery;
        input [31:0] reason;
        begin
            state <= ST_FAILED;
            failure_reason <= reason;
            isolate <= 1'b1;
            // Before a confirmed drain, only isolate: resetting a master with
            // accepted AW/W/AR traffic could strand the shared DDR fabric.
            // Once reset began, retain/reassert it while isolation is intact.
            reset_hold <= reset_started;
        end
    endtask

    always @(posedge clk) begin
        if (!resetn) begin
            state <= ST_IDLE;
            phase_cycles <= 32'd0;
            stable_cycles <= 32'd0;
            drain_seen_low <= 1'b0;
            reset_started <= 1'b0;
            done_latched <= 1'b0;
            isolate <= 1'b0;
            reset_hold <= 1'b0;
            generation <= 32'd0;
            failure_reason <= 32'd0;
            elapsed <= 32'd0;
        end else if (state != ST_FAILED) begin
            if (busy && elapsed != 32'hffff_ffff)
                elapsed <= elapsed + 32'd1;

            if (fault) begin
                fail_recovery(32'd4);
            end else begin
                case (state)
                    ST_IDLE, ST_DONE: begin
                        if (request) begin
                            state <= ST_DRAIN;
                            isolate <= 1'b1;
                            reset_hold <= 1'b0;
                            phase_cycles <= 32'd0;
                            stable_cycles <= 32'd0;
                            drain_seen_low <= !drained;
                            reset_started <= 1'b0;
                            done_latched <= 1'b0;
                            failure_reason <= 32'd0;
                            elapsed <= 32'd0;
                        end
                    end

                    ST_DRAIN: begin
                        if (!drained)
                            drain_seen_low <= 1'b1;
                        if (drain_seen_low && drained) begin
                            state <= ST_HOLD;
                            reset_hold <= 1'b1;
                            reset_started <= 1'b1;
                            phase_cycles <= 32'd0;
                        end else if (phase_cycles >= TIMEOUT_LAST) begin
                            fail_recovery(32'd1);
                        end else begin
                            phase_cycles <= phase_cycles + 32'd1;
                        end
                    end

                    ST_HOLD: begin
                        if (!drained) begin
                            fail_recovery(32'd4);
                        end else if (!gpu_resetn && !tmu_resetn &&
                                     phase_cycles >= HOLD_LAST) begin
                            state <= ST_RELEASE;
                            reset_hold <= 1'b0;
                            phase_cycles <= 32'd0;
                            stable_cycles <= 32'd0;
                        end else if (phase_cycles >= TIMEOUT_LAST) begin
                            fail_recovery(32'd2);
                        end else begin
                            phase_cycles <= phase_cycles + 32'd1;
                        end
                    end

                    ST_RELEASE: begin
                        if (!drained) begin
                            fail_recovery(32'd4);
                        end else if (gpu_resetn && tmu_resetn &&
                                     stable_cycles >= STABLE_LAST) begin
                            state <= ST_GUARD;
                            isolate <= 1'b0;
                            phase_cycles <= 32'd0;
                            // Traffic can resume after isolation is released.
                            // A later fault must obtain a fresh drain before
                            // any further reset; terminal failure does not try.
                            reset_started <= 1'b0;
                        end else if (phase_cycles >= TIMEOUT_LAST) begin
                            fail_recovery(32'd3);
                        end else begin
                            phase_cycles <= phase_cycles + 32'd1;
                            if (gpu_resetn && tmu_resetn)
                                stable_cycles <= stable_cycles + 32'd1;
                            else
                                stable_cycles <= 32'd0;
                        end
                    end

                    ST_GUARD: begin
                        // The registered drained acknowledgement goes low
                        // only after the GPU domain observes isolate release.
                        // A fixed delay cannot prove that a stopped GPU clock
                        // propagated release, even if resetn still reads high.
                        if (!gpu_resetn || !tmu_resetn) begin
                            fail_recovery(32'd3);
                        end else if (!drained && phase_cycles >= GUARD_LAST) begin
                            state <= ST_DONE;
                            done_latched <= 1'b1;
                            generation <= generation + 32'd1;
                        end else if (phase_cycles >= TIMEOUT_LAST) begin
                            // Work could have resumed since isolate fell:
                            // fail_recovery must not reassert reset here.
                            fail_recovery(32'd3);
                        end else begin
                            phase_cycles <= phase_cycles + 32'd1;
                        end
                    end

                    default: fail_recovery(32'd4);
                endcase
            end
        end
        // FAILED is terminal until the base XDMA reset. Preserve the first
        // failure, generation and elapsed time even if software retries.
    end

endmodule
