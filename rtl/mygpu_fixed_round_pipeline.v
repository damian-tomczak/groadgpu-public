`timescale 1ns / 1ps

/*
 * Fixed-shift rounding paths used by the 400 MHz geometry frontend.  The
 * original expressions inferred 64/65-bit carry chains.  These pipelines
 * preserve the same signed rounding rules using registered carry limbs.
 * The matrix path keeps its extra accumulator bit through the final limb.
 */

module mygpu_q16_round_saturate_pipeline #(
    parameter integer WIDTH = 64
) (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire signed [WIDTH-1:0] in_value,
    output reg out_valid,
    output reg signed [31:0] out_value,
    output reg out_saturated
);

    wire [15:0] remainder = in_value[15:0];
    wire round_up = in_value[WIDTH-1] ?
        (remainder > 16'h8000) : (remainder >= 16'h8000);
    wire [32:0] low_sum_next =
        {1'b0, in_value[47:16]} + {{32{1'b0}}, round_up};

    reg stage0_valid;
    reg [31:0] stage0_low;
    reg stage0_carry;
    // Keep an extra sign bit so rounding cannot wrap the saturation sign.
    reg [WIDTH-48:0] stage0_high;

    wire [WIDTH-48:0] high_sum_next =
        stage0_high + {{(WIDTH-48){1'b0}}, stage0_carry};
    wire fits_positive = high_sum_next == 0 && !stage0_low[31];
    wire fits_negative = &high_sum_next && stage0_low[31];

    always @(posedge clk) begin
        if (!resetn) begin
            stage0_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            stage0_valid <= in_valid;
            out_valid <= stage0_valid;
        end

        if (in_valid) begin
            stage0_low <= low_sum_next[31:0];
            stage0_carry <= low_sum_next[32];
            stage0_high <= {in_value[WIDTH-1], in_value[WIDTH-1:48]};
        end

        if (stage0_valid) begin
            out_saturated <= !(fits_positive || fits_negative);
            if (fits_positive || fits_negative)
                out_value <= stage0_low;
            else if (high_sum_next[WIDTH-48])
                out_value <= 32'sh8000_0000;
            else
                out_value <= 32'sh7fff_ffff;
        end
    end

endmodule

/*
 * Signed fixed right shift with nearest rounding and ties away from zero.
 * For a negative two's-complement value the exact rule is equivalent to
 * adding (2^(SHIFT-1)-1) before the arithmetic shift; a positive value adds
 * 2^(SHIFT-1). The 65-bit adjustment is carried through 16-bit limbs.
 */
module mygpu_signed_round_shift_pipeline #(
    parameter integer SHIFT = 4
) (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire signed [63:0] in_value,
    output reg out_valid,
    output reg signed [63:0] out_value
);

    localparam [15:0] POSITIVE_BIAS = 16'd1 << (SHIFT - 1);
    localparam [15:0] NEGATIVE_BIAS = POSITIVE_BIAS - 16'd1;
    wire negative = in_value[63];
    wire [16:0] word0_sum =
        {1'b0, in_value[15:0]} +
        {1'b0, negative ? NEGATIVE_BIAS : POSITIVE_BIAS};

    reg stage0_valid;
    reg stage0_negative;
    reg [15:0] stage0_word0;
    reg stage0_carry;
    reg [47:0] stage0_upper;
    wire [16:0] word1_sum =
        {1'b0, stage0_upper[15:0]} +
        {{16{1'b0}}, stage0_carry};

    reg stage1_valid;
    reg stage1_negative;
    reg [15:0] stage1_word0;
    reg [15:0] stage1_word1;
    reg stage1_carry;
    reg [31:0] stage1_upper;
    wire [16:0] word2_sum =
        {1'b0, stage1_upper[15:0]} +
        {{16{1'b0}}, stage1_carry};

    reg stage2_valid;
    reg stage2_negative;
    reg [15:0] stage2_word0;
    reg [15:0] stage2_word1;
    reg [15:0] stage2_word2;
    reg stage2_carry;
    reg [15:0] stage2_word3;
    wire [16:0] word3_sum =
        {stage2_negative, stage2_word3} +
        {{16{1'b0}}, stage2_carry};
    wire signed [64:0] adjusted_value =
        $signed({word3_sum, stage2_word2, stage2_word1,
            stage2_word0});
    wire signed [64:0] shifted_value = adjusted_value >>> SHIFT;

    always @(posedge clk) begin
        if (!resetn) begin
            stage0_valid <= 1'b0;
            stage1_valid <= 1'b0;
            stage2_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            stage0_valid <= in_valid;
            stage1_valid <= stage0_valid;
            stage2_valid <= stage1_valid;
            out_valid <= stage2_valid;
        end

        if (in_valid) begin
            stage0_negative <= negative;
            stage0_word0 <= word0_sum[15:0];
            stage0_carry <= word0_sum[16];
            stage0_upper <= in_value[63:16];
        end
        if (stage0_valid) begin
            stage1_negative <= stage0_negative;
            stage1_word0 <= stage0_word0;
            stage1_word1 <= word1_sum[15:0];
            stage1_carry <= word1_sum[16];
            stage1_upper <= stage0_upper[47:16];
        end
        if (stage1_valid) begin
            stage2_negative <= stage1_negative;
            stage2_word0 <= stage1_word0;
            stage2_word1 <= stage1_word1;
            stage2_word2 <= word2_sum[15:0];
            stage2_carry <= word2_sum[16];
            stage2_word3 <= stage1_upper[31:16];
        end
        if (stage2_valid)
            out_value <= shifted_value[63:0];
    end

endmodule

/* Exact modulo-64 signed addition followed by signed-32 saturation. */
module mygpu_s64_add_saturate_s32_pipeline (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire signed [63:0] in_a,
    input wire signed [63:0] in_b,
    output reg out_valid,
    output reg signed [31:0] out_value,
    output reg out_saturated
);

    wire [16:0] word0_sum =
        {1'b0, in_a[15:0]} + {1'b0, in_b[15:0]};
    reg stage0_valid;
    reg [15:0] stage0_word0;
    reg stage0_carry;
    reg [47:0] stage0_a_upper;
    reg [47:0] stage0_b_upper;
    wire [16:0] word1_sum =
        {1'b0, stage0_a_upper[15:0]} +
        {1'b0, stage0_b_upper[15:0]} +
        {{16{1'b0}}, stage0_carry};

    reg stage1_valid;
    reg [15:0] stage1_word0;
    reg [15:0] stage1_word1;
    reg stage1_carry;
    reg [31:0] stage1_a_upper;
    reg [31:0] stage1_b_upper;
    wire [16:0] word2_sum =
        {1'b0, stage1_a_upper[15:0]} +
        {1'b0, stage1_b_upper[15:0]} +
        {{16{1'b0}}, stage1_carry};

    reg stage2_valid;
    reg [15:0] stage2_word0;
    reg [15:0] stage2_word1;
    reg [15:0] stage2_word2;
    reg stage2_carry;
    reg [15:0] stage2_a_word3;
    reg [15:0] stage2_b_word3;
    wire [16:0] word3_sum =
        {1'b0, stage2_a_word3} +
        {1'b0, stage2_b_word3} +
        {{16{1'b0}}, stage2_carry};
    wire [31:0] result_low = {stage2_word1, stage2_word0};
    wire [31:0] result_high = {word3_sum[15:0], stage2_word2};
    wire fits_positive = result_high == 32'd0 && !result_low[31];
    wire fits_negative = &result_high && result_low[31];

    always @(posedge clk) begin
        if (!resetn) begin
            stage0_valid <= 1'b0;
            stage1_valid <= 1'b0;
            stage2_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            stage0_valid <= in_valid;
            stage1_valid <= stage0_valid;
            stage2_valid <= stage1_valid;
            out_valid <= stage2_valid;
        end

        if (in_valid) begin
            stage0_word0 <= word0_sum[15:0];
            stage0_carry <= word0_sum[16];
            stage0_a_upper <= in_a[63:16];
            stage0_b_upper <= in_b[63:16];
        end
        if (stage0_valid) begin
            stage1_word0 <= stage0_word0;
            stage1_word1 <= word1_sum[15:0];
            stage1_carry <= word1_sum[16];
            stage1_a_upper <= stage0_a_upper[47:16];
            stage1_b_upper <= stage0_b_upper[47:16];
        end
        if (stage1_valid) begin
            stage2_word0 <= stage1_word0;
            stage2_word1 <= stage1_word1;
            stage2_word2 <= word2_sum[15:0];
            stage2_carry <= word2_sum[16];
            stage2_a_word3 <= stage1_a_upper[31:16];
            stage2_b_word3 <= stage1_b_upper[31:16];
        end
        if (stage2_valid) begin
            out_saturated <= !(fits_positive || fits_negative);
            if (fits_positive || fits_negative)
                out_value <= result_low;
            else if (result_high[31])
                out_value <= 32'sh8000_0000;
            else
                out_value <= 32'sh7fff_ffff;
        end
    end

endmodule

/* Exact modulo-64 subtraction split into four 16-bit carry limbs. */
module mygpu_s64_sub_pipeline (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire signed [63:0] in_a,
    input wire signed [63:0] in_b,
    output reg out_valid,
    output reg signed [63:0] out_value
);

    wire [16:0] word0_sum =
        {1'b0, in_a[15:0]} + {1'b0, ~in_b[15:0]} + 17'd1;
    reg stage0_valid;
    reg [15:0] stage0_word0;
    reg stage0_carry;
    reg [47:0] stage0_a_upper;
    reg [47:0] stage0_b_upper;
    wire [16:0] word1_sum =
        {1'b0, stage0_a_upper[15:0]} +
        {1'b0, ~stage0_b_upper[15:0]} +
        {{16{1'b0}}, stage0_carry};

    reg stage1_valid;
    reg [15:0] stage1_word0;
    reg [15:0] stage1_word1;
    reg stage1_carry;
    reg [31:0] stage1_a_upper;
    reg [31:0] stage1_b_upper;
    wire [16:0] word2_sum =
        {1'b0, stage1_a_upper[15:0]} +
        {1'b0, ~stage1_b_upper[15:0]} +
        {{16{1'b0}}, stage1_carry};

    reg stage2_valid;
    reg [15:0] stage2_word0;
    reg [15:0] stage2_word1;
    reg [15:0] stage2_word2;
    reg stage2_carry;
    reg [15:0] stage2_a_word3;
    reg [15:0] stage2_b_word3;
    wire [16:0] word3_sum =
        {1'b0, stage2_a_word3} +
        {1'b0, ~stage2_b_word3} +
        {{16{1'b0}}, stage2_carry};

    always @(posedge clk) begin
        if (!resetn) begin
            stage0_valid <= 1'b0;
            stage1_valid <= 1'b0;
            stage2_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            stage0_valid <= in_valid;
            stage1_valid <= stage0_valid;
            stage2_valid <= stage1_valid;
            out_valid <= stage2_valid;
        end

        if (in_valid) begin
            stage0_word0 <= word0_sum[15:0];
            stage0_carry <= word0_sum[16];
            stage0_a_upper <= in_a[63:16];
            stage0_b_upper <= in_b[63:16];
        end
        if (stage0_valid) begin
            stage1_word0 <= stage0_word0;
            stage1_word1 <= word1_sum[15:0];
            stage1_carry <= word1_sum[16];
            stage1_a_upper <= stage0_a_upper[47:16];
            stage1_b_upper <= stage0_b_upper[47:16];
        end
        if (stage1_valid) begin
            stage2_word0 <= stage1_word0;
            stage2_word1 <= stage1_word1;
            stage2_word2 <= word2_sum[15:0];
            stage2_carry <= word2_sum[16];
            stage2_a_word3 <= stage1_a_upper[31:16];
            stage2_b_word3 <= stage1_b_upper[31:16];
        end
        if (stage2_valid)
            out_value <= {word3_sum[15:0], stage2_word2,
                stage2_word1, stage2_word0};
    end

endmodule

/*
 * Exact modulo-2^WIDTH addition in four stages. WIDTH=64 preserves the
 * original four 16-bit limbs; WIDTH=65 carries the matrix sign bit in the
 * final 17-bit limb without changing valid/metadata latency.
 */
module mygpu_s64_add_pipeline #(
    parameter integer WIDTH = 64
) (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire signed [WIDTH-1:0] in_a,
    input wire signed [WIDTH-1:0] in_b,
    output reg out_valid,
    output reg signed [WIDTH-1:0] out_value
);

    wire [16:0] word0_sum =
        {1'b0, in_a[15:0]} + {1'b0, in_b[15:0]};
    reg stage0_valid;
    reg [15:0] stage0_word0;
    reg stage0_carry;
    reg [WIDTH-17:0] stage0_a_upper;
    reg [WIDTH-17:0] stage0_b_upper;
    wire [16:0] word1_sum =
        {1'b0, stage0_a_upper[15:0]} +
        {1'b0, stage0_b_upper[15:0]} +
        {{16{1'b0}}, stage0_carry};

    reg stage1_valid;
    reg [15:0] stage1_word0;
    reg [15:0] stage1_word1;
    reg stage1_carry;
    reg [WIDTH-33:0] stage1_a_upper;
    reg [WIDTH-33:0] stage1_b_upper;
    wire [16:0] word2_sum =
        {1'b0, stage1_a_upper[15:0]} +
        {1'b0, stage1_b_upper[15:0]} +
        {{16{1'b0}}, stage1_carry};

    reg stage2_valid;
    reg [15:0] stage2_word0;
    reg [15:0] stage2_word1;
    reg [15:0] stage2_word2;
    reg stage2_carry;
    reg [WIDTH-49:0] stage2_a_word3;
    reg [WIDTH-49:0] stage2_b_word3;
    wire [WIDTH-48:0] word3_sum =
        {1'b0, stage2_a_word3} +
        {1'b0, stage2_b_word3} +
        {{(WIDTH-48){1'b0}}, stage2_carry};

    always @(posedge clk) begin
        if (!resetn) begin
            stage0_valid <= 1'b0;
            stage1_valid <= 1'b0;
            stage2_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            stage0_valid <= in_valid;
            stage1_valid <= stage0_valid;
            stage2_valid <= stage1_valid;
            out_valid <= stage2_valid;
        end

        if (in_valid) begin
            stage0_word0 <= word0_sum[15:0];
            stage0_carry <= word0_sum[16];
            stage0_a_upper <= in_a[WIDTH-1:16];
            stage0_b_upper <= in_b[WIDTH-1:16];
        end
        if (stage0_valid) begin
            stage1_word0 <= stage0_word0;
            stage1_word1 <= word1_sum[15:0];
            stage1_carry <= word1_sum[16];
            stage1_a_upper <= stage0_a_upper[WIDTH-17:16];
            stage1_b_upper <= stage0_b_upper[WIDTH-17:16];
        end
        if (stage1_valid) begin
            stage2_word0 <= stage1_word0;
            stage2_word1 <= stage1_word1;
            stage2_word2 <= word2_sum[15:0];
            stage2_carry <= word2_sum[16];
            stage2_a_word3 <= stage1_a_upper[WIDTH-33:16];
            stage2_b_word3 <= stage1_b_upper[WIDTH-33:16];
        end
        if (stage2_valid)
            out_value <= {word3_sum[WIDTH-49:0], stage2_word2,
                stage2_word1, stage2_word0};
    end

endmodule

module mygpu_screen_coord_pipeline (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire signed [63:0] in_product,
    input wire signed [31:0] in_viewport,
    output reg out_valid,
    output reg signed [15:0] out_value
);

    wire [12:0] remainder = in_product[12:0];
    wire round_up = in_product[63] ?
        (remainder > 13'h1000) : (remainder >= 13'h1000);
    wire [16:0] low_sum_next =
        {1'b0, in_product[28:13]} +
        {1'b0, in_viewport[11:0], 4'b0000} +
        {{16{1'b0}}, round_up};

    reg stage0_valid;
    reg [15:0] stage0_low;
    reg stage0_carry;
    reg [15:0] stage0_product_mid;
    reg [15:0] stage0_viewport_mid;
    reg [19:0] stage0_product_high;
    reg [19:0] stage0_viewport_high;

    wire [16:0] mid_sum_next =
        {1'b0, stage0_product_mid} +
        {1'b0, stage0_viewport_mid} +
        {{16{1'b0}}, stage0_carry};

    reg stage1_valid;
    reg [15:0] stage1_low;
    reg [15:0] stage1_mid;
    reg stage1_carry;
    reg [19:0] stage1_product_high;
    reg [19:0] stage1_viewport_high;
    reg stage2_valid;
    reg signed [15:0] stage2_value;
    reg stage3_valid;
    reg signed [15:0] stage3_value;

    wire signed [20:0] high_sum_next =
        $signed({stage1_product_high[19], stage1_product_high}) +
        $signed({stage1_viewport_high[19], stage1_viewport_high}) +
        $signed({20'd0, stage1_carry});
    wire fits_positive = high_sum_next == 21'sd0 &&
        stage1_mid == 16'd0 && !stage1_low[15];
    wire fits_negative = &high_sum_next &&
        &stage1_mid && stage1_low[15];

    always @(posedge clk) begin
        if (!resetn) begin
            stage0_valid <= 1'b0;
            stage1_valid <= 1'b0;
            stage2_valid <= 1'b0;
            stage3_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            stage0_valid <= in_valid;
            stage1_valid <= stage0_valid;
            stage2_valid <= stage1_valid;
            stage3_valid <= stage2_valid;
            out_valid <= stage3_valid;
        end

        if (in_valid) begin
            stage0_low <= low_sum_next[15:0];
            stage0_carry <= low_sum_next[16];
            stage0_product_mid <= in_product[44:29];
            stage0_viewport_mid <= in_viewport[27:12];
            stage0_product_high <= {in_product[63], in_product[63:45]};
            stage0_viewport_high <=
                {{16{in_viewport[31]}}, in_viewport[31:28]};
        end

        if (stage0_valid) begin
            stage1_low <= stage0_low;
            stage1_mid <= mid_sum_next[15:0];
            stage1_carry <= mid_sum_next[16];
            stage1_product_high <= stage0_product_high;
            stage1_viewport_high <= stage0_viewport_high;
        end

        if (stage1_valid) begin
            if (fits_positive || fits_negative)
                stage2_value <= stage1_low;
            else if (high_sum_next[20])
                stage2_value <= 16'sh8000;
            else
                stage2_value <= 16'sh7fff;
        end
        if (stage2_valid)
            stage3_value <= stage2_value;
        if (stage3_valid)
            out_value <= stage3_value;
    end

endmodule

module mygpu_depth_coord_pipeline (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire signed [63:0] in_product,
    input wire signed [31:0] in_bias,
    output reg out_valid,
    output reg signed [31:0] out_value
);

    wire [16:0] word1_sum_next =
        {1'b0, in_product[31:16]} + {1'b0, in_bias[15:0]};
    reg stage0_valid;
    reg [15:0] stage0_word0;
    reg [15:0] stage0_word1;
    reg stage0_carry;
    reg [15:0] stage0_product_word2;
    reg [15:0] stage0_bias_word2;
    reg [15:0] stage0_product_word3;
    reg [15:0] stage0_bias_word3;

    wire [16:0] word2_sum_next =
        {1'b0, stage0_product_word2} +
        {1'b0, stage0_bias_word2} +
        {{16{1'b0}}, stage0_carry};

    reg stage1_valid;
    reg [15:0] stage1_word0;
    reg [15:0] stage1_word1;
    reg [15:0] stage1_word2;
    reg stage1_carry;
    reg [15:0] stage1_product_word3;
    reg [15:0] stage1_bias_word3;

    wire [16:0] word3_sum_next =
        {1'b0, stage1_product_word3} +
        {1'b0, stage1_bias_word3} +
        {{16{1'b0}}, stage1_carry};

    reg stage2_valid;
    reg [15:0] stage2_word0;
    reg [15:0] stage2_word1;
    reg [15:0] stage2_word2;
    reg [15:0] stage2_word3;

    wire [7:0] stage2_remainder = stage2_word0[7:0];
    wire stage2_round_up = stage2_word3[15] ?
        (stage2_remainder > 8'h80) : (stage2_remainder >= 8'h80);
    wire [32:0] rounded_low_next =
        {1'b0, stage2_word2[7:0], stage2_word1,
         stage2_word0[15:8]} + {{32{1'b0}}, stage2_round_up};

    reg stage3_valid;
    reg [31:0] stage3_low;
    reg stage3_carry;
    reg [24:0] stage3_high;

    wire signed [25:0] high_sum_next =
        $signed({stage3_high[24], stage3_high}) +
        $signed({25'd0, stage3_carry});
    wire fits_positive = high_sum_next == 26'sd0 && !stage3_low[31];
    wire fits_negative = &high_sum_next && stage3_low[31];

    always @(posedge clk) begin
        if (!resetn) begin
            stage0_valid <= 1'b0;
            stage1_valid <= 1'b0;
            stage2_valid <= 1'b0;
            stage3_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            stage0_valid <= in_valid;
            stage1_valid <= stage0_valid;
            stage2_valid <= stage1_valid;
            stage3_valid <= stage2_valid;
            out_valid <= stage3_valid;
        end

        if (in_valid) begin
            stage0_word0 <= in_product[15:0];
            stage0_word1 <= word1_sum_next[15:0];
            stage0_carry <= word1_sum_next[16];
            stage0_product_word2 <= in_product[47:32];
            stage0_bias_word2 <= in_bias[31:16];
            stage0_product_word3 <= in_product[63:48];
            stage0_bias_word3 <= {16{in_bias[31]}};
        end

        if (stage0_valid) begin
            stage1_word0 <= stage0_word0;
            stage1_word1 <= stage0_word1;
            stage1_word2 <= word2_sum_next[15:0];
            stage1_carry <= word2_sum_next[16];
            stage1_product_word3 <= stage0_product_word3;
            stage1_bias_word3 <= stage0_bias_word3;
        end

        if (stage1_valid) begin
            stage2_word0 <= stage1_word0;
            stage2_word1 <= stage1_word1;
            stage2_word2 <= stage1_word2;
            stage2_word3 <= word3_sum_next[15:0];
        end

        if (stage2_valid) begin
            stage3_low <= rounded_low_next[31:0];
            stage3_carry <= rounded_low_next[32];
            stage3_high <=
                {stage2_word3[15], stage2_word3, stage2_word2[15:8]};
        end

        if (stage3_valid) begin
            if (fits_positive || fits_negative)
                out_value <= stage3_low;
            else if (high_sum_next[25])
                out_value <= 32'sh8000_0000;
            else
                out_value <= 32'sh7fff_ffff;
        end
    end

endmodule

/*
 * Exact helpers for the clipped-vertex viewport path.  Unlike the compact
 * transform above, that path historically truncates Q32.32 products at bit
 * 16.  Keep that observable rule while replacing 64-bit comparisons/adders
 * with sign-extension checks and 16-bit carry limbs.
 */
module mygpu_q16_truncate_saturate_pipeline (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire signed [63:0] in_product,
    output reg out_valid,
    output reg signed [31:0] out_value,
    output reg out_saturated
);

    wire fits_positive = in_product[63:48] == 16'd0 &&
        !in_product[47];
    wire fits_negative = &in_product[63:48] && in_product[47];

    always @(posedge clk) begin
        if (!resetn)
            out_valid <= 1'b0;
        else
            out_valid <= in_valid;

        if (in_valid) begin
            out_saturated <= !(fits_positive || fits_negative);
            if (fits_positive || fits_negative)
                out_value <= in_product[47:16];
            else if (in_product[63])
                out_value <= 32'sh8000_0000;
            else
                out_value <= 32'sh7fff_ffff;
        end
    end

endmodule

module mygpu_viewport_depth_truncate_pipeline (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire signed [63:0] in_product,
    input wire signed [31:0] in_bias,
    output reg out_valid,
    output reg signed [31:0] out_value
);

    wire [16:0] word0_sum_next =
        {1'b0, in_product[31:16]} + {1'b0, in_bias[15:0]};

    reg stage0_valid;
    reg [15:0] stage0_word0;
    reg stage0_carry;
    reg [15:0] stage0_product_word1;
    reg [15:0] stage0_bias_word1;
    reg [15:0] stage0_product_word2;
    reg [15:0] stage0_bias_word2;

    wire [16:0] word1_sum_next =
        {1'b0, stage0_product_word1} +
        {1'b0, stage0_bias_word1} +
        {{16{1'b0}}, stage0_carry};

    reg stage1_valid;
    reg [15:0] stage1_word0;
    reg [15:0] stage1_word1;
    reg stage1_carry;
    reg [15:0] stage1_product_word2;
    reg [15:0] stage1_bias_word2;

    wire signed [16:0] word2_sum_next =
        $signed({stage1_product_word2[15], stage1_product_word2}) +
        $signed({stage1_bias_word2[15], stage1_bias_word2}) +
        $signed({16'd0, stage1_carry});
    wire fits_positive = word2_sum_next == 17'd0 &&
        stage1_word1[15:8] == 8'd0 && !stage1_word1[7];
    wire fits_negative = &word2_sum_next &&
        &stage1_word1[15:8] && stage1_word1[7];

    always @(posedge clk) begin
        if (!resetn) begin
            stage0_valid <= 1'b0;
            stage1_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            stage0_valid <= in_valid;
            stage1_valid <= stage0_valid;
            out_valid <= stage1_valid;
        end

        if (in_valid) begin
            stage0_word0 <= word0_sum_next[15:0];
            stage0_carry <= word0_sum_next[16];
            stage0_product_word1 <= in_product[47:32];
            stage0_bias_word1 <= in_bias[31:16];
            stage0_product_word2 <= in_product[63:48];
            stage0_bias_word2 <= {16{in_bias[31]}};
        end

        if (stage0_valid) begin
            stage1_word0 <= stage0_word0;
            stage1_word1 <= word1_sum_next[15:0];
            stage1_carry <= word1_sum_next[16];
            stage1_product_word2 <= stage0_product_word2;
            stage1_bias_word2 <= stage0_bias_word2;
        end

        if (stage1_valid) begin
            if (fits_positive || fits_negative)
                out_value <= {stage1_word1[7:0], stage1_word0, 8'd0};
            else if (word2_sum_next[16])
                out_value <= 32'sh8000_0000;
            else
                out_value <= 32'sh7fff_ffff;
        end
    end

endmodule
