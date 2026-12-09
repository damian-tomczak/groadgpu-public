`timescale 1ns / 1ps

module mygpu_varying_setup #(
    parameter integer VARYING_FRACTION_BITS = 8,
    parameter integer SCREEN_FRACTION_BITS = 4,
    parameter integer EXTRA_PRECISION = 0,
    parameter integer INPUT_FRACTIONS = 0,
    parameter integer COLOR_PRECISION = 1
) (
    input wire clk,
    input wire resetn,
    input wire start,
    input wire texture_enable,
    // Optional exact fractional corrections from perspective projection.
    // All nine attributes use this mode together; fallback retains legacy data.
    input wire in_varying_fraction_valid,
    input wire signed [16:0] in_u_over_w0_fraction,
    input wire signed [16:0] in_v_over_w0_fraction,
    input wire signed [16:0] in_inv_w0_fraction,
    input wire signed [16:0] in_u_over_w1_fraction,
    input wire signed [16:0] in_v_over_w1_fraction,
    input wire signed [16:0] in_inv_w1_fraction,
    input wire signed [16:0] in_u_over_w2_fraction,
    input wire signed [16:0] in_v_over_w2_fraction,
    input wire signed [16:0] in_inv_w2_fraction,


    input wire signed [15:0] in_x0,
    input wire signed [15:0] in_y0,
    input wire signed [31:0] in_u_over_w0,
    input wire signed [31:0] in_v_over_w0,
    input wire signed [31:0] in_inv_w0,
    input wire [31:0] in_color0,
    input wire signed [15:0] in_x1,
    input wire signed [15:0] in_y1,
    input wire signed [31:0] in_u_over_w1,
    input wire signed [31:0] in_v_over_w1,
    input wire signed [31:0] in_inv_w1,
    input wire [31:0] in_color1,
    input wire signed [15:0] in_x2,
    input wire signed [15:0] in_y2,
    input wire signed [31:0] in_u_over_w2,
    input wire signed [31:0] in_v_over_w2,
    input wire signed [31:0] in_inv_w2,
    input wire [31:0] in_color2,

    output reg busy,
    output reg done,
    output reg signed [31:0] out_u_dx,
    output reg signed [31:0] out_u_dy,
    output reg signed [31:0] out_u_c,
    output reg signed [31:0] out_v_dx,
    output reg signed [31:0] out_v_dy,
    output reg signed [31:0] out_v_c,
    output reg signed [31:0] out_inv_w_dx,
    output reg signed [31:0] out_inv_w_dy,
    output reg signed [31:0] out_inv_w_c,
    output reg signed [31:0] out_color_a_dx,
    output reg signed [31:0] out_color_a_dy,
    output reg signed [31:0] out_color_a_c,
    output reg signed [31:0] out_color_r_dx,
    output reg signed [31:0] out_color_r_dy,
    output reg signed [31:0] out_color_r_c,
    output reg signed [31:0] out_color_g_dx,
    output reg signed [31:0] out_color_g_dy,
    output reg signed [31:0] out_color_g_c,
    output reg signed [31:0] out_color_b_dx,
    output reg signed [31:0] out_color_b_dy,
    output reg signed [31:0] out_color_b_c,
    output reg saturation_event,
    output reg out_precision_boost,
    // Q8 RGBA planes, with the final +1/2 UNORM rounding bias already in C.
    // Zero retains the original integer color-plane representation.
    output reg out_color_fractional
);

    localparam [3:0] ST_IDLE = 4'd0;
    localparam [3:0] ST_PREP = 4'd1;
    localparam [3:0] ST_DEN_A = 4'd2;
    localparam [3:0] ST_DEN_B = 4'd3;
    localparam [3:0] ST_DEN_WAIT = 4'd4;
    localparam [3:0] ST_WAVE0_START = 4'd5;
    localparam [3:0] ST_WAVE0_WAIT = 4'd6;
    localparam [3:0] ST_WAVE1_START = 4'd7;
    localparam [3:0] ST_WAVE1_WAIT = 4'd8;
    localparam [3:0] ST_DEN_SUB_WAIT = 4'd9;
    localparam [3:0] ST_RANGE_SELECT = 4'd10;
    localparam [3:0] ST_RANGE_ISSUE = 4'd11;
    localparam [3:0] ST_RANGE_WAIT = 4'd12;

    reg [3:0] state;
    reg batch;
    reg worker_start;
    reg [3:0] worker_done_seen;
    reg texture_enable_reg;
    reg wave0_saturated;
    reg precision_boost;
    reg color_fractional;
    reg color_alpha_fits_q8;
    reg signed [16:0] u0_fraction_reg;
    reg signed [31:0] u0_boosted;
    reg signed [16:0] v0_fraction_reg;
    reg signed [31:0] v0_boosted;
    reg signed [16:0] inv_w0_fraction_reg;
    reg signed [31:0] inv_w0_boosted;
    reg signed [16:0] u1_fraction_reg;
    reg signed [31:0] u1_boosted;
    reg signed [16:0] v1_fraction_reg;
    reg signed [31:0] v1_boosted;
    reg signed [16:0] inv_w1_fraction_reg;
    reg signed [31:0] inv_w1_boosted;
    reg signed [16:0] u2_fraction_reg;
    reg signed [31:0] u2_boosted;
    reg signed [16:0] v2_fraction_reg;
    reg signed [31:0] v2_boosted;
    reg signed [16:0] inv_w2_fraction_reg;
    reg signed [31:0] inv_w2_boosted;

    reg [1:0] range_plane;
    reg [1:0] range_corner;
    reg signed [31:0] range_dx;
    reg signed [31:0] range_dy;
    reg signed [31:0] range_c;
    reg signed [31:0] range_x_corner;
    wire range_valid;
    wire signed [31:0] range_value;
    wire range_saturated;

    reg signed [31:0] x0_reg;
    reg signed [31:0] y0_reg;
    reg signed [31:0] x1_reg;
    reg signed [31:0] y1_reg;
    reg signed [31:0] x2_reg;
    reg signed [31:0] y2_reg;
    reg signed [31:0] dx10_reg;
    reg signed [31:0] dy10_reg;
    reg signed [31:0] dx20_reg;
    reg signed [31:0] dy20_reg;
    reg signed [63:0] denominator_reg;

    reg signed [31:0] u0_reg;
    reg signed [31:0] v0_reg;
    reg signed [31:0] inv_w0_reg;
    reg [31:0] color0_reg;
    reg signed [31:0] u1_reg;
    reg signed [31:0] v1_reg;
    reg signed [31:0] inv_w1_reg;
    reg [31:0] color1_reg;
    reg signed [31:0] u2_reg;
    reg signed [31:0] v2_reg;
    reg signed [31:0] inv_w2_reg;
    reg [31:0] color2_reg;

    reg denominator_mul_valid;
    reg signed [31:0] denominator_mul_a;
    reg signed [31:0] denominator_mul_b;
    wire denominator_mul_out_valid;
    wire [63:0] denominator_mul_product;
    wire denominator_sub_valid;
    wire signed [63:0] denominator_sub_value;

    // Scale vertex colors before the ordinary integer plane worker. This
    // preserves fractional gradients and the matching intercept without
    // changing texture-coordinate precision or the worker's rounding rules.
    function [31:0] color_attribute;
        input [7:0] value;
        begin
            color_attribute = color_fractional ?
                {16'd0, value, 8'd0} : {24'd0, value};
        end
    endfunction

    wire [31:0] worker0_attr0 = batch ?
        color_attribute(color0_reg[23:16]) : (precision_boost ? u0_boosted : u0_reg);
    wire [31:0] worker0_attr1 = batch ?
        color_attribute(color1_reg[23:16]) : (precision_boost ? u1_boosted : u1_reg);
    wire [31:0] worker0_attr2 = batch ?
        color_attribute(color2_reg[23:16]) : (precision_boost ? u2_boosted : u2_reg);
    wire [31:0] worker1_attr0 = batch ?
        color_attribute(color0_reg[15:8]) : (precision_boost ? v0_boosted : v0_reg);
    wire [31:0] worker1_attr1 = batch ?
        color_attribute(color1_reg[15:8]) : (precision_boost ? v1_boosted : v1_reg);
    wire [31:0] worker1_attr2 = batch ?
        color_attribute(color2_reg[15:8]) : (precision_boost ? v2_boosted : v2_reg);
    wire [31:0] worker2_attr0 = batch ?
        color_attribute(color0_reg[7:0]) : (precision_boost ? inv_w0_boosted : inv_w0_reg);
    wire [31:0] worker2_attr1 = batch ?
        color_attribute(color1_reg[7:0]) : (precision_boost ? inv_w1_boosted : inv_w1_reg);
    wire [31:0] worker2_attr2 = batch ?
        color_attribute(color2_reg[7:0]) : (precision_boost ? inv_w2_boosted : inv_w2_reg);
    wire [31:0] worker3_attr0 = batch ? 32'd0 :
        color_attribute(color0_reg[31:24]);
    wire [31:0] worker3_attr1 = batch ? 32'd0 :
        color_attribute(color1_reg[31:24]);
    wire [31:0] worker3_attr2 = batch ? 32'd0 :
        color_attribute(color2_reg[31:24]);

    wire worker0_enable = batch || texture_enable_reg;
    wire worker1_enable = batch || texture_enable_reg;
    wire worker2_enable = batch || texture_enable_reg;
    wire worker3_enable = !batch;
    wire [3:0] worker_done;
    wire [3:0] worker_busy;
    wire [3:0] worker_saturated;
    wire signed [31:0] worker0_dx;
    wire signed [31:0] worker0_dy;
    wire signed [31:0] worker0_c;
    wire signed [31:0] worker1_dx;
    wire signed [31:0] worker1_dy;
    wire signed [31:0] worker1_c;
    wire signed [31:0] worker2_dx;
    wire signed [31:0] worker2_dy;
    wire signed [31:0] worker2_c;
    wire signed [31:0] worker3_dx;
    wire signed [31:0] worker3_dy;
    wire signed [31:0] worker3_c;
    wire [3:0] worker_complete = worker_done_seen | worker_done;

    wire [3:0] worker_color_fits_q8;
    wire color_candidate_fits = color_alpha_fits_q8 && (&worker_color_fits_q8[2:0]);

    function fits_extra_precision;
        input signed [31:0] value;
        begin
            // A vertex with a larger magnitude would already exceed signed
            // 32 bits after the Q8 worker and the additional common Q8 scale.
            // Reject it before launching a candidate (notably HUD 1/W=1.0).
            fits_extra_precision = value[31:15] == {17{value[15]}};
        end
    endfunction

    // Common exact scaling cancels in U/W divided by 1/W. Keep all transport
    // words 32 bits, and accept the candidate only after checking the worker
    // arithmetic and the complete raster domain, including the quad +1 edge.
    // A linear plane reaches its extrema at a rectangle's four corners.
    wire signed [63:0] range_add_a = range_corner == 2'd1 ?
        {{32{range_x_corner[31]}}, range_x_corner} :
        {{32{range_c[31]}}, range_c};
    wire signed [63:0] range_add_b = range_corner == 2'd0 ?
        ($signed({{32{range_dx[31]}}, range_dx}) <<< 11) :
        ($signed({{32{range_dy[31]}}, range_dy}) <<< 10);

    mygpu_s64_add_saturate_s32_pipeline precision_range_add (
        .clk(clk), .resetn(resetn),
        .in_valid(state == ST_RANGE_ISSUE),
        .in_a(range_add_a), .in_b(range_add_b),
        .out_valid(range_valid), .out_value(range_value),
        .out_saturated(range_saturated)
    );

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32),
        .B_WIDTH(32),
        .SIGNED_MULTIPLY(1)
    ) denominator_multiply (
        .clk(clk),
        .resetn(resetn),
        .in_valid(denominator_mul_valid),
        .in_a(denominator_mul_a),
        .in_b(denominator_mul_b),
        .out_valid(denominator_mul_out_valid),
        .out_product(denominator_mul_product)
    );

    mygpu_s64_sub_pipeline denominator_subtract (
        .clk(clk), .resetn(resetn),
        .in_valid(state == ST_DEN_WAIT && denominator_mul_out_valid),
        .in_a(denominator_reg),
        .in_b($signed(denominator_mul_product)),
        .out_valid(denominator_sub_valid),
        .out_value(denominator_sub_value)
    );

    mygpu_attribute_plane_worker #(
        .FRACTION_BITS(VARYING_FRACTION_BITS),
        .SCREEN_FRACTION_BITS(SCREEN_FRACTION_BITS)
    ) worker0 (
        .clk(clk), .resetn(resetn), .start(worker_start),
        .enable(worker0_enable),
        .fractional_enable(!batch && texture_enable_reg),
        .x0(x0_reg), .y0(y0_reg),
        .dx10(dx10_reg), .dy10(dy10_reg),
        .dx20(dx20_reg), .dy20(dy20_reg),
        .denominator(denominator_reg),
        .attr0(worker0_attr0), .attr1(worker0_attr1),
        .attr2(worker0_attr2), .busy(worker_busy[0]),
        .done(worker_done[0]), .out_dx(worker0_dx),
        .out_dy(worker0_dy), .out_c(worker0_c),
        .saturated(worker_saturated[0]), .color_fits_q8(worker_color_fits_q8[0])
    );

    mygpu_attribute_plane_worker #(
        .FRACTION_BITS(VARYING_FRACTION_BITS),
        .SCREEN_FRACTION_BITS(SCREEN_FRACTION_BITS)
    ) worker1 (
        .clk(clk), .resetn(resetn), .start(worker_start),
        .enable(worker1_enable),
        .fractional_enable(!batch && texture_enable_reg),
        .x0(x0_reg), .y0(y0_reg),
        .dx10(dx10_reg), .dy10(dy10_reg),
        .dx20(dx20_reg), .dy20(dy20_reg),
        .denominator(denominator_reg),
        .attr0(worker1_attr0), .attr1(worker1_attr1),
        .attr2(worker1_attr2), .busy(worker_busy[1]),
        .done(worker_done[1]), .out_dx(worker1_dx),
        .out_dy(worker1_dy), .out_c(worker1_c),
        .saturated(worker_saturated[1]), .color_fits_q8(worker_color_fits_q8[1])
    );

    mygpu_attribute_plane_worker #(
        .FRACTION_BITS(VARYING_FRACTION_BITS),
        .SCREEN_FRACTION_BITS(SCREEN_FRACTION_BITS)
    ) worker2 (
        .clk(clk), .resetn(resetn), .start(worker_start),
        .enable(worker2_enable),
        .fractional_enable(!batch && texture_enable_reg),
        .x0(x0_reg), .y0(y0_reg),
        .dx10(dx10_reg), .dy10(dy10_reg),
        .dx20(dx20_reg), .dy20(dy20_reg),
        .denominator(denominator_reg),
        .attr0(worker2_attr0), .attr1(worker2_attr1),
        .attr2(worker2_attr2), .busy(worker_busy[2]),
        .done(worker_done[2]), .out_dx(worker2_dx),
        .out_dy(worker2_dy), .out_c(worker2_c),
        .saturated(worker_saturated[2]), .color_fits_q8(worker_color_fits_q8[2])
    );

    mygpu_attribute_plane_worker #(
        .FRACTION_BITS(VARYING_FRACTION_BITS),
        .SCREEN_FRACTION_BITS(SCREEN_FRACTION_BITS)
    ) worker3 (
        .clk(clk), .resetn(resetn), .start(worker_start),
        .enable(worker3_enable),
        .fractional_enable(1'b0),
        .x0(x0_reg), .y0(y0_reg),
        .dx10(dx10_reg), .dy10(dy10_reg),
        .dx20(dx20_reg), .dy20(dy20_reg),
        .denominator(denominator_reg),
        .attr0(worker3_attr0), .attr1(worker3_attr1),
        .attr2(worker3_attr2), .busy(worker_busy[3]),
        .done(worker_done[3]), .out_dx(worker3_dx),
        .out_dy(worker3_dy), .out_c(worker3_c),
        .saturated(worker_saturated[3]), .color_fits_q8(worker_color_fits_q8[3])
    );

    always @* begin
        denominator_mul_valid = 1'b0;
        denominator_mul_a = 32'sd0;
        denominator_mul_b = 32'sd0;
        case (state)
            ST_DEN_A: begin
                denominator_mul_valid = 1'b1;
                denominator_mul_a = dx10_reg;
                denominator_mul_b = dy20_reg;
            end
            ST_DEN_B: begin
                if (denominator_mul_out_valid) begin
                    denominator_mul_valid = 1'b1;
                    denominator_mul_a = dx20_reg;
                    denominator_mul_b = dy10_reg;
                end
            end
            default: begin
                denominator_mul_valid = 1'b0;
            end
        endcase
    end

    always @(posedge clk) begin
        if (!resetn) begin
            state <= ST_IDLE;
            batch <= 1'b0;
            worker_start <= 1'b0;
            worker_done_seen <= 4'd0;
            texture_enable_reg <= 1'b0;
            wave0_saturated <= 1'b0;
            precision_boost <= 1'b0;
            out_precision_boost <= 1'b0;
            color_fractional <= 1'b0;
            color_alpha_fits_q8 <= 1'b1;
            out_color_fractional <= 1'b0;
            range_plane <= 2'd0;
            range_corner <= 2'd0;
            saturation_event <= 1'b0;
            x0_reg <= 32'sd0;
            y0_reg <= 32'sd0;
            x1_reg <= 32'sd0;
            y1_reg <= 32'sd0;
            x2_reg <= 32'sd0;
            y2_reg <= 32'sd0;
            dx10_reg <= 32'sd0;
            dy10_reg <= 32'sd0;
            dx20_reg <= 32'sd0;
            dy20_reg <= 32'sd0;
            denominator_reg <= 64'sd0;
            u0_reg <= 32'sd0;
            v0_reg <= 32'sd0;
            inv_w0_reg <= 32'sd0;
            color0_reg <= 32'd0;
            u1_reg <= 32'sd0;
            v1_reg <= 32'sd0;
            inv_w1_reg <= 32'sd0;
            color1_reg <= 32'd0;
            u2_reg <= 32'sd0;
            v2_reg <= 32'sd0;
            inv_w2_reg <= 32'sd0;
            color2_reg <= 32'd0;
            busy <= 1'b0;
            done <= 1'b0;
            out_u_dx <= 32'sd0;
            out_u_dy <= 32'sd0;
            out_u_c <= 32'sd0;
            out_v_dx <= 32'sd0;
            out_v_dy <= 32'sd0;
            out_v_c <= 32'sd0;
            out_inv_w_dx <= 32'sd0;
            out_inv_w_dy <= 32'sd0;
            out_inv_w_c <= 32'sd0;
            out_color_a_dx <= 32'sd0;
            out_color_a_dy <= 32'sd0;
            out_color_a_c <= 32'sd0;
            out_color_r_dx <= 32'sd0;
            out_color_r_dy <= 32'sd0;
            out_color_r_c <= 32'sd0;
            out_color_g_dx <= 32'sd0;
            out_color_g_dy <= 32'sd0;
            out_color_g_c <= 32'sd0;
            out_color_b_dx <= 32'sd0;
            out_color_b_dy <= 32'sd0;
            out_color_b_c <= 32'sd0;
        end else begin
            done <= 1'b0;
            worker_start <= 1'b0;
            saturation_event <= 1'b0;
            case (state)
                ST_IDLE: begin
                    busy <= 1'b0;
                    if (start) begin
                        x0_reg <= {{16{in_x0[15]}}, in_x0};
                        y0_reg <= {{16{in_y0[15]}}, in_y0};
                        x1_reg <= {{16{in_x1[15]}}, in_x1};
                        y1_reg <= {{16{in_y1[15]}}, in_y1};
                        x2_reg <= {{16{in_x2[15]}}, in_x2};
                        y2_reg <= {{16{in_y2[15]}}, in_y2};
                        u0_reg <= in_u_over_w0;
                        u0_fraction_reg <= INPUT_FRACTIONS && in_varying_fraction_valid ?
                            in_u_over_w0_fraction : 17'sd0;
                        v0_reg <= in_v_over_w0;
                        v0_fraction_reg <= INPUT_FRACTIONS && in_varying_fraction_valid ?
                            in_v_over_w0_fraction : 17'sd0;
                        inv_w0_reg <= in_inv_w0;
                        inv_w0_fraction_reg <= INPUT_FRACTIONS && in_varying_fraction_valid ?
                            in_inv_w0_fraction : 17'sd0;
                        color0_reg <= in_color0;
                        u1_reg <= in_u_over_w1;
                        u1_fraction_reg <= INPUT_FRACTIONS && in_varying_fraction_valid ?
                            in_u_over_w1_fraction : 17'sd0;
                        v1_reg <= in_v_over_w1;
                        v1_fraction_reg <= INPUT_FRACTIONS && in_varying_fraction_valid ?
                            in_v_over_w1_fraction : 17'sd0;
                        inv_w1_reg <= in_inv_w1;
                        inv_w1_fraction_reg <= INPUT_FRACTIONS && in_varying_fraction_valid ?
                            in_inv_w1_fraction : 17'sd0;
                        color1_reg <= in_color1;
                        u2_reg <= in_u_over_w2;
                        u2_fraction_reg <= INPUT_FRACTIONS && in_varying_fraction_valid ?
                            in_u_over_w2_fraction : 17'sd0;
                        v2_reg <= in_v_over_w2;
                        v2_fraction_reg <= INPUT_FRACTIONS && in_varying_fraction_valid ?
                            in_v_over_w2_fraction : 17'sd0;
                        inv_w2_reg <= in_inv_w2;
                        inv_w2_fraction_reg <= INPUT_FRACTIONS && in_varying_fraction_valid ?
                            in_inv_w2_fraction : 17'sd0;
                        color2_reg <= in_color2;
                        texture_enable_reg <= texture_enable;
                        wave0_saturated <= 1'b0;
                        color_fractional <= COLOR_PRECISION != 0;
                        color_alpha_fits_q8 <= 1'b1;
                        busy <= 1'b1;
                        state <= ST_PREP;
                    end
                end

                ST_PREP: begin
                    // The guard below restricts legacy inputs to signed16.
                    // Thus shifting by 8 and adding a signed17 delta fits
                    // signed25, without shortening the existing signed32 range.
                    u0_boosted <= (u0_reg <<< 8) +
                        {{15{u0_fraction_reg[16]}}, u0_fraction_reg};
                    v0_boosted <= (v0_reg <<< 8) +
                        {{15{v0_fraction_reg[16]}}, v0_fraction_reg};
                    inv_w0_boosted <= (inv_w0_reg <<< 8) +
                        {{15{inv_w0_fraction_reg[16]}}, inv_w0_fraction_reg};
                    u1_boosted <= (u1_reg <<< 8) +
                        {{15{u1_fraction_reg[16]}}, u1_fraction_reg};
                    v1_boosted <= (v1_reg <<< 8) +
                        {{15{v1_fraction_reg[16]}}, v1_fraction_reg};
                    inv_w1_boosted <= (inv_w1_reg <<< 8) +
                        {{15{inv_w1_fraction_reg[16]}}, inv_w1_fraction_reg};
                    u2_boosted <= (u2_reg <<< 8) +
                        {{15{u2_fraction_reg[16]}}, u2_fraction_reg};
                    v2_boosted <= (v2_reg <<< 8) +
                        {{15{v2_fraction_reg[16]}}, v2_fraction_reg};
                    inv_w2_boosted <= (inv_w2_reg <<< 8) +
                        {{15{inv_w2_fraction_reg[16]}}, inv_w2_fraction_reg};
                    precision_boost <= EXTRA_PRECISION != 0 &&
                        texture_enable_reg &&
                        fits_extra_precision(u0_reg) &&
                        fits_extra_precision(v0_reg) &&
                        fits_extra_precision(inv_w0_reg) &&
                        fits_extra_precision(u1_reg) &&
                        fits_extra_precision(v1_reg) &&
                        fits_extra_precision(inv_w1_reg) &&
                        fits_extra_precision(u2_reg) &&
                        fits_extra_precision(v2_reg) &&
                        fits_extra_precision(inv_w2_reg);
                    dx10_reg <= x1_reg - x0_reg;
                    dy10_reg <= y1_reg - y0_reg;
                    dx20_reg <= x2_reg - x0_reg;
                    dy20_reg <= y2_reg - y0_reg;
                    state <= ST_DEN_A;
                end

                ST_DEN_A: begin
                    state <= ST_DEN_B;
                end

                ST_DEN_B: begin
                    if (denominator_mul_out_valid) begin
                        denominator_reg <= $signed(denominator_mul_product);
                        state <= ST_DEN_WAIT;
                    end
                end

                ST_DEN_WAIT: begin
                    if (denominator_mul_out_valid) begin
                        state <= ST_DEN_SUB_WAIT;
                    end
                end

                ST_DEN_SUB_WAIT: begin
                    if (denominator_sub_valid) begin
                        denominator_reg <= denominator_sub_value;
                        state <= ST_WAVE0_START;
                    end
                end

                ST_WAVE0_START: begin
                    batch <= 1'b0;
                    worker_done_seen <= 4'd0;
                    worker_start <= 1'b1;
                    state <= ST_WAVE0_WAIT;
                end

                ST_WAVE0_WAIT: begin
                    worker_done_seen <= worker_complete;
                    if (&worker_complete) begin
                        wave0_saturated <= |worker_saturated;
                        out_u_dx <= worker0_dx;
                        out_u_dy <= worker0_dy;
                        out_u_c <= worker0_c;
                        out_v_dx <= worker1_dx;
                        out_v_dy <= worker1_dy;
                        out_v_c <= worker1_c;
                        out_inv_w_dx <= worker2_dx;
                        out_inv_w_dy <= worker2_dy;
                        out_inv_w_c <= worker2_c;
                        out_color_a_dx <= worker3_dx;
                        out_color_a_dy <= worker3_dy;
                        out_color_a_c <= worker3_c;
                        color_alpha_fits_q8 <= worker_color_fits_q8[3];
                        if (precision_boost && |worker_saturated[2:0]) begin
                            // Discard a rejected candidate's diagnostic event.
                            // The original inputs remain intact for an exact
                            // legacy retry, including its saturation policy.
                            precision_boost <= 1'b0;
                            state <= ST_WAVE0_START;
                        end else if (precision_boost) begin
                            range_plane <= 2'd0;
                            state <= ST_RANGE_SELECT;
                        end else begin
                            state <= ST_WAVE1_START;
                        end
                    end
                end

                ST_RANGE_SELECT: begin
                    case (range_plane)
                        2'd0: begin
                            range_dx <= out_u_dx;
                            range_dy <= out_u_dy;
                            range_c <= out_u_c;
                        end
                        2'd1: begin
                            range_dx <= out_v_dx;
                            range_dy <= out_v_dy;
                            range_c <= out_v_c;
                        end
                        default: begin
                            range_dx <= out_inv_w_dx;
                            range_dy <= out_inv_w_dy;
                            range_c <= out_inv_w_c;
                        end
                    endcase
                    range_corner <= 2'd0;
                    state <= ST_RANGE_ISSUE;
                end

                ST_RANGE_ISSUE: state <= ST_RANGE_WAIT;

                ST_RANGE_WAIT: begin
                    if (range_valid) begin
                        if (range_saturated) begin
                            precision_boost <= 1'b0;
                            state <= ST_WAVE0_START;
                        end else if (range_corner == 2'd2) begin
                            if (range_plane == 2'd2)
                                state <= ST_WAVE1_START;
                            else begin
                                range_plane <= range_plane + 2'd1;
                                state <= ST_RANGE_SELECT;
                            end
                        end else begin
                            if (range_corner == 2'd0)
                                range_x_corner <= range_value;
                            range_corner <= range_corner + 2'd1;
                            state <= ST_RANGE_ISSUE;
                        end
                    end
                end

                ST_WAVE1_START: begin
                    batch <= 1'b1;
                    worker_done_seen <= 4'd0;
                    worker_start <= 1'b1;
                    state <= ST_WAVE1_WAIT;
                end

                ST_WAVE1_WAIT: begin
                    worker_done_seen <= worker_complete;
                    if (&worker_complete) begin
                        if (color_fractional && !color_candidate_fits) begin
                            // Recompute *all* RGBA planes with the original
                            // inputs and integer rounding. Shifting a rejected
                            // Q8 result would not re-anchor C to its newly
                            // rounded gradients. No candidate coefficients or
                            // saturation diagnostics escape with done=1.
                            color_fractional <= 1'b0;
                            state <= ST_WAVE0_START;
                        end else begin
                            saturation_event <=
                                wave0_saturated || (|worker_saturated);
                            out_precision_boost <= precision_boost;
                            out_color_fractional <= color_fractional;
                            if (color_fractional)
                                out_color_a_c <= out_color_a_c + 32'sd128;
                            out_color_r_dx <= worker0_dx;
                            out_color_r_dy <= worker0_dy;
                            out_color_r_c <= worker0_c +
                                (color_fractional ? 32'sd128 : 32'sd0);
                            out_color_g_dx <= worker1_dx;
                            out_color_g_dy <= worker1_dy;
                            out_color_g_c <= worker1_c +
                                (color_fractional ? 32'sd128 : 32'sd0);
                            out_color_b_dx <= worker2_dx;
                            out_color_b_dy <= worker2_dy;
                            out_color_b_c <= worker2_c +
                                (color_fractional ? 32'sd128 : 32'sd0);
                            busy <= 1'b0;
                            done <= 1'b1;
                            state <= ST_IDLE;
                        end
                    end
                end

                default: begin
                    busy <= 1'b0;
                    state <= ST_IDLE;
                end
            endcase
        end
    end

endmodule
