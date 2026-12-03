`timescale 1ns / 1ps

module mygpu_perspective_quad_pipeline (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire signed [31:0] in_u_over_w0,
    input wire signed [31:0] in_v_over_w0,
    input wire signed [31:0] in_inv_w0,
    input wire signed [31:0] in_u_over_w1,
    input wire signed [31:0] in_v_over_w1,
    input wire signed [31:0] in_inv_w1,
    input wire signed [31:0] in_u_over_w2,
    input wire signed [31:0] in_v_over_w2,
    input wire signed [31:0] in_inv_w2,
    input wire signed [31:0] in_u_over_w3,
    input wire signed [31:0] in_v_over_w3,
    input wire signed [31:0] in_inv_w3,
    output wire out_valid,
    output wire out_error,
    output wire signed [31:0] out_u0,
    output wire signed [31:0] out_v0,
    output wire signed [31:0] out_u1,
    output wire signed [31:0] out_v1,
    output wire signed [31:0] out_u2,
    output wire signed [31:0] out_v2,
    output wire signed [31:0] out_u3,
    output wire signed [31:0] out_v3
);

    wire in_ready_unused;
    wire out_tag_unused;

    mygpu_perspective_quad_stream #(
        .TAG_WIDTH(1),
        .FIFO_DEPTH(2)
    ) stream (
        .clk(clk),
        .resetn(resetn),
        .in_valid(in_valid),
        .in_ready(in_ready_unused),
        .in_tag(1'b0),
        .in_u_over_w0(in_u_over_w0),
        .in_v_over_w0(in_v_over_w0),
        .in_inv_w0(in_inv_w0),
        .in_u_over_w1(in_u_over_w1),
        .in_v_over_w1(in_v_over_w1),
        .in_inv_w1(in_inv_w1),
        .in_u_over_w2(in_u_over_w2),
        .in_v_over_w2(in_v_over_w2),
        .in_inv_w2(in_inv_w2),
        .in_u_over_w3(in_u_over_w3),
        .in_v_over_w3(in_v_over_w3),
        .in_inv_w3(in_inv_w3),
        .out_valid(out_valid),
        .out_tag(out_tag_unused),
        .out_error(out_error),
        .out_u0(out_u0),
        .out_v0(out_v0),
        .out_u1(out_u1),
        .out_v1(out_v1),
        .out_u2(out_u2),
        .out_v2(out_v2),
        .out_u3(out_u3),
        .out_v3(out_v3)
    );

endmodule

module mygpu_perspective_quad_stream #(
    parameter integer TAG_WIDTH = 3,
    parameter integer FIFO_DEPTH = 8,
    parameter integer FIFO_PTR_WIDTH = $clog2(FIFO_DEPTH),
    parameter integer FIFO_COUNT_WIDTH = $clog2(FIFO_DEPTH + 1)
) (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    output wire in_ready,
    input wire [TAG_WIDTH-1:0] in_tag,
    input wire signed [31:0] in_u_over_w0,
    input wire signed [31:0] in_v_over_w0,
    input wire signed [31:0] in_inv_w0,
    input wire signed [31:0] in_u_over_w1,
    input wire signed [31:0] in_v_over_w1,
    input wire signed [31:0] in_inv_w1,
    input wire signed [31:0] in_u_over_w2,
    input wire signed [31:0] in_v_over_w2,
    input wire signed [31:0] in_inv_w2,
    input wire signed [31:0] in_u_over_w3,
    input wire signed [31:0] in_v_over_w3,
    input wire signed [31:0] in_inv_w3,
    output wire out_valid,
    output wire [TAG_WIDTH-1:0] out_tag,
    output wire out_error,
    output wire signed [31:0] out_u0,
    output wire signed [31:0] out_v0,
    output wire signed [31:0] out_u1,
    output wire signed [31:0] out_v1,
    output wire signed [31:0] out_u2,
    output wire signed [31:0] out_v2,
    output wire signed [31:0] out_u3,
    output wire signed [31:0] out_v3
);

    reg issue_active;
    reg [1:0] issue_index;
    reg [1:0] collect_index;
    reg error_accumulator;
    reg signed [31:0] saved_u_over_w0;
    reg signed [31:0] saved_v_over_w0;
    reg signed [31:0] saved_inv_w0;
    reg signed [31:0] saved_u_over_w1;
    reg signed [31:0] saved_v_over_w1;
    reg signed [31:0] saved_inv_w1;
    reg signed [31:0] saved_u_over_w2;
    reg signed [31:0] saved_v_over_w2;
    reg signed [31:0] saved_inv_w2;
    reg signed [31:0] saved_u_over_w3;
    reg signed [31:0] saved_v_over_w3;
    reg signed [31:0] saved_inv_w3;

    reg [TAG_WIDTH-1:0] tag_fifo [0:FIFO_DEPTH-1];
    reg [FIFO_PTR_WIDTH-1:0] tag_write_ptr;
    reg [FIFO_PTR_WIDTH-1:0] tag_read_ptr;
    reg [FIFO_COUNT_WIDTH-1:0] tag_count;

    reg out_valid_reg;
    reg [TAG_WIDTH-1:0] out_tag_reg;
    reg out_error_reg;
    reg signed [31:0] out_u0_reg;
    reg signed [31:0] out_v0_reg;
    reg signed [31:0] out_u1_reg;
    reg signed [31:0] out_v1_reg;
    reg signed [31:0] out_u2_reg;
    reg signed [31:0] out_v2_reg;
    reg signed [31:0] out_u3_reg;
    reg signed [31:0] out_v3_reg;

    reg signed [31:0] selected_u_over_w;
    reg signed [31:0] selected_v_over_w;
    reg signed [31:0] selected_inv_w;
    always @* begin
        case (issue_index)
            2'd0: begin
                selected_u_over_w = saved_u_over_w0;
                selected_v_over_w = saved_v_over_w0;
                selected_inv_w = saved_inv_w0;
            end
            2'd1: begin
                selected_u_over_w = saved_u_over_w1;
                selected_v_over_w = saved_v_over_w1;
                selected_inv_w = saved_inv_w1;
            end
            2'd2: begin
                selected_u_over_w = saved_u_over_w2;
                selected_v_over_w = saved_v_over_w2;
                selected_inv_w = saved_inv_w2;
            end
            default: begin
                selected_u_over_w = saved_u_over_w3;
                selected_v_over_w = saved_v_over_w3;
                selected_inv_w = saved_inv_w3;
            end
        endcase
    end

    wire tag_fifo_full = tag_count == FIFO_DEPTH;
    wire last_issue = issue_active && issue_index == 2'd3;
    assign in_ready = (!issue_active || last_issue) && !tag_fifo_full;
    // Payload registers intentionally have no reset. Gate their write event so
    // asserted reset still suppresses every architectural transaction.
    wire accept = resetn && in_valid && in_ready;
    // The quad queue BRAM output can be absorbed into saved_* by inference.
    // Capture the selected pixel once more before normalization so BRAM
    // clock-to-out never shares a 400 MHz cycle with sign/error detection.
    reg pixel_input_valid;
    reg signed [31:0] pixel_input_u_over_w;
    reg signed [31:0] pixel_input_v_over_w;
    reg signed [31:0] pixel_input_inv_w;
    wire pixel_issue_valid = issue_active;
    wire pixel_in_valid = pixel_input_valid;
    wire pixel_out_valid;
    wire pixel_out_error;
    wire signed [31:0] pixel_out_u;
    wire signed [31:0] pixel_out_v;
    wire complete_quad = pixel_out_valid && collect_index == 2'd3;

    mygpu_perspective_pixel_pipeline pixel_pipeline (
        .clk(clk),
        .resetn(resetn),
        .in_valid(pixel_in_valid),
        .in_u_over_w(pixel_input_u_over_w),
        .in_v_over_w(pixel_input_v_over_w),
        .in_inv_w(pixel_input_inv_w),
        .out_valid(pixel_out_valid),
        .out_error(pixel_out_error),
        .out_u(pixel_out_u),
        .out_v(pixel_out_v)
    );

    assign out_valid = out_valid_reg;
    assign out_tag = out_tag_reg;
    assign out_error = out_error_reg;
    assign out_u0 = out_u0_reg;
    assign out_v0 = out_v0_reg;
    assign out_u1 = out_u1_reg;
    assign out_v1 = out_v1_reg;
    assign out_u2 = out_u2_reg;
    assign out_v2 = out_v2_reg;
    assign out_u3 = out_u3_reg;
    assign out_v3 = out_v3_reg;

    // Saved quad data and completed results are payload, not architectural
    // control. Their validity is carried by issue_active/out_valid_reg, so
    // keeping them outside the reset-controlled FSM prevents resetn from being
    // folded into the enables of 384 input bits and 256 output bits.
    always @(posedge clk) begin
        if (accept) begin
            saved_u_over_w0 <= in_u_over_w0;
            saved_v_over_w0 <= in_v_over_w0;
            saved_inv_w0 <= in_inv_w0;
            saved_u_over_w1 <= in_u_over_w1;
            saved_v_over_w1 <= in_v_over_w1;
            saved_inv_w1 <= in_inv_w1;
            saved_u_over_w2 <= in_u_over_w2;
            saved_v_over_w2 <= in_v_over_w2;
            saved_inv_w2 <= in_inv_w2;
            saved_u_over_w3 <= in_u_over_w3;
            saved_v_over_w3 <= in_v_over_w3;
            saved_inv_w3 <= in_inv_w3;
            tag_fifo[tag_write_ptr] <= in_tag;
        end

        if (pixel_issue_valid) begin
            pixel_input_u_over_w <= selected_u_over_w;
            pixel_input_v_over_w <= selected_v_over_w;
            pixel_input_inv_w <= selected_inv_w;
        end

        if (pixel_out_valid) begin
            case (collect_index)
                2'd0: begin
                    out_u0_reg <= pixel_out_u;
                    out_v0_reg <= pixel_out_v;
                end
                2'd1: begin
                    out_u1_reg <= pixel_out_u;
                    out_v1_reg <= pixel_out_v;
                end
                2'd2: begin
                    out_u2_reg <= pixel_out_u;
                    out_v2_reg <= pixel_out_v;
                end
                default: begin
                    out_u3_reg <= pixel_out_u;
                    out_v3_reg <= pixel_out_v;
                end
            endcase

            if (collect_index == 2'd3) begin
                out_tag_reg <= tag_fifo[tag_read_ptr];
                out_error_reg <= error_accumulator || pixel_out_error;
            end
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            issue_active <= 1'b0;
            issue_index <= 2'd0;
            collect_index <= 2'd0;
            error_accumulator <= 1'b0;
            tag_write_ptr <= {FIFO_PTR_WIDTH{1'b0}};
            tag_read_ptr <= {FIFO_PTR_WIDTH{1'b0}};
            tag_count <= {FIFO_COUNT_WIDTH{1'b0}};
            out_valid_reg <= 1'b0;
            pixel_input_valid <= 1'b0;
        end else begin
            out_valid_reg <= 1'b0;
            pixel_input_valid <= pixel_issue_valid;

            if (accept)
                tag_write_ptr <= tag_write_ptr + 1'b1;

            if (pixel_issue_valid) begin
                if (issue_index == 2'd3) begin
                    if (accept) begin
                        issue_active <= 1'b1;
                        issue_index <= 2'd0;
                    end else begin
                        issue_active <= 1'b0;
                    end
                end else begin
                    issue_index <= issue_index + 2'd1;
                end
            end else if (accept) begin
                issue_active <= 1'b1;
                issue_index <= 2'd0;
            end

            if (pixel_out_valid) begin
                if (collect_index == 2'd3) begin
                    collect_index <= 2'd0;
                    tag_read_ptr <= tag_read_ptr + 1'b1;
                    out_valid_reg <= 1'b1;
                    error_accumulator <= 1'b0;
                end else begin
                    collect_index <= collect_index + 2'd1;
                    error_accumulator <=
                        error_accumulator || pixel_out_error;
                end
            end

            case ({accept, complete_quad})
                2'b10: tag_count <= tag_count + 1'b1;
                2'b01: tag_count <= tag_count - 1'b1;
                default: tag_count <= tag_count;
            endcase
        end
    end

endmodule

module mygpu_shared_perspective #(
    parameter integer LANE_COUNT = 5,
    parameter integer TAG_WIDTH = $clog2(LANE_COUNT)
) (
    input wire clk,
    input wire resetn,
    input wire [LANE_COUNT-1:0] req_valid,
    output reg [LANE_COUNT-1:0] req_ready,
    input wire [LANE_COUNT*32-1:0] req_u_over_w0,
    input wire [LANE_COUNT*32-1:0] req_v_over_w0,
    input wire [LANE_COUNT*32-1:0] req_inv_w0,
    input wire [LANE_COUNT*32-1:0] req_u_over_w1,
    input wire [LANE_COUNT*32-1:0] req_v_over_w1,
    input wire [LANE_COUNT*32-1:0] req_inv_w1,
    input wire [LANE_COUNT*32-1:0] req_u_over_w2,
    input wire [LANE_COUNT*32-1:0] req_v_over_w2,
    input wire [LANE_COUNT*32-1:0] req_inv_w2,
    input wire [LANE_COUNT*32-1:0] req_u_over_w3,
    input wire [LANE_COUNT*32-1:0] req_v_over_w3,
    input wire [LANE_COUNT*32-1:0] req_inv_w3,
    output wire [LANE_COUNT-1:0] rsp_valid,
    output wire [LANE_COUNT-1:0] rsp_error,
    output wire signed [31:0] rsp_u0,
    output wire signed [31:0] rsp_v0,
    output wire signed [31:0] rsp_u1,
    output wire signed [31:0] rsp_v1,
    output wire signed [31:0] rsp_u2,
    output wire signed [31:0] rsp_v2,
    output wire signed [31:0] rsp_u3,
    output wire signed [31:0] rsp_v3
);

    reg [TAG_WIDTH-1:0] round_robin;
    reg [TAG_WIDTH-1:0] selected_lane;
    reg selected_valid;
    integer scan_index;
    integer candidate_index;

    wire stream_in_ready;
    wire stream_in_valid = selected_valid;
    wire stream_accept = stream_in_valid && stream_in_ready;
    wire stream_out_valid;
    wire [TAG_WIDTH-1:0] stream_out_tag;
    wire stream_out_error;

    always @* begin
        selected_lane = round_robin;
        selected_valid = 1'b0;
        req_ready = {LANE_COUNT{1'b0}};
        for (scan_index = 0; scan_index < LANE_COUNT;
             scan_index = scan_index + 1) begin
            candidate_index = round_robin + scan_index;
            if (candidate_index >= LANE_COUNT)
                candidate_index = candidate_index - LANE_COUNT;
            if (!selected_valid && req_valid[candidate_index]) begin
                selected_lane = candidate_index[TAG_WIDTH-1:0];
                selected_valid = 1'b1;
            end
        end
        if (selected_valid && stream_in_ready)
            req_ready[selected_lane] = 1'b1;
    end

    wire signed [31:0] selected_u_over_w0 =
        req_u_over_w0[selected_lane*32 +: 32];
    wire signed [31:0] selected_v_over_w0 =
        req_v_over_w0[selected_lane*32 +: 32];
    wire signed [31:0] selected_inv_w0 =
        req_inv_w0[selected_lane*32 +: 32];
    wire signed [31:0] selected_u_over_w1 =
        req_u_over_w1[selected_lane*32 +: 32];
    wire signed [31:0] selected_v_over_w1 =
        req_v_over_w1[selected_lane*32 +: 32];
    wire signed [31:0] selected_inv_w1 =
        req_inv_w1[selected_lane*32 +: 32];
    wire signed [31:0] selected_u_over_w2 =
        req_u_over_w2[selected_lane*32 +: 32];
    wire signed [31:0] selected_v_over_w2 =
        req_v_over_w2[selected_lane*32 +: 32];
    wire signed [31:0] selected_inv_w2 =
        req_inv_w2[selected_lane*32 +: 32];
    wire signed [31:0] selected_u_over_w3 =
        req_u_over_w3[selected_lane*32 +: 32];
    wire signed [31:0] selected_v_over_w3 =
        req_v_over_w3[selected_lane*32 +: 32];
    wire signed [31:0] selected_inv_w3 =
        req_inv_w3[selected_lane*32 +: 32];

    mygpu_perspective_quad_stream #(
        .TAG_WIDTH(TAG_WIDTH),
        .FIFO_DEPTH(8)
    ) stream (
        .clk(clk),
        .resetn(resetn),
        .in_valid(stream_in_valid),
        .in_ready(stream_in_ready),
        .in_tag(selected_lane),
        .in_u_over_w0(selected_u_over_w0),
        .in_v_over_w0(selected_v_over_w0),
        .in_inv_w0(selected_inv_w0),
        .in_u_over_w1(selected_u_over_w1),
        .in_v_over_w1(selected_v_over_w1),
        .in_inv_w1(selected_inv_w1),
        .in_u_over_w2(selected_u_over_w2),
        .in_v_over_w2(selected_v_over_w2),
        .in_inv_w2(selected_inv_w2),
        .in_u_over_w3(selected_u_over_w3),
        .in_v_over_w3(selected_v_over_w3),
        .in_inv_w3(selected_inv_w3),
        .out_valid(stream_out_valid),
        .out_tag(stream_out_tag),
        .out_error(stream_out_error),
        .out_u0(rsp_u0),
        .out_v0(rsp_v0),
        .out_u1(rsp_u1),
        .out_v1(rsp_v1),
        .out_u2(rsp_u2),
        .out_v2(rsp_v2),
        .out_u3(rsp_u3),
        .out_v3(rsp_v3)
    );

    genvar lane_index;
    generate
        for (lane_index = 0; lane_index < LANE_COUNT;
             lane_index = lane_index + 1) begin : response_decode
            assign rsp_valid[lane_index] =
                stream_out_valid && stream_out_tag == lane_index;
            assign rsp_error[lane_index] =
                rsp_valid[lane_index] && stream_out_error;
        end
    endgenerate

    always @(posedge clk) begin
        if (!resetn) begin
            round_robin <= {TAG_WIDTH{1'b0}};
        end else if (stream_accept) begin
            if (selected_lane == LANE_COUNT - 1)
                round_robin <= {TAG_WIDTH{1'b0}};
            else
                round_robin <= selected_lane + 1'b1;
        end
    end

endmodule

module mygpu_dual_perspective_cluster (
    input wire clk,
    input wire resetn,
    input wire [3:0] req_valid,
    output wire [3:0] req_ready,
    input wire [127:0] req_u_over_w0,
    input wire [127:0] req_v_over_w0,
    input wire [127:0] req_inv_w0,
    input wire [127:0] req_u_over_w1,
    input wire [127:0] req_v_over_w1,
    input wire [127:0] req_inv_w1,
    input wire [127:0] req_u_over_w2,
    input wire [127:0] req_v_over_w2,
    input wire [127:0] req_inv_w2,
    input wire [127:0] req_u_over_w3,
    input wire [127:0] req_v_over_w3,
    input wire [127:0] req_inv_w3,
    output wire [3:0] rsp_valid,
    output wire [3:0] rsp_error,
    output wire [127:0] rsp_u0,
    output wire [127:0] rsp_v0,
    output wire [127:0] rsp_u1,
    output wire [127:0] rsp_v1,
    output wire [127:0] rsp_u2,
    output wire [127:0] rsp_v2,
    output wire [127:0] rsp_u3,
    output wire [127:0] rsp_v3
);

    wire signed [31:0] cluster01_rsp_u0;
    wire signed [31:0] cluster01_rsp_v0;
    wire signed [31:0] cluster01_rsp_u1;
    wire signed [31:0] cluster01_rsp_v1;
    wire signed [31:0] cluster01_rsp_u2;
    wire signed [31:0] cluster01_rsp_v2;
    wire signed [31:0] cluster01_rsp_u3;
    wire signed [31:0] cluster01_rsp_v3;
    wire signed [31:0] cluster23_rsp_u0;
    wire signed [31:0] cluster23_rsp_v0;
    wire signed [31:0] cluster23_rsp_u1;
    wire signed [31:0] cluster23_rsp_v1;
    wire signed [31:0] cluster23_rsp_u2;
    wire signed [31:0] cluster23_rsp_v2;
    wire signed [31:0] cluster23_rsp_u3;
    wire signed [31:0] cluster23_rsp_v3;

    mygpu_shared_perspective #(
        .LANE_COUNT(2)
    ) cluster01 (
        .clk(clk),
        .resetn(resetn),
        .req_valid(req_valid[1:0]),
        .req_ready(req_ready[1:0]),
        .req_u_over_w0(req_u_over_w0[63:0]),
        .req_v_over_w0(req_v_over_w0[63:0]),
        .req_inv_w0(req_inv_w0[63:0]),
        .req_u_over_w1(req_u_over_w1[63:0]),
        .req_v_over_w1(req_v_over_w1[63:0]),
        .req_inv_w1(req_inv_w1[63:0]),
        .req_u_over_w2(req_u_over_w2[63:0]),
        .req_v_over_w2(req_v_over_w2[63:0]),
        .req_inv_w2(req_inv_w2[63:0]),
        .req_u_over_w3(req_u_over_w3[63:0]),
        .req_v_over_w3(req_v_over_w3[63:0]),
        .req_inv_w3(req_inv_w3[63:0]),
        .rsp_valid(rsp_valid[1:0]),
        .rsp_error(rsp_error[1:0]),
        .rsp_u0(cluster01_rsp_u0),
        .rsp_v0(cluster01_rsp_v0),
        .rsp_u1(cluster01_rsp_u1),
        .rsp_v1(cluster01_rsp_v1),
        .rsp_u2(cluster01_rsp_u2),
        .rsp_v2(cluster01_rsp_v2),
        .rsp_u3(cluster01_rsp_u3),
        .rsp_v3(cluster01_rsp_v3)
    );

    mygpu_shared_perspective #(
        .LANE_COUNT(2)
    ) cluster23 (
        .clk(clk),
        .resetn(resetn),
        .req_valid(req_valid[3:2]),
        .req_ready(req_ready[3:2]),
        .req_u_over_w0(req_u_over_w0[127:64]),
        .req_v_over_w0(req_v_over_w0[127:64]),
        .req_inv_w0(req_inv_w0[127:64]),
        .req_u_over_w1(req_u_over_w1[127:64]),
        .req_v_over_w1(req_v_over_w1[127:64]),
        .req_inv_w1(req_inv_w1[127:64]),
        .req_u_over_w2(req_u_over_w2[127:64]),
        .req_v_over_w2(req_v_over_w2[127:64]),
        .req_inv_w2(req_inv_w2[127:64]),
        .req_u_over_w3(req_u_over_w3[127:64]),
        .req_v_over_w3(req_v_over_w3[127:64]),
        .req_inv_w3(req_inv_w3[127:64]),
        .rsp_valid(rsp_valid[3:2]),
        .rsp_error(rsp_error[3:2]),
        .rsp_u0(cluster23_rsp_u0),
        .rsp_v0(cluster23_rsp_v0),
        .rsp_u1(cluster23_rsp_u1),
        .rsp_v1(cluster23_rsp_v1),
        .rsp_u2(cluster23_rsp_u2),
        .rsp_v2(cluster23_rsp_v2),
        .rsp_u3(cluster23_rsp_u3),
        .rsp_v3(cluster23_rsp_v3)
    );

    assign rsp_u0 = {
        cluster23_rsp_u0, cluster23_rsp_u0,
        cluster01_rsp_u0, cluster01_rsp_u0
    };
    assign rsp_v0 = {
        cluster23_rsp_v0, cluster23_rsp_v0,
        cluster01_rsp_v0, cluster01_rsp_v0
    };
    assign rsp_u1 = {
        cluster23_rsp_u1, cluster23_rsp_u1,
        cluster01_rsp_u1, cluster01_rsp_u1
    };
    assign rsp_v1 = {
        cluster23_rsp_v1, cluster23_rsp_v1,
        cluster01_rsp_v1, cluster01_rsp_v1
    };
    assign rsp_u2 = {
        cluster23_rsp_u2, cluster23_rsp_u2,
        cluster01_rsp_u2, cluster01_rsp_u2
    };
    assign rsp_v2 = {
        cluster23_rsp_v2, cluster23_rsp_v2,
        cluster01_rsp_v2, cluster01_rsp_v2
    };
    assign rsp_u3 = {
        cluster23_rsp_u3, cluster23_rsp_u3,
        cluster01_rsp_u3, cluster01_rsp_u3
    };
    assign rsp_v3 = {
        cluster23_rsp_v3, cluster23_rsp_v3,
        cluster01_rsp_v3, cluster01_rsp_v3
    };

endmodule

// FuryGPU exposes four independent raster pipelines. Keep one complete
// perspective stream beside each lane so a busy lane never arbitrates a
// divider with its neighbour and the wide quad payload remains local.
module mygpu_lane_perspective_cluster (
    input wire clk,
    input wire resetn,
    input wire [3:0] req_valid,
    output wire [3:0] req_ready,
    input wire [127:0] req_u_over_w0,
    input wire [127:0] req_v_over_w0,
    input wire [127:0] req_inv_w0,
    input wire [127:0] req_u_over_w1,
    input wire [127:0] req_v_over_w1,
    input wire [127:0] req_inv_w1,
    input wire [127:0] req_u_over_w2,
    input wire [127:0] req_v_over_w2,
    input wire [127:0] req_inv_w2,
    input wire [127:0] req_u_over_w3,
    input wire [127:0] req_v_over_w3,
    input wire [127:0] req_inv_w3,
    output wire [3:0] rsp_valid,
    output wire [3:0] rsp_error,
    output wire [127:0] rsp_u0,
    output wire [127:0] rsp_v0,
    output wire [127:0] rsp_u1,
    output wire [127:0] rsp_v1,
    output wire [127:0] rsp_u2,
    output wire [127:0] rsp_v2,
    output wire [127:0] rsp_u3,
    output wire [127:0] rsp_v3
);

    genvar lane;
    generate
        for (lane = 0; lane < 4; lane = lane + 1) begin : lane_stream
            wire tag_unused;

            mygpu_perspective_quad_stream #(
                .TAG_WIDTH(1),
                .FIFO_DEPTH(4)
            ) stream (
                .clk(clk),
                .resetn(resetn),
                .in_valid(req_valid[lane]),
                .in_ready(req_ready[lane]),
                .in_tag(1'b0),
                .in_u_over_w0(req_u_over_w0[lane*32 +: 32]),
                .in_v_over_w0(req_v_over_w0[lane*32 +: 32]),
                .in_inv_w0(req_inv_w0[lane*32 +: 32]),
                .in_u_over_w1(req_u_over_w1[lane*32 +: 32]),
                .in_v_over_w1(req_v_over_w1[lane*32 +: 32]),
                .in_inv_w1(req_inv_w1[lane*32 +: 32]),
                .in_u_over_w2(req_u_over_w2[lane*32 +: 32]),
                .in_v_over_w2(req_v_over_w2[lane*32 +: 32]),
                .in_inv_w2(req_inv_w2[lane*32 +: 32]),
                .in_u_over_w3(req_u_over_w3[lane*32 +: 32]),
                .in_v_over_w3(req_v_over_w3[lane*32 +: 32]),
                .in_inv_w3(req_inv_w3[lane*32 +: 32]),
                .out_valid(rsp_valid[lane]),
                .out_tag(tag_unused),
                .out_error(rsp_error[lane]),
                .out_u0(rsp_u0[lane*32 +: 32]),
                .out_v0(rsp_v0[lane*32 +: 32]),
                .out_u1(rsp_u1[lane*32 +: 32]),
                .out_v1(rsp_v1[lane*32 +: 32]),
                .out_u2(rsp_u2[lane*32 +: 32]),
                .out_v2(rsp_v2[lane*32 +: 32]),
                .out_u3(rsp_u3[lane*32 +: 32]),
                .out_v3(rsp_v3[lane*32 +: 32])
            );
        end
    endgenerate

endmodule

module mygpu_perspective_pixel_pipeline (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire signed [31:0] in_u_over_w,
    input wire signed [31:0] in_v_over_w,
    input wire signed [31:0] in_inv_w,
    output wire out_valid,
    output wire out_error,
    output wire signed [31:0] out_u,
    output wire signed [31:0] out_v,
    output wire out_reciprocal_valid,
    output wire [32:0] out_reciprocal_q32,
    output wire [31:0] out_denominator,
    output wire [4:0] out_denominator_exponent
);

    localparam integer MUL_LATENCY = 7;
    localparam integer ROUND_LATENCY = 2;
    localparam integer ERROR_LATENCY = 2;
    localparam integer QUOTIENT_SHIFT_LATENCY = 8;
    localparam integer META0_WIDTH = 169;
    localparam integer META1_WIDTH = 136;
    localparam integer META2_WIDTH = 169;
    localparam integer META3_WIDTH = 104;
    localparam integer META4_WIDTH = 104;
    localparam integer META5_WIDTH = 165;

    function [32:0] reciprocal_seed;
        input [7:0] index;
        begin
            case (index)
                8'h00: reciprocal_seed = 33'h0ff803fe0;
                8'h01: reciprocal_seed = 33'h0fe823ca5;
                8'h02: reciprocal_seed = 33'h0fd863087;
                8'h03: reciprocal_seed = 33'h0fc8c15b4;
                8'h04: reciprocal_seed = 33'h0fb93e673;
                8'h05: reciprocal_seed = 33'h0fa9d9d20;
                8'h06: reciprocal_seed = 33'h0f9a9342d;
                8'h07: reciprocal_seed = 33'h0f8b6a622;
                8'h08: reciprocal_seed = 33'h0f7c5ed9c;
                8'h09: reciprocal_seed = 33'h0f6d7054e;
                8'h0a: reciprocal_seed = 33'h0f5e9e7fc;
                8'h0b: reciprocal_seed = 33'h0f4fe9082;
                8'h0c: reciprocal_seed = 33'h0f414f9cd;
                8'h0d: reciprocal_seed = 33'h0f32d1edf;
                8'h0e: reciprocal_seed = 33'h0f246facb;
                8'h0f: reciprocal_seed = 33'h0f16288b9;
                8'h10: reciprocal_seed = 33'h0f07fc3e0;
                8'h11: reciprocal_seed = 33'h0ef9ea78c;
                8'h12: reciprocal_seed = 33'h0eebf2f19;
                8'h13: reciprocal_seed = 33'h0ede155f4;
                8'h14: reciprocal_seed = 33'h0ed05179c;
                8'h15: reciprocal_seed = 33'h0ec2a6fa0;
                8'h16: reciprocal_seed = 33'h0eb51599f;
                8'h17: reciprocal_seed = 33'h0ea79d14a;
                8'h18: reciprocal_seed = 33'h0e9a3d25e;
                8'h19: reciprocal_seed = 33'h0e8cf58ab;
                8'h1a: reciprocal_seed = 33'h0e7fc600e;
                8'h1b: reciprocal_seed = 33'h0e72ae475;
                8'h1c: reciprocal_seed = 33'h0e65ae1db;
                8'h1d: reciprocal_seed = 33'h0e58c544a;
                8'h1e: reciprocal_seed = 33'h0e4bf37d9;
                8'h1f: reciprocal_seed = 33'h0e3f388af;
                8'h20: reciprocal_seed = 33'h0e32942ff;
                8'h21: reciprocal_seed = 33'h0e260630a;
                8'h22: reciprocal_seed = 33'h0e198e51f;
                8'h23: reciprocal_seed = 33'h0e0d2c599;
                8'h24: reciprocal_seed = 33'h0e00e00e0;
                8'h25: reciprocal_seed = 33'h0df4a9368;
                8'h26: reciprocal_seed = 33'h0de8879b3;
                8'h27: reciprocal_seed = 33'h0ddc7b04c;
                8'h28: reciprocal_seed = 33'h0dd0833ce;
                8'h29: reciprocal_seed = 33'h0dc4a00dc;
                8'h2a: reciprocal_seed = 33'h0db8d1427;
                8'h2b: reciprocal_seed = 33'h0dad16a6b;
                8'h2c: reciprocal_seed = 33'h0da17006d;
                8'h2d: reciprocal_seed = 33'h0d95dd300;
                8'h2e: reciprocal_seed = 33'h0d8a5deff;
                8'h2f: reciprocal_seed = 33'h0d7ef2151;
                8'h30: reciprocal_seed = 33'h0d73996e9;
                8'h31: reciprocal_seed = 33'h0d6853cc1;
                8'h32: reciprocal_seed = 33'h0d5d20fdf;
                8'h33: reciprocal_seed = 33'h0d5200d52;
                8'h34: reciprocal_seed = 33'h0d46f3234;
                8'h35: reciprocal_seed = 33'h0d3bf7ba8;
                8'h36: reciprocal_seed = 33'h0d310e6da;
                8'h37: reciprocal_seed = 33'h0d2637100;
                8'h38: reciprocal_seed = 33'h0d1b71759;
                8'h39: reciprocal_seed = 33'h0d10bd72c;
                8'h3a: reciprocal_seed = 33'h0d061adc9;
                8'h3b: reciprocal_seed = 33'h0cfb8988c;
                8'h3c: reciprocal_seed = 33'h0cf1094d4;
                8'h3d: reciprocal_seed = 33'h0ce69a00d;
                8'h3e: reciprocal_seed = 33'h0cdc3b7a9;
                8'h3f: reciprocal_seed = 33'h0cd1ed924;
                8'h40: reciprocal_seed = 33'h0cc7b01ff;
                8'h41: reciprocal_seed = 33'h0cbd82fc7;
                8'h42: reciprocal_seed = 33'h0cb36600d;
                8'h43: reciprocal_seed = 33'h0ca95906c;
                8'h44: reciprocal_seed = 33'h0c9f5be85;
                8'h45: reciprocal_seed = 33'h0c956e803;
                8'h46: reciprocal_seed = 33'h0c8b90a96;
                8'h47: reciprocal_seed = 33'h0c81c23f5;
                8'h48: reciprocal_seed = 33'h0c78031e0;
                8'h49: reciprocal_seed = 33'h0c6e5321d;
                8'h4a: reciprocal_seed = 33'h0c64b2278;
                8'h4b: reciprocal_seed = 33'h0c5b200c6;
                8'h4c: reciprocal_seed = 33'h0c519cae0;
                8'h4d: reciprocal_seed = 33'h0c4827ea8;
                8'h4e: reciprocal_seed = 33'h0c3ec1a05;
                8'h4f: reciprocal_seed = 33'h0c3569ae6;
                8'h50: reciprocal_seed = 33'h0c2c1ff3d;
                8'h51: reciprocal_seed = 33'h0c22e4506;
                8'h52: reciprocal_seed = 33'h0c19b6a42;
                8'h53: reciprocal_seed = 33'h0c1096cf6;
                8'h54: reciprocal_seed = 33'h0c0784b2f;
                8'h55: reciprocal_seed = 33'h0bfe80300;
                8'h56: reciprocal_seed = 33'h0bf589280;
                8'h57: reciprocal_seed = 33'h0bec9f7cd;
                8'h58: reciprocal_seed = 33'h0be3c310c;
                8'h59: reciprocal_seed = 33'h0bdaf3c63;
                8'h5a: reciprocal_seed = 33'h0bd231803;
                8'h5b: reciprocal_seed = 33'h0bc97c21e;
                8'h5c: reciprocal_seed = 33'h0bc0d38ee;
                8'h5d: reciprocal_seed = 33'h0bb837ab1;
                8'h5e: reciprocal_seed = 33'h0bafa85a9;
                8'h5f: reciprocal_seed = 33'h0ba725820;
                8'h60: reciprocal_seed = 33'h0b9eaf063;
                8'h61: reciprocal_seed = 33'h0b9644cc4;
                8'h62: reciprocal_seed = 33'h0b8de6b99;
                8'h63: reciprocal_seed = 33'h0b8594b40;
                8'h64: reciprocal_seed = 33'h0b7d4ea19;
                8'h65: reciprocal_seed = 33'h0b7514689;
                8'h66: reciprocal_seed = 33'h0b6ce5ef9;
                8'h67: reciprocal_seed = 33'h0b64c31d9;
                8'h68: reciprocal_seed = 33'h0b5cabd9a;
                8'h69: reciprocal_seed = 33'h0b54a00b5;
                8'h6a: reciprocal_seed = 33'h0b4c9f9a5;
                8'h6b: reciprocal_seed = 33'h0b44aa6e9;
                8'h6c: reciprocal_seed = 33'h0b3cc0706;
                8'h6d: reciprocal_seed = 33'h0b34e1884;
                8'h6e: reciprocal_seed = 33'h0b2d0d9ef;
                8'h6f: reciprocal_seed = 33'h0b25449d7;
                8'h70: reciprocal_seed = 33'h0b1d866d1;
                8'h71: reciprocal_seed = 33'h0b15d2f75;
                8'h72: reciprocal_seed = 33'h0b0e2a260;
                8'h73: reciprocal_seed = 33'h0b068be31;
                8'h74: reciprocal_seed = 33'h0afef818c;
                8'h75: reciprocal_seed = 33'h0af76eb18;
                8'h76: reciprocal_seed = 33'h0aefef982;
                8'h77: reciprocal_seed = 33'h0ae87ab76;
                8'h78: reciprocal_seed = 33'h0ae10ffa9;
                8'h79: reciprocal_seed = 33'h0ad9af4d0;
                8'h7a: reciprocal_seed = 33'h0ad2589a3;
                8'h7b: reciprocal_seed = 33'h0acb0bce1;
                8'h7c: reciprocal_seed = 33'h0ac3c8d4a;
                8'h7d: reciprocal_seed = 33'h0abc8f9a0;
                8'h7e: reciprocal_seed = 33'h0ab5600ab;
                8'h7f: reciprocal_seed = 33'h0aae3a136;
                8'h80: reciprocal_seed = 33'h0aa71da0d;
                8'h81: reciprocal_seed = 33'h0aa00aa01;
                8'h82: reciprocal_seed = 33'h0a9900fe6;
                8'h83: reciprocal_seed = 33'h0a9200a92;
                8'h84: reciprocal_seed = 33'h0a8b098e0;
                8'h85: reciprocal_seed = 33'h0a841b9ad;
                8'h86: reciprocal_seed = 33'h0a7d36bd7;
                8'h87: reciprocal_seed = 33'h0a765ae43;
                8'h88: reciprocal_seed = 33'h0a6f87fd6;
                8'h89: reciprocal_seed = 33'h0a68bdf79;
                8'h8a: reciprocal_seed = 33'h0a61fcc16;
                8'h8b: reciprocal_seed = 33'h0a5b4449d;
                8'h8c: reciprocal_seed = 33'h0a54947fd;
                8'h8d: reciprocal_seed = 33'h0a4ded52c;
                8'h8e: reciprocal_seed = 33'h0a474eb1f;
                8'h8f: reciprocal_seed = 33'h0a40b88d0;
                8'h90: reciprocal_seed = 33'h0a3a2ad39;
                8'h91: reciprocal_seed = 33'h0a33a575a;
                8'h92: reciprocal_seed = 33'h0a2d28634;
                8'h93: reciprocal_seed = 33'h0a26b38c8;
                8'h94: reciprocal_seed = 33'h0a2046e1f;
                8'h95: reciprocal_seed = 33'h0a19e253f;
                8'h96: reciprocal_seed = 33'h0a1385d35;
                8'h97: reciprocal_seed = 33'h0a0d3150c;
                8'h98: reciprocal_seed = 33'h0a06e4bd4;
                8'h99: reciprocal_seed = 33'h0a00a00a0;
                8'h9a: reciprocal_seed = 33'h09fa63284;
                8'h9b: reciprocal_seed = 33'h09f42e095;
                8'h9c: reciprocal_seed = 33'h09ee009ee;
                8'h9d: reciprocal_seed = 33'h09e7dada9;
                8'h9e: reciprocal_seed = 33'h09e1bcae3;
                8'h9f: reciprocal_seed = 33'h09dba60bb;
                8'ha0: reciprocal_seed = 33'h09d596e54;
                8'ha1: reciprocal_seed = 33'h09cf8f2d1;
                8'ha2: reciprocal_seed = 33'h09c98ed58;
                8'ha3: reciprocal_seed = 33'h09c395d10;
                8'ha4: reciprocal_seed = 33'h09bda4124;
                8'ha5: reciprocal_seed = 33'h09b7b98c0;
                8'ha6: reciprocal_seed = 33'h09b1d6311;
                8'ha7: reciprocal_seed = 33'h09abf9f48;
                8'ha8: reciprocal_seed = 33'h09a624c97;
                8'ha9: reciprocal_seed = 33'h09a056a31;
                8'haa: reciprocal_seed = 33'h099a8f74c;
                8'hab: reciprocal_seed = 33'h0994cf320;
                8'hac: reciprocal_seed = 33'h098f15ce7;
                8'had: reciprocal_seed = 33'h0989633db;
                8'hae: reciprocal_seed = 33'h0983b773b;
                8'haf: reciprocal_seed = 33'h097e12644;
                8'hb0: reciprocal_seed = 33'h097874039;
                8'hb1: reciprocal_seed = 33'h0972dc45b;
                8'hb2: reciprocal_seed = 33'h096d4b1ef;
                8'hb3: reciprocal_seed = 33'h0967c083b;
                8'hb4: reciprocal_seed = 33'h09623c686;
                8'hb5: reciprocal_seed = 33'h095cbec1b;
                8'hb6: reciprocal_seed = 33'h095747844;
                8'hb7: reciprocal_seed = 33'h0951d6a4d;
                8'hb8: reciprocal_seed = 33'h094c6c187;
                8'hb9: reciprocal_seed = 33'h094707d3f;
                8'hba: reciprocal_seed = 33'h0941a9cc8;
                8'hbb: reciprocal_seed = 33'h093c51f75;
                8'hbc: reciprocal_seed = 33'h09370049c;
                8'hbd: reciprocal_seed = 33'h0931b4b91;
                8'hbe: reciprocal_seed = 33'h092c6f3ac;
                8'hbf: reciprocal_seed = 33'h09272fc48;
                8'hc0: reciprocal_seed = 33'h0921f64bf;
                8'hc1: reciprocal_seed = 33'h091cc2c6c;
                8'hc2: reciprocal_seed = 33'h0917952ae;
                8'hc3: reciprocal_seed = 33'h09126d6e5;
                8'hc4: reciprocal_seed = 33'h090d4b86f;
                8'hc5: reciprocal_seed = 33'h09082f6b0;
                8'hc6: reciprocal_seed = 33'h09031910a;
                8'hc7: reciprocal_seed = 33'h08fe086e2;
                8'hc8: reciprocal_seed = 33'h08f8fd7a0;
                8'hc9: reciprocal_seed = 33'h08f3f82a8;
                8'hca: reciprocal_seed = 33'h08eef8766;
                8'hcb: reciprocal_seed = 33'h08e9fe542;
                8'hcc: reciprocal_seed = 33'h08e509ba8;
                8'hcd: reciprocal_seed = 33'h08e01aa05;
                8'hce: reciprocal_seed = 33'h08db30fc6;
                8'hcf: reciprocal_seed = 33'h08d64cc5c;
                8'hd0: reciprocal_seed = 33'h08d16df35;
                8'hd1: reciprocal_seed = 33'h08cc947c5;
                8'hd2: reciprocal_seed = 33'h08c7c057d;
                8'hd3: reciprocal_seed = 33'h08c2f17d2;
                8'hd4: reciprocal_seed = 33'h08be27e39;
                8'hd5: reciprocal_seed = 33'h08b963829;
                8'hd6: reciprocal_seed = 33'h08b4a451a;
                8'hd7: reciprocal_seed = 33'h08afea483;
                8'hd8: reciprocal_seed = 33'h08ab355e0;
                8'hd9: reciprocal_seed = 33'h08a6858ab;
                8'hda: reciprocal_seed = 33'h08a1dac60;
                8'hdb: reciprocal_seed = 33'h089d3507d;
                8'hdc: reciprocal_seed = 33'h089894480;
                8'hdd: reciprocal_seed = 33'h0893f87e8;
                8'hde: reciprocal_seed = 33'h088f61a37;
                8'hdf: reciprocal_seed = 33'h088acfaee;
                8'he0: reciprocal_seed = 33'h08864298f;
                8'he1: reciprocal_seed = 33'h0881ba59e;
                8'he2: reciprocal_seed = 33'h087d36ea0;
                8'he3: reciprocal_seed = 33'h0878b841a;
                8'he4: reciprocal_seed = 33'h08743e595;
                8'he5: reciprocal_seed = 33'h086fc9296;
                8'he6: reciprocal_seed = 33'h086b58aa8;
                8'he7: reciprocal_seed = 33'h0866ecd53;
                8'he8: reciprocal_seed = 33'h086285a23;
                8'he9: reciprocal_seed = 33'h085e230a3;
                8'hea: reciprocal_seed = 33'h0859c5060;
                8'heb: reciprocal_seed = 33'h08556b8e7;
                8'hec: reciprocal_seed = 33'h0851169c7;
                8'hed: reciprocal_seed = 33'h084cc6290;
                8'hee: reciprocal_seed = 33'h08487a2d1;
                8'hef: reciprocal_seed = 33'h084432a1b;
                8'hf0: reciprocal_seed = 33'h083fef802;
                8'hf1: reciprocal_seed = 33'h083bb0c18;
                8'hf2: reciprocal_seed = 33'h0837765f0;
                8'hf3: reciprocal_seed = 33'h083340520;
                8'hf4: reciprocal_seed = 33'h082f0e93d;
                8'hf5: reciprocal_seed = 33'h082ae11de;
                8'hf6: reciprocal_seed = 33'h0826b7e99;
                8'hf7: reciprocal_seed = 33'h082292f08;
                8'hf8: reciprocal_seed = 33'h081e722c2;
                8'hf9: reciprocal_seed = 33'h081a55963;
                8'hfa: reciprocal_seed = 33'h08163d283;
                8'hfb: reciprocal_seed = 33'h081228dbf;
                8'hfc: reciprocal_seed = 33'h080e18ab3;
                8'hfd: reciprocal_seed = 33'h080a0c8fb;
                8'hfe: reciprocal_seed = 33'h080604836;
                8'hff: reciprocal_seed = 33'h080200802;
                default: reciprocal_seed = 33'h080000000;
            endcase
        end
    endfunction

    wire reciprocal_normalize_valid;
    wire reciprocal_normalize_error;
    wire reciprocal_normalize_u_negative;
    wire reciprocal_normalize_v_negative;
    wire [4:0] reciprocal_normalize_exponent;
    wire [31:0] reciprocal_normalize_denominator;
    wire [31:0] reciprocal_normalize_u;
    wire [31:0] reciprocal_normalize_v;
    wire [31:0] reciprocal_normalize_x;

    mygpu_perspective_input_normalize_pipeline input_normalize (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .in_u(in_u_over_w), .in_v(in_v_over_w),
        .in_denominator(in_inv_w),
        .out_valid(reciprocal_normalize_valid),
        .out_error(reciprocal_normalize_error),
        .out_u_negative(reciprocal_normalize_u_negative),
        .out_v_negative(reciprocal_normalize_v_negative),
        .out_exponent(reciprocal_normalize_exponent),
        .out_denominator(reciprocal_normalize_denominator),
        .out_u_magnitude(reciprocal_normalize_u),
        .out_v_magnitude(reciprocal_normalize_v),
        .out_normalized_x(reciprocal_normalize_x)
    );

    reg reciprocal_seed_valid;
    reg reciprocal_seed_error;
    reg reciprocal_seed_u_negative;
    reg reciprocal_seed_v_negative;
    reg [4:0] reciprocal_seed_exponent;
    reg [31:0] reciprocal_seed_denominator;
    reg [31:0] reciprocal_seed_u;
    reg [31:0] reciprocal_seed_v;
    reg [31:0] reciprocal_seed_x;
    reg [32:0] reciprocal_seed_value;

    always @(posedge clk) begin
        if (!resetn)
            reciprocal_seed_valid <= 1'b0;
        else
            reciprocal_seed_valid <= reciprocal_normalize_valid;
    end

    always @(posedge clk) begin
        if (reciprocal_normalize_valid) begin
            reciprocal_seed_error <= reciprocal_normalize_error;
            reciprocal_seed_u_negative <=
                reciprocal_normalize_u_negative;
            reciprocal_seed_v_negative <=
                reciprocal_normalize_v_negative;
            reciprocal_seed_exponent <=
                reciprocal_normalize_exponent;
            reciprocal_seed_denominator <=
                reciprocal_normalize_denominator;
            reciprocal_seed_u <= reciprocal_normalize_u;
            reciprocal_seed_v <= reciprocal_normalize_v;
            reciprocal_seed_x <= reciprocal_normalize_x;
        end
    end

    // Read the seed table every cycle. Validity qualifies the result one
    // stage later; keeping this assignment free of a data-dependent enable
    // prevents that enable from entering the seed ROM output cone.
    always @(posedge clk)
        reciprocal_seed_value <=
            reciprocal_seed(reciprocal_normalize_x[30:23]);

    wire [META0_WIDTH-1:0] meta0_in = {
        reciprocal_seed_error,
        reciprocal_seed_v_negative,
        reciprocal_seed_u_negative,
        reciprocal_seed_exponent,
        reciprocal_seed_denominator,
        reciprocal_seed_v,
        reciprocal_seed_u,
        reciprocal_seed_x,
        reciprocal_seed_value
    };
    wire [META0_WIDTH-1:0] meta0_out;

    // These payload-only delays have no reset and expose only their final
    // tap. Map them to SRLs so the reciprocal pipeline does not distribute
    // thousands of one-bit FF chains across the device.
    mygpu_pipeline_delay #(
        .WIDTH(META0_WIDTH), .DEPTH(MUL_LATENCY), .USE_SRL(1)
    ) meta0_delay (
        .clk(clk), .in_data(meta0_in), .out_data(meta0_out)
    );

    wire [32:0] meta0_seed = meta0_out[32:0];
    wire [31:0] meta0_x = meta0_out[64:33];
    wire [31:0] meta0_u = meta0_out[96:65];
    wire [31:0] meta0_v = meta0_out[128:97];
    wire [31:0] meta0_den = meta0_out[160:129];
    wire [4:0] meta0_exp = meta0_out[165:161];
    wire meta0_u_negative = meta0_out[166];
    wire meta0_v_negative = meta0_out[167];
    wire meta0_error = meta0_out[168];

    wire mul0_valid;
    wire [64:0] mul0_product;

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(33), .SIGNED_MULTIPLY(0)
    ) multiply_x_seed (
        .clk(clk), .resetn(resetn), .in_valid(reciprocal_seed_valid),
        .in_a(reciprocal_seed_x), .in_b(reciprocal_seed_value),
        .out_valid(mul0_valid), .out_product(mul0_product)
    );

    wire mul0_round_valid;
    wire [32:0] mul0_xr;
    mygpu_round_shift_33_pipeline #(.SHIFT(31)) round_mul0 (
        .clk(clk), .resetn(resetn), .in_valid(mul0_valid),
        .in_product({1'b0, mul0_product}),
        .out_valid(mul0_round_valid), .out_value(mul0_xr)
    );

    wire [META0_WIDTH-1:0] meta0_round_out;
    mygpu_pipeline_delay #(
        .WIDTH(META0_WIDTH), .DEPTH(ROUND_LATENCY), .USE_SRL(1)
    ) meta0_round_delay (
        .clk(clk), .in_data(meta0_out), .out_data(meta0_round_out)
    );

    wire error0_valid;
    wire [32:0] error0_q32;
    mygpu_reciprocal_error_pipeline error_mul0 (
        .clk(clk), .resetn(resetn), .in_valid(mul0_round_valid),
        .in_approximation(mul0_xr), .out_valid(error0_valid),
        .out_error(error0_q32)
    );

    wire [META0_WIDTH-1:0] meta0_error_out;
    mygpu_pipeline_delay #(
        .WIDTH(META0_WIDTH), .DEPTH(ERROR_LATENCY), .USE_SRL(1)
    ) meta0_error_delay (
        .clk(clk), .in_data(meta0_round_out), .out_data(meta0_error_out)
    );

    wire [META1_WIDTH-1:0] meta1_in = {
        meta0_error_out[168], meta0_error_out[167],
        meta0_error_out[166], meta0_error_out[165:161],
        meta0_error_out[160:129], meta0_error_out[128:97],
        meta0_error_out[96:65], meta0_error_out[64:33]
    };
    wire [META1_WIDTH-1:0] meta1_out;

    mygpu_pipeline_delay #(
        .WIDTH(META1_WIDTH), .DEPTH(MUL_LATENCY), .USE_SRL(1)
    ) meta1_delay (
        .clk(clk), .in_data(meta1_in), .out_data(meta1_out)
    );

    wire [31:0] meta1_x = meta1_out[31:0];
    wire [31:0] meta1_u = meta1_out[63:32];
    wire [31:0] meta1_v = meta1_out[95:64];
    wire [31:0] meta1_den = meta1_out[127:96];
    wire [4:0] meta1_exp = meta1_out[132:128];
    wire meta1_u_negative = meta1_out[133];
    wire meta1_v_negative = meta1_out[134];
    wire meta1_error = meta1_out[135];

    wire mul1_valid;
    wire [65:0] mul1_product;

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(33), .B_WIDTH(33), .SIGNED_MULTIPLY(0)
    ) multiply_seed_error (
        .clk(clk), .resetn(resetn), .in_valid(error0_valid),
        .in_a(meta0_error_out[32:0]), .in_b(error0_q32),
        .out_valid(mul1_valid), .out_product(mul1_product)
    );

    wire reciprocal1_valid;
    wire [32:0] reciprocal1;
    mygpu_round_shift_33_pipeline #(.SHIFT(32)) round_mul1 (
        .clk(clk), .resetn(resetn), .in_valid(mul1_valid),
        .in_product(mul1_product), .out_valid(reciprocal1_valid),
        .out_value(reciprocal1)
    );

    wire [META1_WIDTH-1:0] meta1_round_out;
    mygpu_pipeline_delay #(
        .WIDTH(META1_WIDTH), .DEPTH(ROUND_LATENCY), .USE_SRL(1)
    ) meta1_round_delay (
        .clk(clk), .in_data(meta1_out), .out_data(meta1_round_out)
    );

    wire [META2_WIDTH-1:0] meta2_in = {
        meta1_round_out[135], meta1_round_out[134],
        meta1_round_out[133], meta1_round_out[132:128],
        meta1_round_out[127:96], meta1_round_out[95:64],
        meta1_round_out[63:32], meta1_round_out[31:0], reciprocal1
    };
    wire [META2_WIDTH-1:0] meta2_out;

    mygpu_pipeline_delay #(
        .WIDTH(META2_WIDTH), .DEPTH(MUL_LATENCY), .USE_SRL(1)
    ) meta2_delay (
        .clk(clk), .in_data(meta2_in), .out_data(meta2_out)
    );

    wire [32:0] meta2_reciprocal = meta2_out[32:0];
    wire [31:0] meta2_x = meta2_out[64:33];
    wire [31:0] meta2_u = meta2_out[96:65];
    wire [31:0] meta2_v = meta2_out[128:97];
    wire [31:0] meta2_den = meta2_out[160:129];
    wire [4:0] meta2_exp = meta2_out[165:161];
    wire meta2_u_negative = meta2_out[166];
    wire meta2_v_negative = meta2_out[167];
    wire meta2_error = meta2_out[168];

    wire mul2_valid;
    wire [64:0] mul2_product;

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(33), .SIGNED_MULTIPLY(0)
    ) multiply_x_reciprocal1 (
        .clk(clk), .resetn(resetn), .in_valid(reciprocal1_valid),
        .in_a(meta1_round_out[31:0]), .in_b(reciprocal1),
        .out_valid(mul2_valid), .out_product(mul2_product)
    );

    wire mul2_round_valid;
    wire [32:0] mul2_xr;
    mygpu_round_shift_33_pipeline #(.SHIFT(31)) round_mul2 (
        .clk(clk), .resetn(resetn), .in_valid(mul2_valid),
        .in_product({1'b0, mul2_product}),
        .out_valid(mul2_round_valid), .out_value(mul2_xr)
    );

    wire [META2_WIDTH-1:0] meta2_round_out;
    mygpu_pipeline_delay #(
        .WIDTH(META2_WIDTH), .DEPTH(ROUND_LATENCY), .USE_SRL(1)
    ) meta2_round_delay (
        .clk(clk), .in_data(meta2_out), .out_data(meta2_round_out)
    );

    wire error1_valid;
    wire [32:0] error1_q32;
    mygpu_reciprocal_error_pipeline error_mul2 (
        .clk(clk), .resetn(resetn), .in_valid(mul2_round_valid),
        .in_approximation(mul2_xr), .out_valid(error1_valid),
        .out_error(error1_q32)
    );

    wire [META2_WIDTH-1:0] meta2_error_out;
    mygpu_pipeline_delay #(
        .WIDTH(META2_WIDTH), .DEPTH(ERROR_LATENCY), .USE_SRL(1)
    ) meta2_error_delay (
        .clk(clk), .in_data(meta2_round_out), .out_data(meta2_error_out)
    );

    wire [META3_WIDTH-1:0] meta3_in = {
        meta2_error_out[168], meta2_error_out[167],
        meta2_error_out[166], meta2_error_out[165:161],
        meta2_error_out[160:129], meta2_error_out[128:97],
        meta2_error_out[96:65]
    };
    wire [META3_WIDTH-1:0] meta3_out;

    mygpu_pipeline_delay #(
        .WIDTH(META3_WIDTH), .DEPTH(MUL_LATENCY), .USE_SRL(1)
    ) meta3_delay (
        .clk(clk), .in_data(meta3_in), .out_data(meta3_out)
    );

    wire [31:0] meta3_u = meta3_out[31:0];
    wire [31:0] meta3_v = meta3_out[63:32];
    wire [31:0] meta3_den = meta3_out[95:64];
    wire [4:0] meta3_exp = meta3_out[100:96];
    wire meta3_u_negative = meta3_out[101];
    wire meta3_v_negative = meta3_out[102];
    wire meta3_error = meta3_out[103];

    wire mul3_valid;
    wire [65:0] mul3_product;

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(33), .B_WIDTH(33), .SIGNED_MULTIPLY(0)
    ) multiply_reciprocal1_error (
        .clk(clk), .resetn(resetn), .in_valid(error1_valid),
        .in_a(meta2_error_out[32:0]), .in_b(error1_q32),
        .out_valid(mul3_valid), .out_product(mul3_product)
    );

    wire reciprocal2_valid;
    wire [32:0] reciprocal2;
    mygpu_round_shift_33_pipeline #(.SHIFT(32)) round_mul3 (
        .clk(clk), .resetn(resetn), .in_valid(mul3_valid),
        .in_product(mul3_product), .out_valid(reciprocal2_valid),
        .out_value(reciprocal2)
    );

    wire [META3_WIDTH-1:0] meta3_round_out;
    mygpu_pipeline_delay #(
        .WIDTH(META3_WIDTH), .DEPTH(ROUND_LATENCY), .USE_SRL(1)
    ) meta3_round_delay (
        .clk(clk), .in_data(meta3_out), .out_data(meta3_round_out)
    );

    wire [META4_WIDTH-1:0] meta4_in = {
        meta3_round_out[103], meta3_round_out[102],
        meta3_round_out[101], meta3_round_out[100:96],
        meta3_round_out[95:64], meta3_round_out[63:32],
        meta3_round_out[31:0]
    };
    wire [META4_WIDTH-1:0] meta4_out;

    mygpu_pipeline_delay #(
        .WIDTH(META4_WIDTH), .DEPTH(MUL_LATENCY), .USE_SRL(1)
    ) meta4_delay (
        .clk(clk), .in_data(meta4_in), .out_data(meta4_out)
    );

    wire [31:0] meta4_u = meta4_out[31:0];
    wire [31:0] meta4_v = meta4_out[63:32];
    wire [31:0] meta4_den = meta4_out[95:64];
    wire [4:0] meta4_exp = meta4_out[100:96];
    wire meta4_u_negative = meta4_out[101];
    wire meta4_v_negative = meta4_out[102];
    wire meta4_error = meta4_out[103];

    wire mul4_u_valid;
    wire mul4_v_valid;
    wire [64:0] mul4_u_product;
    wire [64:0] mul4_v_product;

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(33), .SIGNED_MULTIPLY(0)
    ) multiply_u_reciprocal (
        .clk(clk), .resetn(resetn), .in_valid(reciprocal2_valid),
        .in_a(meta3_round_out[31:0]), .in_b(reciprocal2),
        .out_valid(mul4_u_valid), .out_product(mul4_u_product)
    );

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(33), .SIGNED_MULTIPLY(0)
    ) multiply_v_reciprocal (
        .clk(clk), .resetn(resetn), .in_valid(reciprocal2_valid),
        .in_a(meta3_round_out[63:32]), .in_b(reciprocal2),
        .out_valid(mul4_v_valid), .out_product(mul4_v_product)
    );

    wire mul4_valid = mul4_u_valid && mul4_v_valid;
    wire quotient_u_valid;
    wire quotient_v_valid;
    wire [31:0] quotient_u_value;
    wire [31:0] quotient_v_value;
    wire quotient_u_overflow;
    wire quotient_v_overflow;

    mygpu_quotient_shift_pipeline quotient_shift_u (
        .clk(clk), .resetn(resetn), .in_valid(mul4_valid),
        .in_product(mul4_u_product), .in_exponent(meta4_exp),
        .out_valid(quotient_u_valid), .out_quotient(quotient_u_value),
        .out_overflow(quotient_u_overflow)
    );
    mygpu_quotient_shift_pipeline quotient_shift_v (
        .clk(clk), .resetn(resetn), .in_valid(mul4_valid),
        .in_product(mul4_v_product), .in_exponent(meta4_exp),
        .out_valid(quotient_v_valid), .out_quotient(quotient_v_value),
        .out_overflow(quotient_v_overflow)
    );

    wire [META4_WIDTH-1:0] meta4_quotient_out;
    mygpu_pipeline_delay #(
        .WIDTH(META4_WIDTH), .DEPTH(QUOTIENT_SHIFT_LATENCY), .USE_SRL(1)
    ) meta4_quotient_delay (
        .clk(clk), .in_data(meta4_out), .out_data(meta4_quotient_out)
    );

    wire quotient_stage_valid = quotient_u_valid && quotient_v_valid;
    wire [32:0] quotient_stage_u = quotient_u_overflow ?
        {1'b1, 32'hffff_ffff} : {1'b0, quotient_u_value};
    wire [32:0] quotient_stage_v = quotient_v_overflow ?
        {1'b1, 32'hffff_ffff} : {1'b0, quotient_v_value};
    wire [31:0] quotient_stage_source_u = meta4_quotient_out[31:0];
    wire [31:0] quotient_stage_source_v = meta4_quotient_out[63:32];
    wire [31:0] quotient_stage_den = meta4_quotient_out[95:64];
    wire quotient_stage_u_negative = meta4_quotient_out[101];
    wire quotient_stage_v_negative = meta4_quotient_out[102];
    wire quotient_stage_error = meta4_quotient_out[103];

    wire force_saturate_u = quotient_stage_u[32] ||
        (quotient_stage_u[31] &&
         (quotient_stage_u_negative ? |quotient_stage_u[30:1] :
                                      |quotient_stage_u[30:0]));
    wire force_saturate_v = quotient_stage_v[32] ||
        (quotient_stage_v[31] &&
         (quotient_stage_v_negative ? |quotient_stage_v[30:1] :
                                      |quotient_stage_v[30:0]));

    wire [META5_WIDTH-1:0] meta5_in = {
        force_saturate_v, force_saturate_u, quotient_stage_error,
        quotient_stage_v_negative, quotient_stage_u_negative,
        quotient_stage_den, quotient_stage_source_v,
        quotient_stage_source_u, quotient_stage_v[31:0],
        quotient_stage_u[31:0]
    };
    wire [META5_WIDTH-1:0] meta5_out;

    mygpu_pipeline_delay #(
        .WIDTH(META5_WIDTH), .DEPTH(MUL_LATENCY), .USE_SRL(1)
    ) meta5_delay (
        .clk(clk), .in_data(meta5_in), .out_data(meta5_out)
    );

    wire [31:0] meta5_q_u = meta5_out[31:0];
    wire [31:0] meta5_q_v = meta5_out[63:32];
    wire [31:0] meta5_u = meta5_out[95:64];
    wire [31:0] meta5_v = meta5_out[127:96];
    wire [31:0] meta5_den = meta5_out[159:128];
    wire meta5_u_negative = meta5_out[160];
    wire meta5_v_negative = meta5_out[161];
    wire meta5_error = meta5_out[162];
    wire meta5_force_u = meta5_out[163];
    wire meta5_force_v = meta5_out[164];

    wire mul5_u_valid;
    wire mul5_v_valid;
    wire [63:0] mul5_u_product;
    wire [63:0] mul5_v_product;

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(32), .SIGNED_MULTIPLY(0)
    ) multiply_u_correction (
        .clk(clk), .resetn(resetn), .in_valid(quotient_stage_valid),
        .in_a(quotient_stage_u[31:0]), .in_b(quotient_stage_den),
        .out_valid(mul5_u_valid), .out_product(mul5_u_product)
    );

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(32), .SIGNED_MULTIPLY(0)
    ) multiply_v_correction (
        .clk(clk), .resetn(resetn), .in_valid(quotient_stage_valid),
        .in_a(quotient_stage_v[31:0]), .in_b(quotient_stage_den),
        .out_valid(mul5_v_valid), .out_product(mul5_v_product)
    );

    wire correction_input_valid = mul5_u_valid && mul5_v_valid;
    wire correction_valid;
    wire correction_error;
    wire signed [31:0] correction_u;
    wire signed [31:0] correction_v;
    mygpu_perspective_correction_pipeline correction_pipeline (
        .clk(clk), .resetn(resetn), .in_valid(correction_input_valid),
        .in_source_u(meta5_u), .in_source_v(meta5_v),
        .in_product_u(mul5_u_product), .in_product_v(mul5_v_product),
        .in_quotient_u(meta5_q_u), .in_quotient_v(meta5_q_v),
        .in_denominator(meta5_den),
        .in_u_negative(meta5_u_negative),
        .in_v_negative(meta5_v_negative),
        .in_force_u(meta5_force_u), .in_force_v(meta5_force_v),
        .in_error(meta5_error), .out_valid(correction_valid),
        .out_u(correction_u), .out_v(correction_v),
        .out_error(correction_error)
    );

    assign out_valid = correction_valid;
    assign out_error = correction_valid && correction_error;
    wire [32:0] corrected_u = {1'b0, correction_u};
    wire [32:0] corrected_v = {1'b0, correction_v};
    assign out_u = correction_u;
    assign out_v = correction_v;
    assign out_reciprocal_valid = reciprocal2_valid;
    assign out_reciprocal_q32 = reciprocal2;
    assign out_denominator = meta3_round_out[95:64];
    assign out_denominator_exponent = meta3_round_out[100:96];

endmodule

module mygpu_pipeline_delay #(
    parameter integer WIDTH = 1,
    parameter integer DEPTH = 1,
    parameter integer USE_SRL = 1
) (
    input wire clk,
    input wire [WIDTH-1:0] in_data,
    output wire [WIDTH-1:0] out_data
);

    generate
        if (USE_SRL != 0) begin : generate_srl_delay
            (* shreg_extract = "yes" *)
            reg [WIDTH-1:0] delay_pipe [0:DEPTH-1];
            integer delay_index;

            always @(posedge clk) begin
                delay_pipe[0] <= in_data;
                for (delay_index = 1; delay_index < DEPTH;
                     delay_index = delay_index + 1)
                    delay_pipe[delay_index] <= delay_pipe[delay_index - 1];
            end

            assign out_data = delay_pipe[DEPTH-1];
        end else begin : generate_ff_delay
            (* shreg_extract = "no" *)
            reg [WIDTH-1:0] delay_pipe [0:DEPTH-1];
            integer delay_index;

            always @(posedge clk) begin
                delay_pipe[0] <= in_data;
                for (delay_index = 1; delay_index < DEPTH;
                     delay_index = delay_index + 1)
                    delay_pipe[delay_index] <= delay_pipe[delay_index - 1];
            end

            assign out_data = delay_pipe[DEPTH-1];
        end
    endgenerate

endmodule
