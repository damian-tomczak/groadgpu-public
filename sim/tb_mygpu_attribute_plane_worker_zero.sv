`timescale 1ns / 1ps

module tb_mygpu_attribute_plane_worker_zero #(
    parameter integer EXPECT_ZERO_FASTPATH = 1
);
    reg clk = 0;
    always #1.25 clk = ~clk;
    reg resetn = 0;
    reg start = 0;
    reg enable, fractional_enable;
    reg signed [31:0] x0, y0, dx10, dy10, dx20, dy20;
    reg signed [63:0] denominator;
    reg signed [31:0] attr0, attr1, attr2;
    wire busy, done, saturated;
    wire signed [31:0] out_dx, out_dy, out_c;
    mygpu_attribute_plane_worker dut (
        .clk(clk), .resetn(resetn), .start(start), .enable(enable),
        .fractional_enable(fractional_enable), .x0(x0), .y0(y0),
        .dx10(dx10), .dy10(dy10), .dx20(dx20), .dy20(dy20),
        .denominator(denominator), .attr0(attr0), .attr1(attr1), .attr2(attr2),
        .busy(busy), .done(done), .out_dx(out_dx), .out_dy(out_dy),
        .out_c(out_c), .saturated(saturated)
    );
    integer iterations = 0;
    integer cases = 0;
    integer expect_zero_fastpath = EXPECT_ZERO_FASTPATH;
    always @(posedge clk)
        if (resetn && (dut.state == 5'd7 || dut.state == 5'd8) && dut.div_count != 0)
            iterations = iterations + 1;

    reg expected_saturated;
    reg signed [31:0] expected_dx, expected_dy, expected_c;
    integer expected_baseline_iterations, expected_candidate_iterations;
    task automatic run_vector(input integer vector_index);
        integer before_iterations, waited, expected_iterations;
        begin
            before_iterations = iterations;
            expected_iterations = expect_zero_fastpath ?
                expected_candidate_iterations : expected_baseline_iterations;
            @(negedge clk);
            start = 1;
            waited = 0;
            begin : wait_done
                forever begin
                    @(negedge clk);
                    start = 0;
                    waited = waited + 1;
                    if (waited == 8 && busy)
                        start = 1;  // Start while busy must be ignored.
                    if (done)
                        disable wait_done;
                    if (waited >= 1500)
                        $fatal(1, "FAIL worker zero vector %0d timed out", vector_index);
                end
            end
            if (busy)
                $fatal(1, "FAIL worker zero vector %0d busy at done", vector_index);
            if ({saturated, out_dx, out_dy, out_c} !==
                {expected_saturated, expected_dx, expected_dy, expected_c})
                $fatal(1, "FAIL worker zero vector %0d got=%h expected=%h", vector_index,
                       {saturated, out_dx, out_dy, out_c},
                       {expected_saturated, expected_dx, expected_dy, expected_c});
            if (iterations - before_iterations != expected_iterations)
                $fatal(1, "FAIL worker zero vector %0d iterations=%0d expected=%0d", vector_index,
                       iterations - before_iterations, expected_iterations);
            cases = cases + 1;
        end
    endtask

    task automatic reset_now;
        begin
            @(negedge clk);
            resetn = 0;
            start = 0;
            repeat (6) @(negedge clk);
            if (busy || done)
                $fatal(1, "FAIL worker zero reset did not clear busy/done");
            resetn = 1;
            repeat (3) @(negedge clk);
            if (done)
                $fatal(1, "FAIL worker zero stale done after reset");
        end
    endtask

    task automatic abort_in_state(input [4:0] target);
        integer waited;
        begin
            enable = 1; fractional_enable = 1;
            x0 = -7; y0 = 13; dx10 = 16; dy10 = 0; dx20 = 0; dy20 = 16;
            denominator = 256; attr0 = 0; attr1 = 100; attr2 = 200;
            @(negedge clk); start = 1;
            @(negedge clk); start = 0;
            waited = 0;
            while (dut.state != target && waited < 600) begin
                @(negedge clk);
                waited = waited + 1;
            end
            if (dut.state != target)
                $fatal(1, "FAIL worker zero reset state %0d not reached", target);
            reset_now();
            // Independent constant result immediately after a cancelled job.
            attr0 = -37; attr1 = -37; attr2 = -37;
            expected_saturated = 0; expected_dx = 0; expected_dy = 0; expected_c = -9472;
            expected_baseline_iterations = 128; expected_candidate_iterations = 0;
            run_vector(10000 + target);
        end
    endtask

    string vector_path;
    integer fd, count, parsed, index, ignored;
    initial begin
        enable = 0; fractional_enable = 0;
        x0 = 0; y0 = 0; dx10 = 0; dy10 = 0; dx20 = 0; dy20 = 0;
        denominator = 0; attr0 = 0; attr1 = 0; attr2 = 0;
        ignored = $value$plusargs("expect_zero_fastpath=%d", expect_zero_fastpath);
        vector_path = "vectors.txt";
        ignored = $value$plusargs("vectors=%s", vector_path);
        fd = $fopen(vector_path, "r");
        if (!fd) $fatal(1, "FAIL cannot open worker vectors");
        parsed = $fscanf(fd, "%d\n", count);
        if (parsed != 1 || count <= 0)
            $fatal(1, "FAIL invalid worker vector count");
        reset_now();
        for (index = 0; index < count; index = index + 1) begin
            parsed = $fscanf(fd,
                "%h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h\n",
                enable, fractional_enable, x0, y0, dx10, dy10, dx20, dy20,
                denominator, attr0, attr1, attr2, expected_saturated,
                expected_dx, expected_dy, expected_c,
                expected_baseline_iterations, expected_candidate_iterations);
            if (parsed != 18)
                $fatal(1, "FAIL invalid worker vector %0d fields=%0d", index, parsed);
            run_vector(index);
        end
        $fclose(fd);
        abort_in_state(5'd21);
        abort_in_state(5'd22);
        abort_in_state(5'd7);
        abort_in_state(5'd8);
        abort_in_state(5'd23);
        abort_in_state(5'd24);
        $display("PASS exact zero-numerator worker oracle cases=%0d fastpath=%0d", cases,
                 expect_zero_fastpath);
        $finish;
    end
    initial begin
        #5000000;
        $fatal(1, "FAIL worker zero global timeout");
    end
endmodule
