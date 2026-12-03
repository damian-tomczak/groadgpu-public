`timescale 1ns / 1ps

module mygpu_plane_start_evaluator (
    input wire clk,
    input wire resetn,
    input wire start,
    input wire [10:0] x,
    input wire [9:0] y,

    input wire signed [31:0] edge0_dx,
    input wire signed [31:0] edge0_dy,
    input wire signed [31:0] edge0_c,
    input wire signed [31:0] edge1_dx,
    input wire signed [31:0] edge1_dy,
    input wire signed [31:0] edge1_c,
    input wire signed [31:0] edge2_dx,
    input wire signed [31:0] edge2_dy,
    input wire signed [31:0] edge2_c,
    input wire signed [31:0] depth_dx,
    input wire signed [31:0] depth_dy,
    input wire signed [31:0] depth_c,
    input wire signed [31:0] u_dx,
    input wire signed [31:0] u_dy,
    input wire signed [31:0] u_c,
    input wire signed [31:0] v_dx,
    input wire signed [31:0] v_dy,
    input wire signed [31:0] v_c,
    input wire signed [31:0] inv_w_dx,
    input wire signed [31:0] inv_w_dy,
    input wire signed [31:0] inv_w_c,
    input wire signed [31:0] color_a_dx,
    input wire signed [31:0] color_a_dy,
    input wire signed [31:0] color_a_c,
    input wire signed [31:0] color_r_dx,
    input wire signed [31:0] color_r_dy,
    input wire signed [31:0] color_r_c,
    input wire signed [31:0] color_g_dx,
    input wire signed [31:0] color_g_dy,
    input wire signed [31:0] color_g_c,
    input wire signed [31:0] color_b_dx,
    input wire signed [31:0] color_b_dy,
    input wire signed [31:0] color_b_c,

    output reg signed [31:0] edge0_start,
    output reg signed [31:0] edge1_start,
    output reg signed [31:0] edge2_start,
    output reg signed [31:0] depth_start,
    output reg signed [31:0] u_start,
    output reg signed [31:0] v_start,
    output reg signed [31:0] inv_w_start,
    output reg signed [31:0] color_a_start,
    output reg signed [31:0] color_r_start,
    output reg signed [31:0] color_g_start,
    output reg signed [31:0] color_b_start,
    output reg busy,
    output reg done
);

    localparam [3:0] PLANE_EDGE0 = 4'd0;
    localparam [3:0] PLANE_EDGE1 = 4'd1;
    localparam [3:0] PLANE_EDGE2 = 4'd2;
    localparam [3:0] PLANE_DEPTH = 4'd3;
    localparam [3:0] PLANE_U = 4'd4;
    localparam [3:0] PLANE_V = 4'd5;
    localparam [3:0] PLANE_INV_W = 4'd6;
    localparam [3:0] PLANE_COLOR_A = 4'd7;
    localparam [3:0] PLANE_COLOR_R = 4'd8;
    localparam [3:0] PLANE_COLOR_G = 4'd9;
    localparam [3:0] PLANE_COLOR_B = 4'd10;
    localparam integer META_FIFO_DEPTH = 16;

    reg issue_active;
    reg [3:0] issue_index;
    reg issue_valid;
    reg signed [31:0] issue_dx;
    reg signed [31:0] issue_dy;
    reg signed [31:0] issue_c;
    reg [3:0] issue_tag;

    reg signed [31:0] selected_dx;
    reg signed [31:0] selected_dy;
    reg signed [31:0] selected_c;

    wire x_product_valid;
    wire y_product_valid;
    wire [43:0] x_product;
    wire [42:0] y_product;
    wire products_valid = x_product_valid && y_product_valid;

    reg [3:0] meta_tag [0:META_FIFO_DEPTH-1];
    reg signed [31:0] meta_c [0:META_FIFO_DEPTH-1];
    reg [3:0] meta_write_ptr;
    reg [3:0] meta_read_ptr;
    reg [4:0] meta_count;

    reg sum_valid;
    reg [3:0] sum_tag;
    reg signed [31:0] sum_c;
    reg signed [43:0] sum_xy;

    wire meta_push = issue_valid;
    wire meta_pop = products_valid && meta_count != 5'd0;
    wire signed [43:0] x_product_signed = $signed(x_product);
    wire signed [43:0] y_product_signed =
        $signed({y_product[42], y_product});
    wire signed [43:0] product_sum =
        x_product_signed + y_product_signed;
    wire signed [43:0] c_extended =
        $signed({{12{sum_c[31]}}, sum_c});
    wire signed [43:0] plane_value_wide = sum_xy + c_extended;
    wire signed [31:0] plane_value = plane_value_wide[31:0];

    always @* begin
        selected_dx = edge0_dx;
        selected_dy = edge0_dy;
        selected_c = edge0_c;
        case (issue_index)
            PLANE_EDGE0: begin
                selected_dx = edge0_dx;
                selected_dy = edge0_dy;
                selected_c = edge0_c;
            end
            PLANE_EDGE1: begin
                selected_dx = edge1_dx;
                selected_dy = edge1_dy;
                selected_c = edge1_c;
            end
            PLANE_EDGE2: begin
                selected_dx = edge2_dx;
                selected_dy = edge2_dy;
                selected_c = edge2_c;
            end
            PLANE_DEPTH: begin
                selected_dx = depth_dx;
                selected_dy = depth_dy;
                selected_c = depth_c;
            end
            PLANE_U: begin
                selected_dx = u_dx;
                selected_dy = u_dy;
                selected_c = u_c;
            end
            PLANE_V: begin
                selected_dx = v_dx;
                selected_dy = v_dy;
                selected_c = v_c;
            end
            PLANE_INV_W: begin
                selected_dx = inv_w_dx;
                selected_dy = inv_w_dy;
                selected_c = inv_w_c;
            end
            PLANE_COLOR_A: begin
                selected_dx = color_a_dx;
                selected_dy = color_a_dy;
                selected_c = color_a_c;
            end
            PLANE_COLOR_R: begin
                selected_dx = color_r_dx;
                selected_dy = color_r_dy;
                selected_c = color_r_c;
            end
            PLANE_COLOR_G: begin
                selected_dx = color_g_dx;
                selected_dy = color_g_dy;
                selected_c = color_g_c;
            end
            PLANE_COLOR_B: begin
                selected_dx = color_b_dx;
                selected_dy = color_b_dy;
                selected_c = color_b_c;
            end
            default: begin
                selected_dx = 32'sd0;
                selected_dy = 32'sd0;
                selected_c = 32'sd0;
            end
        endcase
    end

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32),
        .B_WIDTH(12),
        .SIGNED_MULTIPLY(1)
    ) x_multiply (
        .clk(clk),
        .resetn(resetn),
        .in_valid(issue_valid),
        .in_a(issue_dx),
        .in_b({1'b0, x}),
        .out_valid(x_product_valid),
        .out_product(x_product)
    );

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32),
        .B_WIDTH(11),
        .SIGNED_MULTIPLY(1)
    ) y_multiply (
        .clk(clk),
        .resetn(resetn),
        .in_valid(issue_valid),
        .in_a(issue_dy),
        .in_b({1'b0, y}),
        .out_valid(y_product_valid),
        .out_product(y_product)
    );

    always @(posedge clk) begin
        if (!resetn) begin
            issue_active <= 1'b0;
            issue_index <= PLANE_EDGE0;
            issue_valid <= 1'b0;
            meta_write_ptr <= 4'd0;
            meta_read_ptr <= 4'd0;
            meta_count <= 5'd0;
            sum_valid <= 1'b0;
            busy <= 1'b0;
            done <= 1'b0;
        end else begin
            done <= 1'b0;
            issue_valid <= 1'b0;
            sum_valid <= meta_pop;

            if (sum_valid && sum_tag == PLANE_COLOR_B) begin
                busy <= 1'b0;
                done <= 1'b1;
            end

            if (start && !busy) begin
                issue_active <= 1'b1;
                issue_index <= PLANE_EDGE0;
                issue_valid <= 1'b0;
                meta_write_ptr <= 4'd0;
                meta_read_ptr <= 4'd0;
                meta_count <= 5'd0;
                sum_valid <= 1'b0;
                busy <= 1'b1;
            end else begin
                if (issue_active) begin
                    issue_valid <= 1'b1;
                    if (issue_index == PLANE_COLOR_B) begin
                        issue_active <= 1'b0;
                    end else begin
                        issue_index <= issue_index + 4'd1;
                    end
                end

                if (meta_push) begin
                    meta_write_ptr <= meta_write_ptr + 4'd1;
                end

                if (meta_pop) begin
                    meta_read_ptr <= meta_read_ptr + 4'd1;
                end

                case ({meta_push, meta_pop})
                    2'b10: meta_count <= meta_count + 5'd1;
                    2'b01: meta_count <= meta_count - 5'd1;
                    default: meta_count <= meta_count;
                endcase
            end
        end
    end

    // Scheduler and FIFO valid/count state above guard every payload use.
    // Keep reset off the replicated plane operands, metadata RAM, adder
    // boundary, and eleven result registers.
    always @(posedge clk) begin
        if (issue_active) begin
            issue_dx <= selected_dx;
            issue_dy <= selected_dy;
            issue_c <= selected_c;
            issue_tag <= issue_index;
        end

        if (meta_push) begin
            meta_tag[meta_write_ptr] <= issue_tag;
            meta_c[meta_write_ptr] <= issue_c;
        end

        if (meta_pop) begin
            sum_tag <= meta_tag[meta_read_ptr];
            sum_c <= meta_c[meta_read_ptr];
            sum_xy <= product_sum;
        end

        if (sum_valid) begin
            case (sum_tag)
                PLANE_EDGE0: edge0_start <= plane_value;
                PLANE_EDGE1: edge1_start <= plane_value;
                PLANE_EDGE2: edge2_start <= plane_value;
                PLANE_DEPTH: depth_start <= plane_value;
                PLANE_U: u_start <= plane_value;
                PLANE_V: v_start <= plane_value;
                PLANE_INV_W: inv_w_start <= plane_value;
                PLANE_COLOR_A: color_a_start <= plane_value;
                PLANE_COLOR_R: color_r_start <= plane_value;
                PLANE_COLOR_G: color_g_start <= plane_value;
                PLANE_COLOR_B: color_b_start <= plane_value;
                default: begin
                end
            endcase
        end
    end

endmodule
