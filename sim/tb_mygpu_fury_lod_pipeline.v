`timescale 1ns / 1ps

module tb_mygpu_fury_lod_pipeline;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg resetn = 1'b0;
    reg flush = 1'b0;
    reg in_valid = 1'b0;
    reg [1:0] in_slot = 2'd0;
    reg [31:0] in_product0 = 32'd0;
    reg [31:0] in_product1 = 32'd0;
    reg [31:0] in_product2 = 32'd0;
    reg [31:0] in_product3 = 32'd0;
    reg [7:0] in_mip_count = 8'd1;
    reg [2:0] in_min_filter = 3'd0;
    reg in_mag_filter_linear = 1'b0;

    wire out_valid;
    wire [1:0] out_slot;
    wire [3:0] out_level;
    wire out_linear;

    reg [1:0] expected_slot [0:3];
    reg [3:0] expected_level [0:3];
    reg expected_linear [0:3];
    integer received = 0;
    integer cycle;

    mygpu_fury_lod_pipeline #(
        .SLOT_WIDTH(2)
    ) dut (
        .clk(clk), .resetn(resetn), .flush(flush),
        .in_valid(in_valid), .in_slot(in_slot),
        .in_product0(in_product0), .in_product1(in_product1),
        .in_product2(in_product2), .in_product3(in_product3),
        .in_mip_count(in_mip_count), .in_min_filter(in_min_filter),
        .in_mag_filter_linear(in_mag_filter_linear),
        .out_valid(out_valid), .out_slot(out_slot),
        .out_level(out_level), .out_linear(out_linear)
    );

    always @(negedge clk) begin
        if (out_valid) begin
            if (received >= 4 ||
                out_slot !== expected_slot[received] ||
                out_level !== expected_level[received] ||
                out_linear !== expected_linear[received]) begin
                $display("FAIL Fury LOD output=%0d slot=%0d/%0d level=%0d/%0d linear=%0d/%0d",
                         received, out_slot, expected_slot[received],
                         out_level, expected_level[received],
                         out_linear, expected_linear[received]);
                $finish;
            end
            received = received + 1;
        end
    end

    initial begin
        expected_slot[0] = 2'd0;
        expected_level[0] = 4'd0;
        expected_linear[0] = 1'b1;
        expected_slot[1] = 2'd1;
        expected_level[1] = 4'd4;
        expected_linear[1] = 1'b0;
        expected_slot[2] = 2'd2;
        expected_level[2] = 4'd5;
        expected_linear[2] = 1'b1;
        expected_slot[3] = 2'd3;
        expected_level[3] = 4'd12;
        expected_linear[3] = 1'b0;

        repeat (3) @(negedge clk);
        resetn = 1'b1;

        // Exactly one texel squared selects magnification filtering.
        @(negedge clk);
        in_valid = 1'b1;
        in_slot = 2'd0;
        in_product0 = 32'd128;
        in_product1 = 32'd128;
        in_product2 = 32'd1;
        in_product3 = 32'd1;
        in_mip_count = 8'd8;
        in_min_filter = 3'd2;
        in_mag_filter_linear = 1'b1;

        // 2^16 footprint selects level four.
        @(negedge clk);
        in_slot = 2'd1;
        in_product0 = 32'd32768;
        in_product1 = 32'd32768;
        in_product2 = 32'd16;
        in_product3 = 32'd16;
        in_mip_count = 8'd8;
        in_min_filter = 3'd2;
        in_mag_filter_linear = 1'b1;

        // A large Y derivative is clamped to the final available mip.
        @(negedge clk);
        in_slot = 2'd2;
        in_product0 = 32'd0;
        in_product1 = 32'd0;
        in_product2 = 32'h1000_0000;
        in_product3 = 32'd0;
        in_mip_count = 8'd6;
        in_min_filter = 3'd5;
        in_mag_filter_linear = 1'b0;

        // Exercise the 33rd sum bit without saturating the selected level.
        @(negedge clk);
        in_slot = 2'd3;
        in_product0 = 32'hffff_ffff;
        in_product1 = 32'd1;
        in_product2 = 32'd0;
        in_product3 = 32'd0;
        in_mip_count = 8'd16;
        in_min_filter = 3'd2;
        in_mag_filter_linear = 1'b1;

        @(negedge clk);
        in_valid = 1'b0;

        for (cycle = 0; cycle < 24 && received != 4;
             cycle = cycle + 1)
            @(negedge clk);
        if (received != 4) begin
            $display("FAIL Fury LOD timeout received=%0d", received);
            $finish;
        end

        // Flush must discard a partially completed selection.
        @(negedge clk);
        in_valid = 1'b1;
        in_slot = 2'd0;
        in_product0 = 32'h0100_0000;
        in_product1 = 32'd0;
        in_product2 = 32'd0;
        in_product3 = 32'd0;
        @(negedge clk);
        in_valid = 1'b0;
        flush = 1'b1;
        @(negedge clk);
        flush = 1'b0;
        repeat (8) @(negedge clk);
        if (received != 4) begin
            $display("FAIL Fury LOD flush leaked output received=%0d",
                     received);
            $finish;
        end

        $display("PASS Fury pipelined LOD selection");
        $finish;
    end

endmodule
