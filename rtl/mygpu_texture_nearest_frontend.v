`timescale 1ns / 1ps

module mygpu_texture_nearest_frontend #(
    parameter integer SLOT_WIDTH = 1,
    parameter integer OFFSET_WIDTH = 34
) (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    output wire in_ready,
    input wire [SLOT_WIDTH-1:0] in_slot,
    input wire [15:0] in_texture_width,
    input wire [15:0] in_texture_height,
    input wire in_indexed,
    input wire signed [31:0] in_u0,
    input wire signed [31:0] in_v0,
    input wire signed [31:0] in_u1,
    input wire signed [31:0] in_v1,
    input wire signed [31:0] in_u2,
    input wire signed [31:0] in_v2,
    input wire signed [31:0] in_u3,
    input wire signed [31:0] in_v3,
    output reg out_valid,
    output reg [SLOT_WIDTH-1:0] out_slot,
    output reg [OFFSET_WIDTH-1:0] out_offset0,
    output reg [OFFSET_WIDTH-1:0] out_offset1,
    output reg [OFFSET_WIDTH-1:0] out_offset2,
    output reg [OFFSET_WIDTH-1:0] out_offset3
);

    localparam integer DSP_PIPELINE_STAGES = 3;

    reg ingress_active;
    reg [1:0] ingress_sample;
    reg [SLOT_WIDTH-1:0] ingress_slot;
    reg [15:0] ingress_width;
    reg [15:0] ingress_height;
    reg ingress_indexed;
    reg [15:0] ingress_u [0:3];
    reg [15:0] ingress_v [0:3];

    wire accept_request = in_valid && in_ready;
    wire scale_issue_valid = ingress_active;
    wire [1:0] scale_issue_sample = ingress_sample;
    wire [SLOT_WIDTH-1:0] scale_issue_slot = ingress_slot;
    wire [15:0] scale_issue_width = ingress_width;
    wire [15:0] scale_issue_height = ingress_height;
    wire scale_issue_indexed = ingress_indexed;
    reg [15:0] scale_issue_u;
    reg [15:0] scale_issue_v;

    reg [DSP_PIPELINE_STAGES-1:0] scale_meta_valid;
    reg [SLOT_WIDTH-1:0]
        scale_meta_slot [0:DSP_PIPELINE_STAGES-1];
    reg [15:0] scale_meta_width_groups [0:DSP_PIPELINE_STAGES-1];
    reg [1:0] scale_meta_sample [0:DSP_PIPELINE_STAGES-1];
    reg scale_meta_indexed [0:DSP_PIPELINE_STAGES-1];

    wire [31:0] scale_product_u;
    wire [31:0] scale_product_v;
    wire scale_valid_u;
    wire scale_valid_v;
    wire scale_products_valid = scale_valid_u && scale_valid_v;
    wire [15:0] scaled_x = scale_product_u[30:15];
    wire [15:0] scaled_y = scale_product_v[30:15];

    reg [DSP_PIPELINE_STAGES-1:0] row_meta_valid;
    reg [SLOT_WIDTH-1:0]
        row_meta_slot [0:DSP_PIPELINE_STAGES-1];
    reg [15:0] row_meta_x [0:DSP_PIPELINE_STAGES-1];
    reg [1:0] row_meta_y [0:DSP_PIPELINE_STAGES-1];
    reg [1:0] row_meta_sample [0:DSP_PIPELINE_STAGES-1];
    reg row_meta_indexed [0:DSP_PIPELINE_STAGES-1];

    wire [31:0] row_product;
    wire row_valid;
    wire [SLOT_WIDTH-1:0] result_slot =
        row_meta_slot[DSP_PIPELINE_STAGES-1];
    wire [15:0] result_x =
        row_meta_x[DSP_PIPELINE_STAGES-1];
    wire [1:0] result_y =
        row_meta_y[DSP_PIPELINE_STAGES-1];
    wire [1:0] result_sample =
        row_meta_sample[DSP_PIPELINE_STAGES-1];
    wire result_indexed =
        row_meta_indexed[DSP_PIPELINE_STAGES-1];
    wire [OFFSET_WIDTH-1:0] result_offset =
        nearest_texel_offset(row_product, result_x, result_y,
                             result_indexed);

    integer stage_i;
    integer payload_stage_i;

    // The first sample must cross the same register boundary as the other
    // three.  Accept a replacement while sample 3 is issued so this removes
    // the FIFO-to-DSP bypass without adding a steady-state bubble.
    // The parent admission state suppresses in_valid throughout reset. Keep
    // reset out of this ready path so it cannot become a high-fanout enable
    // source for every context payload register in the texture cache.
    assign in_ready = !ingress_active || ingress_sample == 2'd3;

    always @* begin
        case (ingress_sample)
            2'd0: begin
                scale_issue_u = ingress_u[0];
                scale_issue_v = ingress_v[0];
            end
            2'd1: begin
                scale_issue_u = ingress_u[1];
                scale_issue_v = ingress_v[1];
            end
            2'd2: begin
                scale_issue_u = ingress_u[2];
                scale_issue_v = ingress_v[2];
            end
            default: begin
                scale_issue_u = ingress_u[3];
                scale_issue_v = ingress_v[3];
            end
        endcase
    end

    function [OFFSET_WIDTH-1:0] nearest_texel_offset;
        input [31:0] row_group_offset;
        input [15:0] x;
        input [1:0] y_low;
        input indexed;
        begin
            if (indexed)
                nearest_texel_offset =
                    {row_group_offset[29:0], 4'b0000} +
                    {{(OFFSET_WIDTH-18){1'b0}}, x[15:2], 4'b0000} +
                    {{(OFFSET_WIDTH-4){1'b0}}, y_low, x[1:0]};
            else
                nearest_texel_offset =
                    {row_group_offset[27:0], 6'b000000} +
                    {{(OFFSET_WIDTH-20){1'b0}}, x[15:2], 6'b000000} +
                    {{(OFFSET_WIDTH-6){1'b0}}, y_low, x[1:0], 2'b00};
        end
    endfunction

    mygpu_dsp_mul_chunk #(
        .A_WIDTH(16), .B_WIDTH(16)
    ) scale_u (
        .clk(clk), .resetn(resetn), .in_valid(scale_issue_valid),
        .in_a(scale_issue_u), .in_b(scale_issue_width),
        .out_valid(scale_valid_u), .out_product(scale_product_u)
    );

    mygpu_dsp_mul_chunk #(
        .A_WIDTH(16), .B_WIDTH(16)
    ) scale_v (
        .clk(clk), .resetn(resetn), .in_valid(scale_issue_valid),
        .in_a(scale_issue_v), .in_b(scale_issue_height),
        .out_valid(scale_valid_v), .out_product(scale_product_v)
    );

    mygpu_dsp_mul_chunk #(
        .A_WIDTH(16), .B_WIDTH(16)
    ) row (
        .clk(clk), .resetn(resetn), .in_valid(scale_products_valid),
        .in_a({2'b00, scaled_y[15:2]}),
        .in_b(scale_meta_width_groups[DSP_PIPELINE_STAGES-1]),
        .out_valid(row_valid), .out_product(row_product)
    );

    // Payload is meaningful only alongside the valid pipeline. Keep it out
    // of the reset-controlled process so reset does not become a clock enable
    // for every coordinate and metadata bit in this 480 MHz frontend.
    always @(posedge clk) begin
        for (payload_stage_i = 1;
             payload_stage_i < DSP_PIPELINE_STAGES;
             payload_stage_i = payload_stage_i + 1) begin
            scale_meta_slot[payload_stage_i] <=
                scale_meta_slot[payload_stage_i-1];
            scale_meta_width_groups[payload_stage_i] <=
                scale_meta_width_groups[payload_stage_i-1];
            scale_meta_sample[payload_stage_i] <=
                scale_meta_sample[payload_stage_i-1];
            scale_meta_indexed[payload_stage_i] <=
                scale_meta_indexed[payload_stage_i-1];
            row_meta_slot[payload_stage_i] <=
                row_meta_slot[payload_stage_i-1];
            row_meta_x[payload_stage_i] <=
                row_meta_x[payload_stage_i-1];
            row_meta_y[payload_stage_i] <=
                row_meta_y[payload_stage_i-1];
            row_meta_sample[payload_stage_i] <=
                row_meta_sample[payload_stage_i-1];
            row_meta_indexed[payload_stage_i] <=
                row_meta_indexed[payload_stage_i-1];
        end

        if (accept_request) begin
            ingress_slot <= in_slot;
            ingress_width <= in_texture_width;
            ingress_height <= in_texture_height;
            ingress_indexed <= in_indexed;
            ingress_u[0] <= {1'b0, in_u0[14:0]};
            ingress_v[0] <= {1'b0, in_v0[14:0]};
            ingress_u[1] <= {1'b0, in_u1[14:0]};
            ingress_v[1] <= {1'b0, in_v1[14:0]};
            ingress_u[2] <= {1'b0, in_u2[14:0]};
            ingress_v[2] <= {1'b0, in_v2[14:0]};
            ingress_u[3] <= {1'b0, in_u3[14:0]};
            ingress_v[3] <= {1'b0, in_v3[14:0]};
        end

        if (scale_issue_valid) begin
            scale_meta_slot[0] <= scale_issue_slot;
            scale_meta_width_groups[0] <=
                (scale_issue_width + 16'd3) >> 2;
            scale_meta_sample[0] <= scale_issue_sample;
            scale_meta_indexed[0] <= scale_issue_indexed;
        end

        if (scale_products_valid) begin
            row_meta_slot[0] <=
                scale_meta_slot[DSP_PIPELINE_STAGES-1];
            row_meta_x[0] <= scaled_x;
            row_meta_y[0] <= scaled_y[1:0];
            row_meta_sample[0] <=
                scale_meta_sample[DSP_PIPELINE_STAGES-1];
            row_meta_indexed[0] <=
                scale_meta_indexed[DSP_PIPELINE_STAGES-1];
        end

        if (row_valid && row_meta_valid[DSP_PIPELINE_STAGES-1]) begin
            case (result_sample)
                2'd0: out_offset0 <= result_offset;
                2'd1: out_offset1 <= result_offset;
                2'd2: out_offset2 <= result_offset;
                default: begin
                    out_slot <= result_slot;
                    out_offset3 <= result_offset;
                end
            endcase
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            ingress_active <= 1'b0;
            ingress_sample <= 2'd0;
            scale_meta_valid <= {DSP_PIPELINE_STAGES{1'b0}};
            row_meta_valid <= {DSP_PIPELINE_STAGES{1'b0}};
            out_valid <= 1'b0;
        end else begin
            out_valid <= 1'b0;
            scale_meta_valid[0] <= scale_issue_valid;
            row_meta_valid[0] <= scale_products_valid;

            for (stage_i = 1; stage_i < DSP_PIPELINE_STAGES;
                 stage_i = stage_i + 1) begin
                scale_meta_valid[stage_i] <=
                    scale_meta_valid[stage_i-1];
                row_meta_valid[stage_i] <= row_meta_valid[stage_i-1];
            end

            if (accept_request) begin
                ingress_active <= 1'b1;
                ingress_sample <= 2'd0;
            end else if (ingress_active) begin
                if (ingress_sample == 2'd3) begin
                    ingress_active <= 1'b0;
                end else begin
                    ingress_sample <= ingress_sample + 2'd1;
                end
            end

            if (row_valid &&
                row_meta_valid[DSP_PIPELINE_STAGES-1] &&
                result_sample == 2'd3)
                out_valid <= 1'b1;
        end
    end

endmodule
