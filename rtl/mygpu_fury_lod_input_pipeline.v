`timescale 1ns / 1ps

// Fixed-throughput frontend for Fury-profile LOD derivatives.  Each boundary
// accepts one quad per clock; latency is traded for a short TMU critical path.
module mygpu_fury_lod_input_pipeline (
    input wire clk,
    input wire resetn,
    input wire flush,

    input wire in_valid,
    input wire [3:0] in_mask,
    input wire signed [31:0] in_u0,
    input wire signed [31:0] in_v0,
    input wire signed [31:0] in_u1,
    input wire signed [31:0] in_v1,
    input wire signed [31:0] in_u2,
    input wire signed [31:0] in_v2,
    input wire signed [31:0] in_u3,
    input wire signed [31:0] in_v3,
    input wire [3:0] in_width_log2,
    input wire [3:0] in_height_log2,

    output reg out_valid,
    output reg [15:0] out_scaled_u_x,
    output reg [15:0] out_scaled_v_x,
    output reg [15:0] out_scaled_u_y,
    output reg [15:0] out_scaled_v_y
);

    reg select_valid;
    reg signed [31:0] select_u_x_a;
    reg signed [31:0] select_u_x_b;
    reg signed [31:0] select_v_x_a;
    reg signed [31:0] select_v_x_b;
    reg signed [31:0] select_u_y_a;
    reg signed [31:0] select_u_y_b;
    reg signed [31:0] select_v_y_a;
    reg signed [31:0] select_v_y_b;
    reg [3:0] select_width_log2;
    reg [3:0] select_height_log2;

    wire delta_valid_u_x;
    wire delta_valid_v_x;
    wire delta_valid_u_y;
    wire delta_valid_v_y;
    wire delta_valid = delta_valid_u_x && delta_valid_v_x &&
        delta_valid_u_y && delta_valid_v_y;
    wire [31:0] delta_u_x;
    wire [31:0] delta_v_x;
    wire [31:0] delta_u_y;
    wire [31:0] delta_v_y;
    reg [3:0] delta_dimension_width_pipe0;
    reg [3:0] delta_dimension_height_pipe0;
    reg [3:0] delta_width_log2;
    reg [3:0] delta_height_log2;

    reg scale_low_valid;
    reg [47:0] scale_low_u_x;
    reg [47:0] scale_low_v_x;
    reg [47:0] scale_low_u_y;
    reg [47:0] scale_low_v_y;
    reg [1:0] scale_low_width_high;
    reg [1:0] scale_low_height_high;

    reg scale_valid;
    reg [47:0] scale_u_x;
    reg [47:0] scale_v_x;
    reg [47:0] scale_u_y;
    reg [47:0] scale_v_y;

    reg clamp_valid;
    reg [15:0] clamp_u_x;
    reg [15:0] clamp_v_x;
    reg [15:0] clamp_u_y;
    reg [15:0] clamp_v_y;
    reg clamp_u_x_overflow;
    reg clamp_v_x_overflow;
    reg clamp_u_y_overflow;
    reg clamp_v_y_overflow;

    wire use_bottom_row = in_mask[2] && in_mask[3];
    wire use_right_column = in_mask[1] && in_mask[3];

    always @(posedge clk) begin
        if (!resetn || flush) begin
            select_valid <= 1'b0;
            scale_low_valid <= 1'b0;
            scale_valid <= 1'b0;
            clamp_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            select_valid <= in_valid;
            scale_low_valid <= delta_valid;
            scale_valid <= scale_low_valid;
            clamp_valid <= scale_valid;
            out_valid <= clamp_valid;
        end
    end

    // Stage 0: isolate the wide request FIFO and select derivative endpoints.
    always @(posedge clk) begin
        if (in_valid) begin
            select_u_x_a <= use_bottom_row ? in_u3 : in_u1;
            select_u_x_b <= use_bottom_row ? in_u2 : in_u0;
            select_v_x_a <= use_bottom_row ? in_v3 : in_v1;
            select_v_x_b <= use_bottom_row ? in_v2 : in_v0;
            select_u_y_a <= use_right_column ? in_u3 : in_u2;
            select_u_y_b <= use_right_column ? in_u1 : in_u0;
            select_v_y_a <= use_right_column ? in_v3 : in_v2;
            select_v_y_b <= use_right_column ? in_v1 : in_v0;
            select_width_log2 <= in_width_log2;
            select_height_log2 <= in_height_log2;
        end
    end

    // Match the two-cycle absolute-difference lanes without adding a wide
    // clock-enable cone to their dimension metadata.
    always @(posedge clk) begin
        delta_dimension_width_pipe0 <= select_width_log2;
        delta_dimension_height_pipe0 <= select_height_log2;
        delta_width_log2 <= delta_dimension_width_pipe0;
        delta_height_log2 <= delta_dimension_height_pipe0;
    end

    // Four identical lanes form |a-b| as two 16/17-bit subtractions. This
    // removes the five-CARRY8 signed subtract followed by a second 32-bit
    // negate chain from the 480 MHz TMU domain.
    mygpu_abs_difference_pipeline delta_u_x_lane (
        .clk(clk), .resetn(resetn), .flush(flush),
        .in_valid(select_valid), .in_a(select_u_x_a), .in_b(select_u_x_b),
        .out_valid(delta_valid_u_x), .out_magnitude(delta_u_x)
    );
    mygpu_abs_difference_pipeline delta_v_x_lane (
        .clk(clk), .resetn(resetn), .flush(flush),
        .in_valid(select_valid), .in_a(select_v_x_a), .in_b(select_v_x_b),
        .out_valid(delta_valid_v_x), .out_magnitude(delta_v_x)
    );
    mygpu_abs_difference_pipeline delta_u_y_lane (
        .clk(clk), .resetn(resetn), .flush(flush),
        .in_valid(select_valid), .in_a(select_u_y_a), .in_b(select_u_y_b),
        .out_valid(delta_valid_u_y), .out_magnitude(delta_u_y)
    );
    mygpu_abs_difference_pipeline delta_v_y_lane (
        .clk(clk), .resetn(resetn), .flush(flush),
        .in_valid(select_valid), .in_a(select_v_y_a), .in_b(select_v_y_b),
        .out_valid(delta_valid_v_y), .out_magnitude(delta_v_y)
    );

    // Split the POT scale barrel mux into low and high two-bit shifts.
    always @(posedge clk) begin
        if (delta_valid) begin
            scale_low_u_x <= {16'd0, delta_u_x} <<
                delta_width_log2[1:0];
            scale_low_v_x <= {16'd0, delta_v_x} <<
                delta_height_log2[1:0];
            scale_low_u_y <= {16'd0, delta_u_y} <<
                delta_width_log2[1:0];
            scale_low_v_y <= {16'd0, delta_v_y} <<
                delta_height_log2[1:0];
            scale_low_width_high <= delta_width_log2[3:2];
            scale_low_height_high <= delta_height_log2[3:2];
        end
    end

    always @(posedge clk) begin
        if (scale_low_valid) begin
            scale_u_x <= scale_low_u_x << {scale_low_width_high, 2'b00};
            scale_v_x <= scale_low_v_x << {scale_low_height_high, 2'b00};
            scale_u_y <= scale_low_u_y << {scale_low_width_high, 2'b00};
            scale_v_y <= scale_low_v_y << {scale_low_height_high, 2'b00};
        end
    end

    // Split the fixed shift/reduction and the saturating mux. A 21-input
    // overflow reduction followed by a 16-bit mux was still one complete
    // 480 MHz cone even though the shift itself is wiring.
    always @(posedge clk) begin
        if (scale_valid) begin
            clamp_u_x <= scale_u_x[26:11];
            clamp_v_x <= scale_v_x[26:11];
            clamp_u_y <= scale_u_y[26:11];
            clamp_v_y <= scale_v_y[26:11];
            clamp_u_x_overflow <= |scale_u_x[47:27];
            clamp_v_x_overflow <= |scale_v_x[47:27];
            clamp_u_y_overflow <= |scale_u_y[47:27];
            clamp_v_y_overflow <= |scale_v_y[47:27];
        end

        if (clamp_valid) begin
            out_scaled_u_x <= clamp_u_x_overflow ? 16'hffff : clamp_u_x;
            out_scaled_v_x <= clamp_v_x_overflow ? 16'hffff : clamp_v_x;
            out_scaled_u_y <= clamp_u_y_overflow ? 16'hffff : clamp_u_y;
            out_scaled_v_y <= clamp_v_y_overflow ? 16'hffff : clamp_v_y;
        end
    end

endmodule

module mygpu_abs_difference_pipeline (
    input wire clk,
    input wire resetn,
    input wire flush,
    input wire in_valid,
    input wire signed [31:0] in_a,
    input wire signed [31:0] in_b,
    output reg out_valid,
    output reg [31:0] out_magnitude
);

    wire [16:0] ab_low_next =
        {1'b0, in_a[15:0]} - {1'b0, in_b[15:0]};
    wire [16:0] ba_low_next =
        {1'b0, in_b[15:0]} - {1'b0, in_a[15:0]};

    reg low_valid;
    reg [15:0] ab_low;
    reg [15:0] ba_low;
    reg ab_borrow;
    reg ba_borrow;
    reg [16:0] a_high;
    reg [16:0] b_high;

    wire [17:0] ab_high_next =
        {1'b0, a_high} - {1'b0, b_high} - ab_borrow;
    wire [17:0] ba_high_next =
        {1'b0, b_high} - {1'b0, a_high} - ba_borrow;

    always @(posedge clk) begin
        if (!resetn || flush) begin
            low_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            low_valid <= in_valid;
            out_valid <= low_valid;
        end
    end

    // Payload is guarded by low_valid/out_valid, keeping reset and flush off
    // the four replicated derivative datapaths.
    always @(posedge clk) begin
        if (in_valid) begin
            ab_low <= ab_low_next[15:0];
            ba_low <= ba_low_next[15:0];
            ab_borrow <= ab_low_next[16];
            ba_borrow <= ba_low_next[16];
            a_high <= {in_a[31], in_a[31:16]};
            b_high <= {in_b[31], in_b[31:16]};
        end

        if (low_valid) begin
            out_magnitude <= ab_high_next[16] ?
                {ba_high_next[15:0], ba_low} :
                {ab_high_next[15:0], ab_low};
        end
    end

endmodule
