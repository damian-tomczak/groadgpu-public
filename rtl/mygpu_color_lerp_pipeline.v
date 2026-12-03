`timescale 1ns / 1ps

module mygpu_color_lerp_pipeline (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire [31:0] in_color_a,
    input wire [31:0] in_color_b,
    input wire [7:0] in_fraction,
    output reg out_valid,
    output reg [31:0] out_color
);

    wire signed [8:0] input_delta0 =
        $signed({1'b0, in_color_b[7:0]}) -
        $signed({1'b0, in_color_a[7:0]});
    wire signed [8:0] input_delta1 =
        $signed({1'b0, in_color_b[15:8]}) -
        $signed({1'b0, in_color_a[15:8]});
    wire signed [8:0] input_delta2 =
        $signed({1'b0, in_color_b[23:16]}) -
        $signed({1'b0, in_color_a[23:16]});
    wire signed [8:0] input_delta3 =
        $signed({1'b0, in_color_b[31:24]}) -
        $signed({1'b0, in_color_a[31:24]});

    reg delta_stage_valid;
    reg [31:0] delta_stage_color_a;
    reg [7:0] delta_stage_fraction;
    reg signed [8:0] delta_stage_delta0;
    reg signed [8:0] delta_stage_delta1;
    reg signed [8:0] delta_stage_delta2;
    reg signed [8:0] delta_stage_delta3;

    wire [8:0] delta_stage_magnitude0 = delta_stage_delta0[8] ?
        (~delta_stage_delta0 + 9'd1) : delta_stage_delta0;
    wire [8:0] delta_stage_magnitude1 = delta_stage_delta1[8] ?
        (~delta_stage_delta1 + 9'd1) : delta_stage_delta1;
    wire [8:0] delta_stage_magnitude2 = delta_stage_delta2[8] ?
        (~delta_stage_delta2 + 9'd1) : delta_stage_delta2;
    wire [8:0] delta_stage_magnitude3 = delta_stage_delta3[8] ?
        (~delta_stage_delta3 + 9'd1) : delta_stage_delta3;

    reg stage0_valid;
    reg [31:0] stage0_color_a;
    reg [7:0] stage0_fraction;
    reg [8:0] stage0_magnitude0;
    reg [8:0] stage0_magnitude1;
    reg [8:0] stage0_magnitude2;
    reg [8:0] stage0_magnitude3;
    reg [3:0] stage0_negative;

    reg stage1_valid;
    reg [31:0] stage1_color_a;
    reg [3:0] stage1_negative;

    reg stage2_valid;
    reg [31:0] stage2_color_a;
    reg [3:0] stage2_negative;
    reg product_meta_valid;
    reg [31:0] product_meta_color_a;
    reg [3:0] product_meta_negative;

    wire product_valid0;
    wire product_valid1;
    wire product_valid2;
    wire product_valid3;
    wire [16:0] product0;
    wire [16:0] product1;
    wire [16:0] product2;
    wire [16:0] product3;

    mygpu_dsp_mul_chunk #(.A_WIDTH(9), .B_WIDTH(8)) product_lane0 (
        .clk(clk), .resetn(resetn), .in_valid(stage0_valid),
        .in_a(stage0_magnitude0), .in_b(stage0_fraction),
        .out_valid(product_valid0), .out_product(product0)
    );
    mygpu_dsp_mul_chunk #(.A_WIDTH(9), .B_WIDTH(8)) product_lane1 (
        .clk(clk), .resetn(resetn), .in_valid(stage0_valid),
        .in_a(stage0_magnitude1), .in_b(stage0_fraction),
        .out_valid(product_valid1), .out_product(product1)
    );
    mygpu_dsp_mul_chunk #(.A_WIDTH(9), .B_WIDTH(8)) product_lane2 (
        .clk(clk), .resetn(resetn), .in_valid(stage0_valid),
        .in_a(stage0_magnitude2), .in_b(stage0_fraction),
        .out_valid(product_valid2), .out_product(product2)
    );
    mygpu_dsp_mul_chunk #(.A_WIDTH(9), .B_WIDTH(8)) product_lane3 (
        .clk(clk), .resetn(resetn), .in_valid(stage0_valid),
        .in_a(stage0_magnitude3), .in_b(stage0_fraction),
        .out_valid(product_valid3), .out_product(product3)
    );

    wire product_values_valid = product_meta_valid && product_valid0 &&
        product_valid1 && product_valid2 && product_valid3;

    wire signed [18:0] stage2_signed_product0 = product_meta_negative[0] ?
        -$signed({2'b00, product0}) : $signed({2'b00, product0});
    wire signed [18:0] stage2_signed_product1 = product_meta_negative[1] ?
        -$signed({2'b00, product1}) : $signed({2'b00, product1});
    wire signed [18:0] stage2_signed_product2 = product_meta_negative[2] ?
        -$signed({2'b00, product2}) : $signed({2'b00, product2});
    wire signed [18:0] stage2_signed_product3 = product_meta_negative[3] ?
        -$signed({2'b00, product3}) : $signed({2'b00, product3});

    wire signed [18:0] stage2_value0 =
        $signed({3'b000, product_meta_color_a[7:0], 1'b1, 7'd0}) +
        stage2_signed_product0;
    wire signed [18:0] stage2_value1 =
        $signed({3'b000, product_meta_color_a[15:8], 1'b1, 7'd0}) +
        stage2_signed_product1;
    wire signed [18:0] stage2_value2 =
        $signed({3'b000, product_meta_color_a[23:16], 1'b1, 7'd0}) +
        stage2_signed_product2;
    wire signed [18:0] stage2_value3 =
        $signed({3'b000, product_meta_color_a[31:24], 1'b1, 7'd0}) +
        stage2_signed_product3;

    reg stage3_valid;
    reg signed [18:0] stage3_value0;
    reg signed [18:0] stage3_value1;
    reg signed [18:0] stage3_value2;
    reg signed [18:0] stage3_value3;

    function [7:0] clamp_channel;
        input signed [18:0] value;
        begin
            if (value < 19'sd0)
                clamp_channel = 8'd0;
            else if (value > 19'sd65535)
                clamp_channel = 8'd255;
            else
                clamp_channel = value[15:8];
        end
    endfunction

    always @(posedge clk) begin
        if (!resetn) begin
            delta_stage_valid <= 1'b0;
            stage0_valid <= 1'b0;
            stage1_valid <= 1'b0;
            stage2_valid <= 1'b0;
            product_meta_valid <= 1'b0;
            stage3_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            delta_stage_valid <= in_valid;
            if (in_valid) begin
                delta_stage_color_a <= in_color_a;
                delta_stage_fraction <= in_fraction;
                delta_stage_delta0 <= input_delta0;
                delta_stage_delta1 <= input_delta1;
                delta_stage_delta2 <= input_delta2;
                delta_stage_delta3 <= input_delta3;
            end

            stage0_valid <= delta_stage_valid;
            if (delta_stage_valid) begin
                stage0_color_a <= delta_stage_color_a;
                stage0_fraction <= delta_stage_fraction;
                stage0_magnitude0 <= delta_stage_magnitude0;
                stage0_magnitude1 <= delta_stage_magnitude1;
                stage0_magnitude2 <= delta_stage_magnitude2;
                stage0_magnitude3 <= delta_stage_magnitude3;
                stage0_negative <= {
                    delta_stage_delta3[8], delta_stage_delta2[8],
                    delta_stage_delta1[8], delta_stage_delta0[8]
                };
            end

            stage1_valid <= stage0_valid;
            if (stage0_valid) begin
                stage1_color_a <= stage0_color_a;
                stage1_negative <= stage0_negative;
            end

            stage2_valid <= stage1_valid;
            if (stage1_valid) begin
                stage2_color_a <= stage1_color_a;
                stage2_negative <= stage1_negative;
            end

            product_meta_valid <= stage2_valid;
            if (stage2_valid) begin
                product_meta_color_a <= stage2_color_a;
                product_meta_negative <= stage2_negative;
            end

            stage3_valid <= product_values_valid;
            if (product_values_valid) begin
                stage3_value0 <= stage2_value0;
                stage3_value1 <= stage2_value1;
                stage3_value2 <= stage2_value2;
                stage3_value3 <= stage2_value3;
            end

            out_valid <= stage3_valid;
            if (stage3_valid) begin
                out_color <= {
                    clamp_channel(stage3_value3),
                    clamp_channel(stage3_value2),
                    clamp_channel(stage3_value1),
                    clamp_channel(stage3_value0)
                };
            end
        end
    end

endmodule
