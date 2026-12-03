`timescale 1ns / 1ps

module tb_mygpu_fury_lod_input_pipeline;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg flush = 1'b0;
    reg in_valid = 1'b0;
    reg [3:0] in_mask = 4'd0;
    reg signed [31:0] in_u0 = 32'sd0;
    reg signed [31:0] in_v0 = 32'sd0;
    reg signed [31:0] in_u1 = 32'sd0;
    reg signed [31:0] in_v1 = 32'sd0;
    reg signed [31:0] in_u2 = 32'sd0;
    reg signed [31:0] in_v2 = 32'sd0;
    reg signed [31:0] in_u3 = 32'sd0;
    reg signed [31:0] in_v3 = 32'sd0;
    reg [3:0] in_width_log2 = 4'd0;
    reg [3:0] in_height_log2 = 4'd0;

    wire out_valid;
    wire [15:0] out_scaled_u_x;
    wire [15:0] out_scaled_v_x;
    wire [15:0] out_scaled_u_y;
    wire [15:0] out_scaled_v_y;

    integer output_count = 0;
    integer timeout_cycles = 0;
    reg allow_output = 1'b1;

    always #5 clk = ~clk;

    mygpu_fury_lod_input_pipeline dut (
        .clk(clk), .resetn(resetn), .flush(flush),
        .in_valid(in_valid), .in_mask(in_mask),
        .in_u0(in_u0), .in_v0(in_v0),
        .in_u1(in_u1), .in_v1(in_v1),
        .in_u2(in_u2), .in_v2(in_v2),
        .in_u3(in_u3), .in_v3(in_v3),
        .in_width_log2(in_width_log2),
        .in_height_log2(in_height_log2),
        .out_valid(out_valid),
        .out_scaled_u_x(out_scaled_u_x),
        .out_scaled_v_x(out_scaled_v_x),
        .out_scaled_u_y(out_scaled_u_y),
        .out_scaled_v_y(out_scaled_v_y)
    );

    task drive_request;
        input [3:0] mask;
        input signed [31:0] u0;
        input signed [31:0] v0;
        input signed [31:0] u1;
        input signed [31:0] v1;
        input signed [31:0] u2;
        input signed [31:0] v2;
        input signed [31:0] u3;
        input signed [31:0] v3;
        input [3:0] width_log2;
        input [3:0] height_log2;
        begin
            @(negedge clk);
            in_valid = 1'b1;
            in_mask = mask;
            in_u0 = u0;
            in_v0 = v0;
            in_u1 = u1;
            in_v1 = v1;
            in_u2 = u2;
            in_v2 = v2;
            in_u3 = u3;
            in_v3 = v3;
            in_width_log2 = width_log2;
            in_height_log2 = height_log2;
        end
    endtask

    always @(negedge clk) begin
        if (resetn && out_valid) begin
            if (!allow_output) begin
                $display("FAIL flushed LOD request produced output");
                $finish;
            end
            case (output_count)
                0: if (out_scaled_u_x != 16'd512 ||
                       out_scaled_v_x != 16'd0 ||
                       out_scaled_u_y != 16'd0 ||
                       out_scaled_v_y != 16'd512) begin
                    $display("FAIL LOD request 0 got %0d %0d %0d %0d",
                             out_scaled_u_x, out_scaled_v_x,
                             out_scaled_u_y, out_scaled_v_y);
                    $finish;
                end
                1: if (out_scaled_u_x != 16'd1024 ||
                       out_scaled_v_x != 16'd2048 ||
                       out_scaled_u_y != 16'd1024 ||
                       out_scaled_v_y != 16'd2048) begin
                    $display("FAIL LOD request 1 got %0d %0d %0d %0d",
                             out_scaled_u_x, out_scaled_v_x,
                             out_scaled_u_y, out_scaled_v_y);
                    $finish;
                end
                2: if (out_scaled_u_x != 16'hffff ||
                       out_scaled_v_x != 16'hffff ||
                       out_scaled_u_y != 16'hffff ||
                       out_scaled_v_y != 16'hffff) begin
                    $display("FAIL LOD saturation got %h %h %h %h",
                             out_scaled_u_x, out_scaled_v_x,
                             out_scaled_u_y, out_scaled_v_y);
                    $finish;
                end
                3: if (out_scaled_u_x != 16'd256 ||
                       out_scaled_v_x != 16'd128 ||
                       out_scaled_u_y != 16'd256 ||
                       out_scaled_v_y != 16'd128) begin
                    $display("FAIL post-flush LOD request got %0d %0d %0d %0d",
                             out_scaled_u_x, out_scaled_v_x,
                             out_scaled_u_y, out_scaled_v_y);
                    $finish;
                end
                default: begin
                    $display("FAIL unexpected extra LOD output");
                    $finish;
                end
            endcase
            output_count = output_count + 1;
        end
    end

    initial begin
        repeat (4) @(posedge clk);
        resetn = 1'b1;

        // Three consecutive requests prove one-quad-per-clock throughput.
        drive_request(4'b1111,
            0, 0, 32768, 0, 0, 65536, 32768, 65536, 4'd5, 4'd4);
        drive_request(4'b1111,
            0, 0, 1024, 2048, 1024, 2048, 2048, 4096,
            4'd11, 4'd11);
        drive_request(4'b1111,
            -32'sd200000, -32'sd200000, 0, 0,
            0, 0, 32'sd200000, 32'sd200000,
            4'd11, 4'd11);
        @(negedge clk);
        in_valid = 1'b0;

        while (output_count != 3) begin
            @(negedge clk);
            timeout_cycles = timeout_cycles + 1;
            if (timeout_cycles > 30) begin
                $display("FAIL LOD input pipeline stream timeout");
                $finish;
            end
        end

        // A flush must cancel every valid bit already in the four stages.
        drive_request(4'b1111,
            0, 0, 4096, 4096, 0, 4096, 4096, 8192, 4'd8, 4'd8);
        @(negedge clk);
        in_valid = 1'b0;
        flush = 1'b1;
        allow_output = 1'b0;
        @(negedge clk);
        flush = 1'b0;
        repeat (7) @(negedge clk);

        allow_output = 1'b1;
        drive_request(4'b1111,
            0, 0, 16384, 8192, 16384, 8192, 32768, 16384,
            4'd5, 4'd5);
        @(negedge clk);
        in_valid = 1'b0;
        timeout_cycles = 0;
        while (output_count != 4) begin
            @(negedge clk);
            timeout_cycles = timeout_cycles + 1;
            if (timeout_cycles > 20) begin
                $display("FAIL post-flush LOD request timeout");
                $finish;
            end
        end

        repeat (2) @(negedge clk);
        $display("PASS Fury pipelined LOD derivative input");
        $finish;
    end
endmodule
