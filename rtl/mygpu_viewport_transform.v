`timescale 1ns / 1ps

module mygpu_viewport_transform #(
    parameter integer VARYING_EXTRA_PRECISION = 0
) (
    input wire clk,
    input wire resetn,
    input wire start,
    input wire signed [31:0] clip_x,
    input wire signed [31:0] clip_y,
    input wire signed [31:0] clip_z,
    input wire signed [31:0] clip_w,
    input wire signed [31:0] u_q17_15,
    input wire signed [31:0] v_q17_15,
    input wire signed [31:0] viewport_x,
    input wire signed [31:0] viewport_y,
    input wire signed [31:0] viewport_width,
    input wire signed [31:0] viewport_height,
    input wire signed [31:0] depth_range_near_q16_16,
    input wire signed [31:0] depth_range_far_q16_16,
    output reg busy,
    output reg done,
    output reg error,
    output reg signed [15:0] screen_x,
    output reg signed [15:0] screen_y,
    output reg signed [31:0] screen_z,
    output reg signed [31:0] inv_w,
    output reg signed [31:0] u_over_w,
    output reg signed [31:0] v_over_w,
    output reg uv_saturation_event,
    output reg signed [16:0] inv_w_fraction,
    output reg signed [16:0] u_over_w_fraction,
    output reg signed [16:0] v_over_w_fraction,
    output reg varying_fraction_valid
);

    // Matches mygpu_vertex_transform: screen_x/screen_y are signed Q12.4.
    localparam integer SCREEN_FRACTION_BITS = 4;

    localparam [4:0] ST_IDLE = 5'd0;
    localparam [4:0] ST_DIV_X_START = 5'd1;
    localparam [4:0] ST_DIV_X_WAIT = 5'd2;
    localparam [4:0] ST_DIV_Y_START = 5'd3;
    localparam [4:0] ST_DIV_Y_WAIT = 5'd4;
    localparam [4:0] ST_DIV_Z_START = 5'd5;
    localparam [4:0] ST_DIV_Z_WAIT = 5'd6;
    localparam [4:0] ST_DIV_INV_START = 5'd7;
    localparam [4:0] ST_DIV_INV_WAIT = 5'd8;
    localparam [4:0] ST_MAP_X_START = 5'd9;
    localparam [4:0] ST_MAP_X_WAIT = 5'd10;
    localparam [4:0] ST_MAP_Y_START = 5'd11;
    localparam [4:0] ST_MAP_Y_WAIT = 5'd12;
    localparam [4:0] ST_MAP_Z_START = 5'd13;
    localparam [4:0] ST_MAP_Z_WAIT = 5'd14;
    localparam [4:0] ST_U_START = 5'd15;
    localparam [4:0] ST_U_WAIT = 5'd16;
    localparam [4:0] ST_V_START = 5'd17;
    localparam [4:0] ST_V_WAIT = 5'd18;
    localparam [4:0] ST_U_DIV_START = 5'd19;
    localparam [4:0] ST_U_DIV_WAIT = 5'd20;
    localparam [4:0] ST_U_FRACTION_WAIT = 5'd21;
    localparam [4:0] ST_V_DIV_START = 5'd22;
    localparam [4:0] ST_V_DIV_WAIT = 5'd23;
    localparam [4:0] ST_V_FRACTION_WAIT = 5'd24;

    reg [4:0] state;
    reg signed [31:0] clip_x_q;
    reg signed [31:0] clip_y_q;
    reg signed [31:0] clip_z_q;
    reg signed [31:0] clip_w_q;
    reg signed [31:0] u_q;
    reg signed [31:0] v_q;
    reg signed [31:0] viewport_x_q;
    reg signed [31:0] viewport_y_q;
    reg signed [31:0] viewport_width_q;
    reg signed [31:0] viewport_height_q;
    reg signed [31:0] depth_scale_q;
    reg signed [31:0] depth_bias_q;
    reg signed [31:0] ndc_x;
    reg signed [31:0] ndc_y;
    reg signed [31:0] ndc_z;

    reg divider_start;
    reg signed [31:0] divider_numerator;
    wire divider_done;
    wire divider_error;
    wire divider_saturated;
    wire signed [31:0] divider_quotient;
    wire signed [8:0] divider_fraction;

    mygpu_signed_divider #(
        .EXTRA_PRECISION(VARYING_EXTRA_PRECISION)
    ) perspective_divider (
        .clk(clk), .resetn(resetn), .start(divider_start),
        .numerator_q16_16(divider_numerator),
        .denominator_q16_16(clip_w_q), .busy(),
        .done(divider_done), .error(divider_error),
        .saturated(divider_saturated),
        .quotient_q16_16(divider_quotient),
        .quotient_fraction(divider_fraction)
    );

    reg mul_valid;
    reg signed [31:0] mul_a;
    reg signed [31:0] mul_b;
    wire mul_out_valid;
    wire [63:0] mul_product;
    wire signed [63:0] signed_mul_product = $signed(mul_product);

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(32), .SIGNED_MULTIPLY(1)
    ) viewport_multiplier (
        .clk(clk), .resetn(resetn), .in_valid(mul_valid),
        .in_a(mul_a), .in_b(mul_b), .out_valid(mul_out_valid),
        .out_product(mul_product)
    );

    wire screen_pipe_in_valid = mul_out_valid &&
        (state == ST_MAP_X_WAIT || state == ST_MAP_Y_WAIT);
    wire screen_pipe_out_valid;
    wire signed [15:0] screen_pipe_value;
    mygpu_screen_coord_pipeline screen_pipe (
        .clk(clk), .resetn(resetn), .in_valid(screen_pipe_in_valid),
        .in_product(signed_mul_product),
        .in_viewport(state == ST_MAP_X_WAIT ?
            viewport_x_q : viewport_y_q),
        .out_valid(screen_pipe_out_valid), .out_value(screen_pipe_value)
    );

    wire depth_pipe_in_valid = mul_out_valid && state == ST_MAP_Z_WAIT;
    wire depth_pipe_out_valid;
    wire signed [31:0] depth_pipe_value;
    mygpu_viewport_depth_truncate_pipeline depth_pipe (
        .clk(clk), .resetn(resetn), .in_valid(depth_pipe_in_valid),
        .in_product(signed_mul_product), .in_bias(depth_bias_q),
        .out_valid(depth_pipe_out_valid), .out_value(depth_pipe_value)
    );

    wire uv_pipe_in_valid = mul_out_valid &&
        (state == ST_U_WAIT || state == ST_V_WAIT);
    wire uv_pipe_out_valid;
    wire signed [31:0] uv_pipe_value;
    wire uv_pipe_saturated;
    // Keep the original rounded-reciprocal product in both modes. Optional
    // corrections recover a directly divided Q24 candidate without changing
    // these low words when the triangle's higher-precision setup falls back.
    mygpu_q16_round_saturate_pipeline uv_pipe (
        .clk(clk), .resetn(resetn), .in_valid(uv_pipe_in_valid),
        .in_value(signed_mul_product), .out_valid(uv_pipe_out_valid),
        .out_value(uv_pipe_value), .out_saturated(uv_pipe_saturated)
    );

    wire fraction_candidate_valid;
    wire [63:0] fraction_candidate;
    mygpu_s64_add_pipeline fraction_candidate_pipeline (
        .clk(clk), .resetn(resetn),
        .in_valid(VARYING_EXTRA_PRECISION != 0 && divider_done &&
            !divider_error && !divider_saturated &&
            (state == ST_U_DIV_WAIT || state == ST_V_DIV_WAIT)),
        .in_a($signed({{32{divider_quotient[31]}}, divider_quotient}) <<< 8),
        .in_b({{55{divider_fraction[8]}}, divider_fraction}),
        .out_valid(fraction_candidate_valid), .out_value(fraction_candidate)
    );
    wire signed [31:0] fraction_legacy_value =
        state == ST_U_FRACTION_WAIT ? u_over_w : v_over_w;
    wire fraction_delta_valid;
    wire [63:0] fraction_delta;
    mygpu_s64_sub_pipeline fraction_delta_pipeline (
        .clk(clk), .resetn(resetn), .in_valid(fraction_candidate_valid),
        .in_a(fraction_candidate),
        .in_b($signed({{32{fraction_legacy_value[31]}}, fraction_legacy_value}) <<< 8),
        .out_valid(fraction_delta_valid), .out_value(fraction_delta)
    );
    // For an unsaturated reciprocal the correction magnitude is bounded by
    // abs(source_UV)/512 + 128.5. Do not rely on scene UV bounds: reject an
    // out-of-range exact difference before packing the signed17 extension.
    // The operands and difference fit signed41; these pipelines retain64.
    wire fraction_delta_fits =
        fraction_delta[63:16] == {48{fraction_delta[16]}};

    always @(posedge clk) begin
        if (!resetn) begin
            state <= ST_IDLE;
            clip_x_q <= 32'sd0;
            clip_y_q <= 32'sd0;
            clip_z_q <= 32'sd0;
            clip_w_q <= 32'sd65536;
            u_q <= 32'sd0;
            v_q <= 32'sd0;
            viewport_x_q <= 32'sd0;
            viewport_y_q <= 32'sd0;
            viewport_width_q <= 32'sd0;
            viewport_height_q <= 32'sd0;
            depth_scale_q <= 32'sd32768;
            depth_bias_q <= 32'sd32768;
            ndc_x <= 32'sd0;
            ndc_y <= 32'sd0;
            ndc_z <= 32'sd0;
            divider_start <= 1'b0;
            divider_numerator <= 32'sd0;
            mul_valid <= 1'b0;
            mul_a <= 32'sd0;
            mul_b <= 32'sd0;
            busy <= 1'b0;
            done <= 1'b0;
            error <= 1'b0;
            screen_x <= 16'sd0;
            screen_y <= 16'sd0;
            screen_z <= 32'sd0;
            inv_w <= 32'sd0;
            u_over_w <= 32'sd0;
            v_over_w <= 32'sd0;
            uv_saturation_event <= 1'b0;
            inv_w_fraction <= 17'sd0;
            u_over_w_fraction <= 17'sd0;
            v_over_w_fraction <= 17'sd0;
            varying_fraction_valid <= 1'b0;
        end else begin
            done <= 1'b0;
            divider_start <= 1'b0;
            mul_valid <= 1'b0;
            uv_saturation_event <= 1'b0;
            case (state)
                ST_IDLE: begin
                    busy <= 1'b0;
                    if (start) begin
                        inv_w_fraction <= 17'sd0;
                        u_over_w_fraction <= 17'sd0;
                        v_over_w_fraction <= 17'sd0;
                        varying_fraction_valid <= 1'b0;
                        clip_x_q <= clip_x;
                        clip_y_q <= clip_y;
                        clip_z_q <= clip_z;
                        clip_w_q <= clip_w;
                        u_q <= u_q17_15;
                        v_q <= v_q17_15;
                        viewport_x_q <= viewport_x;
                        viewport_y_q <= viewport_y;
                        viewport_width_q <= viewport_width;
                        viewport_height_q <= viewport_height;
                        depth_scale_q <=
                            ($signed(depth_range_far_q16_16) -
                             $signed(depth_range_near_q16_16)) >>> 1;
                        depth_bias_q <=
                            ($signed(depth_range_far_q16_16) +
                             $signed(depth_range_near_q16_16)) >>> 1;
                        error <= clip_w <= 32'sd0;
                        busy <= clip_w > 32'sd0;
                        if (clip_w <= 32'sd0)
                            done <= 1'b1;
                        else
                            state <= ST_DIV_X_START;
                    end
                end
                ST_DIV_X_START: begin
                    divider_numerator <= clip_x_q;
                    divider_start <= 1'b1;
                    state <= ST_DIV_X_WAIT;
                end
                ST_DIV_X_WAIT: if (divider_done) begin
                    ndc_x <= divider_quotient;
                    if (divider_error) begin
                        error <= 1'b1;
                        busy <= 1'b0;
                        done <= 1'b1;
                        state <= ST_IDLE;
                    end
                    else state <= ST_DIV_Y_START;
                end
                ST_DIV_Y_START: begin
                    divider_numerator <= clip_y_q;
                    divider_start <= 1'b1;
                    state <= ST_DIV_Y_WAIT;
                end
                ST_DIV_Y_WAIT: if (divider_done) begin
                    ndc_y <= divider_quotient;
                    if (divider_error) begin
                        error <= 1'b1;
                        busy <= 1'b0;
                        done <= 1'b1;
                        state <= ST_IDLE;
                    end
                    else state <= ST_DIV_Z_START;
                end
                ST_DIV_Z_START: begin
                    divider_numerator <= clip_z_q;
                    divider_start <= 1'b1;
                    state <= ST_DIV_Z_WAIT;
                end
                ST_DIV_Z_WAIT: if (divider_done) begin
                    ndc_z <= divider_quotient;
                    if (divider_error) begin
                        error <= 1'b1;
                        busy <= 1'b0;
                        done <= 1'b1;
                        state <= ST_IDLE;
                    end
                    else state <= ST_DIV_INV_START;
                end
                ST_DIV_INV_START: begin
                    divider_numerator <= 32'sd65536;
                    divider_start <= 1'b1;
                    state <= ST_DIV_INV_WAIT;
                end
                ST_DIV_INV_WAIT: if (divider_done) begin
                    inv_w <= divider_quotient;
                    inv_w_fraction <= divider_fraction;
                    varying_fraction_valid <=
                        VARYING_EXTRA_PRECISION != 0 &&
                        !divider_error && !divider_saturated;
                    if (divider_error) begin
                        error <= 1'b1;
                        busy <= 1'b0;
                        done <= 1'b1;
                        state <= ST_IDLE;
                    end
                    else state <= ST_MAP_X_START;
                end
                ST_MAP_X_START: begin
                    mul_a <= ndc_x + 32'sd65536;
                    mul_b <= viewport_width_q;
                    mul_valid <= 1'b1;
                    state <= ST_MAP_X_WAIT;
                end
                ST_MAP_X_WAIT: if (screen_pipe_out_valid) begin
                    screen_x <= screen_pipe_value;
                    state <= ST_MAP_Y_START;
                end
                ST_MAP_Y_START: begin
                    mul_a <= 32'sd65536 - ndc_y;
                    mul_b <= viewport_height_q;
                    mul_valid <= 1'b1;
                    state <= ST_MAP_Y_WAIT;
                end
                ST_MAP_Y_WAIT: if (screen_pipe_out_valid) begin
                    screen_y <= screen_pipe_value;
                    state <= ST_MAP_Z_START;
                end
                ST_MAP_Z_START: begin
                    mul_a <= ndc_z;
                    mul_b <= depth_scale_q;
                    mul_valid <= 1'b1;
                    state <= ST_MAP_Z_WAIT;
                end
                ST_MAP_Z_WAIT: if (depth_pipe_out_valid) begin
                    screen_z <= depth_pipe_value;
                    state <= ST_U_START;
                end
                ST_U_START: begin
                    mul_a <= u_q;
                    mul_b <= inv_w;
                    mul_valid <= 1'b1;
                    state <= ST_U_WAIT;
                end
                ST_U_WAIT: if (uv_pipe_out_valid) begin
                    u_over_w <= uv_pipe_value;
                    if (uv_pipe_saturated) begin
                        uv_saturation_event <= 1'b1;
                        varying_fraction_valid <= 1'b0;
                    end
                    state <= VARYING_EXTRA_PRECISION != 0 ?
                        ST_U_DIV_START : ST_V_START;
                end
                ST_U_DIV_START: begin
                    divider_numerator <= u_q;
                    divider_start <= 1'b1;
                    state <= ST_U_DIV_WAIT;
                end
                ST_U_DIV_WAIT: if (divider_done) begin
                    if (divider_error || divider_saturated) begin
                        varying_fraction_valid <= 1'b0;
                        state <= ST_V_START;
                    end else begin
                        state <= ST_U_FRACTION_WAIT;
                    end
                end
                ST_U_FRACTION_WAIT: if (fraction_delta_valid) begin
                    u_over_w_fraction <= fraction_delta_fits ?
                        fraction_delta[16:0] : 17'sd0;
                    if (!fraction_delta_fits)
                        varying_fraction_valid <= 1'b0;
                    state <= ST_V_START;
                end
                ST_V_START: begin
                    mul_a <= v_q;
                    mul_b <= inv_w;
                    mul_valid <= 1'b1;
                    state <= ST_V_WAIT;
                end
                ST_V_WAIT: if (uv_pipe_out_valid) begin
                    v_over_w <= uv_pipe_value;
                    if (uv_pipe_saturated) begin
                        uv_saturation_event <= 1'b1;
                        varying_fraction_valid <= 1'b0;
                    end
                    if (VARYING_EXTRA_PRECISION != 0) begin
                        state <= ST_V_DIV_START;
                    end else begin
                        busy <= 1'b0;
                        done <= 1'b1;
                        state <= ST_IDLE;
                    end
                end
                ST_V_DIV_START: begin
                    divider_numerator <= v_q;
                    divider_start <= 1'b1;
                    state <= ST_V_DIV_WAIT;
                end
                ST_V_DIV_WAIT: if (divider_done) begin
                    if (divider_error || divider_saturated) begin
                        varying_fraction_valid <= 1'b0;
                        busy <= 1'b0;
                        done <= 1'b1;
                        state <= ST_IDLE;
                    end else begin
                        state <= ST_V_FRACTION_WAIT;
                    end
                end
                ST_V_FRACTION_WAIT: if (fraction_delta_valid) begin
                    v_over_w_fraction <= fraction_delta_fits ?
                        fraction_delta[16:0] : 17'sd0;
                    if (!fraction_delta_fits)
                        varying_fraction_valid <= 1'b0;
                    busy <= 1'b0;
                    done <= 1'b1;
                    state <= ST_IDLE;
                end
                default: begin
                    varying_fraction_valid <= 1'b0;
                    error <= 1'b1;
                    busy <= 1'b0;
                    done <= 1'b1;
                    state <= ST_IDLE;
                end
            endcase
        end
    end
endmodule
