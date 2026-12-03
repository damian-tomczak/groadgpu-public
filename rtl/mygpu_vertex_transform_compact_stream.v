`timescale 1ns / 1ps

module mygpu_vertex_transform_compact_stream #(
    parameter integer VARYING_EXTRA_PRECISION = 0,
    parameter integer RESULT_FIFO_DEPTH = 16,
    parameter integer RESULT_PTR_WIDTH = $clog2(RESULT_FIFO_DEPTH),
    parameter integer RESULT_COUNT_WIDTH = $clog2(RESULT_FIFO_DEPTH + 1)
) (
    input wire clk,
    input wire resetn,

    input wire in_valid,
    output wire in_ready,
    input wire [31:0] in_tag,
    input wire signed [31:0] in_x_q16_16,
    input wire signed [31:0] in_y_q16_16,
    input wire signed [31:0] in_z_q16_16,
    input wire signed [31:0] in_u_q17_15,
    input wire signed [31:0] in_v_q17_15,
    input wire [31:0] in_color,
    input wire [31:0] in_flags,
    input wire [511:0] in_mvp_q16_16,
    input wire signed [31:0] in_viewport_x,
    input wire signed [31:0] in_viewport_y,
    input wire signed [31:0] in_viewport_width,
    input wire signed [31:0] in_viewport_height,
    input wire signed [31:0] in_depth_range_near_q16_16,
    input wire signed [31:0] in_depth_range_far_q16_16,

    output wire out_valid,
    input wire out_ready,
    output wire [31:0] out_tag,
    output wire [31:0] out_color,
    output wire [31:0] out_flags,
    output wire signed [31:0] out_source_u,
    output wire signed [31:0] out_source_v,
    output wire signed [15:0] out_screen_x,
    output wire signed [15:0] out_screen_y,
    output wire signed [31:0] out_screen_z,
    output wire [5:0] out_clip_outcode,
    output wire signed [31:0] out_clip_x,
    output wire signed [31:0] out_clip_y,
    output wire signed [31:0] out_clip_z,
    output wire signed [31:0] out_clip_w,
    output wire signed [31:0] out_inv_w,
    output wire signed [31:0] out_u_over_w,
    output wire signed [31:0] out_v_over_w,
    output wire signed [8:0] out_inv_w_fraction,
    output wire signed [8:0] out_u_over_w_fraction,
    output wire signed [8:0] out_v_over_w_fraction,
    output wire out_varying_fraction_valid,
    output wire out_error,
    output wire out_clip_coord_saturation_event,
    output wire out_uv_saturation_event
);

    localparam integer SCREEN_FRACTION_BITS = 4;
    localparam integer MATRIX_META_DEPTH = 16;
    localparam integer RECIPROCAL_META_DEPTH = 8;
    localparam integer CONTEXT_DEPTH = 16;
    localparam integer TERM_FIFO_DEPTH = 16;
    localparam integer QUOTIENT_LATENCY = VARYING_EXTRA_PRECISION ? 40 : 29;

    function [5:0] clip_outcode_for;
        input signed [31:0] clip_x;
        input signed [31:0] clip_y;
        input signed [31:0] clip_z;
        input signed [31:0] clip_w;
        reg signed [31:0] negative_w;
        begin
            negative_w = -clip_w;
            clip_outcode_for = {
                clip_z > clip_w,
                clip_z < negative_w,
                clip_y > clip_w,
                clip_y < negative_w,
                clip_x > clip_w,
                clip_x < negative_w
            };
        end
    endfunction

    reg [RESULT_COUNT_WIDTH-1:0] reserved_count;
    wire result_pop;
    wire result_capacity = reserved_count < RESULT_FIFO_DEPTH;

    /*
     * Two matrix multipliers consume six row-pairs per vertex. This is the
     * throughput limiter (II=6) and keeps the transform lane small enough to
     * coexist with XDMA, DDR4, and four fragment lanes on KU5P.
     */
    reg matrix_issue_active;
    reg [2:0] matrix_issue_slot;
    reg signed [31:0] matrix_issue_x;
    reg signed [31:0] matrix_issue_y;
    reg signed [31:0] matrix_issue_z;
    reg [511:0] matrix_issue_mvp;

    assign in_ready = result_capacity &&
        (!matrix_issue_active || matrix_issue_slot == 3'd5);
    wire accept = in_valid && in_ready;

    reg signed [31:0] matrix_coord;
    reg signed [31:0] matrix_coefficient0;
    reg signed [31:0] matrix_coefficient1;
    always @* begin
        case (matrix_issue_slot)
            3'd0: begin
                matrix_coord = matrix_issue_x;
                matrix_coefficient0 = matrix_issue_mvp[0 * 32 +: 32];
                matrix_coefficient1 = matrix_issue_mvp[4 * 32 +: 32];
            end
            3'd1: begin
                matrix_coord = matrix_issue_x;
                matrix_coefficient0 = matrix_issue_mvp[8 * 32 +: 32];
                matrix_coefficient1 = matrix_issue_mvp[12 * 32 +: 32];
            end
            3'd2: begin
                matrix_coord = matrix_issue_y;
                matrix_coefficient0 = matrix_issue_mvp[1 * 32 +: 32];
                matrix_coefficient1 = matrix_issue_mvp[5 * 32 +: 32];
            end
            3'd3: begin
                matrix_coord = matrix_issue_y;
                matrix_coefficient0 = matrix_issue_mvp[9 * 32 +: 32];
                matrix_coefficient1 = matrix_issue_mvp[13 * 32 +: 32];
            end
            3'd4: begin
                matrix_coord = matrix_issue_z;
                matrix_coefficient0 = matrix_issue_mvp[2 * 32 +: 32];
                matrix_coefficient1 = matrix_issue_mvp[6 * 32 +: 32];
            end
            default: begin
                matrix_coord = matrix_issue_z;
                matrix_coefficient0 = matrix_issue_mvp[10 * 32 +: 32];
                matrix_coefficient1 = matrix_issue_mvp[14 * 32 +: 32];
            end
        endcase
    end

    wire matrix_product_valid0;
    wire matrix_product_valid1;
    wire [63:0] matrix_product0;
    wire [63:0] matrix_product1;
    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(32), .SIGNED_MULTIPLY(1)
    ) matrix_multiply0 (
        .clk(clk), .resetn(resetn),
        .in_valid(matrix_issue_active),
        .in_a(matrix_coord), .in_b(matrix_coefficient0),
        .out_valid(matrix_product_valid0), .out_product(matrix_product0)
    );
    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(32), .SIGNED_MULTIPLY(1)
    ) matrix_multiply1 (
        .clk(clk), .resetn(resetn),
        .in_valid(matrix_issue_active),
        .in_a(matrix_coord), .in_b(matrix_coefficient1),
        .out_valid(matrix_product_valid1), .out_product(matrix_product1)
    );

    reg [2:0] matrix_term_fifo [0:TERM_FIFO_DEPTH-1];
    reg [3:0] matrix_term_write_ptr;
    reg [3:0] matrix_term_read_ptr;
    wire [2:0] completed_matrix_term =
        matrix_term_fifo[matrix_term_read_ptr];
    wire matrix_products_valid =
        matrix_product_valid0 && matrix_product_valid1;
    wire [64:0] matrix_product_extended0 =
        {matrix_product0[63], matrix_product0};
    wire [64:0] matrix_product_extended1 =
        {matrix_product1[63], matrix_product1};
    /*
     * Signed32 products are in [-2^62 + 2^31, 2^62]; translation is a
     * signed32 value shifted left 16. The raw row sum (32 fraction bits) is in
     * [-3*2^62 + 3*2^31 - 2^47, 3*2^62 + 2^47 - 2^16], which requires
     * signed65 (and leaves room for the rounding bias of at most 32768).
     * Extend each product BEFORE compression. CSA words retain the sum
     * modulo 2^65; they are not individually signed partial sums. Only the
     * final limb-pipelined add normalizes the pair, with no early saturation.
     * This preserves the II=6 scheduler and all pipeline latencies.
     */
    function [129:0] matrix_compress3;
        input [64:0] a;
        input [64:0] b;
        input [64:0] c;
        reg [64:0] sum;
        reg [64:0] carry;
        begin
            sum = a ^ b ^ c;
            carry = ((a & b) | (a & c) | (b & c)) << 1;
            matrix_compress3 = {carry, sum};
        end
    endfunction

    (* ram_style = "block" *)
    reg [479:0] matrix_meta_fifo [0:MATRIX_META_DEPTH-1];
    reg [3:0] matrix_meta_write_ptr;
    reg [3:0] matrix_meta_read_ptr;
    reg [479:0] matrix_meta_head;
    wire [479:0] accepted_matrix_meta = {
        in_tag,
        in_flags,
        in_color,
        in_depth_range_far_q16_16,
        in_depth_range_near_q16_16,
        in_viewport_height,
        in_viewport_width,
        in_viewport_y,
        in_viewport_x,
        in_v_q17_15,
        in_u_q17_15,
        in_mvp_q16_16[15 * 32 +: 32],
        in_mvp_q16_16[11 * 32 +: 32],
        in_mvp_q16_16[7 * 32 +: 32],
        in_mvp_q16_16[3 * 32 +: 32]
    };
    wire signed [31:0] matrix_translation0 = matrix_meta_head[31:0];
    wire signed [31:0] matrix_translation1 = matrix_meta_head[63:32];
    wire signed [31:0] matrix_translation2 = matrix_meta_head[95:64];
    wire signed [31:0] matrix_translation3 = matrix_meta_head[127:96];

    reg [64:0] matrix_csa_sum0;
    reg [64:0] matrix_csa_sum1;
    reg [64:0] matrix_csa_sum2;
    reg [64:0] matrix_csa_sum3;
    reg [64:0] matrix_csa_carry0;
    reg [64:0] matrix_csa_carry1;
    reg [64:0] matrix_csa_carry2;
    reg [64:0] matrix_csa_carry3;
    wire signed [64:0] matrix_translation_extended0 =
        $signed({{33{matrix_translation0[31]}}, matrix_translation0}) <<<
        16;
    wire signed [64:0] matrix_translation_extended1 =
        $signed({{33{matrix_translation1[31]}}, matrix_translation1}) <<<
        16;
    wire signed [64:0] matrix_translation_extended2 =
        $signed({{33{matrix_translation2[31]}}, matrix_translation2}) <<<
        16;
    wire signed [64:0] matrix_translation_extended3 =
        $signed({{33{matrix_translation3[31]}}, matrix_translation3}) <<<
        16;
    wire [129:0] matrix_product_csa0 = matrix_compress3(
        matrix_csa_sum0, matrix_csa_carry0, matrix_product_extended0);
    wire [129:0] matrix_product_csa1 = matrix_compress3(
        matrix_csa_sum1, matrix_csa_carry1, matrix_product_extended1);
    wire [129:0] matrix_product_csa2 = matrix_compress3(
        matrix_csa_sum2, matrix_csa_carry2, matrix_product_extended0);
    wire [129:0] matrix_product_csa3 = matrix_compress3(
        matrix_csa_sum3, matrix_csa_carry3, matrix_product_extended1);

    reg matrix_tail_valid;
    reg matrix_tail_kind;
    reg [64:0] matrix_tail_sum0;
    reg [64:0] matrix_tail_carry0;
    reg [64:0] matrix_tail_sum1;
    reg [64:0] matrix_tail_carry1;
    reg [64:0] matrix_tail_translation0;
    reg [64:0] matrix_tail_translation1;
    reg [351:0] matrix_tail_meta;
    wire [129:0] matrix_tail_csa0 = matrix_compress3(
        matrix_tail_sum0, matrix_tail_carry0,
        matrix_tail_translation0);
    wire [129:0] matrix_tail_csa1 = matrix_compress3(
        matrix_tail_sum1, matrix_tail_carry1,
        matrix_tail_translation1);

    reg matrix_add_issue_valid;
    reg matrix_add_issue_kind;
    reg signed [64:0] matrix_add_issue_a0;
    reg signed [64:0] matrix_add_issue_b0;
    reg signed [64:0] matrix_add_issue_a1;
    reg signed [64:0] matrix_add_issue_b1;
    reg [351:0] matrix_add_issue_meta;
    wire matrix_add_valid0;
    wire matrix_add_valid1;
    wire signed [64:0] matrix_add_value0;
    wire signed [64:0] matrix_add_value1;
    mygpu_s64_add_pipeline #(.WIDTH(65)) matrix_final_add0 (
        .clk(clk), .resetn(resetn),
        .in_valid(matrix_add_issue_valid),
        .in_a(matrix_add_issue_a0), .in_b(matrix_add_issue_b0),
        .out_valid(matrix_add_valid0), .out_value(matrix_add_value0)
    );
    mygpu_s64_add_pipeline #(.WIDTH(65)) matrix_final_add1 (
        .clk(clk), .resetn(resetn),
        .in_valid(matrix_add_issue_valid),
        .in_a(matrix_add_issue_a1), .in_b(matrix_add_issue_b1),
        .out_valid(matrix_add_valid1), .out_value(matrix_add_value1)
    );

    reg [3:0] matrix_add_kind_pipe;
    reg [351:0] matrix_add_meta_pipe0;
    reg [351:0] matrix_add_meta_pipe1;
    reg [351:0] matrix_add_meta_pipe2;
    reg [351:0] matrix_add_meta_pipe3;
    reg signed [64:0] matrix_final_pair0;
    reg signed [64:0] matrix_final_pair1;
    reg matrix_final_valid;
    reg signed [64:0] matrix_final_q0;
    reg signed [64:0] matrix_final_q1;
    reg signed [64:0] matrix_final_q2;
    reg signed [64:0] matrix_final_q3;
    reg [351:0] matrix_final_meta;

    always @(posedge clk) begin
        if (!resetn) begin
            matrix_add_issue_valid <= 1'b0;
            matrix_add_issue_kind <= 1'b0;
            matrix_add_issue_a0 <= 65'sd0;
            matrix_add_issue_b0 <= 65'sd0;
            matrix_add_issue_a1 <= 65'sd0;
            matrix_add_issue_b1 <= 65'sd0;
            matrix_add_issue_meta <= 352'd0;
            matrix_add_kind_pipe <= 4'd0;
            matrix_add_meta_pipe0 <= 352'd0;
            matrix_add_meta_pipe1 <= 352'd0;
            matrix_add_meta_pipe2 <= 352'd0;
            matrix_add_meta_pipe3 <= 352'd0;
        end else begin
            matrix_add_issue_valid <= matrix_tail_valid;
            if (matrix_tail_valid) begin
                matrix_add_issue_kind <= matrix_tail_kind;
                matrix_add_issue_a0 <= matrix_tail_csa0[64:0];
                matrix_add_issue_b0 <= matrix_tail_csa0[129:65];
                matrix_add_issue_a1 <= matrix_tail_csa1[64:0];
                matrix_add_issue_b1 <= matrix_tail_csa1[129:65];
                matrix_add_issue_meta <= matrix_tail_meta;
            end
            matrix_add_kind_pipe <= {
                matrix_add_kind_pipe[2:0], matrix_add_issue_kind};
            matrix_add_meta_pipe0 <= matrix_add_issue_meta;
            matrix_add_meta_pipe1 <= matrix_add_meta_pipe0;
            matrix_add_meta_pipe2 <= matrix_add_meta_pipe1;
            matrix_add_meta_pipe3 <= matrix_add_meta_pipe2;
        end
    end

    wire matrix_round_valid0;
    wire matrix_round_valid1;
    wire matrix_round_valid2;
    wire matrix_round_valid3;
    wire signed [31:0] matrix_clip_x;
    wire signed [31:0] matrix_clip_y;
    wire signed [31:0] matrix_clip_z;
    wire signed [31:0] matrix_clip_w;
    wire matrix_round_saturated0;
    wire matrix_round_saturated1;
    wire matrix_round_saturated2;
    wire matrix_round_saturated3;

    mygpu_q16_round_saturate_pipeline #(.WIDTH(65)) matrix_round0 (
        .clk(clk), .resetn(resetn),
        .in_valid(matrix_final_valid), .in_value(matrix_final_q0),
        .out_valid(matrix_round_valid0), .out_value(matrix_clip_x),
        .out_saturated(matrix_round_saturated0)
    );
    mygpu_q16_round_saturate_pipeline #(.WIDTH(65)) matrix_round1 (
        .clk(clk), .resetn(resetn),
        .in_valid(matrix_final_valid), .in_value(matrix_final_q1),
        .out_valid(matrix_round_valid1), .out_value(matrix_clip_y),
        .out_saturated(matrix_round_saturated1)
    );
    mygpu_q16_round_saturate_pipeline #(.WIDTH(65)) matrix_round2 (
        .clk(clk), .resetn(resetn),
        .in_valid(matrix_final_valid), .in_value(matrix_final_q2),
        .out_valid(matrix_round_valid2), .out_value(matrix_clip_z),
        .out_saturated(matrix_round_saturated2)
    );
    mygpu_q16_round_saturate_pipeline #(.WIDTH(65)) matrix_round3 (
        .clk(clk), .resetn(resetn),
        .in_valid(matrix_final_valid), .in_value(matrix_final_q3),
        .out_valid(matrix_round_valid3), .out_value(matrix_clip_w),
        .out_saturated(matrix_round_saturated3)
    );

    wire matrix_pre_round_saturated =
        matrix_final_q0[64:47] != {18{matrix_final_q0[47]}} ||
        matrix_final_q1[64:47] != {18{matrix_final_q1[47]}} ||
        matrix_final_q2[64:47] != {18{matrix_final_q2[47]}} ||
        matrix_final_q3[64:47] != {18{matrix_final_q3[47]}};
    wire [352:0] matrix_round_meta_out;
    mygpu_pipeline_delay #(
        .WIDTH(353), .DEPTH(2), .USE_SRL(0)
    ) matrix_round_meta_delay (
        .clk(clk),
        .in_data({matrix_pre_round_saturated, matrix_final_meta}),
        .out_data(matrix_round_meta_out)
    );

    wire matrix_result_valid = matrix_round_valid0 &&
        matrix_round_valid1 && matrix_round_valid2 && matrix_round_valid3;
    wire [351:0] matrix_result_meta = matrix_round_meta_out[351:0];
    wire matrix_result_clip_saturated = matrix_round_meta_out[352] ||
        matrix_round_saturated0 || matrix_round_saturated1 ||
        matrix_round_saturated2 || matrix_round_saturated3;

    always @(posedge clk) begin
        if (!resetn) begin
            matrix_issue_active <= 1'b0;
            matrix_issue_slot <= 3'd0;
            matrix_issue_x <= 32'sd0;
            matrix_issue_y <= 32'sd0;
            matrix_issue_z <= 32'sd0;
            matrix_issue_mvp <= 512'd0;
            matrix_meta_write_ptr <= 4'd0;
        end else begin
            if (accept) begin
                matrix_issue_x <= in_x_q16_16;
                matrix_issue_y <= in_y_q16_16;
                matrix_issue_z <= in_z_q16_16;
                matrix_issue_mvp <= in_mvp_q16_16;
                matrix_meta_write_ptr <= matrix_meta_write_ptr + 4'd1;
            end

            if (matrix_issue_active) begin
                if (matrix_issue_slot == 3'd5) begin
                    if (accept) begin
                        matrix_issue_active <= 1'b1;
                        matrix_issue_slot <= 3'd0;
                    end else begin
                        matrix_issue_active <= 1'b0;
                        matrix_issue_slot <= 3'd0;
                    end
                end else begin
                    matrix_issue_slot <= matrix_issue_slot + 3'd1;
                end
            end else if (accept) begin
                matrix_issue_active <= 1'b1;
                matrix_issue_slot <= 3'd0;
            end
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            matrix_meta_head <= 480'd0;
        end else begin
            if (accept)
                matrix_meta_fifo[matrix_meta_write_ptr] <=
                    accepted_matrix_meta;
            matrix_meta_head <= matrix_meta_fifo[matrix_meta_read_ptr];
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            matrix_term_write_ptr <= 4'd0;
            matrix_term_read_ptr <= 4'd0;
        end else begin
            if (matrix_issue_active) begin
                matrix_term_fifo[matrix_term_write_ptr] <=
                    matrix_issue_slot;
                matrix_term_write_ptr <= matrix_term_write_ptr + 4'd1;
            end
            if (matrix_products_valid)
                matrix_term_read_ptr <= matrix_term_read_ptr + 4'd1;
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            matrix_csa_sum0 <= 65'd0;
            matrix_csa_sum1 <= 65'd0;
            matrix_csa_sum2 <= 65'd0;
            matrix_csa_sum3 <= 65'd0;
            matrix_csa_carry0 <= 65'd0;
            matrix_csa_carry1 <= 65'd0;
            matrix_csa_carry2 <= 65'd0;
            matrix_csa_carry3 <= 65'd0;
            matrix_tail_valid <= 1'b0;
            matrix_tail_kind <= 1'b0;
            matrix_tail_sum0 <= 65'd0;
            matrix_tail_carry0 <= 65'd0;
            matrix_tail_sum1 <= 65'd0;
            matrix_tail_carry1 <= 65'd0;
            matrix_tail_translation0 <= 65'd0;
            matrix_tail_translation1 <= 65'd0;
            matrix_tail_meta <= 352'd0;
            matrix_final_pair0 <= 65'sd0;
            matrix_final_pair1 <= 65'sd0;
            matrix_final_valid <= 1'b0;
            matrix_final_q0 <= 65'sd0;
            matrix_final_q1 <= 65'sd0;
            matrix_final_q2 <= 65'sd0;
            matrix_final_q3 <= 65'sd0;
            matrix_final_meta <= 352'd0;
            matrix_meta_read_ptr <= 4'd0;
        end else begin
            matrix_tail_valid <= 1'b0;
            matrix_final_valid <= 1'b0;
            // The metadata is consumed only by the second matrix-result pair.
            // Let the BRAM output advance continuously so term selection does
            // not become a LUT/CE cone across this 352-bit payload.
            matrix_tail_meta <= matrix_meta_head[479:128];
            if (matrix_add_valid0 && matrix_add_valid1) begin
                if (!matrix_add_kind_pipe[3]) begin
                    matrix_final_pair0 <= matrix_add_value0;
                    matrix_final_pair1 <= matrix_add_value1;
                end else begin
                    matrix_final_q0 <= matrix_final_pair0;
                    matrix_final_q1 <= matrix_final_pair1;
                    matrix_final_q2 <= matrix_add_value0;
                    matrix_final_q3 <= matrix_add_value1;
                    matrix_final_meta <= matrix_add_meta_pipe3;
                    matrix_final_valid <= 1'b1;
                end
            end
            if (matrix_products_valid) begin
                case (completed_matrix_term)
                    3'd0: begin
                        matrix_csa_sum0 <= matrix_product_extended0;
                        matrix_csa_sum1 <= matrix_product_extended1;
                        matrix_csa_carry0 <= 65'd0;
                        matrix_csa_carry1 <= 65'd0;
                    end
                    3'd1: begin
                        matrix_csa_sum2 <= matrix_product_extended0;
                        matrix_csa_sum3 <= matrix_product_extended1;
                        matrix_csa_carry2 <= 65'd0;
                        matrix_csa_carry3 <= 65'd0;
                    end
                    3'd2: begin
                        matrix_csa_sum0 <= matrix_product_csa0[64:0];
                        matrix_csa_carry0 <= matrix_product_csa0[129:65];
                        matrix_csa_sum1 <= matrix_product_csa1[64:0];
                        matrix_csa_carry1 <= matrix_product_csa1[129:65];
                    end
                    3'd3: begin
                        matrix_csa_sum2 <= matrix_product_csa2[64:0];
                        matrix_csa_carry2 <= matrix_product_csa2[129:65];
                        matrix_csa_sum3 <= matrix_product_csa3[64:0];
                        matrix_csa_carry3 <= matrix_product_csa3[129:65];
                    end
                    3'd4: begin
                        matrix_tail_sum0 <= matrix_product_csa0[64:0];
                        matrix_tail_carry0 <= matrix_product_csa0[129:65];
                        matrix_tail_sum1 <= matrix_product_csa1[64:0];
                        matrix_tail_carry1 <= matrix_product_csa1[129:65];
                        matrix_tail_translation0 <=
                            matrix_translation_extended0;
                        matrix_tail_translation1 <=
                            matrix_translation_extended1;
                        matrix_tail_kind <= 1'b0;
                        matrix_tail_valid <= 1'b1;
                    end
                    default: begin
                        matrix_tail_sum0 <= matrix_product_csa2[64:0];
                        matrix_tail_carry0 <= matrix_product_csa2[129:65];
                        matrix_tail_sum1 <= matrix_product_csa3[64:0];
                        matrix_tail_carry1 <= matrix_product_csa3[129:65];
                        matrix_tail_translation0 <=
                            matrix_translation_extended2;
                        matrix_tail_translation1 <=
                            matrix_translation_extended3;
                        matrix_tail_kind <= 1'b1;
                        matrix_tail_valid <= 1'b1;
                        matrix_meta_read_ptr <=
                            matrix_meta_read_ptr + 4'd1;
                    end
                endcase
            end
        end
    end

    /*
     * The reciprocal Newton pipeline is shared by all six per-vertex
     * quotients. Its early reciprocal output lets synthesis remove the
     * otherwise unused dual U/V correction tail.
     */
    wire reciprocal_stage_valid;
    wire [32:0] reciprocal_stage_q32;
    wire [31:0] reciprocal_stage_denominator;
    wire [4:0] reciprocal_stage_exponent;
    wire reciprocal_tail_valid_unused;
    wire reciprocal_tail_error_unused;
    wire signed [31:0] reciprocal_tail_u_unused;
    wire signed [31:0] reciprocal_tail_v_unused;
    mygpu_perspective_pixel_pipeline reciprocal_pipeline (
        .clk(clk),
        .resetn(resetn),
        .in_valid(matrix_result_valid),
        .in_u_over_w(32'sd0),
        .in_v_over_w(32'sd0),
        .in_inv_w(matrix_clip_w),
        .out_valid(reciprocal_tail_valid_unused),
        .out_error(reciprocal_tail_error_unused),
        .out_u(reciprocal_tail_u_unused),
        .out_v(reciprocal_tail_v_unused),
        .out_reciprocal_valid(reciprocal_stage_valid),
        .out_reciprocal_q32(reciprocal_stage_q32),
        .out_denominator(reciprocal_stage_denominator),
        .out_denominator_exponent(reciprocal_stage_exponent)
    );

    (* ram_style = "block" *)
    reg [480:0] reciprocal_meta_fifo [0:RECIPROCAL_META_DEPTH-1];
    reg [2:0] reciprocal_meta_write_ptr;
    reg [2:0] reciprocal_meta_read_ptr;
    reg [480:0] reciprocal_meta_head;
    wire [480:0] reciprocal_meta_input = {
        matrix_result_clip_saturated,
        matrix_result_meta,
        matrix_clip_w,
        matrix_clip_z,
        matrix_clip_y,
        matrix_clip_x
    };

    always @(posedge clk) begin
        if (!resetn) begin
            reciprocal_meta_write_ptr <= 3'd0;
            reciprocal_meta_read_ptr <= 3'd0;
            reciprocal_meta_head <= 481'd0;
        end else begin
            if (matrix_result_valid) begin
                reciprocal_meta_write_ptr <=
                    reciprocal_meta_write_ptr + 3'd1;
            end
            if (reciprocal_stage_valid)
                reciprocal_meta_read_ptr <=
                    reciprocal_meta_read_ptr + 3'd1;
            reciprocal_meta_head <=
                reciprocal_meta_fifo[reciprocal_meta_read_ptr];
        end
    end

    // Payload contents are unreachable until matrix_result_valid is produced
    // by the reset pipeline. Keep the RAM write outside the reset branch so
    // resetn is not synthesized into the reciprocal metadata BRAM WEBWE cone.
    always @(posedge clk) begin
        if (matrix_result_valid)
            reciprocal_meta_fifo[reciprocal_meta_write_ptr] <=
                reciprocal_meta_input;
    end

    reg quotient_issue_active;
    reg [2:0] quotient_issue_kind;
    reg [3:0] quotient_issue_context;
    reg [480:0] quotient_issue_meta;
    reg [32:0] quotient_issue_reciprocal;
    reg [31:0] quotient_issue_denominator;
    reg [4:0] quotient_issue_exponent;
    reg [3:0] quotient_context_write_ptr;
    (* ram_style = "block" *)
    reg [480:0] quotient_context_meta [0:CONTEXT_DEPTH-1];
    reg [480:0] quotient_context_meta_head;

    reg signed [31:0] quotient_numerator;
    always @* begin
        case (quotient_issue_kind)
            3'd0: quotient_numerator = quotient_issue_meta[31:0];
            3'd1: quotient_numerator = quotient_issue_meta[63:32];
            3'd2: quotient_numerator = quotient_issue_meta[95:64];
            3'd3: quotient_numerator = 32'sd65536;
            3'd4: quotient_numerator = quotient_issue_meta[159:128];
            default: quotient_numerator = quotient_issue_meta[191:160];
        endcase
    end

    wire quotient_lane_valid;
    wire quotient_lane_error;
    wire quotient_lane_saturated;
    wire signed [31:0] quotient_lane_value;
    wire signed [8:0] quotient_lane_fraction;
    wire quotient_lane_fraction_valid;
    mygpu_vertex_quotient_lane #(
        .EXTRA_PRECISION(VARYING_EXTRA_PRECISION)
    ) quotient_lane (
        .clk(clk),
        .resetn(resetn),
        .in_valid(quotient_issue_active),
        .in_numerator(quotient_numerator),
        .in_reciprocal_q32(quotient_issue_reciprocal),
        .in_denominator(quotient_issue_denominator),
        .in_denominator_exponent(quotient_issue_exponent),
        .out_valid(quotient_lane_valid),
        .out_error(quotient_lane_error),
        .out_saturated(quotient_lane_saturated),
        .out_quotient(quotient_lane_value),
        .out_fraction(quotient_lane_fraction),
        .out_fraction_valid(quotient_lane_fraction_valid)
    );

    wire [6:0] quotient_tag_in = {
        quotient_issue_context, quotient_issue_kind
    };
    wire [6:0] quotient_tag_out;
    mygpu_pipeline_delay #(
        .WIDTH(7), .DEPTH(QUOTIENT_LATENCY)
    ) quotient_tag_delay (
        .clk(clk),
        .in_data(quotient_tag_in),
        .out_data(quotient_tag_out)
    );
    wire [2:0] completed_quotient_kind = quotient_tag_out[2:0];
    wire [3:0] completed_quotient_context = quotient_tag_out[6:3];
    wire [3:0] quotient_meta_prefetch_context;
    mygpu_pipeline_delay #(
        .WIDTH(4), .DEPTH(QUOTIENT_LATENCY - 1)
    ) quotient_meta_prefetch_delay (
        .clk(clk),
        .in_data(quotient_issue_context),
        .out_data(quotient_meta_prefetch_context)
    );

    always @(posedge clk) begin
        if (!resetn) begin
            quotient_issue_active <= 1'b0;
            quotient_issue_kind <= 3'd0;
            quotient_issue_context <= 4'd0;
            quotient_issue_meta <= 481'd0;
            quotient_issue_reciprocal <= 33'd0;
            quotient_issue_denominator <= 32'd1;
            quotient_issue_exponent <= 5'd0;
            quotient_context_write_ptr <= 4'd0;
        end else begin
            if (reciprocal_stage_valid) begin
                quotient_issue_context <= quotient_context_write_ptr;
                quotient_issue_meta <= reciprocal_meta_head;
                quotient_issue_reciprocal <= reciprocal_stage_q32;
                quotient_issue_denominator <=
                    reciprocal_stage_denominator;
                quotient_issue_exponent <= reciprocal_stage_exponent;
                quotient_context_write_ptr <=
                    quotient_context_write_ptr + 4'd1;
            end

            if (quotient_issue_active) begin
                if (quotient_issue_kind == 3'd5) begin
                    if (reciprocal_stage_valid) begin
                        quotient_issue_active <= 1'b1;
                        quotient_issue_kind <= 3'd0;
                    end else begin
                        quotient_issue_active <= 1'b0;
                        quotient_issue_kind <= 3'd0;
                    end
                end else begin
                    quotient_issue_kind <= quotient_issue_kind + 3'd1;
                end
            end else if (reciprocal_stage_valid) begin
                quotient_issue_active <= 1'b1;
                quotient_issue_kind <= 3'd0;
            end
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            quotient_context_meta_head <= 481'd0;
        end else begin
            quotient_context_meta_head <=
                quotient_context_meta[quotient_meta_prefetch_context];
        end
    end

    // The payload is unreachable until reciprocal_stage_valid is generated
    // after reset. Keep reset out of the BRAM write-enable cone; at 400 MHz a
    // root-level reset replica otherwise becomes a long route to every WEBWE.
    always @(posedge clk) begin
        if (reciprocal_stage_valid)
            quotient_context_meta[quotient_context_write_ptr] <=
                reciprocal_meta_head;
    end

    reg signed [31:0] quotient_ndc_x [0:CONTEXT_DEPTH-1];
    reg signed [31:0] quotient_ndc_y [0:CONTEXT_DEPTH-1];
    reg signed [31:0] quotient_ndc_z [0:CONTEXT_DEPTH-1];
    reg signed [31:0] quotient_inv_w [0:CONTEXT_DEPTH-1];
    reg signed [31:0] quotient_u [0:CONTEXT_DEPTH-1];
    reg signed [8:0] quotient_inv_w_fraction [0:CONTEXT_DEPTH-1];
    reg signed [8:0] quotient_u_fraction [0:CONTEXT_DEPTH-1];
    reg quotient_fraction_valid_accumulator [0:CONTEXT_DEPTH-1];
    reg [27:0] quotient_result_fraction;
    reg quotient_error_accumulator [0:CONTEXT_DEPTH-1];
    reg quotient_uv_saturation_accumulator [0:CONTEXT_DEPTH-1];

    reg quotient_result_valid;
    reg [480:0] quotient_result_meta;
    reg signed [31:0] quotient_result_ndc_x;
    reg signed [31:0] quotient_result_ndc_y;
    reg signed [31:0] quotient_result_ndc_z;
    reg signed [31:0] quotient_result_inv_w;
    reg signed [31:0] quotient_result_u;
    reg signed [31:0] quotient_result_v;
    reg quotient_result_error;
    reg quotient_result_uv_saturated;

    always @(posedge clk) begin
        if (!resetn) begin
            quotient_result_valid <= 1'b0;
            quotient_result_fraction <= 28'd0;
            quotient_result_meta <= 481'd0;
            quotient_result_ndc_x <= 32'sd0;
            quotient_result_ndc_y <= 32'sd0;
            quotient_result_ndc_z <= 32'sd0;
            quotient_result_inv_w <= 32'sd0;
            quotient_result_u <= 32'sd0;
            quotient_result_v <= 32'sd0;
            quotient_result_error <= 1'b0;
            quotient_result_uv_saturated <= 1'b0;
        end else begin
            quotient_result_valid <= 1'b0;
            if (quotient_lane_valid) begin
                case (completed_quotient_kind)
                    3'd0: begin
                        quotient_ndc_x[completed_quotient_context] <=
                            quotient_lane_value;
                        quotient_error_accumulator[
                            completed_quotient_context] <=
                            quotient_lane_error;
                        quotient_uv_saturation_accumulator[
                            completed_quotient_context] <= 1'b0;
                    end
                    3'd1: begin
                        quotient_ndc_y[completed_quotient_context] <=
                            quotient_lane_value;
                        quotient_error_accumulator[
                            completed_quotient_context] <=
                            quotient_error_accumulator[
                                completed_quotient_context] ||
                            quotient_lane_error;
                    end
                    3'd2: begin
                        quotient_ndc_z[completed_quotient_context] <=
                            quotient_lane_value;
                        quotient_error_accumulator[
                            completed_quotient_context] <=
                            quotient_error_accumulator[
                                completed_quotient_context] ||
                            quotient_lane_error;
                    end
                    3'd3: begin
                        quotient_inv_w_fraction[completed_quotient_context] <=
                            quotient_lane_fraction;
                        quotient_fraction_valid_accumulator[completed_quotient_context] <=
                            quotient_lane_fraction_valid;
                        quotient_inv_w[completed_quotient_context] <=
                            quotient_lane_value;
                        quotient_error_accumulator[
                            completed_quotient_context] <=
                            quotient_error_accumulator[
                                completed_quotient_context] ||
                            quotient_lane_error;
                    end
                    3'd4: begin
                        quotient_u_fraction[completed_quotient_context] <=
                            quotient_lane_fraction;
                        quotient_fraction_valid_accumulator[completed_quotient_context] <=
                            quotient_fraction_valid_accumulator[completed_quotient_context] &&
                            quotient_lane_fraction_valid;
                        quotient_u[completed_quotient_context] <=
                            quotient_lane_value;
                        quotient_error_accumulator[
                            completed_quotient_context] <=
                            quotient_error_accumulator[
                                completed_quotient_context] ||
                            quotient_lane_error;
                        quotient_uv_saturation_accumulator[
                            completed_quotient_context] <=
                            quotient_lane_saturated;
                    end
                    default: begin
                        quotient_result_fraction <= {
                            quotient_fraction_valid_accumulator[completed_quotient_context] &&
                                quotient_lane_fraction_valid,
                            quotient_inv_w_fraction[completed_quotient_context],
                            quotient_lane_fraction,
                            quotient_u_fraction[completed_quotient_context]
                        };
                        quotient_result_meta <=
                            quotient_context_meta_head;
                        quotient_result_ndc_x <= quotient_ndc_x[
                            completed_quotient_context];
                        quotient_result_ndc_y <= quotient_ndc_y[
                            completed_quotient_context];
                        quotient_result_ndc_z <= quotient_ndc_z[
                            completed_quotient_context];
                        quotient_result_inv_w <= quotient_inv_w[
                            completed_quotient_context];
                        quotient_result_u <= quotient_u[
                            completed_quotient_context];
                        quotient_result_v <= quotient_lane_value;
                        quotient_result_error <=
                            quotient_error_accumulator[
                                completed_quotient_context] ||
                            quotient_lane_error;
                        quotient_result_uv_saturated <=
                            quotient_uv_saturation_accumulator[
                                completed_quotient_context] ||
                            quotient_lane_saturated;
                        quotient_result_valid <= 1'b1;
                    end
                endcase
            end
        end
    end

    wire signed [31:0] quotient_meta_clip_x =
        quotient_result_meta[31:0];
    wire signed [31:0] quotient_meta_clip_y =
        quotient_result_meta[63:32];
    wire signed [31:0] quotient_meta_clip_z =
        quotient_result_meta[95:64];
    wire signed [31:0] quotient_meta_clip_w =
        quotient_result_meta[127:96];
    wire signed [31:0] quotient_meta_source_u =
        quotient_result_meta[159:128];
    wire signed [31:0] quotient_meta_source_v =
        quotient_result_meta[191:160];
    wire signed [31:0] quotient_meta_viewport_x =
        quotient_result_meta[223:192];
    wire signed [31:0] quotient_meta_viewport_y =
        quotient_result_meta[255:224];
    wire signed [31:0] quotient_meta_viewport_width =
        quotient_result_meta[287:256];
    wire signed [31:0] quotient_meta_viewport_height =
        quotient_result_meta[319:288];
    wire signed [31:0] quotient_meta_depth_near =
        quotient_result_meta[351:320];
    wire signed [31:0] quotient_meta_depth_far =
        quotient_result_meta[383:352];
    wire [31:0] quotient_meta_color =
        quotient_result_meta[415:384];
    wire [31:0] quotient_meta_flags =
        quotient_result_meta[447:416];
    wire [31:0] quotient_meta_tag =
        quotient_result_meta[479:448];
    wire quotient_meta_clip_saturated = quotient_result_meta[480];
    wire signed [31:0] clamped_ndc_x =
        quotient_result_ndc_x < -32'sd65536 ? -32'sd65536 :
        (quotient_result_ndc_x > 32'sd65536 ?
            32'sd65536 : quotient_result_ndc_x);
    wire signed [31:0] clamped_ndc_y =
        quotient_result_ndc_y < -32'sd65536 ? -32'sd65536 :
        (quotient_result_ndc_y > 32'sd65536 ?
            32'sd65536 : quotient_result_ndc_y);
    wire signed [31:0] depth_scale =
        ($signed(quotient_meta_depth_far) -
         $signed(quotient_meta_depth_near)) >>> 1;

    // Keep the wide context BRAM output and the clip/depth carry chains in
    // separate cycles.  The map multiplier needs three terms per vertex, so
    // this extra stage changes latency but not steady-state throughput.
    wire [606:0] map_prepare_input = {
        quotient_result_fraction,
        quotient_result_error,
        quotient_result_uv_saturated,
        quotient_result_v,
        quotient_result_u,
        quotient_result_inv_w,
        quotient_result_meta
    };
    reg map_prepare_valid;
    (* DONT_TOUCH = "TRUE" *) reg [606:0] map_prepare_data;

    wire signed [31:0] map_prepare_clip_x =
        map_prepare_data[31:0];
    wire signed [31:0] map_prepare_clip_y =
        map_prepare_data[63:32];
    wire signed [31:0] map_prepare_clip_z =
        map_prepare_data[95:64];
    wire signed [31:0] map_prepare_clip_w =
        map_prepare_data[127:96];
    wire signed [31:0] map_prepare_source_u =
        map_prepare_data[159:128];
    wire signed [31:0] map_prepare_source_v =
        map_prepare_data[191:160];
    wire signed [31:0] map_prepare_viewport_x =
        map_prepare_data[223:192];
    wire signed [31:0] map_prepare_viewport_y =
        map_prepare_data[255:224];
    wire signed [31:0] map_prepare_depth_near =
        map_prepare_data[351:320];
    wire signed [31:0] map_prepare_depth_far =
        map_prepare_data[383:352];
    wire [31:0] map_prepare_color = map_prepare_data[415:384];
    wire [31:0] map_prepare_flags = map_prepare_data[447:416];
    wire [31:0] map_prepare_tag = map_prepare_data[479:448];
    wire map_prepare_clip_saturated = map_prepare_data[480];
    wire signed [31:0] map_prepare_inv_w = map_prepare_data[512:481];
    wire signed [31:0] map_prepare_u = map_prepare_data[544:513];
    wire signed [31:0] map_prepare_v = map_prepare_data[576:545];
    wire map_prepare_uv_saturated = map_prepare_data[577];
    wire map_prepare_error = map_prepare_data[578];
    wire map_prepare_w_nonpositive = map_prepare_clip_w <= 32'sd0;
    wire signed [31:0] map_prepare_depth_bias =
        ($signed(map_prepare_depth_far) +
         $signed(map_prepare_depth_near)) >>> 1;
    wire [5:0] map_prepare_clip_outcode = clip_outcode_for(
        map_prepare_clip_x,
        map_prepare_clip_y,
        map_prepare_clip_z,
        map_prepare_clip_w);

    reg map_issue_active;
    reg [1:0] map_issue_term;
    reg signed [31:0] map_issue_x_operand;
    reg signed [31:0] map_issue_y_operand;
    reg signed [31:0] map_issue_z_operand;
    reg signed [31:0] map_issue_width;
    reg signed [31:0] map_issue_height;
    reg signed [31:0] map_issue_depth_scale;
    reg signed [31:0] map_operand_a;
    reg signed [31:0] map_operand_b;
    always @* begin
        case (map_issue_term)
            2'd0: begin
                map_operand_a = map_issue_x_operand;
                map_operand_b = map_issue_width;
            end
            2'd1: begin
                map_operand_a = map_issue_y_operand;
                map_operand_b = map_issue_height;
            end
            default: begin
                map_operand_a = map_issue_z_operand;
                map_operand_b = map_issue_depth_scale;
            end
        endcase
    end

    wire map_product_valid;
    wire [63:0] map_product;
    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(32), .SIGNED_MULTIPLY(1)
    ) map_multiply (
        .clk(clk),
        .resetn(resetn),
        .in_valid(map_issue_active),
        .in_a(map_operand_a),
        .in_b(map_operand_b),
        .out_valid(map_product_valid),
        .out_product(map_product)
    );

    wire [517:0] map_meta_input = {
        map_prepare_data[606:579],
        map_prepare_w_nonpositive,
        map_prepare_error,
        map_prepare_uv_saturated,
        map_prepare_clip_saturated,
        map_prepare_clip_outcode,
        map_prepare_tag,
        map_prepare_flags,
        map_prepare_color,
        map_prepare_source_v,
        map_prepare_source_u,
        map_prepare_v,
        map_prepare_u,
        map_prepare_inv_w,
        map_prepare_clip_w,
        map_prepare_clip_z,
        map_prepare_clip_y,
        map_prepare_clip_x,
        map_prepare_depth_bias,
        map_prepare_viewport_y,
        map_prepare_viewport_x
    };
    // Preserve a physical register boundary between the quotient metadata
    // BRAM and the map metadata BRAM.  Without this stage Vivado can fold the
    // transfer into a BRAM-to-BRAM path that also contains clip comparisons.
    reg map_meta_stage_valid;
    (* DONT_TOUCH = "TRUE" *) reg [517:0] map_meta_stage_data;
    (* ram_style = "block" *)
    reg [517:0] map_meta_fifo [0:CONTEXT_DEPTH-1];
    reg [3:0] map_meta_write_ptr;
    reg [3:0] map_meta_read_ptr;
    reg [517:0] map_meta_head;

    reg [1:0] map_term_fifo [0:TERM_FIFO_DEPTH-1];
    reg [3:0] map_term_write_ptr;
    reg [3:0] map_term_read_ptr;
    wire [1:0] completed_map_term = map_term_fifo[map_term_read_ptr];
    reg signed [63:0] map_x_product;
    reg signed [63:0] map_y_product;

    // Keep the BRAM output, viewport arithmetic, saturation and result FIFO
    // write in separate pipeline stages.  Mapping already emits one completed
    // vertex every three multiply terms, so these stages add latency without
    // reducing the steady-state vertex throughput.
    reg map_result_raw_valid;
    reg [517:0] map_result_raw_meta;
    reg signed [63:0] map_result_raw_x_product;
    reg signed [63:0] map_result_raw_y_product;
    reg signed [63:0] map_result_raw_depth_product;

    always @(posedge clk) begin
        if (!resetn) begin
            map_issue_active <= 1'b0;
            map_issue_term <= 2'd0;
            map_issue_x_operand <= 32'sd0;
            map_issue_y_operand <= 32'sd0;
            map_issue_z_operand <= 32'sd0;
            map_issue_width <= 32'sd0;
            map_issue_height <= 32'sd0;
            map_issue_depth_scale <= 32'sd0;
        end else begin
            if (quotient_result_valid) begin
                map_issue_x_operand <= clamped_ndc_x + 32'sd65536;
                map_issue_y_operand <= 32'sd65536 - clamped_ndc_y;
                map_issue_z_operand <= quotient_result_ndc_z;
                map_issue_width <= quotient_meta_viewport_width;
                map_issue_height <= quotient_meta_viewport_height;
                map_issue_depth_scale <= depth_scale;
            end

            if (map_issue_active) begin
                if (map_issue_term == 2'd2) begin
                    if (quotient_result_valid) begin
                        map_issue_active <= 1'b1;
                        map_issue_term <= 2'd0;
                    end else begin
                        map_issue_active <= 1'b0;
                        map_issue_term <= 2'd0;
                    end
                end else begin
                    map_issue_term <= map_issue_term + 2'd1;
                end
            end else if (quotient_result_valid) begin
                map_issue_active <= 1'b1;
                map_issue_term <= 2'd0;
            end
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            map_prepare_valid <= 1'b0;
            map_meta_stage_valid <= 1'b0;
            map_meta_write_ptr <= 4'd0;
            map_meta_head <= 518'd0;
        end else begin
            map_prepare_valid <= quotient_result_valid;
            map_prepare_data <= map_prepare_input;
            map_meta_stage_valid <= map_prepare_valid;
            if (map_prepare_valid)
                map_meta_stage_data <= map_meta_input;
            if (map_meta_stage_valid)
                map_meta_write_ptr <= map_meta_write_ptr + 4'd1;
            map_meta_head <= map_meta_fifo[map_meta_read_ptr];
        end
    end


    // As above, reset only the pointer/valid state. The BRAM payload itself is
    // never observable before a valid write and therefore needs no reset mux
    // on its wide write-enable path.
    always @(posedge clk) begin
        if (map_meta_stage_valid)
            map_meta_fifo[map_meta_write_ptr] <= map_meta_stage_data;
    end

    always @(posedge clk) begin
        if (!resetn) begin
            map_term_write_ptr <= 4'd0;
            map_term_read_ptr <= 4'd0;
            map_meta_read_ptr <= 4'd0;
            map_x_product <= 64'sd0;
            map_y_product <= 64'sd0;
        end else begin
            if (map_issue_active) begin
                map_term_fifo[map_term_write_ptr] <= map_issue_term;
                map_term_write_ptr <= map_term_write_ptr + 4'd1;
            end
            if (map_product_valid) begin
                map_term_read_ptr <= map_term_read_ptr + 4'd1;
                case (completed_map_term)
                    2'd0: map_x_product <= $signed(map_product);
                    2'd1: map_y_product <= $signed(map_product);
                    default:
                        map_meta_read_ptr <= map_meta_read_ptr + 4'd1;
                endcase
            end
        end
    end

    wire map_result_complete =
        map_product_valid && completed_map_term == 2'd2;
    wire map_screen_x_valid;
    wire map_screen_y_valid;
    wire map_screen_z_valid;
    wire signed [15:0] calculated_screen_x;
    wire signed [15:0] calculated_screen_y;
    wire signed [31:0] calculated_screen_z;
    mygpu_screen_coord_pipeline map_screen_x_pipeline (
        .clk(clk), .resetn(resetn),
        .in_valid(map_result_raw_valid),
        .in_product(map_result_raw_x_product),
        .in_viewport(map_result_raw_meta[31:0]),
        .out_valid(map_screen_x_valid), .out_value(calculated_screen_x)
    );
    mygpu_screen_coord_pipeline map_screen_y_pipeline (
        .clk(clk), .resetn(resetn),
        .in_valid(map_result_raw_valid),
        .in_product(map_result_raw_y_product),
        .in_viewport(map_result_raw_meta[63:32]),
        .out_valid(map_screen_y_valid), .out_value(calculated_screen_y)
    );
    mygpu_depth_coord_pipeline map_screen_z_pipeline (
        .clk(clk), .resetn(resetn),
        .in_valid(map_result_raw_valid),
        .in_product(map_result_raw_depth_product),
        .in_bias(map_result_raw_meta[95:64]),
        .out_valid(map_screen_z_valid), .out_value(calculated_screen_z)
    );

    wire [517:0] map_result_coord_meta;
    mygpu_pipeline_delay #(
        .WIDTH(518), .DEPTH(5), .USE_SRL(0)
    ) map_result_meta_delay (
        .clk(clk), .in_data(map_result_raw_meta),
        .out_data(map_result_coord_meta)
    );
    wire map_result_coord_valid = map_screen_x_valid &&
        map_screen_y_valid && map_screen_z_valid;

    wire signed [31:0] map_meta_clip_x =
        map_result_coord_meta[127:96];
    wire signed [31:0] map_meta_clip_y =
        map_result_coord_meta[159:128];
    wire signed [31:0] map_meta_clip_z =
        map_result_coord_meta[191:160];
    wire signed [31:0] map_meta_clip_w =
        map_result_coord_meta[223:192];
    wire signed [31:0] map_meta_inv_w =
        map_result_coord_meta[255:224];
    wire signed [31:0] map_meta_u_over_w =
        map_result_coord_meta[287:256];
    wire signed [31:0] map_meta_v_over_w =
        map_result_coord_meta[319:288];
    wire signed [31:0] map_meta_source_u =
        map_result_coord_meta[351:320];
    wire signed [31:0] map_meta_source_v =
        map_result_coord_meta[383:352];
    wire [31:0] map_meta_color = map_result_coord_meta[415:384];
    wire [31:0] map_meta_flags = map_result_coord_meta[447:416];
    wire [31:0] map_meta_tag = map_result_coord_meta[479:448];
    wire [5:0] map_meta_clip_outcode =
        map_result_coord_meta[485:480];
    wire map_meta_clip_saturated = map_result_coord_meta[486];
    wire map_meta_uv_saturated = map_result_coord_meta[487];
    wire map_meta_error = map_result_coord_meta[488];
    wire map_meta_w_nonpositive = map_result_coord_meta[489];
    wire signed [15:0] final_screen_x =
        map_meta_w_nonpositive ? 16'sd0 : calculated_screen_x;
    wire signed [15:0] final_screen_y =
        map_meta_w_nonpositive ? 16'sd0 : calculated_screen_y;
    wire signed [31:0] final_screen_z =
        map_meta_w_nonpositive ? 32'sh7fff_ffff : calculated_screen_z;
    wire [5:0] final_clip_outcode =
        map_meta_w_nonpositive ? 6'h3f : map_meta_clip_outcode;
    wire signed [31:0] final_inv_w =
        map_meta_w_nonpositive ? 32'sd0 : map_meta_inv_w;
    wire signed [31:0] final_u_over_w =
        map_meta_w_nonpositive ? 32'sd0 : map_meta_u_over_w;
    wire signed [31:0] final_v_over_w =
        map_meta_w_nonpositive ? 32'sd0 : map_meta_v_over_w;
    wire final_error =
        map_meta_w_nonpositive ? 1'b0 : map_meta_error;
    wire [31:0] final_control = {
        23'd0,
        map_meta_uv_saturated,
        map_meta_clip_saturated,
        final_error,
        final_clip_outcode
    };
    wire [539:0] result_input = {
        (map_meta_w_nonpositive || final_error) ? 28'd0 : map_result_coord_meta[517:490],
        final_control,
        final_v_over_w,
        final_u_over_w,
        final_inv_w,
        map_meta_clip_w,
        map_meta_clip_z,
        map_meta_clip_y,
        map_meta_clip_x,
        final_screen_z,
        {{16{final_screen_y[15]}}, final_screen_y},
        {{16{final_screen_x[15]}}, final_screen_x},
        map_meta_source_v,
        map_meta_source_u,
        map_meta_flags,
        map_meta_color,
        map_meta_tag
    };

    wire result_push = map_result_coord_valid;

    always @(posedge clk) begin
        if (!resetn) begin
            map_result_raw_valid <= 1'b0;
            map_result_raw_meta <= 518'd0;
            map_result_raw_x_product <= 64'sd0;
            map_result_raw_y_product <= 64'sd0;
            map_result_raw_depth_product <= 64'sd0;
        end else begin
            map_result_raw_valid <= map_result_complete;
            if (map_result_complete) begin
                map_result_raw_meta <= map_meta_head;
                map_result_raw_x_product <= map_x_product;
                map_result_raw_y_product <= map_y_product;
                map_result_raw_depth_product <= $signed(map_product);
            end
        end
    end

    reg [539:0] result_fifo [0:RESULT_FIFO_DEPTH-1];
    reg [RESULT_PTR_WIDTH-1:0] result_write_ptr;
    reg [RESULT_PTR_WIDTH-1:0] result_read_ptr;
    reg [RESULT_COUNT_WIDTH-1:0] result_count;
    wire [539:0] result_head = result_fifo[result_read_ptr];

    assign out_valid = result_count != 0;
    assign result_pop = out_valid && out_ready;
    assign out_tag = result_head[31:0];
    assign out_color = result_head[63:32];
    assign out_flags = result_head[95:64];
    assign out_source_u = result_head[127:96];
    assign out_source_v = result_head[159:128];
    assign out_screen_x = result_head[175:160];
    assign out_screen_y = result_head[207:192];
    assign out_screen_z = result_head[255:224];
    assign out_clip_x = result_head[287:256];
    assign out_clip_y = result_head[319:288];
    assign out_clip_z = result_head[351:320];
    assign out_clip_w = result_head[383:352];
    assign out_inv_w = result_head[415:384];
    assign out_u_over_w = result_head[447:416];
    assign out_v_over_w = result_head[479:448];
    assign out_clip_outcode = result_head[485:480];
    assign out_error = result_head[486];
    assign out_clip_coord_saturation_event = result_head[487];
    assign out_uv_saturation_event = result_head[488];
    assign out_u_over_w_fraction = result_head[520:512];
    assign out_v_over_w_fraction = result_head[529:521];
    assign out_inv_w_fraction = result_head[538:530];
    assign out_varying_fraction_valid = result_head[539];

    always @(posedge clk) begin
        if (!resetn) begin
            result_write_ptr <= {RESULT_PTR_WIDTH{1'b0}};
            result_read_ptr <= {RESULT_PTR_WIDTH{1'b0}};
            result_count <= {RESULT_COUNT_WIDTH{1'b0}};
            reserved_count <= {RESULT_COUNT_WIDTH{1'b0}};
        end else begin
            if (result_push) begin
                result_fifo[result_write_ptr] <= result_input;
                result_write_ptr <= result_write_ptr + 1'b1;
            end
            if (result_pop)
                result_read_ptr <= result_read_ptr + 1'b1;

            case ({result_push, result_pop})
                2'b10: result_count <= result_count + 1'b1;
                2'b01: result_count <= result_count - 1'b1;
                default: result_count <= result_count;
            endcase

            case ({accept, result_pop})
                2'b10: reserved_count <= reserved_count + 1'b1;
                2'b01: reserved_count <= reserved_count - 1'b1;
                default: reserved_count <= reserved_count;
            endcase
        end
    end

endmodule
