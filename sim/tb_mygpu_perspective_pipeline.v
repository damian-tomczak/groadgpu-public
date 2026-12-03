`timescale 1ns / 1ps

module tb_mygpu_perspective_pipeline;
    localparam integer SAMPLE_COUNT = 16384;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg in_valid = 1'b0;
    reg signed [31:0] in_u = 32'sd0;
    reg signed [31:0] in_v = 32'sd0;
    reg signed [31:0] in_inv_w = 32'sd1;
    wire out_valid;
    wire out_error;
    wire signed [31:0] out_u;
    wire signed [31:0] out_v;

    reg signed [31:0] expected_u [0:SAMPLE_COUNT+6];
    reg signed [31:0] expected_v [0:SAMPLE_COUNT+6];
    reg expected_error [0:SAMPLE_COUNT+6];
    integer write_count = 0;
    integer read_count = 0;
    integer cycle_count = 0;
    integer first_output_cycle = -1;
    integer previous_output_cycle = -1;
    integer random_index;
    reg driving_done = 1'b0;
    reg signed [31:0] random_u;
    reg signed [31:0] random_v;
    reg signed [31:0] random_den;

    always #5 clk = ~clk;

    mygpu_perspective_pixel_pipeline dut (
        .clk(clk),
        .resetn(resetn),
        .in_valid(in_valid),
        .in_u_over_w(in_u),
        .in_v_over_w(in_v),
        .in_inv_w(in_inv_w),
        .out_valid(out_valid),
        .out_error(out_error),
        .out_u(out_u),
        .out_v(out_v)
    );

    function signed [31:0] reference_divide;
        input signed [31:0] numerator;
        input signed [31:0] denominator;
        reg negative;
        reg [31:0] numerator_magnitude;
        reg [47:0] dividend;
        reg [47:0] quotient;
        reg [31:0] remainder;
        reg [48:0] rounded_quotient;
        begin
            negative = numerator[31] ^ denominator[31];
            numerator_magnitude = numerator[31] ?
                (~numerator + 32'd1) : numerator;
            if (denominator == 32'sd0) begin
                reference_divide = 32'sd0;
            end else begin
                dividend = {numerator_magnitude, 16'd0};
                quotient = dividend / denominator[31:0];
                remainder = dividend % denominator[31:0];
                rounded_quotient = {1'b0, quotient} +
                    (({remainder, 1'b0} >= denominator[31:0]) ?
                        49'd1 : 49'd0);
                if (!negative &&
                    rounded_quotient > 49'h0_7fff_ffff)
                    reference_divide = 32'sh7fff_ffff;
                else if (negative &&
                         rounded_quotient > 49'h0_8000_0000)
                    reference_divide = 32'sh8000_0000;
                else if (negative)
                    reference_divide =
                        -$signed(rounded_quotient[31:0]);
                else
                    reference_divide =
                        $signed(rounded_quotient[31:0]);
            end
        end
    endfunction

    task drive_sample;
        input signed [31:0] sample_u;
        input signed [31:0] sample_v;
        input signed [31:0] sample_den;
        begin
            @(negedge clk);
            in_valid = 1'b1;
            in_u = sample_u;
            in_v = sample_v;
            in_inv_w = sample_den;
            expected_u[write_count] =
                reference_divide(sample_u, sample_den);
            expected_v[write_count] =
                reference_divide(sample_v, sample_den);
            expected_error[write_count] = sample_den <= 32'sd0;
            write_count = write_count + 1;
        end
    endtask

    always @(posedge clk) begin
        if (resetn) begin
            cycle_count = cycle_count + 1;
            if (out_valid) begin
                if (read_count >= write_count) begin
                    $display("FAIL unexpected perspective result");
                    $finish;
                end
                if (out_error !== expected_error[read_count]) begin
                    $display("FAIL perspective error sample=%0d got=%0d expected=%0d q=%h/%h corrected=%h/%h meta_error=%0d force=%0d/%0d exp=%0d den=%0d uv=%0d/%0d r1=%h r2=%h",
                             read_count, out_error,
                             expected_error[read_count],
                             dut.meta5_q_u, dut.meta5_q_v,
                             dut.corrected_u, dut.corrected_v,
                             dut.meta5_error,
                             dut.meta5_force_u, dut.meta5_force_v,
                             dut.meta4_exp, dut.meta5_den,
                             dut.meta5_u, dut.meta5_v,
                             dut.reciprocal1, dut.reciprocal2);
                    $finish;
                end
                if (!expected_error[read_count] &&
                    (out_u !== expected_u[read_count] ||
                     out_v !== expected_v[read_count])) begin
                    $display("FAIL perspective sample=%0d den=%0d u=%0d/%0d v=%0d/%0d",
                             read_count, in_inv_w,
                             out_u, expected_u[read_count],
                             out_v, expected_v[read_count]);
                    $finish;
                end
                if (first_output_cycle < 0)
                    first_output_cycle = cycle_count;
                if (previous_output_cycle >= 0 &&
                    read_count < SAMPLE_COUNT &&
                    cycle_count != previous_output_cycle + 1) begin
                    $display("FAIL perspective pipeline output gap at sample=%0d",
                             read_count);
                    $finish;
                end
                previous_output_cycle = cycle_count;
                read_count = read_count + 1;
            end
            if (cycle_count > SAMPLE_COUNT + 400) begin
                $display("FAIL perspective pipeline timeout in=%0d out=%0d",
                         write_count, read_count);
                $finish;
            end
        end
    end

    initial begin
        repeat (4) @(posedge clk);
        resetn = 1'b1;

        drive_sample(32'sd11613, -32'sd41213, 32'sd41044);
        drive_sample(32'sd65536, 32'sd32768, 32'sd65536);
        drive_sample(32'sh7fff_ffff, -32'sh7fff_ffff, 32'sd1);
        drive_sample(32'sh7fff_ffff, 32'sh8000_0000, 32'sd65536);
        drive_sample(32'sd1, -32'sd1, 32'sh7fff_ffff);
        drive_sample(32'sd32768, -32'sd32768, 32'sd3);
        drive_sample(32'sh8000_0000, 32'sh7fff_ffff, 32'sd65537);
        drive_sample(32'sd0, 32'sd0, 32'sd1);

        for (random_index = 0; random_index < SAMPLE_COUNT - 8;
             random_index = random_index + 1) begin
            random_u = $random;
            random_v = $random;
            random_den = $random & 32'h7fff_ffff;
            if (random_den == 32'sd0)
                random_den = 32'sd1;
            drive_sample(random_u, random_v, random_den);
        end

        @(negedge clk);
        in_valid = 1'b0;
        driving_done = 1'b1;

        wait (driving_done && read_count == write_count);
        @(posedge clk);
        $display("PASS pipelined reciprocal perspective divide: samples=%0d latency=%0d",
                 read_count, first_output_cycle);
        $finish;
    end

endmodule

module tb_mygpu_lane_perspective_cluster;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg [3:0] req_valid = 4'd0;
    wire [3:0] req_ready;
    wire [3:0] rsp_valid;
    wire [3:0] rsp_error;
    reg [127:0] req_u0 = 0;
    reg [127:0] req_v0 = 0;
    reg [127:0] req_w0 = 0;
    reg [127:0] req_u1 = 0;
    reg [127:0] req_v1 = 0;
    reg [127:0] req_w1 = 0;
    reg [127:0] req_u2 = 0;
    reg [127:0] req_v2 = 0;
    reg [127:0] req_w2 = 0;
    reg [127:0] req_u3 = 0;
    reg [127:0] req_v3 = 0;
    reg [127:0] req_w3 = 0;
    wire [127:0] rsp_u0;
    wire [127:0] rsp_v0;
    wire [127:0] rsp_u1;
    wire [127:0] rsp_v1;
    wire [127:0] rsp_u2;
    wire [127:0] rsp_v2;
    wire [127:0] rsp_u3;
    wire [127:0] rsp_v3;
    integer lane;
    integer cycles = 0;

    always #5 clk = ~clk;

    mygpu_lane_perspective_cluster dut (
        .clk(clk), .resetn(resetn), .req_valid(req_valid),
        .req_ready(req_ready), .req_u_over_w0(req_u0),
        .req_v_over_w0(req_v0), .req_inv_w0(req_w0),
        .req_u_over_w1(req_u1), .req_v_over_w1(req_v1),
        .req_inv_w1(req_w1), .req_u_over_w2(req_u2),
        .req_v_over_w2(req_v2), .req_inv_w2(req_w2),
        .req_u_over_w3(req_u3), .req_v_over_w3(req_v3),
        .req_inv_w3(req_w3), .rsp_valid(rsp_valid),
        .rsp_error(rsp_error), .rsp_u0(rsp_u0), .rsp_v0(rsp_v0),
        .rsp_u1(rsp_u1), .rsp_v1(rsp_v1), .rsp_u2(rsp_u2),
        .rsp_v2(rsp_v2), .rsp_u3(rsp_u3), .rsp_v3(rsp_v3)
    );

    initial begin
        for (lane = 0; lane < 4; lane = lane + 1) begin
            req_u0[lane*32 +: 32] = 32'sd32768 + lane;
            req_v0[lane*32 +: 32] = 32'sd16384 + lane;
            req_w0[lane*32 +: 32] = 32'sd32768;
            req_u1[lane*32 +: 32] = 32'sd65536 + lane;
            req_v1[lane*32 +: 32] = 32'sd32768 + lane;
            req_w1[lane*32 +: 32] = 32'sd65536;
            req_u2[lane*32 +: 32] = 32'sd16384 + lane;
            req_v2[lane*32 +: 32] = 32'sd8192 + lane;
            req_w2[lane*32 +: 32] = 32'sd16384;
            req_u3[lane*32 +: 32] = 32'sd49152 + lane;
            req_v3[lane*32 +: 32] = 32'sd24576 + lane;
            req_w3[lane*32 +: 32] = 32'sd49152;
        end
        repeat (4) @(posedge clk);
        resetn = 1'b1;
        @(negedge clk);
        if (req_ready != 4'hf) begin
            $display("FAIL private perspective lanes were not ready together");
            $finish;
        end
        req_valid = 4'hf;
        @(negedge clk);
        req_valid = 4'd0;
        while (rsp_valid != 4'hf) begin
            @(posedge clk);
            cycles = cycles + 1;
            if (cycles > 160) begin
                $display("FAIL private perspective lanes timeout valid=%x",
                         rsp_valid);
                $finish;
            end
        end
        if (|rsp_error) begin
            $display("FAIL private perspective lane error=%x", rsp_error);
            $finish;
        end
        $display("PASS four private perspective lanes accept four quads in parallel");
        $finish;
    end
endmodule

module tb_mygpu_dual_perspective_cluster;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg [3:0] req_valid = 4'd0;
    wire [3:0] req_ready;
    reg [127:0] req_u0 = 128'd0;
    reg [127:0] req_v0 = 128'd0;
    reg [127:0] req_w0 = 128'd0;
    reg [127:0] req_u1 = 128'd0;
    reg [127:0] req_v1 = 128'd0;
    reg [127:0] req_w1 = 128'd0;
    reg [127:0] req_u2 = 128'd0;
    reg [127:0] req_v2 = 128'd0;
    reg [127:0] req_w2 = 128'd0;
    reg [127:0] req_u3 = 128'd0;
    reg [127:0] req_v3 = 128'd0;
    reg [127:0] req_w3 = 128'd0;
    wire [3:0] rsp_valid;
    wire [3:0] rsp_error;
    wire [127:0] rsp_u0;
    wire [127:0] rsp_v0;
    wire [127:0] rsp_u1;
    wire [127:0] rsp_v1;
    wire [127:0] rsp_u2;
    wire [127:0] rsp_v2;
    wire [127:0] rsp_u3;
    wire [127:0] rsp_v3;
    integer cycle_count = 0;

    always #5 clk = ~clk;

    mygpu_dual_perspective_cluster dut (
        .clk(clk),
        .resetn(resetn),
        .req_valid(req_valid),
        .req_ready(req_ready),
        .req_u_over_w0(req_u0),
        .req_v_over_w0(req_v0),
        .req_inv_w0(req_w0),
        .req_u_over_w1(req_u1),
        .req_v_over_w1(req_v1),
        .req_inv_w1(req_w1),
        .req_u_over_w2(req_u2),
        .req_v_over_w2(req_v2),
        .req_inv_w2(req_w2),
        .req_u_over_w3(req_u3),
        .req_v_over_w3(req_v3),
        .req_inv_w3(req_w3),
        .rsp_valid(rsp_valid),
        .rsp_error(rsp_error),
        .rsp_u0(rsp_u0),
        .rsp_v0(rsp_v0),
        .rsp_u1(rsp_u1),
        .rsp_v1(rsp_v1),
        .rsp_u2(rsp_u2),
        .rsp_v2(rsp_v2),
        .rsp_u3(rsp_u3),
        .rsp_v3(rsp_v3)
    );

    always @(posedge clk) begin
        if (resetn) begin
            cycle_count = cycle_count + 1;
            if (cycle_count > 300) begin
                $display("FAIL dual perspective cluster timeout");
                $finish;
            end
        end
    end

    task set_lane;
        input integer lane;
        input signed [31:0] numerator;
        begin
            req_u0[lane*32 +: 32] = numerator;
            req_v0[lane*32 +: 32] = numerator >>> 1;
            req_w0[lane*32 +: 32] = 32'sd65536;
            req_u1[lane*32 +: 32] = numerator;
            req_v1[lane*32 +: 32] = numerator >>> 1;
            req_w1[lane*32 +: 32] = 32'sd65536;
            req_u2[lane*32 +: 32] = numerator;
            req_v2[lane*32 +: 32] = numerator >>> 1;
            req_w2[lane*32 +: 32] = 32'sd65536;
            req_u3[lane*32 +: 32] = numerator;
            req_v3[lane*32 +: 32] = numerator >>> 1;
            req_w3[lane*32 +: 32] = 32'sd65536;
        end
    endtask

    task issue_pair;
        input [3:0] lanes;
        input signed [31:0] expected_low;
        input signed [31:0] expected_high;
        input integer low_lane;
        input integer high_lane;
        begin
            @(negedge clk);
            req_valid = lanes;
            #1;
            if ((req_ready & lanes) != lanes) begin
                $display("FAIL dual cluster did not accept both pairs");
                $finish;
            end
            @(negedge clk);
            req_valid = 4'd0;
            wait (|rsp_valid);
            #1;
            if (rsp_valid != lanes || |rsp_error ||
                $signed(rsp_u0[low_lane*32 +: 32]) !== expected_low ||
                $signed(rsp_u0[high_lane*32 +: 32]) !== expected_high) begin
                $display("FAIL dual cluster response lanes=%b rsp=%b",
                         lanes, rsp_valid);
                $finish;
            end
            @(negedge clk);
        end
    endtask

    initial begin
        set_lane(0, 32'sd65536);
        set_lane(1, 32'sd98304);
        set_lane(2, 32'sd131072);
        set_lane(3, 32'sd163840);

        repeat (4) @(posedge clk);
        resetn = 1'b1;
        issue_pair(4'b0101, 32'sd65536, 32'sd131072, 0, 2);
        issue_pair(4'b1010, 32'sd98304, 32'sd163840, 1, 3);

        $display("PASS dual perspective clusters accept two quads in parallel");
        $finish;
    end
endmodule

module tb_mygpu_perspective_quad_pipeline;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg in_valid = 1'b0;
    reg signed [31:0] in_u0;
    reg signed [31:0] in_v0;
    reg signed [31:0] in_w0;
    reg signed [31:0] in_u1;
    reg signed [31:0] in_v1;
    reg signed [31:0] in_w1;
    reg signed [31:0] in_u2;
    reg signed [31:0] in_v2;
    reg signed [31:0] in_w2;
    reg signed [31:0] in_u3;
    reg signed [31:0] in_v3;
    reg signed [31:0] in_w3;
    wire out_valid;
    wire out_error;
    wire signed [31:0] out_u0;
    wire signed [31:0] out_v0;
    wire signed [31:0] out_u1;
    wire signed [31:0] out_v1;
    wire signed [31:0] out_u2;
    wire signed [31:0] out_v2;
    wire signed [31:0] out_u3;
    wire signed [31:0] out_v3;
    integer cycle_count = 0;
    integer request_cycle = 0;
    integer first_latency = 0;

    always #5 clk = ~clk;

    mygpu_perspective_quad_pipeline dut (
        .clk(clk),
        .resetn(resetn),
        .in_valid(in_valid),
        .in_u_over_w0(in_u0),
        .in_v_over_w0(in_v0),
        .in_inv_w0(in_w0),
        .in_u_over_w1(in_u1),
        .in_v_over_w1(in_v1),
        .in_inv_w1(in_w1),
        .in_u_over_w2(in_u2),
        .in_v_over_w2(in_v2),
        .in_inv_w2(in_w2),
        .in_u_over_w3(in_u3),
        .in_v_over_w3(in_v3),
        .in_inv_w3(in_w3),
        .out_valid(out_valid),
        .out_error(out_error),
        .out_u0(out_u0),
        .out_v0(out_v0),
        .out_u1(out_u1),
        .out_v1(out_v1),
        .out_u2(out_u2),
        .out_v2(out_v2),
        .out_u3(out_u3),
        .out_v3(out_v3)
    );

    function signed [31:0] reference_divide;
        input signed [31:0] numerator;
        input signed [31:0] denominator;
        reg negative;
        reg [31:0] numerator_magnitude;
        reg [47:0] dividend;
        reg [47:0] quotient;
        reg [31:0] remainder;
        reg [48:0] rounded_quotient;
        begin
            negative = numerator[31] ^ denominator[31];
            numerator_magnitude = numerator[31] ?
                (~numerator + 32'd1) : numerator;
            if (denominator == 32'sd0) begin
                reference_divide = 32'sd0;
            end else begin
                dividend = {numerator_magnitude, 16'd0};
                quotient = dividend / denominator[31:0];
                remainder = dividend % denominator[31:0];
                rounded_quotient = {1'b0, quotient} +
                    (({remainder, 1'b0} >= denominator[31:0]) ?
                        49'd1 : 49'd0);
                if (!negative &&
                    rounded_quotient > 49'h0_7fff_ffff)
                    reference_divide = 32'sh7fff_ffff;
                else if (negative &&
                         rounded_quotient > 49'h0_8000_0000)
                    reference_divide = 32'sh8000_0000;
                else if (negative)
                    reference_divide =
                        -$signed(rounded_quotient[31:0]);
                else
                    reference_divide =
                        $signed(rounded_quotient[31:0]);
            end
        end
    endfunction

    always @(posedge clk) begin
        if (resetn) begin
            cycle_count = cycle_count + 1;
            if (cycle_count > 300) begin
                $display("FAIL shared perspective quad pipeline timeout issue=%0d/%0d collect=%0d pixel_in=%0d pixel_out=%0d normalize=%0d seed=%0d correction=%0d",
                         dut.stream.issue_active,
                         dut.stream.issue_index,
                         dut.stream.collect_index,
                         dut.stream.pixel_in_valid,
                         dut.stream.pixel_out_valid,
                         dut.stream.pixel_pipeline.reciprocal_normalize_valid,
                         dut.stream.pixel_pipeline.reciprocal_seed_valid,
                         dut.stream.pixel_pipeline.correction_valid);
                $finish;
            end
        end
    end

    initial begin
        in_u0 = 32'sd11613;
        in_v0 = -32'sd41213;
        in_w0 = 32'sd41044;
        in_u1 = 32'sd65536;
        in_v1 = 32'sd32768;
        in_w1 = 32'sd65536;
        in_u2 = 32'sd32768;
        in_v2 = -32'sd32768;
        in_w2 = 32'sd3;
        in_u3 = 32'sh8000_0000;
        in_v3 = 32'sh7fff_ffff;
        in_w3 = 32'sd65537;

        repeat (4) @(posedge clk);
        resetn = 1'b1;
        @(negedge clk);
        request_cycle = cycle_count;
        in_valid = 1'b1;
        @(negedge clk);
        in_valid = 1'b0;

        wait (out_valid);
        first_latency = cycle_count - request_cycle;
        if (out_error ||
            out_u0 !== reference_divide(in_u0, in_w0) ||
            out_v0 !== reference_divide(in_v0, in_w0) ||
            out_u1 !== reference_divide(in_u1, in_w1) ||
            out_v1 !== reference_divide(in_v1, in_w1) ||
            out_u2 !== reference_divide(in_u2, in_w2) ||
            out_v2 !== reference_divide(in_v2, in_w2) ||
            out_u3 !== reference_divide(in_u3, in_w3) ||
            out_v3 !== reference_divide(in_v3, in_w3)) begin
            $display("FAIL shared perspective quad result/order");
            $finish;
        end

        @(negedge clk);
        in_w2 = 32'sd0;
        in_valid = 1'b1;
        @(negedge clk);
        in_valid = 1'b0;
        wait (out_valid);
        if (!out_error) begin
            $display("FAIL shared perspective quad error accumulation");
            $finish;
        end

        $display("PASS shared pipelined perspective divider: latency=%0d",
                 first_latency);
        $finish;
    end
endmodule

module tb_mygpu_shared_perspective;
    localparam integer LANE_COUNT = 4;
    localparam integer REQUEST_COUNT = 4;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg [LANE_COUNT-1:0] req_valid = {LANE_COUNT{1'b0}};
    wire [LANE_COUNT-1:0] req_ready;
    reg [LANE_COUNT*32-1:0] req_u0 = 0;
    reg [LANE_COUNT*32-1:0] req_v0 = 0;
    reg [LANE_COUNT*32-1:0] req_w0 = 0;
    reg [LANE_COUNT*32-1:0] req_u1 = 0;
    reg [LANE_COUNT*32-1:0] req_v1 = 0;
    reg [LANE_COUNT*32-1:0] req_w1 = 0;
    reg [LANE_COUNT*32-1:0] req_u2 = 0;
    reg [LANE_COUNT*32-1:0] req_v2 = 0;
    reg [LANE_COUNT*32-1:0] req_w2 = 0;
    reg [LANE_COUNT*32-1:0] req_u3 = 0;
    reg [LANE_COUNT*32-1:0] req_v3 = 0;
    reg [LANE_COUNT*32-1:0] req_w3 = 0;
    wire [LANE_COUNT-1:0] rsp_valid;
    wire [LANE_COUNT-1:0] rsp_error;
    wire signed [31:0] rsp_u0;
    wire signed [31:0] rsp_v0;
    wire signed [31:0] rsp_u1;
    wire signed [31:0] rsp_v1;
    wire signed [31:0] rsp_u2;
    wire signed [31:0] rsp_v2;
    wire signed [31:0] rsp_u3;
    wire signed [31:0] rsp_v3;

    integer accepted_count = 0;
    integer response_count = 0;
    integer cycle_count = 0;
    integer previous_accept_cycle = -1;
    integer lane;
    reg [1:0] expected_lane [0:REQUEST_COUNT-1];
    reg signed [31:0] expected_u0 [0:REQUEST_COUNT-1];
    reg signed [31:0] expected_v0 [0:REQUEST_COUNT-1];
    reg signed [31:0] expected_u1 [0:REQUEST_COUNT-1];
    reg signed [31:0] expected_v1 [0:REQUEST_COUNT-1];
    reg signed [31:0] expected_u2 [0:REQUEST_COUNT-1];
    reg signed [31:0] expected_v2 [0:REQUEST_COUNT-1];
    reg signed [31:0] expected_u3 [0:REQUEST_COUNT-1];
    reg signed [31:0] expected_v3 [0:REQUEST_COUNT-1];

    always #5 clk = ~clk;

    mygpu_shared_perspective #(
        .LANE_COUNT(LANE_COUNT)
    ) dut (
        .clk(clk),
        .resetn(resetn),
        .req_valid(req_valid),
        .req_ready(req_ready),
        .req_u_over_w0(req_u0),
        .req_v_over_w0(req_v0),
        .req_inv_w0(req_w0),
        .req_u_over_w1(req_u1),
        .req_v_over_w1(req_v1),
        .req_inv_w1(req_w1),
        .req_u_over_w2(req_u2),
        .req_v_over_w2(req_v2),
        .req_inv_w2(req_w2),
        .req_u_over_w3(req_u3),
        .req_v_over_w3(req_v3),
        .req_inv_w3(req_w3),
        .rsp_valid(rsp_valid),
        .rsp_error(rsp_error),
        .rsp_u0(rsp_u0),
        .rsp_v0(rsp_v0),
        .rsp_u1(rsp_u1),
        .rsp_v1(rsp_v1),
        .rsp_u2(rsp_u2),
        .rsp_v2(rsp_v2),
        .rsp_u3(rsp_u3),
        .rsp_v3(rsp_v3)
    );

    function signed [31:0] select_lane_word;
        input [LANE_COUNT*32-1:0] words;
        input integer lane_index;
        begin
            select_lane_word = words[lane_index*32 +: 32];
        end
    endfunction

    function signed [31:0] reference_divide;
        input signed [31:0] numerator;
        input signed [31:0] denominator;
        reg negative;
        reg [31:0] numerator_magnitude;
        reg [47:0] dividend;
        reg [47:0] quotient;
        reg [31:0] remainder;
        reg [48:0] rounded_quotient;
        begin
            negative = numerator[31] ^ denominator[31];
            numerator_magnitude = numerator[31] ?
                (~numerator + 32'd1) : numerator;
            dividend = {numerator_magnitude, 16'd0};
            quotient = dividend / denominator[31:0];
            remainder = dividend % denominator[31:0];
            rounded_quotient = {1'b0, quotient} +
                (({remainder, 1'b0} >= denominator[31:0]) ?
                    49'd1 : 49'd0);
            if (!negative && rounded_quotient > 49'h0_7fff_ffff)
                reference_divide = 32'sh7fff_ffff;
            else if (negative &&
                     rounded_quotient > 49'h0_8000_0000)
                reference_divide = 32'sh8000_0000;
            else if (negative)
                reference_divide = -$signed(rounded_quotient[31:0]);
            else
                reference_divide = $signed(rounded_quotient[31:0]);
        end
    endfunction

    task set_lane;
        input integer lane_index;
        input signed [31:0] base;
        begin
            req_u0[lane_index*32 +: 32] = base + 32'sd101;
            req_v0[lane_index*32 +: 32] = -base - 32'sd203;
            req_w0[lane_index*32 +: 32] = 32'sd41044 + lane_index;
            req_u1[lane_index*32 +: 32] = base + 32'sd307;
            req_v1[lane_index*32 +: 32] = -base - 32'sd409;
            req_w1[lane_index*32 +: 32] = 32'sd65536 + lane_index;
            req_u2[lane_index*32 +: 32] = base + 32'sd503;
            req_v2[lane_index*32 +: 32] = -base - 32'sd601;
            req_w2[lane_index*32 +: 32] = 32'sd32769 + lane_index;
            req_u3[lane_index*32 +: 32] = base + 32'sd701;
            req_v3[lane_index*32 +: 32] = -base - 32'sd809;
            req_w3[lane_index*32 +: 32] = 32'sd49157 + lane_index;
        end
    endtask

    always @(posedge clk) begin
        if (resetn) begin
            cycle_count = cycle_count + 1;
            if (|(req_valid & req_ready)) begin
                for (lane = 0; lane < LANE_COUNT; lane = lane + 1) begin
                    if (req_valid[lane] && req_ready[lane]) begin
                        if (accepted_count >= REQUEST_COUNT) begin
                            $display("FAIL too many shared perspective accepts");
                            $finish;
                        end
                        if (accepted_count != lane) begin
                            $display("FAIL round-robin order accept=%0d lane=%0d",
                                     accepted_count, lane);
                            $finish;
                        end
                        if (previous_accept_cycle >= 0 &&
                            cycle_count != previous_accept_cycle + 4) begin
                            $display("FAIL shared perspective issue spacing=%0d",
                                     cycle_count - previous_accept_cycle);
                            $finish;
                        end
                        previous_accept_cycle = cycle_count;
                        expected_lane[accepted_count] = lane;
                        expected_u0[accepted_count] = reference_divide(
                            select_lane_word(req_u0, lane),
                            select_lane_word(req_w0, lane));
                        expected_v0[accepted_count] = reference_divide(
                            select_lane_word(req_v0, lane),
                            select_lane_word(req_w0, lane));
                        expected_u1[accepted_count] = reference_divide(
                            select_lane_word(req_u1, lane),
                            select_lane_word(req_w1, lane));
                        expected_v1[accepted_count] = reference_divide(
                            select_lane_word(req_v1, lane),
                            select_lane_word(req_w1, lane));
                        expected_u2[accepted_count] = reference_divide(
                            select_lane_word(req_u2, lane),
                            select_lane_word(req_w2, lane));
                        expected_v2[accepted_count] = reference_divide(
                            select_lane_word(req_v2, lane),
                            select_lane_word(req_w2, lane));
                        expected_u3[accepted_count] = reference_divide(
                            select_lane_word(req_u3, lane),
                            select_lane_word(req_w3, lane));
                        expected_v3[accepted_count] = reference_divide(
                            select_lane_word(req_v3, lane),
                            select_lane_word(req_w3, lane));
                        accepted_count = accepted_count + 1;
                        req_valid[lane] <= 1'b0;
                    end
                end
            end

            if (|rsp_valid) begin
                if (rsp_valid != (4'b0001 << expected_lane[response_count])) begin
                    $display("FAIL shared perspective response tag/order");
                    $finish;
                end
                if (|rsp_error ||
                    rsp_u0 !== expected_u0[response_count] ||
                    rsp_v0 !== expected_v0[response_count] ||
                    rsp_u1 !== expected_u1[response_count] ||
                    rsp_v1 !== expected_v1[response_count] ||
                    rsp_u2 !== expected_u2[response_count] ||
                    rsp_v2 !== expected_v2[response_count] ||
                    rsp_u3 !== expected_u3[response_count] ||
                    rsp_v3 !== expected_v3[response_count]) begin
                    $display("FAIL shared perspective payload response=%0d",
                             response_count);
                    $finish;
                end
                response_count = response_count + 1;
            end

            if (cycle_count > 300) begin
                $display("FAIL shared perspective timeout accept=%0d rsp=%0d",
                         accepted_count, response_count);
                $finish;
            end
        end
    end

    initial begin
        for (lane = 0; lane < LANE_COUNT; lane = lane + 1)
            set_lane(lane, 32'sd10000 * (lane + 1));

        repeat (4) @(posedge clk);
        resetn = 1'b1;
        @(negedge clk);
        req_valid = {LANE_COUNT{1'b1}};

        wait (response_count == REQUEST_COUNT);
        @(posedge clk);
        $display("PASS shared perspective round-robin tags and quad throughput");
        $finish;
    end
endmodule
