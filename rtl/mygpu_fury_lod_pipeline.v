`timescale 1ns / 1ps

// Frequency-oriented Fury-profile LOD selection. The pipeline accepts one
// quad derivative result per clock while keeping the add, max, leading-bit
// classification and mip clamp in separate timing cones.
module mygpu_fury_lod_pipeline #(
    parameter integer SLOT_WIDTH = 2
) (
    input wire clk,
    input wire resetn,
    input wire flush,

    input wire in_valid,
    input wire [SLOT_WIDTH-1:0] in_slot,
    input wire [31:0] in_product0,
    input wire [31:0] in_product1,
    input wire [31:0] in_product2,
    input wire [31:0] in_product3,
    input wire [7:0] in_mip_count,
    input wire [2:0] in_min_filter,
    input wire in_mag_filter_linear,

    output reg out_valid,
    output reg [SLOT_WIDTH-1:0] out_slot,
    output reg [3:0] out_level,
    output reg out_linear
);

    reg sum_valid;
    reg [SLOT_WIDTH-1:0] sum_slot;
    reg [32:0] sum_ddx_squared;
    reg [32:0] sum_ddy_squared;
    reg [7:0] sum_mip_count;
    reg [2:0] sum_min_filter;
    reg sum_mag_filter_linear;

    reg compare_valid;
    reg [SLOT_WIDTH-1:0] compare_slot;
    reg [32:0] compare_ddx_squared;
    reg [32:0] compare_ddy_squared;
    reg compare_select_ddx;
    reg [7:0] compare_mip_count;
    reg [2:0] compare_min_filter;
    reg compare_mag_filter_linear;

    reg max_valid;
    reg [SLOT_WIDTH-1:0] max_slot;
    reg [32:0] max_derivative_squared;
    reg [7:0] max_mip_count;
    reg [2:0] max_min_filter;
    reg max_mag_filter_linear;

    reg bucket_valid;
    reg [SLOT_WIDTH-1:0] bucket_slot;
    reg [7:0] bucket_value;
    reg [5:0] bucket_base;
    reg bucket_minified;
    reg [7:0] bucket_mip_count;
    reg [2:0] bucket_min_filter;
    reg bucket_mag_filter_linear;

    reg msb_valid;
    reg [SLOT_WIDTH-1:0] msb_slot;
    reg [5:0] msb_index;
    reg msb_minified;
    reg [7:0] msb_mip_count;
    reg [2:0] msb_min_filter;
    reg msb_mag_filter_linear;

    reg level_valid;
    reg [SLOT_WIDTH-1:0] level_slot;
    reg [3:0] level_candidate;
    reg [3:0] level_limit;
    reg level_linear;

    function [2:0] highest_bit8;
        input [7:0] value;
        begin
            casez (value)
                8'b1???????: highest_bit8 = 3'd7;
                8'b01??????: highest_bit8 = 3'd6;
                8'b001?????: highest_bit8 = 3'd5;
                8'b0001????: highest_bit8 = 3'd4;
                8'b00001???: highest_bit8 = 3'd3;
                8'b000001??: highest_bit8 = 3'd2;
                8'b0000001?: highest_bit8 = 3'd1;
                default: highest_bit8 = 3'd0;
            endcase
        end
    endfunction

    function [3:0] decode_mip_level;
        input minified;
        input [5:0] highest_bit;
        input [2:0] min_filter;
        begin
            if (!minified || min_filter < 3'd2) begin
                decode_mip_level = 4'd0;
            end else begin
                // max_derivative_squared is 33 bits, so highest_bit is at
                // most 32. Decode floor((highest_bit - 8) / 2) directly and
                // leave descriptor clamping to the following stage.
                case (highest_bit[5:1])
                    5'd4:  decode_mip_level = 4'd0;
                    5'd5:  decode_mip_level = 4'd1;
                    5'd6:  decode_mip_level = 4'd2;
                    5'd7:  decode_mip_level = 4'd3;
                    5'd8:  decode_mip_level = 4'd4;
                    5'd9:  decode_mip_level = 4'd5;
                    5'd10: decode_mip_level = 4'd6;
                    5'd11: decode_mip_level = 4'd7;
                    5'd12: decode_mip_level = 4'd8;
                    5'd13: decode_mip_level = 4'd9;
                    5'd14: decode_mip_level = 4'd10;
                    5'd15: decode_mip_level = 4'd11;
                    5'd16: decode_mip_level = 4'd12;
                    default: decode_mip_level = 4'd0;
                endcase
            end
        end
    endfunction

    function [3:0] mip_level_limit;
        input [7:0] mip_count;
        begin
            if (mip_count <= 8'd1)
                mip_level_limit = 4'd0;
            else if (mip_count >= 8'd16)
                mip_level_limit = 4'd15;
            else
                mip_level_limit = mip_count[3:0] - 1'b1;
        end
    endfunction

    function select_linear_filter;
        input minified;
        input [2:0] min_filter;
        input mag_filter_linear;
        begin
            if (!minified)
                select_linear_filter = mag_filter_linear;
            else
                select_linear_filter = min_filter == 3'd1 ||
                    min_filter == 3'd3 || min_filter == 3'd5;
        end
    endfunction

    always @(posedge clk) begin
        if (!resetn || flush) begin
            sum_valid <= 1'b0;
            compare_valid <= 1'b0;
            max_valid <= 1'b0;
            bucket_valid <= 1'b0;
            msb_valid <= 1'b0;
            level_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            sum_valid <= in_valid;
            compare_valid <= sum_valid;
            max_valid <= compare_valid;
            bucket_valid <= max_valid;
            msb_valid <= bucket_valid;
            level_valid <= msb_valid;
            out_valid <= level_valid;

            if (in_valid) begin
                sum_slot <= in_slot;
                sum_ddx_squared <=
                    {1'b0, in_product0} + {1'b0, in_product1};
                sum_ddy_squared <=
                    {1'b0, in_product2} + {1'b0, in_product3};
                sum_mip_count <= in_mip_count;
                sum_min_filter <= in_min_filter;
                sum_mag_filter_linear <= in_mag_filter_linear;
            end

            if (sum_valid) begin
                compare_slot <= sum_slot;
                compare_ddx_squared <= sum_ddx_squared;
                compare_ddy_squared <= sum_ddy_squared;
                compare_select_ddx <=
                    sum_ddx_squared > sum_ddy_squared;
                compare_mip_count <= sum_mip_count;
                compare_min_filter <= sum_min_filter;
                compare_mag_filter_linear <= sum_mag_filter_linear;
            end

            if (compare_valid) begin
                max_slot <= compare_slot;
                max_derivative_squared <= compare_select_ddx ?
                    compare_ddx_squared : compare_ddy_squared;
                max_mip_count <= compare_mip_count;
                max_min_filter <= compare_min_filter;
                max_mag_filter_linear <= compare_mag_filter_linear;
            end

            if (max_valid) begin
                bucket_slot <= max_slot;
                bucket_minified <= max_derivative_squared > 33'd256;
                bucket_mip_count <= max_mip_count;
                bucket_min_filter <= max_min_filter;
                bucket_mag_filter_linear <= max_mag_filter_linear;
                if (max_derivative_squared[32]) begin
                    bucket_value <= {7'd0, max_derivative_squared[32]};
                    bucket_base <= 6'd32;
                end else if (|max_derivative_squared[31:24]) begin
                    bucket_value <= max_derivative_squared[31:24];
                    bucket_base <= 6'd24;
                end else if (|max_derivative_squared[23:16]) begin
                    bucket_value <= max_derivative_squared[23:16];
                    bucket_base <= 6'd16;
                end else if (|max_derivative_squared[15:8]) begin
                    bucket_value <= max_derivative_squared[15:8];
                    bucket_base <= 6'd8;
                end else begin
                    bucket_value <= max_derivative_squared[7:0];
                    bucket_base <= 6'd0;
                end
            end

            if (bucket_valid) begin
                msb_slot <= bucket_slot;
                msb_index <= bucket_base + highest_bit8(bucket_value);
                msb_minified <= bucket_minified;
                msb_mip_count <= bucket_mip_count;
                msb_min_filter <= bucket_min_filter;
                msb_mag_filter_linear <= bucket_mag_filter_linear;
            end

            if (msb_valid) begin
                level_slot <= msb_slot;
                level_candidate <= decode_mip_level(
                    msb_minified, msb_index, msb_min_filter);
                level_limit <= mip_level_limit(msb_mip_count);
                level_linear <= select_linear_filter(
                    msb_minified, msb_min_filter,
                    msb_mag_filter_linear);
            end

            // Keep the result registers free of data-dependent clock enables.
            // The registered candidate/limit comparison is the only remaining
            // mip-selection logic in this cycle.
            out_slot <= level_slot;
            out_level <= level_candidate > level_limit ?
                level_limit : level_candidate;
            out_linear <= level_linear;
        end
    end

endmodule
