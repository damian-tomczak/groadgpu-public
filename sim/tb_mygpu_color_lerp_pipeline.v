`timescale 1ns / 1ps

module tb_mygpu_color_lerp_pipeline;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg in_valid = 1'b0;
    reg [31:0] in_color_a = 32'd0;
    reg [31:0] in_color_b = 32'd0;
    reg [7:0] in_fraction = 8'd0;
    wire out_valid;
    wire [31:0] out_color;

    reg [31:0] colors_a [0:7];
    reg [31:0] colors_b [0:7];
    reg [7:0] fractions [0:7];
    reg [31:0] expected [0:7];
    integer sent = 0;
    integer received = 0;
    integer cycles = 0;

    always #4 clk = ~clk;

    function [7:0] reference_channel;
        input [7:0] a;
        input [7:0] b;
        input [7:0] fraction;
        integer delta;
        integer value;
        begin
            delta = b - a;
            value = a * 256 + delta * fraction + 128;
            if (value < 0)
                reference_channel = 8'd0;
            else if (value > 65535)
                reference_channel = 8'd255;
            else
                reference_channel = value >> 8;
        end
    endfunction

    function [31:0] reference_color;
        input [31:0] a;
        input [31:0] b;
        input [7:0] fraction;
        begin
            reference_color = {
                reference_channel(a[31:24], b[31:24], fraction),
                reference_channel(a[23:16], b[23:16], fraction),
                reference_channel(a[15:8], b[15:8], fraction),
                reference_channel(a[7:0], b[7:0], fraction)
            };
        end
    endfunction

    mygpu_color_lerp_pipeline dut (
        .clk(clk),
        .resetn(resetn),
        .in_valid(in_valid),
        .in_color_a(in_color_a),
        .in_color_b(in_color_b),
        .in_fraction(in_fraction),
        .out_valid(out_valid),
        .out_color(out_color)
    );

    always @(posedge clk) begin
        if (resetn) begin
            cycles = cycles + 1;
            if (out_valid) begin
                if (out_color !== expected[received]) begin
                    $display("FAIL color lerp sample=%0d expected=%08x got=%08x",
                             received, expected[received], out_color);
                    $finish;
                end
                received = received + 1;
                if (received == 8) begin
                    $display("PASS registered DSP color lerp pipeline");
                    $finish;
                end
            end
            if (cycles > 100) begin
                $display("FAIL color lerp timeout sent=%0d received=%0d",
                         sent, received);
                $finish;
            end
        end
    end

    initial begin
        colors_a[0] = 32'h0000_0000;
        colors_b[0] = 32'hffff_ffff;
        fractions[0] = 8'd0;
        colors_a[1] = 32'h0000_0000;
        colors_b[1] = 32'hffff_ffff;
        fractions[1] = 8'd128;
        colors_a[2] = 32'hffff_ffff;
        colors_b[2] = 32'h0000_0000;
        fractions[2] = 8'd128;
        colors_a[3] = 32'h1020_3040;
        colors_b[3] = 32'he0c0_a080;
        fractions[3] = 8'd64;
        colors_a[4] = 32'he0c0_a080;
        colors_b[4] = 32'h1020_3040;
        fractions[4] = 8'd192;
        colors_a[5] = 32'hff00_7f80;
        colors_b[5] = 32'h00ff_807f;
        fractions[5] = 8'd255;
        colors_a[6] = 32'h0102_0304;
        colors_b[6] = 32'h0506_0708;
        fractions[6] = 8'd1;
        colors_a[7] = 32'h89ab_cdef;
        colors_b[7] = 32'h7654_3210;
        fractions[7] = 8'd213;

        repeat (4) @(posedge clk);
        resetn = 1'b1;
        for (sent = 0; sent < 8; sent = sent + 1) begin
            @(negedge clk);
            in_valid = 1'b1;
            in_color_a = colors_a[sent];
            in_color_b = colors_b[sent];
            in_fraction = fractions[sent];
            expected[sent] = reference_color(
                colors_a[sent], colors_b[sent], fractions[sent]);
        end
        @(negedge clk);
        in_valid = 1'b0;
    end

endmodule
