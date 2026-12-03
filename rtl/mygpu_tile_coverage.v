`timescale 1ns / 1ps

// Conservative coverage of an integer-pixel rectangle. Setup has already
// included sample-center bias in C. Keep rectangles whose 32-bit edge
// arithmetic might wrap, matching the rasterizer's existing coverage rules.
module mygpu_tile_coverage (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire [10:0] min_x,
    input wire [10:0] max_x,
    input wire [9:0] min_y,
    input wire [9:0] max_y,
    input wire signed [31:0] a0,
    input wire signed [31:0] b0,
    input wire signed [31:0] c0,
    input wire signed [31:0] a1,
    input wire signed [31:0] b1,
    input wire signed [31:0] c1,
    input wire signed [31:0] a2,
    input wire signed [31:0] b2,
    input wire signed [31:0] c2,
    output reg out_valid,
    output reg reject
);
    localparam signed [43:0] EDGE_MIN = -44'sd2147483648;
    localparam integer MULTIPLIER_STAGES = 7;
    wire [2:0] edge_valid;
    wire [2:0] edge_reject;

    genvar edge_index;
    generate for (edge_index = 0; edge_index < 3;
                  edge_index = edge_index + 1) begin : edge_bounds
        wire signed [31:0] a =
            edge_index == 0 ? a0 : edge_index == 1 ? a1 : a2;
        wire signed [31:0] b =
            edge_index == 0 ? b0 : edge_index == 1 ? b1 : b2;
        wire signed [31:0] c =
            edge_index == 0 ? c0 : edge_index == 1 ? c1 : c2;
        wire signed [11:0] x_low =
            $signed({1'b0, a[31] ? max_x : min_x});
        wire signed [11:0] x_high =
            $signed({1'b0, a[31] ? min_x : max_x});
        wire signed [10:0] y_low =
            $signed({1'b0, b[31] ? max_y : min_y});
        wire signed [10:0] y_high =
            $signed({1'b0, b[31] ? min_y : max_y});

        wire signed [43:0] ax_low;
        wire signed [43:0] ax_high;
        wire signed [42:0] by_low;
        wire signed [42:0] by_high;
        wire ax_low_valid;
        wire ax_high_valid;
        wire by_low_valid;
        wire by_high_valid;
        (* shreg_extract = "no" *)
        reg signed [31:0] c_delay [0:MULTIPLIER_STAGES-1];
        reg signed [43:0] xy_low;
        reg signed [43:0] xy_high;
        reg signed [31:0] c_sum;
        reg signed [43:0] value_low;
        reg signed [43:0] value_high;
        reg xy_valid;
        reg value_valid;
        integer stage;

        // The shared multiplier registers its chunk products and sums instead
        // of placing a wide DSP cascade between two adjacent clock edges.
        mygpu_dsp_mul_pipeline #(
            .A_WIDTH(32), .B_WIDTH(12), .SIGNED_MULTIPLY(1)
        ) multiply_ax_low (
            .clk(clk), .resetn(resetn), .in_valid(in_valid),
            .in_a(a), .in_b(x_low),
            .out_valid(ax_low_valid), .out_product(ax_low)
        );
        mygpu_dsp_mul_pipeline #(
            .A_WIDTH(32), .B_WIDTH(12), .SIGNED_MULTIPLY(1)
        ) multiply_ax_high (
            .clk(clk), .resetn(resetn), .in_valid(in_valid),
            .in_a(a), .in_b(x_high),
            .out_valid(ax_high_valid), .out_product(ax_high)
        );
        mygpu_dsp_mul_pipeline #(
            .A_WIDTH(32), .B_WIDTH(11), .SIGNED_MULTIPLY(1)
        ) multiply_by_low (
            .clk(clk), .resetn(resetn), .in_valid(in_valid),
            .in_a(b), .in_b(y_low),
            .out_valid(by_low_valid), .out_product(by_low)
        );
        mygpu_dsp_mul_pipeline #(
            .A_WIDTH(32), .B_WIDTH(11), .SIGNED_MULTIPLY(1)
        ) multiply_by_high (
            .clk(clk), .resetn(resetn), .in_valid(in_valid),
            .in_a(b), .in_b(y_high),
            .out_valid(by_high_valid), .out_product(by_high)
        );

        always @(posedge clk) begin
            if (!resetn) begin
                xy_valid <= 1'b0;
                value_valid <= 1'b0;
            end else begin
                xy_valid <= ax_low_valid && ax_high_valid &&
                            by_low_valid && by_high_valid;
                value_valid <= xy_valid;
            end
        end

        // Payload advances freely. Only the validity token needs reset.
        always @(posedge clk) begin
            c_delay[0] <= c;
            for (stage = 1; stage < MULTIPLIER_STAGES; stage = stage + 1)
                c_delay[stage] <= c_delay[stage-1];
            xy_low <= ax_low + $signed({by_low[42], by_low});
            xy_high <= ax_high + $signed({by_high[42], by_high});
            c_sum <= c_delay[MULTIPLIER_STAGES-1];
            value_low <= xy_low + $signed({{12{c_sum[31]}}, c_sum});
            value_high <= xy_high + $signed({{12{c_sum[31]}}, c_sum});
        end

        assign edge_valid[edge_index] = value_valid;
        // Every actual edge result lies in this negative signed32 interval.
        // A wider negative interval could wrap into covered positive values.
        assign edge_reject[edge_index] =
            value_low >= EDGE_MIN && value_high < 44'sd0;
    end endgenerate

    // Keep the wide edge comparisons and their reduction on the input
    // side of this register. The binning FSM consumes only this decision
    // and its matching valid token.
    always @(posedge clk) begin
        out_valid <= resetn && (&edge_valid);
        reject <= resetn && (&edge_valid) && (|edge_reject);
    end
endmodule
