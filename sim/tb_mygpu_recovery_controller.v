`timescale 1ns / 1ps

module tb_mygpu_recovery_controller;
    localparam integer TIMEOUT = 96;
    localparam integer HOLD = 64;
    localparam integer STABLE = 8;
    localparam integer GUARD = 8;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg request = 1'b0;
    reg drained = 1'b0;
    reg fault = 1'b0;
    reg gpu_resetn = 1'b1;
    reg tmu_resetn = 1'b1;
    wire isolate;
    wire reset_hold;
    wire [31:0] status, generation, failure_reason, elapsed;
    integer checks = 0;
    integer index;
    reg [31:0] held_elapsed;

    always #2 clk = ~clk;

    mygpu_recovery_controller #(
        .TIMEOUT_CYCLES(TIMEOUT), .MIN_HOLD_CYCLES(HOLD),
        .RESET_STABLE_CYCLES(STABLE), .GUARD_CYCLES(GUARD)
    ) dut (
        .clk(clk), .resetn(resetn), .request(request), .drained(drained),
        .fault(fault), .gpu_resetn(gpu_resetn), .tmu_resetn(tmu_resetn),
        .isolate(isolate), .reset_hold(reset_hold), .status(status),
        .generation(generation), .failure_reason(failure_reason),
        .elapsed(elapsed)
    );

    task tick;
        begin
            @(posedge clk);
            #1;
            checks = checks + 1;
            if (status[31:7] !== 25'd0 || status[6] !== fault ||
                status[5] !== drained || status[4] !== reset_hold ||
                status[3] !== isolate)
                $fatal(1, "FAIL status layout / live inputs");
            if (reset_hold && !isolate)
                $fatal(1, "FAIL reset escaped isolation");
        end
    endtask

    task ticks;
        input integer count;
        integer i;
        begin
            for (i = 0; i < count; i = i + 1)
                tick;
        end
    endtask

    task base_reset;
        begin
            @(negedge clk);
            resetn = 0;
            request = 0;
            drained = 0;
            fault = 0;
            gpu_resetn = 1;
            tmu_resetn = 1;
            ticks(3);
            @(negedge clk);
            resetn = 1;
            tick;
            if (status !== 0 || generation !== 0 || failure_reason !== 0 ||
                elapsed !== 0)
                $fatal(1, "FAIL base reset did not clear recovery state");
        end
    endtask

    task pulse_request;
        begin
            @(negedge clk);
            request = 1;
            tick;
            @(negedge clk);
            request = 0;
        end
    endtask

    task expect_draining;
        begin
            if (!status[0] || status[2:1] !== 2'd0 || !isolate || reset_hold)
                $fatal(1, "FAIL request did not wait in isolation for drain");
        end
    endtask

    task acknowledge_drain;
        begin
            @(negedge clk);
            drained = 1;
            tick;
            if (!reset_hold || !isolate || !status[0])
                $fatal(1, "FAIL fresh drained acknowledgement did not hold reset");
        end
    endtask

    task complete_hold;
        integer i;
        begin
            @(negedge clk);
            gpu_resetn = 0;
            tmu_resetn = 0;
            for (i = 1; i < HOLD; i = i + 1) begin
                tick;
                if (!reset_hold)
                    $fatal(1, "FAIL reset released before minimum hold (%0d)", i);
            end
            tick;
            if (reset_hold || !isolate || !status[0])
                $fatal(1, "FAIL minimum hold did not enter isolated release");
        end
    endtask

    task enter_guard;
        integer i;
        begin
            @(negedge clk);
            gpu_resetn = 1;
            tmu_resetn = 1;
            for (i = 1; i < STABLE; i = i + 1) begin
                tick;
                if (!isolate || reset_hold || !status[0])
                    $fatal(1, "FAIL isolation ended before stable reset release");
            end
            tick;
            if (isolate || reset_hold || !status[0] || status[1])
                $fatal(1, "FAIL stable release did not enter guard");
        end
    endtask

    task complete_release;
        begin
            enter_guard;
            @(negedge clk);
            drained = 0;
        end
    endtask

    task complete_guard;
        input [31:0] expected_generation;
        integer i;
        begin
            for (i = 1; i < GUARD; i = i + 1) begin
                tick;
                if (!status[0] || status[1] ||
                    generation !== expected_generation - 1)
                    $fatal(1, "FAIL generation/DONE advanced before guard");
            end
            tick;
            if (status !== 32'd2 || generation !== expected_generation ||
                failure_reason !== 0)
                $fatal(1, "FAIL successful recovery result");
            held_elapsed = elapsed;
            ticks(10);
            if (status !== 32'd2 || generation !== expected_generation ||
                elapsed !== held_elapsed)
                $fatal(1, "FAIL completed response was not stable");
        end
    endtask

    task expect_failure;
        input [31:0] expected_reason;
        input expected_hold;
        integer i;
        reg [31:0] saved_elapsed;
        reg [31:0] saved_generation;
        reg [4:0] saved_flags;
        begin
            for (i = 0; i <= TIMEOUT && !status[2]; i = i + 1)
                tick;
            if (!status[2] || status[0] || !isolate ||
                reset_hold !== expected_hold || failure_reason !== expected_reason)
                $fatal(1, "FAIL recovery failure reason/containment: status=%x reason=%0d expected=%0d",
                       status, failure_reason, expected_reason);
            saved_elapsed = elapsed;
            saved_generation = generation;
            saved_flags = status[4:0];
            // Late drain/reset acknowledgements, retries and later faults must
            // not erase the first failure or manufacture a successful reset.
            for (i = 0; i < 8; i = i + 1) begin
                @(negedge clk);
                request = i[0];
                drained = i[1];
                fault = i[2];
                gpu_resetn = i[0];
                tmu_resetn = !i[0];
                tick;
                if (status[4:0] !== saved_flags ||
                    generation !== saved_generation || elapsed !== saved_elapsed ||
                    failure_reason !== expected_reason)
                    $fatal(1, "FAIL terminal result changed after retry/late response");
            end
        end
    endtask

    initial begin
        base_reset;
        pulse_request;
        expect_draining;
        ticks(4);
        pulse_request; // A busy request cannot restart the timeout/generation.
        expect_draining;
        acknowledge_drain;
        complete_hold;
        complete_release;
        complete_guard(1);

        pulse_request;
        expect_draining;
        if (generation !== 1 || elapsed !== 0)
            $fatal(1, "FAIL repeat request reused completion or lost generation");
        acknowledge_drain;
        complete_hold;
        complete_release;
        complete_guard(2);

        base_reset;
        pulse_request;
        acknowledge_drain;
        request = 1; // Held throughout every busy phase, even the DONE edge.
        complete_hold;
        complete_release;
        ticks(GUARD);
        if (status !== 32'd2 || generation !== 1)
            $fatal(1, "FAIL busy requests disturbed reset/guard completion");
        @(negedge clk);
        request = 0;
        ticks(3);
        if (status !== 32'd2 || generation !== 1)
            $fatal(1, "FAIL busy request was queued for a later recovery");

        base_reset;
        @(negedge clk);
        drained = 1; // Stale pre-request acknowledgement must not start reset.
        pulse_request;
        ticks(5);
        expect_draining;
        @(negedge clk);
        drained = 0;
        tick;
        acknowledge_drain;
        complete_hold;
        complete_release;
        complete_guard(1);

        // A stopped GPU clock can leave the old high drained acknowledgement
        // latched after isolate has been commanded low. Guard time alone must
        // not manufacture successful recovery.
        base_reset;
        pulse_request;
        acknowledge_drain;
        complete_hold;
        enter_guard;
        ticks(GUARD + 3);
        if (!status[0] || status[1] || generation !== 0 || isolate || reset_hold)
            $fatal(1, "FAIL guard completed without isolation release acknowledgement");
        @(negedge clk);
        drained = 0;
        tick;
        if (status !== 32'd2 || generation !== 1)
            $fatal(1, "FAIL delayed release acknowledgement did not complete guard");

        base_reset;
        pulse_request;
        acknowledge_drain;
        complete_hold;
        enter_guard;
        ticks(TIMEOUT - 1);
        if (!status[0] || status[1] || generation !== 0)
            $fatal(1, "FAIL guard expired before final permitted acknowledgement");
        @(negedge clk);
        drained = 0;
        tick;
        if (status !== 32'd2 || generation !== 1)
            $fatal(1, "FAIL final permitted release acknowledgement rejected");

        base_reset;
        pulse_request;
        acknowledge_drain;
        complete_hold;
        enter_guard;
        expect_failure(3, 0);
        if (generation !== 0)
            $fatal(1, "FAIL missing isolation release acknowledgement advanced generation");

        base_reset;
        pulse_request;
        acknowledge_drain;
        complete_hold;
        complete_release;
        @(negedge clk);
        gpu_resetn = 0;
        tick;
        expect_failure(3, 0);

        base_reset;
        pulse_request;
        ticks(TIMEOUT - 2);
        pulse_request; // Ignored; cannot extend a nearly expired deadline.
        expect_failure(1, 0);
        if (elapsed !== TIMEOUT || generation !== 0)
            $fatal(1, "FAIL drain timeout deadline or generation");

        base_reset;
        @(negedge clk);
        drained = 1;
        pulse_request;
        expect_failure(1, 0); // High forever is not a fresh acknowledgement.

        base_reset;
        pulse_request;
        ticks(TIMEOUT - 1);
        acknowledge_drain; // The final permitted drain cycle is accepted.
        complete_hold;
        complete_release;
        complete_guard(1);

        base_reset;
        pulse_request;
        acknowledge_drain;
        @(negedge clk);
        gpu_resetn = 0; // TMU reset never asserts.
        expect_failure(2, 1);

        base_reset;
        pulse_request;
        acknowledge_drain;
        complete_hold;
        @(negedge clk);
        gpu_resetn = 1; // TMU reset never releases.
        expect_failure(3, 1);

        base_reset;
        pulse_request;
        acknowledge_drain;
        complete_hold;
        @(negedge clk);
        gpu_resetn = 1;
        tmu_resetn = 1;
        ticks(STABLE - 1);
        @(negedge clk);
        tmu_resetn = 0;
        request = 1; // Ignore busy request during release, including glitch.
        tick;
        @(negedge clk);
        request = 0;
        complete_release;
        complete_guard(1);

        for (index = 0; index < 6; index = index + 1) begin
            base_reset;
            if (index >= 1) pulse_request;
            if (index >= 2) acknowledge_drain;
            if (index >= 3) complete_hold;
            if (index >= 4) complete_release;
            if (index >= 5) complete_guard(1);
            @(negedge clk);
            fault = 1;
            request = 1; // Fault has priority even over a new idle request.
            tick;
            expect_failure(4, index == 2 || index == 3);
        end

        for (index = 0; index < 2; index = index + 1) begin
            base_reset;
            pulse_request;
            acknowledge_drain;
            if (index == 1) complete_hold;
            @(negedge clk);
            drained = 0;
            tick;
            expect_failure(4, 1);
        end

        // The base reset must clear every phase, including terminal failure.
        for (index = 0; index < 5; index = index + 1) begin
            base_reset;
            pulse_request;
            if (index >= 1) acknowledge_drain;
            if (index >= 2) complete_hold;
            if (index >= 3) complete_release;
            if (index == 4) begin
                @(negedge clk);
                fault = 1;
                tick;
            end
            base_reset;
        end

        $display("PASS recovery controller: %0d checks, repeated requests, stale/late acknowledgements, timeouts, faults, reset and stable results", checks);
        $finish;
    end

    initial begin
        #100000;
        $fatal(1, "FAIL recovery controller simulation timeout");
    end
endmodule
