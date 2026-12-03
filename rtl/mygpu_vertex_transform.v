`timescale 1ns / 1ps

module mygpu_vertex_transform (
    input wire clk,
    input wire resetn,
    input wire start,
    input wire signed [31:0] x_q16_16,
    input wire signed [31:0] y_q16_16,
    input wire signed [31:0] z_q16_16,
    input wire signed [31:0] u_q17_15,
    input wire signed [31:0] v_q17_15,
    input wire [511:0] mvp_q16_16,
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
    output reg [5:0] clip_outcode,
    output reg signed [31:0] clip_x_out,
    output reg signed [31:0] clip_y_out,
    output reg signed [31:0] clip_z_out,
    output reg signed [31:0] clip_w_out,
    output reg signed [31:0] inv_w,
    output reg signed [31:0] u_over_w,
    output reg signed [31:0] v_over_w,
    output reg clip_coord_saturation_event,
    output reg uv_saturation_event
);

    reg request_valid;
    reg signed [31:0] request_x;
    reg signed [31:0] request_y;
    reg signed [31:0] request_z;
    reg signed [31:0] request_u;
    reg signed [31:0] request_v;
    reg [511:0] request_mvp;
    reg signed [31:0] request_viewport_x;
    reg signed [31:0] request_viewport_y;
    reg signed [31:0] request_viewport_width;
    reg signed [31:0] request_viewport_height;
    reg signed [31:0] request_depth_near;
    reg signed [31:0] request_depth_far;

    wire stream_in_ready;
    wire stream_out_valid;
    wire signed [15:0] stream_screen_x;
    wire signed [15:0] stream_screen_y;
    wire signed [31:0] stream_screen_z;
    wire [5:0] stream_clip_outcode;
    wire signed [31:0] stream_clip_x;
    wire signed [31:0] stream_clip_y;
    wire signed [31:0] stream_clip_z;
    wire signed [31:0] stream_clip_w;
    wire signed [31:0] stream_inv_w;
    wire signed [31:0] stream_u_over_w;
    wire signed [31:0] stream_v_over_w;
    wire stream_error;
    wire stream_clip_saturation;
    wire stream_uv_saturation;

    mygpu_vertex_transform_compact_stream stream (
        .clk(clk),
        .resetn(resetn),
        .in_valid(request_valid),
        .in_ready(stream_in_ready),
        .in_tag(32'd0),
        .in_x_q16_16(request_x),
        .in_y_q16_16(request_y),
        .in_z_q16_16(request_z),
        .in_u_q17_15(request_u),
        .in_v_q17_15(request_v),
        .in_color(32'd0),
        .in_flags(32'd0),
        .in_mvp_q16_16(request_mvp),
        .in_viewport_x(request_viewport_x),
        .in_viewport_y(request_viewport_y),
        .in_viewport_width(request_viewport_width),
        .in_viewport_height(request_viewport_height),
        .in_depth_range_near_q16_16(request_depth_near),
        .in_depth_range_far_q16_16(request_depth_far),
        .out_valid(stream_out_valid),
        .out_ready(1'b1),
        .out_tag(),
        .out_color(),
        .out_flags(),
        .out_source_u(),
        .out_source_v(),
        .out_screen_x(stream_screen_x),
        .out_screen_y(stream_screen_y),
        .out_screen_z(stream_screen_z),
        .out_clip_outcode(stream_clip_outcode),
        .out_clip_x(stream_clip_x),
        .out_clip_y(stream_clip_y),
        .out_clip_z(stream_clip_z),
        .out_clip_w(stream_clip_w),
        .out_inv_w(stream_inv_w),
        .out_u_over_w(stream_u_over_w),
        .out_v_over_w(stream_v_over_w),
        .out_error(stream_error),
        .out_clip_coord_saturation_event(stream_clip_saturation),
        .out_uv_saturation_event(stream_uv_saturation)
    );

    always @(posedge clk) begin
        if (!resetn) begin
            request_valid <= 1'b0;
            request_x <= 32'sd0;
            request_y <= 32'sd0;
            request_z <= 32'sd0;
            request_u <= 32'sd0;
            request_v <= 32'sd0;
            request_mvp <= 512'd0;
            request_viewport_x <= 32'sd0;
            request_viewport_y <= 32'sd0;
            request_viewport_width <= 32'sd0;
            request_viewport_height <= 32'sd0;
            request_depth_near <= 32'sd0;
            request_depth_far <= 32'sd65536;
            busy <= 1'b0;
            done <= 1'b0;
            error <= 1'b0;
            screen_x <= 16'sd0;
            screen_y <= 16'sd0;
            screen_z <= 32'sd0;
            clip_outcode <= 6'd0;
            clip_x_out <= 32'sd0;
            clip_y_out <= 32'sd0;
            clip_z_out <= 32'sd0;
            clip_w_out <= 32'sd0;
            inv_w <= 32'sd0;
            u_over_w <= 32'sd0;
            v_over_w <= 32'sd0;
            clip_coord_saturation_event <= 1'b0;
            uv_saturation_event <= 1'b0;
        end else begin
            done <= 1'b0;
            clip_coord_saturation_event <= 1'b0;
            uv_saturation_event <= 1'b0;

            if (start && !busy) begin
                request_valid <= 1'b1;
                request_x <= x_q16_16;
                request_y <= y_q16_16;
                request_z <= z_q16_16;
                request_u <= u_q17_15;
                request_v <= v_q17_15;
                request_mvp <= mvp_q16_16;
                request_viewport_x <= viewport_x;
                request_viewport_y <= viewport_y;
                request_viewport_width <= viewport_width;
                request_viewport_height <= viewport_height;
                request_depth_near <= depth_range_near_q16_16;
                request_depth_far <= depth_range_far_q16_16;
                busy <= 1'b1;
                error <= 1'b0;
            end

            if (request_valid && stream_in_ready)
                request_valid <= 1'b0;

            if (stream_out_valid) begin
                screen_x <= stream_screen_x;
                screen_y <= stream_screen_y;
                screen_z <= stream_screen_z;
                clip_outcode <= stream_clip_outcode;
                clip_x_out <= stream_clip_x;
                clip_y_out <= stream_clip_y;
                clip_z_out <= stream_clip_z;
                clip_w_out <= stream_clip_w;
                inv_w <= stream_inv_w;
                u_over_w <= stream_u_over_w;
                v_over_w <= stream_v_over_w;
                error <= stream_error;
                clip_coord_saturation_event <= stream_clip_saturation;
                uv_saturation_event <= stream_uv_saturation;
                busy <= 1'b0;
                done <= 1'b1;
            end
        end
    end

endmodule
