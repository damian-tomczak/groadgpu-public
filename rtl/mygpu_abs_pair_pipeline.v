`timescale 1ns / 1ps

/*
 * Two exact signed-64 absolute values, split into 16-bit carry limbs.  Setup
 * engines use both magnitudes together, so one shared valid/sign pipeline is
 * cheaper than two independent wide negators and keeps every carry chain at
 * 17 bits.
 */
module mygpu_abs_pair_pipeline (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire signed [63:0] in_a,
    input wire signed [63:0] in_b,
    output reg out_valid,
    output reg [63:0] out_abs_a,
    output reg [63:0] out_abs_b,
    output reg out_sign_xor
);

    wire a_negative = in_a[63];
    wire b_negative = in_b[63];
    wire [16:0] a_word0_sum =
        {1'b0, a_negative ? ~in_a[15:0] : in_a[15:0]} +
        {{16{1'b0}}, a_negative};
    wire [16:0] b_word0_sum =
        {1'b0, b_negative ? ~in_b[15:0] : in_b[15:0]} +
        {{16{1'b0}}, b_negative};

    reg stage0_valid;
    reg stage0_sign_xor;
    reg stage0_a_negative;
    reg stage0_b_negative;
    reg [15:0] stage0_a_word0;
    reg [15:0] stage0_b_word0;
    reg stage0_a_carry;
    reg stage0_b_carry;
    reg [47:0] stage0_a_upper;
    reg [47:0] stage0_b_upper;

    wire [16:0] a_word1_sum =
        {1'b0, stage0_a_negative ?
            ~stage0_a_upper[15:0] : stage0_a_upper[15:0]} +
        {{16{1'b0}}, stage0_a_carry};
    wire [16:0] b_word1_sum =
        {1'b0, stage0_b_negative ?
            ~stage0_b_upper[15:0] : stage0_b_upper[15:0]} +
        {{16{1'b0}}, stage0_b_carry};

    reg stage1_valid;
    reg stage1_sign_xor;
    reg stage1_a_negative;
    reg stage1_b_negative;
    reg [15:0] stage1_a_word0;
    reg [15:0] stage1_a_word1;
    reg [15:0] stage1_b_word0;
    reg [15:0] stage1_b_word1;
    reg stage1_a_carry;
    reg stage1_b_carry;
    reg [31:0] stage1_a_upper;
    reg [31:0] stage1_b_upper;

    wire [16:0] a_word2_sum =
        {1'b0, stage1_a_negative ?
            ~stage1_a_upper[15:0] : stage1_a_upper[15:0]} +
        {{16{1'b0}}, stage1_a_carry};
    wire [16:0] b_word2_sum =
        {1'b0, stage1_b_negative ?
            ~stage1_b_upper[15:0] : stage1_b_upper[15:0]} +
        {{16{1'b0}}, stage1_b_carry};

    reg stage2_valid;
    reg stage2_sign_xor;
    reg stage2_a_negative;
    reg stage2_b_negative;
    reg [15:0] stage2_a_word0;
    reg [15:0] stage2_a_word1;
    reg [15:0] stage2_a_word2;
    reg [15:0] stage2_b_word0;
    reg [15:0] stage2_b_word1;
    reg [15:0] stage2_b_word2;
    reg stage2_a_carry;
    reg stage2_b_carry;
    reg [15:0] stage2_a_word3;
    reg [15:0] stage2_b_word3;

    wire [16:0] a_word3_sum =
        {1'b0, stage2_a_negative ?
            ~stage2_a_word3 : stage2_a_word3} +
        {{16{1'b0}}, stage2_a_carry};
    wire [16:0] b_word3_sum =
        {1'b0, stage2_b_negative ?
            ~stage2_b_word3 : stage2_b_word3} +
        {{16{1'b0}}, stage2_b_carry};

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

        // Payload registers advance every cycle. Valid bits remain the only
        // visibility contract, avoiding long valid-to-CE routes and allowing
        // these wide stages to share a simple clock-only control set.
        stage0_sign_xor <= a_negative ^ b_negative;
        stage0_a_negative <= a_negative;
        stage0_b_negative <= b_negative;
        stage0_a_word0 <= a_word0_sum[15:0];
        stage0_b_word0 <= b_word0_sum[15:0];
        stage0_a_carry <= a_word0_sum[16];
        stage0_b_carry <= b_word0_sum[16];
        stage0_a_upper <= in_a[63:16];
        stage0_b_upper <= in_b[63:16];

        stage1_sign_xor <= stage0_sign_xor;
        stage1_a_negative <= stage0_a_negative;
        stage1_b_negative <= stage0_b_negative;
        stage1_a_word0 <= stage0_a_word0;
        stage1_a_word1 <= a_word1_sum[15:0];
        stage1_b_word0 <= stage0_b_word0;
        stage1_b_word1 <= b_word1_sum[15:0];
        stage1_a_carry <= a_word1_sum[16];
        stage1_b_carry <= b_word1_sum[16];
        stage1_a_upper <= stage0_a_upper[47:16];
        stage1_b_upper <= stage0_b_upper[47:16];

        stage2_sign_xor <= stage1_sign_xor;
        stage2_a_negative <= stage1_a_negative;
        stage2_b_negative <= stage1_b_negative;
        stage2_a_word0 <= stage1_a_word0;
        stage2_a_word1 <= stage1_a_word1;
        stage2_a_word2 <= a_word2_sum[15:0];
        stage2_b_word0 <= stage1_b_word0;
        stage2_b_word1 <= stage1_b_word1;
        stage2_b_word2 <= b_word2_sum[15:0];
        stage2_a_carry <= a_word2_sum[16];
        stage2_b_carry <= b_word2_sum[16];
        stage2_a_word3 <= stage1_a_upper[31:16];
        stage2_b_word3 <= stage1_b_upper[31:16];

        out_abs_a <= {a_word3_sum[15:0], stage2_a_word2,
            stage2_a_word1, stage2_a_word0};
        out_abs_b <= {b_word3_sum[15:0], stage2_b_word2,
            stage2_b_word1, stage2_b_word0};
        out_sign_xor <= stage2_sign_xor;
    end

endmodule
