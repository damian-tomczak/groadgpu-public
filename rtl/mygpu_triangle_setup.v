`timescale 1ns / 1ps

module mygpu_triangle_setup #(
    parameter integer FB_WIDTH = 1280,
    parameter integer FB_HEIGHT = 720,
    parameter integer SCREEN_FRACTION_BITS = 4,
    parameter signed [31:0] DEPTH_CLEAR = 32'sh7fff_ffff
) (
    input wire clk,
    input wire resetn,

    input wire start,
    input wire [15:0] framebuffer_width,
    input wire [15:0] framebuffer_height,
    input wire z_setup_mode,
    input wire [31:0] in_color,
    input wire signed [15:0] in_x0,
    input wire signed [15:0] in_y0,
    input wire signed [31:0] in_z0,
    input wire signed [15:0] in_x1,
    input wire signed [15:0] in_y1,
    input wire signed [31:0] in_z1,
    input wire signed [15:0] in_x2,
    input wire signed [15:0] in_y2,
    input wire signed [31:0] in_z2,
    input wire signed [31:0] in_z_dx,
    input wire signed [31:0] in_z_dy,
    input wire signed [31:0] in_z_c,

    output reg busy,
    output reg done,
    output reg visible,
    output reg [31:0] out_color,
    output reg [15:0] out_min_x,
    output reg [15:0] out_min_y,
    output reg [15:0] out_max_x,
    output reg [15:0] out_max_y,
    output reg signed [31:0] out_a0,
    output reg signed [31:0] out_b0,
    output reg signed [31:0] out_c0,
    output reg signed [31:0] out_a1,
    output reg signed [31:0] out_b1,
    output reg signed [31:0] out_c1,
    output reg signed [31:0] out_a2,
    output reg signed [31:0] out_b2,
    output reg signed [31:0] out_c2,
    output reg signed [31:0] out_z_dx,
    output reg signed [31:0] out_z_dy,
    output reg signed [31:0] out_z_c
);

    localparam [5:0] ST_IDLE = 6'd0;
    localparam [5:0] ST_AREA = 6'd1;
    localparam [5:0] ST_AREA_WAIT = 6'd2;
    localparam [5:0] ST_EDGE0 = 6'd3;
    localparam [5:0] ST_EDGE0_WAIT = 6'd4;
    localparam [5:0] ST_EDGE1 = 6'd5;
    localparam [5:0] ST_EDGE1_WAIT = 6'd6;
    localparam [5:0] ST_EDGE2 = 6'd7;
    localparam [5:0] ST_EDGE2_WAIT = 6'd8;
    localparam [5:0] ST_Z_PREP = 6'd9;
    localparam [5:0] ST_Z_MUL_DEN_A = 6'd10;
    localparam [5:0] ST_Z_MUL_DEN_B = 6'd11;
    localparam [5:0] ST_Z_MUL_DX_A = 6'd12;
    localparam [5:0] ST_Z_MUL_DX_B = 6'd13;
    localparam [5:0] ST_Z_MUL_DY_A = 6'd14;
    localparam [5:0] ST_Z_MUL_DY_B = 6'd15;
    localparam [5:0] ST_Z_MUL_DONE = 6'd16;
    localparam [5:0] ST_Z_START = 6'd17;
    localparam [5:0] ST_Z_DX_DIV = 6'd18;
    localparam [5:0] ST_Z_DY_DIV = 6'd19;
    localparam [5:0] ST_Z_C_MUL_X = 6'd20;
    localparam [5:0] ST_Z_C_MUL_Y = 6'd21;
    localparam [5:0] ST_Z_C_MUL_DONE = 6'd22;
    localparam [5:0] ST_STORE = 6'd23;
    localparam [5:0] ST_Z_C_ROUND = 6'd24;
    localparam [5:0] ST_Z_C_CLAMP = 6'd25;
    localparam [5:0] ST_EDGE0_CENTER = 6'd26;
    localparam [5:0] ST_EDGE1_CENTER = 6'd27;
    localparam [5:0] ST_EDGE2_CENTER = 6'd28;
    localparam [5:0] ST_EDGE0_CENTER_FINISH = 6'd29;
    localparam [5:0] ST_EDGE1_CENTER_FINISH = 6'd30;
    localparam [5:0] ST_EDGE2_CENTER_FINISH = 6'd31;
    localparam [5:0] ST_BBOX_REDUCE = 6'd32;
    localparam [5:0] ST_BBOX_ROUND = 6'd33;
    localparam [5:0] ST_EDGE0_CENTER_CLAMP = 6'd34;
    localparam [5:0] ST_EDGE1_CENTER_CLAMP = 6'd35;
    localparam [5:0] ST_EDGE2_CENTER_CLAMP = 6'd36;
    localparam [5:0] ST_Z_DIV_ABS_ISSUE = 6'd37;
    localparam [5:0] ST_Z_DIV_ABS_WAIT = 6'd38;
    localparam [5:0] ST_Z_DIV_ROUND_HIGH = 6'd39;
    localparam [5:0] ST_Z_C_ROUND_WAIT = 6'd40;
    localparam [5:0] ST_Z_C_CLAMP_WAIT = 6'd41;
    localparam [5:0] ST_Z_DEN_SUB_WAIT = 6'd42;
    localparam [5:0] ST_Z_DX_ISSUE_A = 6'd43;
    localparam [5:0] ST_Z_DX_SUB_WAIT = 6'd44;
    localparam [5:0] ST_Z_DY_ISSUE_A = 6'd45;
    localparam [5:0] ST_Z_DY_SUB_WAIT = 6'd46;
    localparam [5:0] ST_Z_C_X_SUB_WAIT = 6'd47;
    localparam [5:0] ST_Z_C_Y_ISSUE = 6'd48;
    localparam [5:0] ST_Z_C_Y_SUB_WAIT = 6'd49;

    reg [5:0] state;
    reg z_setup_mode_reg;
    reg [31:0] color_reg;
    reg signed [15:0] x0_reg;
    reg signed [15:0] y0_reg;
    reg signed [15:0] x1_reg;
    reg signed [15:0] y1_reg;
    reg signed [15:0] x2_reg;
    reg signed [15:0] y2_reg;
    reg signed [31:0] z0_reg;
    reg signed [31:0] z1_reg;
    reg signed [31:0] z2_reg;
    reg signed [15:0] min_x01_reg;
    reg signed [15:0] min_y01_reg;
    reg signed [15:0] max_x01_reg;
    reg signed [15:0] max_y01_reg;
    reg signed [15:0] min_x_subpixel_reg;
    reg signed [15:0] min_y_subpixel_reg;
    reg signed [15:0] max_x_subpixel_reg;
    reg signed [15:0] max_y_subpixel_reg;
    reg signed [15:0] min_x_reg;
    reg signed [15:0] min_y_reg;
    reg signed [15:0] max_x_reg;
    reg signed [15:0] max_y_reg;
    reg bbox_visible_reg;
    reg flip_reg;
    reg signed [31:0] a0_reg;
    reg signed [31:0] b0_reg;
    reg signed [31:0] c0_reg;
    reg signed [31:0] a1_reg;
    reg signed [31:0] b1_reg;
    reg signed [31:0] c1_reg;
    reg signed [31:0] a2_reg;
    reg signed [31:0] b2_reg;
    reg signed [31:0] c2_reg;
    reg signed [31:0] edge_raw_c_reg;
    reg signed [31:0] edge_center_bias_reg;
    reg signed [32:0] edge_center_sum_reg;
    reg signed [31:0] z_dx_reg;
    reg signed [31:0] z_dy_reg;
    reg signed [31:0] z_c_reg;
    reg signed [31:0] dx10_reg;
    reg signed [31:0] dy10_reg;
    reg signed [31:0] dx20_reg;
    reg signed [31:0] dy20_reg;
    reg signed [31:0] dz10_reg;
    reg signed [31:0] dz20_reg;
    reg signed [63:0] z_den_reg;
    reg signed [63:0] z_dx_num_reg;
    reg signed [63:0] z_dy_num_reg;
    reg signed [63:0] z_c_acc_reg;
    reg signed [63:0] z_c_plane_reg;
    reg signed [63:0] z_c_gradient_reg;
    reg signed [63:0] z_c_plane_rounded_reg;
    reg signed [63:0] z_c_gradient_rounded_reg;
    reg mul0_in_valid;
    reg signed [31:0] mul0_in_a;
    reg signed [31:0] mul0_in_b;
    reg mul0_issue_valid;
    reg signed [31:0] mul0_issue_a;
    reg signed [31:0] mul0_issue_b;
    wire mul0_out_valid;
    wire [63:0] mul0_out_product;
    reg mul1_in_valid;
    reg signed [31:0] mul1_in_a;
    reg signed [31:0] mul1_in_b;
    reg mul1_issue_valid;
    reg signed [31:0] mul1_issue_a;
    reg signed [31:0] mul1_issue_b;
    wire mul1_out_valid;
    wire [63:0] mul1_out_product;
    reg [63:0] div_abs_num;
    reg [32:0] div_abs_den;
    reg [63:0] div_quot;
    reg [33:0] div_rem;
    reg [6:0] div_count;
    reg div_negative;
    reg div_target_dy;
    reg div_prepare_pending;
    reg signed [63:0] div_prepare_num_reg;
    reg signed [63:0] div_prepare_den_reg;
    reg [31:0] div_round_low_reg;
    reg div_round_carry_reg;

    wire div_abs_pipeline_valid;
    wire [63:0] div_abs_pipeline_num;
    wire [63:0] div_abs_pipeline_den;
    wire div_abs_pipeline_negative;
    wire z_c_plane_round_valid;
    wire signed [63:0] z_c_plane_round_value;
    wire z_c_gradient_round_valid;
    wire signed [63:0] z_c_gradient_round_value;
    wire z_c_add_valid;
    wire signed [31:0] z_c_add_value;
    wire wide_sub_valid;
    wire signed [63:0] wide_sub_value;
    wire signed [63:0] z0_screen_s64 =
        $signed({{32{z0_reg[31]}}, z0_reg}) <<<
        SCREEN_FRACTION_BITS;
    wire wide_sub_in_valid = mul0_out_valid &&
        (state == ST_Z_MUL_DX_A || state == ST_Z_MUL_DY_A ||
         state == ST_Z_MUL_DONE || state == ST_Z_C_MUL_Y ||
         state == ST_Z_C_MUL_DONE);
    wire signed [63:0] wide_sub_a =
        (state == ST_Z_MUL_DX_A) ? z_den_reg :
        (state == ST_Z_MUL_DY_A) ? z_dx_num_reg :
        (state == ST_Z_MUL_DONE) ? z_dy_num_reg :
        (state == ST_Z_C_MUL_Y) ? z0_screen_s64 : z_c_acc_reg;
    wire [32:0] div_half_den = div_abs_den >> 1;
    wire [32:0] div_round_low_sum =
        {1'b0, div_abs_num[31:0]} + {1'b0, div_half_den[31:0]};
    wire [32:0] div_round_high_sum =
        {1'b0, div_abs_num[63:32]} +
        {32'd0, div_half_den[32]} +
        {32'd0, div_round_carry_reg};

    wire signed [15:0] min_x01_calc =
        x0_reg < x1_reg ? x0_reg : x1_reg;
    wire signed [15:0] min_y01_calc =
        y0_reg < y1_reg ? y0_reg : y1_reg;
    wire signed [15:0] max_x01_calc =
        x0_reg > x1_reg ? x0_reg : x1_reg;
    wire signed [15:0] max_y01_calc =
        y0_reg > y1_reg ? y0_reg : y1_reg;
    wire signed [15:0] min_x_subpixel_calc =
        min_x01_reg < x2_reg ? min_x01_reg : x2_reg;
    wire signed [15:0] min_y_subpixel_calc =
        min_y01_reg < y2_reg ? min_y01_reg : y2_reg;
    wire signed [15:0] max_x_subpixel_calc =
        max_x01_reg > x2_reg ? max_x01_reg : x2_reg;
    wire signed [15:0] max_y_subpixel_calc =
        max_y01_reg > y2_reg ? max_y01_reg : y2_reg;
    wire signed [15:0] min_x_calc =
        subpixel_floor(min_x_subpixel_reg);
    wire signed [15:0] min_y_calc =
        subpixel_floor(min_y_subpixel_reg);
    wire signed [15:0] max_x_calc =
        subpixel_ceil(max_x_subpixel_reg);
    wire signed [15:0] max_y_calc =
        subpixel_ceil(max_y_subpixel_reg);
    wire bbox_bounds_visible_calc =
        max_x_reg >= 16'sd0 &&
        max_y_reg >= 16'sd0 &&
        min_x_reg < $signed(framebuffer_width) &&
        min_y_reg < $signed(framebuffer_height);
    // Screen coordinates are signed 16-bit subpixels. Their cross-product
    // denominator has at most 33 magnitude bits, so the restoring divider
    // needs only one guard bit in its remainder rather than a 65-bit chain.
    wire [33:0] div_abs_den_ext = {1'b0, div_abs_den};
    wire [33:0] div_trial_rem = {div_rem[32:0], div_abs_num[63]};
    wire div_take = div_trial_rem >= div_abs_den_ext;
    wire signed [31:0] div_result_s32 =
        signed_div_result(div_negative, div_quot);
    wire signed [31:0] x0_s32 = {{16{x0_reg[15]}}, x0_reg};
    wire signed [31:0] y0_s32 = {{16{y0_reg[15]}}, y0_reg};
    wire signed [31:0] x1_s32 = {{16{x1_reg[15]}}, x1_reg};
    wire signed [31:0] y1_s32 = {{16{y1_reg[15]}}, y1_reg};
    wire signed [31:0] x2_s32 = {{16{x2_reg[15]}}, x2_reg};
    wire signed [31:0] y2_s32 = {{16{y2_reg[15]}}, y2_reg};
    wire signed [31:0] x10_s32 = x1_s32 - x0_s32;
    wire signed [31:0] y10_s32 = y1_s32 - y0_s32;
    wire signed [31:0] x20_s32 = x2_s32 - x0_s32;
    wire signed [31:0] y20_s32 = y2_s32 - y0_s32;
    wire signed [63:0] z0_s64 = {{32{z0_reg[31]}}, z0_reg};
    // Edge equations consume the subtraction modulo 2^32. Subtracting only
    // the low words is exactly equivalent and avoids a discarded 64-bit carry
    // chain on every area/edge product pair.
    wire signed [31:0] mul_pair_diff_s32 =
        $signed(mul0_out_product[31:0]) -
        $signed(mul1_out_product[31:0]);
    wire signed [32:0] dz10_wide =
        {z1_reg[31], z1_reg} - {z0_reg[31], z0_reg};
    wire signed [32:0] dz20_wide =
        {z2_reg[31], z2_reg} - {z0_reg[31], z0_reg};

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32),
        .B_WIDTH(32),
        .SIGNED_MULTIPLY(1)
    ) setup_multiply0 (
        .clk(clk),
        .resetn(resetn),
        .in_valid(mul0_issue_valid),
        .in_a(mul0_issue_a),
        .in_b(mul0_issue_b),
        .out_valid(mul0_out_valid),
        .out_product(mul0_out_product)
    );

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32),
        .B_WIDTH(32),
        .SIGNED_MULTIPLY(1)
    ) setup_multiply1 (
        .clk(clk),
        .resetn(resetn),
        .in_valid(mul1_issue_valid),
        .in_a(mul1_issue_a),
        .in_b(mul1_issue_b),
        .out_valid(mul1_out_valid),
        .out_product(mul1_out_product)
    );

    mygpu_abs_pair_pipeline divide_abs_pipeline (
        .clk(clk),
        .resetn(resetn),
        .in_valid(state == ST_Z_DIV_ABS_ISSUE),
        .in_a(div_prepare_num_reg),
        .in_b(div_prepare_den_reg),
        .out_valid(div_abs_pipeline_valid),
        .out_abs_a(div_abs_pipeline_num),
        .out_abs_b(div_abs_pipeline_den),
        .out_sign_xor(div_abs_pipeline_negative)
    );

    mygpu_signed_round_shift_pipeline #(
        .SHIFT(SCREEN_FRACTION_BITS)
    ) z_c_plane_round_pipeline (
        .clk(clk),
        .resetn(resetn),
        .in_valid(state == ST_Z_C_ROUND),
        .in_value(z_c_plane_reg),
        .out_valid(z_c_plane_round_valid),
        .out_value(z_c_plane_round_value)
    );

    mygpu_signed_round_shift_pipeline #(
        .SHIFT(1)
    ) z_c_gradient_round_pipeline (
        .clk(clk),
        .resetn(resetn),
        .in_valid(state == ST_Z_C_ROUND),
        .in_value(z_c_gradient_reg),
        .out_valid(z_c_gradient_round_valid),
        .out_value(z_c_gradient_round_value)
    );

    mygpu_s64_add_saturate_s32_pipeline z_c_add_pipeline (
        .clk(clk),
        .resetn(resetn),
        .in_valid(state == ST_Z_C_CLAMP),
        .in_a(z_c_plane_rounded_reg),
        .in_b(z_c_gradient_rounded_reg),
        .out_valid(z_c_add_valid),
        .out_value(z_c_add_value),
        .out_saturated()
    );

    mygpu_s64_sub_pipeline wide_sub_pipeline (
        .clk(clk),
        .resetn(resetn),
        .in_valid(wide_sub_in_valid),
        .in_a(wide_sub_a),
        .in_b($signed(mul0_out_product)),
        .out_valid(wide_sub_valid),
        .out_value(wide_sub_value)
    );

    // Stage scheduler operands in fabric before the signed-magnitude and DSP
    // input registers. This keeps state decode and coordinate subtraction off
    // the DSP A/B setup path while retaining one issued multiply per cycle.
    always @(posedge clk) begin
        if (!resetn) begin
            mul0_issue_valid <= 1'b0;
            mul1_issue_valid <= 1'b0;
        end else begin
            mul0_issue_valid <= mul0_in_valid;
            mul1_issue_valid <= mul1_in_valid;
        end
    end

    // The valid tokens are the sole visibility guards for this payload. Keep
    // reset and scheduler-valid clock enables off the replicated DSP operands.
    always @(posedge clk) begin
        mul0_issue_a <= mul0_in_a;
        mul0_issue_b <= mul0_in_b;
        mul1_issue_a <= mul1_in_a;
        mul1_issue_b <= mul1_in_b;
    end

    always @* begin
        mul0_in_valid = 1'b0;
        mul0_in_a = 32'sd0;
        mul0_in_b = 32'sd0;
        mul1_in_valid = 1'b0;
        mul1_in_a = 32'sd0;
        mul1_in_b = 32'sd0;

        case (state)
            ST_AREA: begin
                mul0_in_valid = 1'b1;
                mul0_in_a = x20_s32;
                mul0_in_b = y10_s32;
                mul1_in_valid = 1'b1;
                mul1_in_a = y20_s32;
                mul1_in_b = x10_s32;
            end
            ST_EDGE0: begin
                mul0_in_valid = 1'b1;
                mul0_in_a = y1_s32;
                mul0_in_b = x2_s32;
                mul1_in_valid = 1'b1;
                mul1_in_a = x1_s32;
                mul1_in_b = y2_s32;
            end
            ST_EDGE1: begin
                mul0_in_valid = 1'b1;
                mul0_in_a = y2_s32;
                mul0_in_b = x0_s32;
                mul1_in_valid = 1'b1;
                mul1_in_a = x2_s32;
                mul1_in_b = y0_s32;
            end
            ST_EDGE2: begin
                mul0_in_valid = 1'b1;
                mul0_in_a = y0_s32;
                mul0_in_b = x1_s32;
                mul1_in_valid = 1'b1;
                mul1_in_a = x0_s32;
                mul1_in_b = y1_s32;
            end
            ST_Z_MUL_DEN_A: begin
                mul0_in_valid = 1'b1;
                mul0_in_a = dx10_reg;
                mul0_in_b = dy20_reg;
            end
            ST_Z_MUL_DEN_B: begin
                if (mul0_out_valid) begin
                    mul0_in_valid = 1'b1;
                    mul0_in_a = dx20_reg;
                    mul0_in_b = dy10_reg;
                end
            end
            ST_Z_MUL_DX_A: begin
                mul0_in_valid = 1'b0;
            end
            ST_Z_DX_ISSUE_A: begin
                mul0_in_valid = 1'b1;
                mul0_in_a = dz10_reg;
                mul0_in_b = dy20_reg;
            end
            ST_Z_MUL_DX_B: begin
                if (mul0_out_valid) begin
                    mul0_in_valid = 1'b1;
                    mul0_in_a = dz20_reg;
                    mul0_in_b = dy10_reg;
                end
            end
            ST_Z_MUL_DY_A: begin
                mul0_in_valid = 1'b0;
            end
            ST_Z_DY_ISSUE_A: begin
                mul0_in_valid = 1'b1;
                mul0_in_a = dx10_reg;
                mul0_in_b = dz20_reg;
            end
            ST_Z_MUL_DY_B: begin
                if (mul0_out_valid) begin
                    mul0_in_valid = 1'b1;
                    mul0_in_a = dx20_reg;
                    mul0_in_b = dz10_reg;
                end
            end
            ST_Z_C_MUL_X: begin
                mul0_in_valid = 1'b1;
                mul0_in_a = z_dx_reg;
                mul0_in_b = x0_s32;
            end
            ST_Z_C_MUL_Y: begin
                mul0_in_valid = 1'b0;
            end
            ST_Z_C_Y_ISSUE: begin
                mul0_in_valid = 1'b1;
                mul0_in_a = z_dy_reg;
                mul0_in_b = y0_s32;
            end
            default: begin
                mul0_in_valid = 1'b0;
                mul1_in_valid = 1'b0;
            end
        endcase
    end

    function signed [15:0] min3_s16;
        input signed [15:0] a;
        input signed [15:0] b;
        input signed [15:0] c;
        reg signed [15:0] m;
        begin
            m = (a < b) ? a : b;
            min3_s16 = (m < c) ? m : c;
        end
    endfunction

    function signed [15:0] max3_s16;
        input signed [15:0] a;
        input signed [15:0] b;
        input signed [15:0] c;
        reg signed [15:0] m;
        begin
            m = (a > b) ? a : b;
            max3_s16 = (m > c) ? m : c;
        end
    endfunction

    function signed [15:0] subpixel_floor;
        input signed [15:0] value;
        reg signed [31:0] extended;
        begin
            extended = {{16{value[15]}}, value};
            subpixel_floor = extended >>> SCREEN_FRACTION_BITS;
        end
    endfunction

    function signed [15:0] subpixel_ceil;
        input signed [15:0] value;
        reg signed [31:0] extended;
        begin
            extended = {{16{value[15]}}, value};
            subpixel_ceil =
                (extended + ((32'sd1 <<< SCREEN_FRACTION_BITS) - 32'sd1)) >>>
                SCREEN_FRACTION_BITS;
        end
    endfunction

    function [15:0] clamp_screen_x;
        input signed [15:0] value;
        begin
            if (value < 0) begin
                clamp_screen_x = 16'd0;
            end else if (value > $signed(framebuffer_width - 16'd1)) begin
                clamp_screen_x = framebuffer_width - 16'd1;
            end else begin
                clamp_screen_x = value[15:0];
            end
        end
    endfunction

    function [15:0] clamp_screen_y;
        input signed [15:0] value;
        begin
            if (value < 0) begin
                clamp_screen_y = 16'd0;
            end else if (value > $signed(framebuffer_height - 16'd1)) begin
                clamp_screen_y = framebuffer_height - 16'd1;
            end else begin
                clamp_screen_y = value[15:0];
            end
        end
    endfunction

    function signed [31:0] edge_a;
        input signed [15:0] x0;
        input signed [15:0] y0;
        input signed [15:0] x1;
        input signed [15:0] y1;
        reg signed [31:0] delta;
        begin
            delta = $signed({{16{y1[15]}}, y1}) -
                $signed({{16{y0[15]}}, y0});
            edge_a = delta <<< SCREEN_FRACTION_BITS;
        end
    endfunction

    function signed [31:0] edge_b;
        input signed [15:0] x0;
        input signed [15:0] y0;
        input signed [15:0] x1;
        input signed [15:0] y1;
        reg signed [31:0] delta;
        begin
            delta = $signed({{16{x0[15]}}, x0}) -
                $signed({{16{x1[15]}}, x1});
            edge_b = delta <<< SCREEN_FRACTION_BITS;
        end
    endfunction

    function signed [31:0] centered_edge_bias;
        input signed [31:0] step_x;
        input signed [31:0] step_y;
        reg signed [32:0] sum;
        begin
            sum = {step_x[31], step_x} + {step_y[31], step_y};
            centered_edge_bias = sum >>> 1;
        end
    endfunction

    function signed [31:0] clamp_s33_to_s32;
        input signed [32:0] value;
        begin
            if (value[32] == value[31])
                clamp_s33_to_s32 = value[31:0];
            else if (value[32])
                clamp_s33_to_s32 = 32'sh8000_0000;
            else
                clamp_s33_to_s32 = 32'sh7fff_ffff;
        end
    endfunction

    function signed [31:0] signed_div_result;
        input negative;
        input [63:0] quotient;
        begin
            if (!negative) begin
                if (|quotient[63:31]) begin
                    signed_div_result = 32'sh7fff_ffff;
                end else begin
                    signed_div_result = {1'b0, quotient[30:0]};
                end
            end else begin
                if (|quotient[63:31]) begin
                    signed_div_result = 32'sh8000_0000;
                end else begin
                    signed_div_result = -$signed({1'b0, quotient[30:0]});
                end
            end
        end
    endfunction

    // `done` and `visible` are the architectural guards for this result bank.
    // Keep the wide setup payload off reset while retaining the same ST_STORE
    // capture boundary.
    always @(posedge clk) begin
        if (state == ST_STORE) begin
            out_color <= color_reg;
            if (bbox_visible_reg) begin
                out_min_x <= clamp_screen_x(min_x_reg);
                out_min_y <= clamp_screen_y(min_y_reg);
                out_max_x <= clamp_screen_x(max_x_reg);
                out_max_y <= clamp_screen_y(max_y_reg);
                out_a0 <= flip_reg ? -a0_reg : a0_reg;
                out_b0 <= flip_reg ? -b0_reg : b0_reg;
                out_c0 <= flip_reg ? -c0_reg : c0_reg;
                out_a1 <= flip_reg ? -a1_reg : a1_reg;
                out_b1 <= flip_reg ? -b1_reg : b1_reg;
                out_c1 <= flip_reg ? -c1_reg : c1_reg;
                out_a2 <= flip_reg ? -a2_reg : a2_reg;
                out_b2 <= flip_reg ? -b2_reg : b2_reg;
                out_c2 <= flip_reg ? -c2_reg : c2_reg;
                out_z_dx <= z_dx_reg;
                out_z_dy <= z_dy_reg;
                out_z_c <= z_c_reg;
            end else begin
                out_min_x <= 16'd1;
                out_min_y <= 16'd0;
                out_max_x <= 16'd0;
                out_max_y <= 16'd0;
                out_a0 <= 32'sd0;
                out_b0 <= 32'sd0;
                out_c0 <= 32'sd0;
                out_a1 <= 32'sd0;
                out_b1 <= 32'sd0;
                out_c1 <= 32'sd0;
                out_a2 <= 32'sd0;
                out_b2 <= 32'sd0;
                out_c2 <= 32'sd0;
                out_z_dx <= 32'sd0;
                out_z_dy <= 32'sd0;
                out_z_c <= DEPTH_CLEAR;
            end
        end
    end

    // `start` accepted in ST_IDLE is the sole visibility boundary for source
    // geometry. The payload remains stable until setup returns to ST_IDLE.
    always @(posedge clk) begin
        if (state == ST_IDLE && start) begin
            z_setup_mode_reg <= z_setup_mode;
            color_reg <= in_color;
            x0_reg <= in_x0;
            y0_reg <= in_y0;
            z0_reg <= in_z0;
            x1_reg <= in_x1;
            y1_reg <= in_y1;
            z1_reg <= in_z1;
            x2_reg <= in_x2;
            y2_reg <= in_y2;
            z2_reg <= in_z2;
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            state <= ST_IDLE;
            busy <= 1'b0;
            done <= 1'b0;
            visible <= 1'b0;
            min_x01_reg <= 16'sd0;
            min_y01_reg <= 16'sd0;
            max_x01_reg <= 16'sd0;
            max_y01_reg <= 16'sd0;
            min_x_subpixel_reg <= 16'sd0;
            min_y_subpixel_reg <= 16'sd0;
            max_x_subpixel_reg <= 16'sd0;
            max_y_subpixel_reg <= 16'sd0;
            min_x_reg <= 16'sd0;
            min_y_reg <= 16'sd0;
            max_x_reg <= 16'sd0;
            max_y_reg <= 16'sd0;
            bbox_visible_reg <= 1'b0;
            flip_reg <= 1'b0;
            a0_reg <= 32'sd0;
            b0_reg <= 32'sd0;
            c0_reg <= 32'sd0;
            a1_reg <= 32'sd0;
            b1_reg <= 32'sd0;
            c1_reg <= 32'sd0;
            a2_reg <= 32'sd0;
            b2_reg <= 32'sd0;
            c2_reg <= 32'sd0;
            edge_raw_c_reg <= 32'sd0;
            edge_center_bias_reg <= 32'sd0;
            edge_center_sum_reg <= 33'sd0;
            z_dx_reg <= 32'sd0;
            z_dy_reg <= 32'sd0;
            z_c_reg <= DEPTH_CLEAR;
            dx10_reg <= 32'sd0;
            dy10_reg <= 32'sd0;
            dx20_reg <= 32'sd0;
            dy20_reg <= 32'sd0;
            dz10_reg <= 32'sd0;
            dz20_reg <= 32'sd0;
            z_den_reg <= 64'sd0;
            z_dx_num_reg <= 64'sd0;
            z_dy_num_reg <= 64'sd0;
            z_c_acc_reg <= 64'sd0;
            z_c_plane_reg <= 64'sd0;
            z_c_gradient_reg <= 64'sd0;
            z_c_plane_rounded_reg <= 64'sd0;
            z_c_gradient_rounded_reg <= 64'sd0;
            div_abs_num <= 64'd0;
            div_abs_den <= 33'd1;
            div_quot <= 64'd0;
            div_rem <= 34'd0;
            div_count <= 7'd0;
            div_negative <= 1'b0;
            div_target_dy <= 1'b0;
            div_prepare_pending <= 1'b0;
            div_prepare_num_reg <= 64'sd0;
            div_prepare_den_reg <= 64'sd1;
            div_round_low_reg <= 32'd0;
            div_round_carry_reg <= 1'b0;
        end else begin
            done <= 1'b0;

            case (state)
                ST_IDLE: begin
                    busy <= 1'b0;
                    if (start) begin
                        busy <= 1'b1;
                        div_prepare_pending <= 1'b0;
                        if (z_setup_mode) begin
                            z_dx_reg <= 32'sd0;
                            z_dy_reg <= 32'sd0;
                            z_c_reg <= DEPTH_CLEAR;
                        end else begin
                            z_dx_reg <= in_z_dx;
                            z_dy_reg <= in_z_dy;
                            z_c_reg <= in_z_c;
                        end
                        state <= ST_AREA;
                    end
                end

                ST_AREA: begin
                    min_x01_reg <= min_x01_calc;
                    min_y01_reg <= min_y01_calc;
                    max_x01_reg <= max_x01_calc;
                    max_y01_reg <= max_y01_calc;
                    state <= ST_BBOX_REDUCE;
                end

                ST_BBOX_REDUCE: begin
                    min_x_subpixel_reg <= min_x_subpixel_calc;
                    min_y_subpixel_reg <= min_y_subpixel_calc;
                    max_x_subpixel_reg <= max_x_subpixel_calc;
                    max_y_subpixel_reg <= max_y_subpixel_calc;
                    state <= ST_BBOX_ROUND;
                end

                ST_BBOX_ROUND: begin
                    min_x_reg <= min_x_calc;
                    min_y_reg <= min_y_calc;
                    max_x_reg <= max_x_calc;
                    max_y_reg <= max_y_calc;
                    state <= ST_AREA_WAIT;
                end

                ST_AREA_WAIT: begin
                    if (mul0_out_valid && mul1_out_valid) begin
                        bbox_visible_reg <= bbox_bounds_visible_calc &&
                            mul_pair_diff_s32 != 32'sd0;
                        flip_reg <= mul_pair_diff_s32 < 32'sd0;
                        state <= ST_EDGE0;
                    end
                end

                ST_EDGE0: begin
                    state <= ST_EDGE0_WAIT;
                end

                ST_EDGE0_WAIT: begin
                    if (mul0_out_valid && mul1_out_valid) begin
                        a0_reg <= edge_a(x1_reg, y1_reg, x2_reg, y2_reg);
                        b0_reg <= edge_b(x1_reg, y1_reg, x2_reg, y2_reg);
                        edge_raw_c_reg <= mul_pair_diff_s32;
                        state <= ST_EDGE0_CENTER;
                    end
                end

                ST_EDGE0_CENTER: begin
                    edge_center_bias_reg <= centered_edge_bias(a0_reg, b0_reg);
                    state <= ST_EDGE0_CENTER_FINISH;
                end

                ST_EDGE0_CENTER_FINISH: begin
                    edge_center_sum_reg <=
                        {edge_raw_c_reg[31], edge_raw_c_reg} +
                        {edge_center_bias_reg[31], edge_center_bias_reg};
                    state <= ST_EDGE0_CENTER_CLAMP;
                end

                ST_EDGE0_CENTER_CLAMP: begin
                    c0_reg <= clamp_s33_to_s32(edge_center_sum_reg);
                    state <= ST_EDGE1;
                end

                ST_EDGE1: begin
                    state <= ST_EDGE1_WAIT;
                end

                ST_EDGE1_WAIT: begin
                    if (mul0_out_valid && mul1_out_valid) begin
                        a1_reg <= edge_a(x2_reg, y2_reg, x0_reg, y0_reg);
                        b1_reg <= edge_b(x2_reg, y2_reg, x0_reg, y0_reg);
                        edge_raw_c_reg <= mul_pair_diff_s32;
                        state <= ST_EDGE1_CENTER;
                    end
                end

                ST_EDGE1_CENTER: begin
                    edge_center_bias_reg <= centered_edge_bias(a1_reg, b1_reg);
                    state <= ST_EDGE1_CENTER_FINISH;
                end

                ST_EDGE1_CENTER_FINISH: begin
                    edge_center_sum_reg <=
                        {edge_raw_c_reg[31], edge_raw_c_reg} +
                        {edge_center_bias_reg[31], edge_center_bias_reg};
                    state <= ST_EDGE1_CENTER_CLAMP;
                end

                ST_EDGE1_CENTER_CLAMP: begin
                    c1_reg <= clamp_s33_to_s32(edge_center_sum_reg);
                    state <= ST_EDGE2;
                end

                ST_EDGE2: begin
                    state <= ST_EDGE2_WAIT;
                end

                ST_EDGE2_WAIT: begin
                    if (mul0_out_valid && mul1_out_valid) begin
                        a2_reg <= edge_a(x0_reg, y0_reg, x1_reg, y1_reg);
                        b2_reg <= edge_b(x0_reg, y0_reg, x1_reg, y1_reg);
                        edge_raw_c_reg <= mul_pair_diff_s32;
                        state <= ST_EDGE2_CENTER;
                    end
                end

                ST_EDGE2_CENTER: begin
                    edge_center_bias_reg <= centered_edge_bias(a2_reg, b2_reg);
                    state <= ST_EDGE2_CENTER_FINISH;
                end

                ST_EDGE2_CENTER_FINISH: begin
                    edge_center_sum_reg <=
                        {edge_raw_c_reg[31], edge_raw_c_reg} +
                        {edge_center_bias_reg[31], edge_center_bias_reg};
                    state <= ST_EDGE2_CENTER_CLAMP;
                end

                ST_EDGE2_CENTER_CLAMP: begin
                    c2_reg <= clamp_s33_to_s32(edge_center_sum_reg);
                    if (z_setup_mode_reg) begin
                        state <= ST_Z_PREP;
                    end else begin
                        state <= ST_STORE;
                    end
                end

                ST_Z_PREP: begin
                    dx10_reg <=
                        $signed({{16{x1_reg[15]}}, x1_reg}) -
                        $signed({{16{x0_reg[15]}}, x0_reg});
                    dy10_reg <=
                        $signed({{16{y1_reg[15]}}, y1_reg}) -
                        $signed({{16{y0_reg[15]}}, y0_reg});
                    dx20_reg <=
                        $signed({{16{x2_reg[15]}}, x2_reg}) -
                        $signed({{16{x0_reg[15]}}, x0_reg});
                    dy20_reg <=
                        $signed({{16{y2_reg[15]}}, y2_reg}) -
                        $signed({{16{y0_reg[15]}}, y0_reg});
                    dz10_reg <= clamp_s33_to_s32(dz10_wide);
                    dz20_reg <= clamp_s33_to_s32(dz20_wide);
                    state <= ST_Z_MUL_DEN_A;
                end

                ST_Z_MUL_DEN_A: begin
                    state <= ST_Z_MUL_DEN_B;
                end

                ST_Z_MUL_DEN_B: begin
                    if (mul0_out_valid) begin
                        z_den_reg <= $signed(mul0_out_product);
                        state <= ST_Z_MUL_DX_A;
                    end
                end

                ST_Z_MUL_DX_A: begin
                    if (mul0_out_valid) begin
                        state <= ST_Z_DEN_SUB_WAIT;
                    end
                end

                ST_Z_DEN_SUB_WAIT: begin
                    if (wide_sub_valid) begin
                        z_den_reg <= wide_sub_value;
                        state <= ST_Z_DX_ISSUE_A;
                    end
                end

                ST_Z_DX_ISSUE_A: state <= ST_Z_MUL_DX_B;

                ST_Z_MUL_DX_B: begin
                    if (mul0_out_valid) begin
                        z_dx_num_reg <= $signed(mul0_out_product);
                        state <= ST_Z_MUL_DY_A;
                    end
                end

                ST_Z_MUL_DY_A: begin
                    if (mul0_out_valid) begin
                        state <= ST_Z_DX_SUB_WAIT;
                    end
                end

                ST_Z_DX_SUB_WAIT: begin
                    if (wide_sub_valid) begin
                        z_dx_num_reg <= wide_sub_value;
                        state <= ST_Z_DY_ISSUE_A;
                    end
                end

                ST_Z_DY_ISSUE_A: state <= ST_Z_MUL_DY_B;

                ST_Z_MUL_DY_B: begin
                    if (mul0_out_valid) begin
                        z_dy_num_reg <= $signed(mul0_out_product);
                        state <= ST_Z_MUL_DONE;
                    end
                end

                ST_Z_MUL_DONE: begin
                    if (mul0_out_valid) begin
                        state <= ST_Z_DY_SUB_WAIT;
                    end
                end

                ST_Z_DY_SUB_WAIT: begin
                    if (wide_sub_valid) begin
                        z_dy_num_reg <= wide_sub_value;
                        state <= ST_Z_START;
                    end
                end

                ST_Z_START: begin
                    if (div_prepare_pending) begin
                        div_round_low_reg <= div_round_low_sum[31:0];
                        div_round_carry_reg <= div_round_low_sum[32];
                        div_prepare_pending <= 1'b0;
                        state <= ST_Z_DIV_ROUND_HIGH;
                    end else if (!bbox_visible_reg ||
                                 z_den_reg == 64'sd0) begin
                        bbox_visible_reg <= 1'b0;
                        z_dx_reg <= 32'sd0;
                        z_dy_reg <= 32'sd0;
                        z_c_reg <= DEPTH_CLEAR;
                        state <= ST_STORE;
                    end else begin
                        div_prepare_num_reg <=
                            z_dx_num_reg <<< SCREEN_FRACTION_BITS;
                        div_prepare_den_reg <= z_den_reg;
                        div_target_dy <= 1'b0;
                        state <= ST_Z_DIV_ABS_ISSUE;
                    end
                end

                ST_Z_DX_DIV: begin
                    if (div_count != 7'd0) begin
                        div_abs_num <= {div_abs_num[62:0], 1'b0};
                        div_quot <= {div_quot[62:0], div_take};
                        if (div_take) begin
                            div_rem <= div_trial_rem - div_abs_den_ext;
                        end else begin
                            div_rem <= div_trial_rem;
                        end
                        div_count <= div_count - 7'd1;
                    end else begin
                        z_dx_reg <= div_result_s32;
                        div_prepare_num_reg <=
                            z_dy_num_reg <<< SCREEN_FRACTION_BITS;
                        div_prepare_den_reg <= z_den_reg;
                        div_target_dy <= 1'b1;
                        state <= ST_Z_DIV_ABS_ISSUE;
                    end
                end

                ST_Z_DY_DIV: begin
                    if (div_count != 7'd0) begin
                        div_abs_num <= {div_abs_num[62:0], 1'b0};
                        div_quot <= {div_quot[62:0], div_take};
                        if (div_take) begin
                            div_rem <= div_trial_rem - div_abs_den_ext;
                        end else begin
                            div_rem <= div_trial_rem;
                        end
                        div_count <= div_count - 7'd1;
                    end else begin
                        z_dy_reg <= div_result_s32;
                        state <= ST_Z_C_MUL_X;
                    end
                end

                ST_Z_DIV_ABS_ISSUE: begin
                    state <= ST_Z_DIV_ABS_WAIT;
                end

                ST_Z_DIV_ABS_WAIT: begin
                    if (div_abs_pipeline_valid) begin
                        div_abs_num <= div_abs_pipeline_num;
                        div_abs_den <= div_abs_pipeline_den[32:0];
                        div_negative <= div_abs_pipeline_negative;
                        div_prepare_pending <= 1'b1;
                        state <= ST_Z_START;
                    end
                end

                ST_Z_DIV_ROUND_HIGH: begin
                    div_abs_num <=
                        {div_round_high_sum[31:0], div_round_low_reg};
                    div_quot <= 64'd0;
                    div_rem <= 34'd0;
                    div_count <= 7'd64;
                    state <= div_target_dy ? ST_Z_DY_DIV : ST_Z_DX_DIV;
                end

                ST_Z_C_MUL_X: begin
                    z_c_gradient_reg <=
                        $signed({{32{z_dx_reg[31]}}, z_dx_reg}) +
                        $signed({{32{z_dy_reg[31]}}, z_dy_reg});
                    state <= ST_Z_C_MUL_Y;
                end

                ST_Z_C_MUL_Y: begin
                    if (mul0_out_valid) begin
                        state <= ST_Z_C_X_SUB_WAIT;
                    end
                end

                ST_Z_C_X_SUB_WAIT: begin
                    if (wide_sub_valid) begin
                        z_c_acc_reg <= wide_sub_value;
                        state <= ST_Z_C_Y_ISSUE;
                    end
                end

                ST_Z_C_Y_ISSUE: state <= ST_Z_C_MUL_DONE;

                ST_Z_C_MUL_DONE: begin
                    if (mul0_out_valid) begin
                        state <= ST_Z_C_Y_SUB_WAIT;
                    end
                end

                ST_Z_C_Y_SUB_WAIT: begin
                    if (wide_sub_valid) begin
                        z_c_plane_reg <= wide_sub_value;
                        state <= ST_Z_C_ROUND;
                    end
                end

                ST_Z_C_ROUND: begin
                    state <= ST_Z_C_ROUND_WAIT;
                end

                ST_Z_C_ROUND_WAIT: begin
                    if (z_c_plane_round_valid &&
                        z_c_gradient_round_valid) begin
                        z_c_plane_rounded_reg <= z_c_plane_round_value;
                        z_c_gradient_rounded_reg <=
                            z_c_gradient_round_value;
                        state <= ST_Z_C_CLAMP;
                    end
                end

                ST_Z_C_CLAMP: begin
                    state <= ST_Z_C_CLAMP_WAIT;
                end

                ST_Z_C_CLAMP_WAIT: begin
                    if (z_c_add_valid) begin
                        z_c_reg <= z_c_add_value;
                        state <= ST_STORE;
                    end
                end

                ST_STORE: begin
                    done <= 1'b1;
                    busy <= 1'b0;
                    if (bbox_visible_reg) begin
                        visible <= 1'b1;
                    end else begin
                        visible <= 1'b0;
                    end
                    state <= ST_IDLE;
                end

                default: begin
                    busy <= 1'b0;
                    done <= 1'b0;
                    state <= ST_IDLE;
                end
            endcase
        end
    end

endmodule
