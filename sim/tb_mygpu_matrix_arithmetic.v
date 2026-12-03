`timescale 1ns / 1ps

/*
 * The matrix CSA produces two modulo-65 words, not two independent signed
 * products. Check their final addition, the Q16 rounding boundary and the
 * connected path against wider arithmetic. The round oracle uses magnitude,
 * division and remainder, independently of the RTL's limb/carry formulation.
 */
module tb_mygpu_matrix_arithmetic;
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg resetn = 1'b0;
    reg in_valid = 1'b0;
    reg signed [64:0] in_a = 65'sd0;
    reg signed [64:0] in_b = 65'sd0;
    reg signed [64:0] in_value = 65'sd0;

    wire add_valid, round_valid, chain_valid;
    wire signed [64:0] add_value;
    wire signed [31:0] round_value, chain_value;
    wire round_saturated, chain_saturated;

    mygpu_s64_add_pipeline #(.WIDTH(65)) add_dut (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .in_a(in_a), .in_b(in_b),
        .out_valid(add_valid), .out_value(add_value)
    );
    mygpu_q16_round_saturate_pipeline #(.WIDTH(65)) round_dut (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .in_value(in_value), .out_valid(round_valid),
        .out_value(round_value), .out_saturated(round_saturated)
    );
    mygpu_q16_round_saturate_pipeline #(.WIDTH(65)) chain_dut (
        .clk(clk), .resetn(resetn), .in_valid(add_valid),
        .in_value(add_value), .out_valid(chain_valid),
        .out_value(chain_value), .out_saturated(chain_saturated)
    );

    function [64:0] sum_reference;
        input signed [64:0] a, b;
        reg signed [127:0] wide_a, wide_b, sum;
        begin
            wide_a = a;
            wide_b = b;
            sum = wide_a + wide_b;
            sum_reference = sum[64:0];
        end
    endfunction

    /* Bit 32 is the saturation indication; bits 31:0 are the result. */
    function [32:0] round_reference;
        input signed [64:0] value;
        reg signed [127:0] wide_value, magnitude, rounded;
        begin
            wide_value = value;
            magnitude = wide_value < 0 ? -wide_value : wide_value;
            rounded = magnitude / 128'sd65536;
            if (magnitude % 128'sd65536 >= 128'sd32768)
                rounded = rounded + 128'sd1;
            if (wide_value < 0)
                rounded = -rounded;
            if (rounded > 128'sd2147483647)
                round_reference = {1'b1, 32'h7fffffff};
            else if (rounded < -128'sd2147483648)
                round_reference = {1'b1, 32'h80000000};
            else
                round_reference = {1'b0, rounded[31:0]};
        end
    endfunction

    reg [5:0] valid_history = 6'd0;
    reg [64:0] expected_add [0:3];
    reg [32:0] expected_round [0:1];
    reg [32:0] expected_chain [0:5];
    integer i;
    integer failures = 0;
    integer add_checked = 0;
    integer round_checked = 0;
    integer chain_checked = 0;
    integer reset_checks = 0;

    always @(posedge clk) begin
        if (!resetn) begin
            valid_history = 6'd0;
            reset_checks = reset_checks + 1;
        end else begin
            valid_history = {valid_history[4:0], in_valid};
            for (i = 3; i > 0; i = i - 1)
                expected_add[i] = expected_add[i-1];
            expected_add[0] = sum_reference(in_a, in_b);
            expected_round[1] = expected_round[0];
            expected_round[0] = round_reference(in_value);
            for (i = 5; i > 0; i = i - 1)
                expected_chain[i] = expected_chain[i-1];
            expected_chain[0] = round_reference(sum_reference(in_a, in_b));
        end
        #1;
        if ({chain_valid, add_valid, round_valid} !==
            {valid_history[5], valid_history[3], valid_history[1]}) begin
            $display("FAIL matrix arithmetic valid latency/reset at %0t", $time);
            failures = failures + 1;
        end
        if (add_valid && valid_history[3]) begin
            add_checked = add_checked + 1;
            if (add_value !== expected_add[3]) begin
                $display("FAIL matrix add got=%h expected=%h", add_value, expected_add[3]);
                failures = failures + 1;
            end
        end
        if (round_valid && valid_history[1]) begin
            round_checked = round_checked + 1;
            if ({round_saturated, round_value} !== expected_round[1]) begin
                $display("FAIL matrix round got=%h expected=%h",
                    {round_saturated, round_value}, expected_round[1]);
                failures = failures + 1;
            end
        end
        if (chain_valid && valid_history[5]) begin
            chain_checked = chain_checked + 1;
            if ({chain_saturated, chain_value} !== expected_chain[5]) begin
                $display("FAIL matrix add/round got=%h expected=%h",
                    {chain_saturated, chain_value}, expected_chain[5]);
                failures = failures + 1;
            end
        end
        if (failures > 10)
            $fatal(1, "FAIL matrix arithmetic stopped after repeated mismatches");
    end

    task drive;
        input valid;
        input signed [64:0] a, b, value;
        begin
            @(negedge clk);
            in_valid = valid;
            in_a = a;
            in_b = b;
            in_value = value;
        end
    endtask

    task reset_pipeline;
        begin
            @(negedge clk);
            resetn = 1'b0;
            // Deliberately assert valid during reset: it must still flush.
            in_valid = 1'b1;
            in_a = 65'h1ffffffffffffffff;
            in_b = 65'h0ffffffffffffffff;
            in_value = 65'h10000000000000000;
            repeat (2) @(negedge clk);
            resetn = 1'b1;
            in_valid = 1'b0;
        end
    endtask

    reg [31:0] rng = 32'h219ac753;
    function [31:0] random_word;
        input unused;
        begin
            rng = rng ^ (rng << 13);
            rng = rng ^ (rng >> 17);
            rng = rng ^ (rng << 5);
            random_word = rng;
        end
    endfunction

    reg signed [64:0] boundaries [0:8];
    reg signed [64:0] a, b, value;
    reg signed [127:0] base, matrix_sum;
    reg [31:0] rand0, rand1, rand2;
    integer j, k, n, offset, bit_index;

    initial begin
        boundaries[0] = 65'sd0;
        boundaries[1] = 65'sd1;
        boundaries[2] = -65'sd1;
        boundaries[3] = 65'h0ffffffffffffffff; // signed-65 maximum
        boundaries[4] = 65'h10000000000000000; // signed-65 minimum
        boundaries[5] = 65'h07fffffffffffffff; // signed-64 maximum
        boundaries[6] = -65'sh08000000000000000; // signed-64 minimum
        boundaries[7] = 65'h08000000000000000; // positive, bit 63 set
        boundaries[8] = -65'sh08000000000000001; // negative below -2^63
        reset_pipeline;

        // Both operands' sign bits, 65-bit wrap and cancellation combinations.
        for (j = 0; j < 9; j = j + 1)
            for (k = 0; k < 9; k = k + 1)
                drive(1'b1, boundaries[j], boundaries[k], boundaries[j]);

        // Carry into and across each 16-bit limb, including new bit 64.
        for (bit_index = 1; bit_index <= 64; bit_index = bit_index + 1) begin
            a = (65'd1 << bit_index) - 65'd1;
            drive(1'b1, a, 65'sd1, a);
            drive(1'b1, -a, -65'sd1, -a);
            drive(1'b1, a, -a, 65'sd0);
        end

        // Half-unit ties (away from zero) and neighbours at both saturation
        // thresholds, plus low-word carry into high-word/sign detection.
        for (j = 0; j < 7; j = j + 1) begin
            case (j)
                0: base = 128'sd0;
                1: base = 128'sd1;
                2: base = 128'sd2147483646;
                3: base = 128'sd2147483647;
                4: base = 128'sd2147483648;
                5: base = 128'sd2147483649;
                6: base = 128'sd4294967295;
            endcase
            base = base * 128'sd65536;
            for (offset = -1; offset <= 1; offset = offset + 1) begin
                value = base + offset;
                drive(1'b1, value, 65'sd0, value);
                drive(1'b1, -value, 65'sd0, -value);
                value = base + 128'sd32768 + offset;
                drive(1'b1, value, 65'sd0, value);
                drive(1'b1, -value, 65'sd0, -value);
            end
        end

        // Requested overflowing matrix sum, computed without 64-bit operands.
        matrix_sum = 128'sd3 * 128'sh7fff0000 * 128'sh7fff0000;
        value = matrix_sum[64:0];
        if (round_reference(value) !== {1'b1, 32'h7fffffff})
            $fatal(1, "FAIL matrix oracle for 3 * 32767.0 * 32767.0");
        drive(1'b1, value, 65'sd0, value);
        drive(1'b1, -value, 65'sd0, -value);

        // Reproducible full-range samples test arbitrary CSA word pairs. A
        // second Q16 sample per iteration covers non-saturated rounded values.
        for (n = 0; n < 2048; n = n + 1) begin
            rand0 = random_word(1'b0);
            rand1 = random_word(1'b0);
            rand2 = random_word(1'b0);
            a = {rand0[0], rand1, rand2};
            rand0 = random_word(1'b0);
            rand1 = random_word(1'b0);
            rand2 = random_word(1'b0);
            b = {rand0[0], rand1, rand2};
            drive(1'b1, a, b, a);
            rand0 = random_word(1'b0);
            rand1 = random_word(1'b0);
            value = {{17{rand0[31]}}, rand0, rand1[15:0]};
            drive(1'b1, value, 65'sd0, value);
            if (n % 7 == 0)
                drive(1'b0, ~a, ~b, ~value);
            if (n % 257 == 0)
                reset_pipeline;
        end

        // Reset with every pipeline occupancy, including single-cycle inputs.
        for (j = 1; j <= 6; j = j + 1) begin
            for (k = 0; k < j; k = k + 1)
                drive(1'b1, boundaries[k], boundaries[j], boundaries[k]);
            reset_pipeline;
            repeat (8) drive(1'b0, 65'sd0, 65'sd0, 65'sd0);
            drive(1'b1, 65'sd123, -65'sd123, 65'sd32768);
        end
        repeat (8) drive(1'b0, 65'sd0, 65'sd0, 65'sd0);
        @(negedge clk);
        if (add_checked < 4000 || round_checked < 4000 ||
            chain_checked < 4000 || reset_checks < 25)
            $fatal(1, "FAIL matrix arithmetic coverage unexpectedly incomplete");
        if (failures != 0)
            $fatal(1, "FAIL matrix arithmetic: %0d mismatches", failures);
        $display("PASS 65-bit matrix arithmetic: add=%0d round=%0d chain=%0d; bubbles, ties, extrema and reset flush",
            add_checked, round_checked, chain_checked);
        $finish;
    end

    initial begin
        #1000000;
        $fatal(1, "FAIL matrix arithmetic watchdog timeout");
    end
endmodule
