`timescale 1ns / 1ps

module tb_mygpu_fixed_round_pipeline;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg in_valid = 1'b0;
    reg signed [63:0] in_value = 64'sd0;
    reg signed [63:0] math_b = 64'sd0;
    reg signed [31:0] in_viewport = 32'sd0;
    reg signed [31:0] in_bias = 32'sd0;

    wire q_valid;
    wire signed [31:0] q_value;
    wire q_saturated;
    wire screen_valid;
    wire signed [15:0] screen_value;
    wire depth_valid;
    wire signed [31:0] depth_value;
    wire truncate_valid;
    wire signed [31:0] truncate_value;
    wire truncate_saturated;
    wire viewport_depth_valid;
    wire signed [31:0] viewport_depth_value;
    wire round4_valid;
    wire signed [63:0] round4_value;
    wire round1_valid;
    wire signed [63:0] round1_value;
    wire add_valid;
    wire signed [31:0] add_value;
    wire add_saturated;
    wire sub_valid;
    wire signed [63:0] sub_value;
    wire wide_add_valid;
    wire signed [63:0] wide_add_value;

    mygpu_q16_round_saturate_pipeline q16_pipe (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .in_value(in_value), .out_valid(q_valid),
        .out_value(q_value), .out_saturated(q_saturated)
    );
    mygpu_screen_coord_pipeline screen_pipe (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .in_product(in_value), .in_viewport(in_viewport),
        .out_valid(screen_valid), .out_value(screen_value)
    );
    mygpu_depth_coord_pipeline depth_pipe (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .in_product(in_value), .in_bias(in_bias),
        .out_valid(depth_valid), .out_value(depth_value)
    );
    mygpu_q16_truncate_saturate_pipeline truncate_pipe (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .in_product(in_value), .out_valid(truncate_valid),
        .out_value(truncate_value),
        .out_saturated(truncate_saturated)
    );
    mygpu_viewport_depth_truncate_pipeline viewport_depth_pipe (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .in_product(in_value), .in_bias(in_bias),
        .out_valid(viewport_depth_valid),
        .out_value(viewport_depth_value)
    );
    mygpu_signed_round_shift_pipeline #(.SHIFT(4)) round4_pipe (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .in_value(in_value), .out_valid(round4_valid),
        .out_value(round4_value)
    );
    mygpu_signed_round_shift_pipeline #(.SHIFT(1)) round1_pipe (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .in_value(in_value), .out_valid(round1_valid),
        .out_value(round1_value)
    );
    mygpu_s64_add_saturate_s32_pipeline add_pipe (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .in_a(in_value), .in_b(math_b), .out_valid(add_valid),
        .out_value(add_value), .out_saturated(add_saturated)
    );
    mygpu_s64_sub_pipeline sub_pipe (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .in_a(in_value), .in_b(math_b), .out_valid(sub_valid),
        .out_value(sub_value)
    );
    mygpu_s64_add_pipeline wide_add_pipe (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .in_a(in_value), .in_b(math_b), .out_valid(wide_add_valid),
        .out_value(wide_add_value)
    );

    always #1 clk = ~clk;

    reg signed [31:0] expected_q [0:255];
    reg expected_q_saturated [0:255];
    reg signed [15:0] expected_screen [0:255];
    reg signed [31:0] expected_depth [0:255];
    reg signed [31:0] expected_truncate [0:255];
    reg expected_truncate_saturated [0:255];
    reg signed [31:0] expected_viewport_depth [0:255];
    reg signed [63:0] expected_round4 [0:255];
    reg signed [63:0] expected_round1 [0:255];
    reg signed [31:0] expected_add [0:255];
    reg expected_add_saturated [0:255];
    reg signed [63:0] expected_sub [0:255];
    reg signed [63:0] expected_wide_add [0:255];
    integer write_count = 0;
    integer q_read_count = 0;
    integer screen_read_count = 0;
    integer depth_read_count = 0;
    integer truncate_read_count = 0;
    integer viewport_depth_read_count = 0;
    integer round4_read_count = 0;
    integer round1_read_count = 0;
    integer add_read_count = 0;
    integer sub_read_count = 0;
    integer wide_add_read_count = 0;
    integer failures = 0;
    integer random_index;
    reg signed [63:0] random_value;
    reg signed [31:0] random_viewport;
    reg signed [31:0] random_bias;

    function signed [63:0] rounded_shift;
        input signed [63:0] value;
        input integer shift;
        reg signed [64:0] adjusted;
        reg signed [64:0] shifted;
        reg signed [64:0] positive_bias;
        reg signed [64:0] negative_bias;
        begin
            positive_bias = 65'sd1 <<< (shift - 1);
            negative_bias = positive_bias - 65'sd1;
            adjusted = $signed({value[63], value}) +
                (value[63] ? negative_bias : positive_bias);
            shifted = adjusted >>> shift;
            rounded_shift = shifted[63:0];
        end
    endfunction

    function signed [31:0] reference_q16;
        input signed [63:0] value;
        reg signed [63:0] rounded;
        begin
            rounded = rounded_shift(value, 16);
            if (rounded[63:31] == 33'd0 || &rounded[63:31])
                reference_q16 = rounded[31:0];
            else if (rounded[63])
                reference_q16 = 32'sh8000_0000;
            else
                reference_q16 = 32'sh7fff_ffff;
        end
    endfunction

    function reference_q16_saturated;
        input signed [63:0] value;
        reg signed [63:0] rounded;
        begin
            rounded = rounded_shift(value, 16);
            reference_q16_saturated =
                !(rounded[63:31] == 33'd0 || &rounded[63:31]);
        end
    endfunction

    function signed [15:0] reference_screen;
        input signed [63:0] product;
        input signed [31:0] viewport;
        reg signed [63:0] rounded;
        reg signed [63:0] viewport_extended;
        reg signed [63:0] result;
        begin
            rounded = rounded_shift(product, 13);
            viewport_extended = {{32{viewport[31]}}, viewport};
            result = rounded + (viewport_extended <<< 4);
            if (result > 64'sd32767)
                reference_screen = 16'sh7fff;
            else if (result < -64'sd32768)
                reference_screen = 16'sh8000;
            else
                reference_screen = result[15:0];
        end
    endfunction

    function signed [31:0] reference_depth;
        input signed [63:0] product;
        input signed [31:0] bias;
        reg signed [63:0] bias_extended;
        reg signed [63:0] biased_product;
        reg signed [63:0] rounded;
        begin
            bias_extended = {{32{bias[31]}}, bias};
            biased_product = product + (bias_extended <<< 16);
            rounded = rounded_shift(biased_product, 8);
            if (rounded > 64'sh0000_0000_7fff_ffff)
                reference_depth = 32'sh7fff_ffff;
            else if (rounded < -64'sh0000_0000_8000_0000)
                reference_depth = 32'sh8000_0000;
            else
                reference_depth = rounded[31:0];
        end
    endfunction

    function signed [31:0] reference_truncate;
        input signed [63:0] product;
        reg signed [63:0] shifted;
        begin
            shifted = product >>> 16;
            if (shifted > 64'sd2147483647)
                reference_truncate = 32'sh7fff_ffff;
            else if (shifted < (-64'sd2147483647 - 64'sd1))
                reference_truncate = 32'sh8000_0000;
            else
                reference_truncate = shifted[31:0];
        end
    endfunction

    function reference_truncate_saturated;
        input signed [63:0] product;
        reg signed [63:0] shifted;
        begin
            shifted = product >>> 16;
            reference_truncate_saturated =
                shifted > 64'sd2147483647 ||
                shifted < (-64'sd2147483647 - 64'sd1);
        end
    endfunction

    function signed [31:0] reference_viewport_depth;
        input signed [63:0] product;
        input signed [31:0] bias;
        reg signed [63:0] bias_extended;
        reg signed [63:0] shifted;
        begin
            bias_extended = {{32{bias[31]}}, bias};
            shifted = ((product >>> 16) + bias_extended) <<< 8;
            if (shifted > 64'sd2147483647)
                reference_viewport_depth = 32'sh7fff_ffff;
            else if (shifted < (-64'sd2147483647 - 64'sd1))
                reference_viewport_depth = 32'sh8000_0000;
            else
                reference_viewport_depth = shifted[31:0];
        end
    endfunction

    function signed [31:0] reference_add;
        input signed [63:0] a;
        input signed [63:0] b;
        reg signed [63:0] sum;
        begin
            sum = a + b;
            if (sum[63:31] == 33'd0 || &sum[63:31])
                reference_add = sum[31:0];
            else if (sum[63])
                reference_add = 32'sh8000_0000;
            else
                reference_add = 32'sh7fff_ffff;
        end
    endfunction

    function reference_add_saturated;
        input signed [63:0] a;
        input signed [63:0] b;
        reg signed [63:0] sum;
        begin
            sum = a + b;
            reference_add_saturated =
                !(sum[63:31] == 33'd0 || &sum[63:31]);
        end
    endfunction

    task send_value;
        input signed [63:0] value;
        input signed [31:0] viewport;
        input signed [31:0] bias;
        begin
            @(negedge clk);
            in_valid = 1'b1;
            in_value = value;
            math_b = $signed({viewport, bias});
            in_viewport = viewport;
            in_bias = bias;
            expected_q[write_count] = reference_q16(value);
            expected_q_saturated[write_count] =
                reference_q16_saturated(value);
            expected_screen[write_count] = reference_screen(value, viewport);
            expected_depth[write_count] = reference_depth(value, bias);
            expected_truncate[write_count] = reference_truncate(value);
            expected_truncate_saturated[write_count] =
                reference_truncate_saturated(value);
            expected_viewport_depth[write_count] =
                reference_viewport_depth(value, bias);
            expected_round4[write_count] = rounded_shift(value, 4);
            expected_round1[write_count] = rounded_shift(value, 1);
            expected_add[write_count] = reference_add(value, math_b);
            expected_add_saturated[write_count] =
                reference_add_saturated(value, math_b);
            expected_sub[write_count] = value - math_b;
            expected_wide_add[write_count] = value + math_b;
            write_count = write_count + 1;
        end
    endtask

    always @(posedge clk) begin
        #0.1;
        if (q_valid) begin
            if (q_value !== expected_q[q_read_count] ||
                q_saturated !== expected_q_saturated[q_read_count]) begin
                $display("FAIL q16 index=%0d got=%h/%b expected=%h/%b",
                    q_read_count, q_value, q_saturated,
                    expected_q[q_read_count],
                    expected_q_saturated[q_read_count]);
                failures = failures + 1;
            end
            q_read_count = q_read_count + 1;
        end
        if (screen_valid) begin
            if (screen_value !== expected_screen[screen_read_count]) begin
                $display("FAIL screen index=%0d got=%h expected=%h",
                    screen_read_count, screen_value,
                    expected_screen[screen_read_count]);
                failures = failures + 1;
            end
            screen_read_count = screen_read_count + 1;
        end
        if (depth_valid) begin
            if (depth_value !== expected_depth[depth_read_count]) begin
                $display("FAIL depth index=%0d got=%h expected=%h",
                    depth_read_count, depth_value,
                    expected_depth[depth_read_count]);
                failures = failures + 1;
            end
            depth_read_count = depth_read_count + 1;
        end
        if (truncate_valid) begin
            if (truncate_value !== expected_truncate[truncate_read_count] ||
                truncate_saturated !==
                    expected_truncate_saturated[truncate_read_count]) begin
                $display("FAIL truncate index=%0d got=%h/%b expected=%h/%b",
                    truncate_read_count, truncate_value,
                    truncate_saturated,
                    expected_truncate[truncate_read_count],
                    expected_truncate_saturated[truncate_read_count]);
                failures = failures + 1;
            end
            truncate_read_count = truncate_read_count + 1;
        end
        if (viewport_depth_valid) begin
            if (viewport_depth_value !==
                expected_viewport_depth[viewport_depth_read_count]) begin
                $display("FAIL viewport depth index=%0d got=%h expected=%h",
                    viewport_depth_read_count, viewport_depth_value,
                    expected_viewport_depth[viewport_depth_read_count]);
                failures = failures + 1;
            end
            viewport_depth_read_count = viewport_depth_read_count + 1;
        end
        if (round4_valid) begin
            if (round4_value !== expected_round4[round4_read_count]) begin
                $display("FAIL round4 index=%0d got=%h expected=%h",
                    round4_read_count, round4_value,
                    expected_round4[round4_read_count]);
                failures = failures + 1;
            end
            round4_read_count = round4_read_count + 1;
        end
        if (round1_valid) begin
            if (round1_value !== expected_round1[round1_read_count]) begin
                $display("FAIL round1 index=%0d got=%h expected=%h",
                    round1_read_count, round1_value,
                    expected_round1[round1_read_count]);
                failures = failures + 1;
            end
            round1_read_count = round1_read_count + 1;
        end
        if (add_valid) begin
            if (add_value !== expected_add[add_read_count] ||
                add_saturated !== expected_add_saturated[add_read_count]) begin
                $display("FAIL add index=%0d got=%h/%b expected=%h/%b",
                    add_read_count, add_value, add_saturated,
                    expected_add[add_read_count],
                    expected_add_saturated[add_read_count]);
                failures = failures + 1;
            end
            add_read_count = add_read_count + 1;
        end
        if (sub_valid) begin
            if (sub_value !== expected_sub[sub_read_count]) begin
                $display("FAIL sub index=%0d got=%h expected=%h",
                    sub_read_count, sub_value,
                    expected_sub[sub_read_count]);
                failures = failures + 1;
            end
            sub_read_count = sub_read_count + 1;
        end
        if (wide_add_valid) begin
            if (wide_add_value !== expected_wide_add[wide_add_read_count]) begin
                $display("FAIL wide add index=%0d got=%h expected=%h",
                    wide_add_read_count, wide_add_value,
                    expected_wide_add[wide_add_read_count]);
                failures = failures + 1;
            end
            wide_add_read_count = wide_add_read_count + 1;
        end
    end

    initial begin
        repeat (4) @(negedge clk);
        resetn = 1'b1;

        send_value(64'sd0, 32'sd0, 32'sd0);
        send_value(64'sd32767, 32'sd1, 32'sd1);
        send_value(64'sd32768, -32'sd1, -32'sd1);
        send_value(-64'sd32768, 32'sd32767, 32'sh7fff_ffff);
        send_value(-64'sd32769, -32'sd32768, 32'sh8000_0000);
        send_value(64'sh0000_7fff_ffff_8000, 32'sd0, 32'sd0);
        send_value(64'sh0000_8000_0000_0000, 32'sd0, 32'sd0);
        send_value(64'shffff_7fff_ffff_7fff, 32'sd0, 32'sd0);
        send_value(64'shffff_8000_0000_0000, 32'sd0, 32'sd0);
        send_value(64'sh7fff_ffff_ffff_ffff,
            32'sh7fff_ffff, 32'sh7fff_ffff);
        send_value(64'sh8000_0000_0000_0000,
            32'sh8000_0000, 32'sh8000_0000);

        for (random_index = 0; random_index < 128;
             random_index = random_index + 1) begin
            random_value = {$random, $random};
            random_viewport = $random;
            random_bias = $random;
            send_value(random_value, random_viewport, random_bias);
        end

        @(negedge clk);
        in_valid = 1'b0;

        wait (q_read_count == write_count &&
              screen_read_count == write_count &&
              depth_read_count == write_count &&
              truncate_read_count == write_count &&
              viewport_depth_read_count == write_count &&
              round4_read_count == write_count &&
              round1_read_count == write_count &&
              add_read_count == write_count &&
              sub_read_count == write_count &&
              wide_add_read_count == write_count);
        repeat (2) @(posedge clk);
        if (failures == 0)
            $display("PASS fixed round pipelines match 65-bit reference");
        else
            $display("FAIL fixed round pipelines failures=%0d", failures);
        $finish;
    end

    initial begin
        #2000;
        $display("FAIL fixed round pipeline timeout");
        $finish;
    end

endmodule
