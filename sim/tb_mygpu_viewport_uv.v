`timescale 1ns / 1ps

module tb_mygpu_viewport_uv;
    reg clk = 0;
    always #1.25 clk = ~clk;
    reg resetn = 0, start = 0;
    reg signed [31:0] w = 65536, u = 0, v = 0;
    wire busy, done, error, saturation;
    wire signed [31:0] iw, uw, vw;
    reg saturation_seen = 0;
    integer cycles = 0, tests = 0, i;

    mygpu_viewport_transform dut (
        .clk(clk), .resetn(resetn), .start(start),
        .clip_x(32'sd0), .clip_y(32'sd0), .clip_z(32'sd0), .clip_w(w),
        .u_q17_15(u), .v_q17_15(v),
        .viewport_x(32'sd0), .viewport_y(32'sd0),
        .viewport_width(32'sd640), .viewport_height(32'sd336),
        .depth_range_near_q16_16(32'sd0), .depth_range_far_q16_16(32'sd65536),
        .busy(busy), .done(done), .error(error),
        .inv_w(iw), .u_over_w(uw), .v_over_w(vw),
        .uv_saturation_event(saturation)
    );

    function signed [63:0] rounded_product;
        input signed [31:0] value, reciprocal;
        reg signed [63:0] product;
        begin
            product = $signed(value) * $signed(reciprocal);
            if (product < 0)
                rounded_product = -((-product + 64'sd32768) / 64'sd65536);
            else
                rounded_product = (product + 64'sd32768) / 64'sd65536;
        end
    endfunction

    function signed [31:0] clamp;
        input signed [63:0] value;
        begin
            if (value > 64'sd2147483647) clamp = 32'sh7fffffff;
            else if (value < -64'sd2147483648) clamp = 32'sh80000000;
            else clamp = value[31:0];
        end
    endfunction

    always @(posedge clk) begin
        cycles <= cycles + 1;
        if (cycles > 100000) begin
            $display("FAIL viewport UV timeout");
            $finish;
        end
        if (!resetn || start) saturation_seen <= 0;
        else if (saturation) saturation_seen <= 1;
    end

    task check;
        input signed [31:0] in_w, in_u, in_v;
        reg signed [31:0] expected_iw;
        reg signed [63:0] expected_u, expected_v;
        reg expected_saturation;
        begin
            @(negedge clk);
            w = in_w; u = in_u; v = in_v; start = 1;
            @(negedge clk); start = 0;
            wait(done);
            @(negedge clk);
            tests = tests + 1;
            if (busy || error !== (in_w <= 0)) begin
                $display("FAIL viewport UV completion/error test %0d", tests);
                $finish;
            end
            if (in_w > 0) begin
                expected_iw = clamp((64'd4294967296 + in_w/2) / in_w);
                expected_u = rounded_product(in_u, expected_iw);
                expected_v = rounded_product(in_v, expected_iw);
                expected_saturation = (expected_u != $signed(clamp(expected_u))) ||
                    (expected_v != $signed(clamp(expected_v)));
                if (iw !== expected_iw || uw !== clamp(expected_u) ||
                    vw !== clamp(expected_v) || saturation_seen !== expected_saturation) begin
                    $display("FAIL viewport UV test %0d w=%0d u=%0d v=%0d got=%0d,%0d,%0d expected=%0d,%0d,%0d sat=%0d/%0d",
                        tests, in_w, in_u, in_v, iw, uw, vw, expected_iw,
                        clamp(expected_u), clamp(expected_v), saturation_seen, expected_saturation);
                    $finish;
                end
            end
        end
    endtask

    initial begin
        repeat (8) @(negedge clk);
        resetn = 1;
        check(131072, 1, -1); // Exact +/- half, ties away from zero.
        check(131072, 3, -3);
        check(196608, 1, -1); // Below half.
        check(196608, 2, -2); // Above half.
        check(19997603, -805937, -100263); // Captured clipped Quake vertex.
        check(20827781, -839680, -131072);
        check(65536, 32'sh7fffffff, 32'sh80000000);
        check(16384, 32'sh7fffffff, 32'sh80000000); // Saturation of both signs.
        check(2147483647, 32'sh7fffffff, 32'sh80000000); // Small reciprocal.
        check(1, 100000, -100000); // Reciprocal and UV saturation.
        check(2, 1, -1);
        check(3, 2, -2);
        check(0, 12345, -98765);
        check(-65536, 12345, -98765);
        for (i=1; i<=64; i=i+1)
            check(8000000 + i*190187, -900003+i*5711, 400001-i*7013);

        // Reset while the divider is busy, then start again with other UV.
        @(negedge clk); w = 10000001; u = -123457; v = 987651; start = 1;
        @(negedge clk); start = 0;
        repeat (15) @(negedge clk);
        resetn = 0;
        repeat (4) @(negedge clk);
        resetn = 1;
        repeat (400) begin
            @(negedge clk);
            if (done || busy) begin
                $display("FAIL stale viewport result after reset");
                $finish;
            end
        end
        check(20000003, 888889, -333331);
        $display("PASS viewport UV nearest rounding, saturation and reset: %0d cases", tests);
        $finish;
    end
endmodule
