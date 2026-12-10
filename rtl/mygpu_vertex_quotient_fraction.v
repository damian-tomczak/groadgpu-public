`timescale 1ns / 1ps

// Preserve the rounded signed32 result and encode eight additional fraction
// bits as a signed correction in [-128,128]:
//   round(N*2^24/D) = out_quotient*256 + out_fraction.
// Ties round away from zero, exactly as in the legacy quotient. Reconstruct
// using signed41 arithmetic: INT32_MIN*256 plus a negative correction can
// fall just below signed40's minimum without saturating the legacy result.
module mygpu_vertex_quotient_fraction (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire signed [31:0] in_quotient,
    input wire in_error,
    input wire in_saturated,
    input wire in_negative,
    input wire [31:0] in_rounded_remainder,
    input wire [31:0] in_denominator,
    output reg out_valid,
    output reg signed [31:0] out_quotient,
    output reg out_error,
    output reg out_saturated,
    output reg signed [8:0] out_fraction,
    output reg out_fraction_valid
);
    reg [8:0] valid_q;
    reg [31:0] remainder_q [0:8];
    reg [31:0] denominator_q [0:8];
    reg [7:0] fraction_q [0:8];
    // bit36: old magnitude rounded up; bit35: fraction usable;
    // bit34: negative; bit33: saturated; bit32: error; bits31:0: quotient.
    (* shreg_extract = "no" *) reg [36:0] metadata_q [0:8];
    wire [31:0] half_denominator = {1'b0, in_denominator[31:1]};
    wire [31:0] ceil_half_denominator =
        half_denominator + {31'd0, in_denominator[0]};
    wire old_rounded_up = in_rounded_remainder < half_denominator;
    wire fraction_usable = !in_error && !in_saturated &&
        in_denominator != 32'd0 && in_rounded_remainder < in_denominator;

    always @(posedge clk) begin
        if (!resetn)
            valid_q[0] <= 1'b0;
        else
            valid_q[0] <= in_valid;
        // Remove the old rounding bias. For a rounded-up integer this
        // restores the floor quotient's remainder by adding ceil(D/2).
        remainder_q[0] <= old_rounded_up ?
            in_rounded_remainder + ceil_half_denominator :
            in_rounded_remainder - half_denominator;
        denominator_q[0] <= in_denominator;
        fraction_q[0] <= 8'd0;
        metadata_q[0] <= {old_rounded_up, fraction_usable, in_negative,
                          in_saturated, in_error, in_quotient};
    end

    genvar fraction_bit;
    generate
        for (fraction_bit = 0; fraction_bit < 8; fraction_bit = fraction_bit + 1) begin : restoring_bit
            wire [32:0] shifted_remainder = {remainder_q[fraction_bit], 1'b0};
            wire [32:0] extended_denominator = {1'b0, denominator_q[fraction_bit]};
            wire subtract_denominator = shifted_remainder >= extended_denominator;
            wire [32:0] next_remainder = subtract_denominator ?
                shifted_remainder - extended_denominator : shifted_remainder;
            always @(posedge clk) begin
                if (!resetn)
                    valid_q[fraction_bit + 1] <= 1'b0;
                else
                    valid_q[fraction_bit + 1] <= valid_q[fraction_bit];
                remainder_q[fraction_bit + 1] <= next_remainder[31:0];
                denominator_q[fraction_bit + 1] <= denominator_q[fraction_bit];
                fraction_q[fraction_bit + 1] <=
                    {fraction_q[fraction_bit][6:0], subtract_denominator};
                metadata_q[fraction_bit + 1] <= metadata_q[fraction_bit];
            end
        end
    endgenerate

    wire fraction_round_up = {remainder_q[8], 1'b0} >=
        {1'b0, denominator_q[8]};
    reg round_valid;
    reg signed [9:0] rounded_delta;
    (* shreg_extract = "no" *) reg [36:0] round_metadata;
    wire delta_in_range = rounded_delta >= -10'sd128 &&
        rounded_delta <= 10'sd128;
    always @(posedge clk) begin
        if (!resetn) begin
            round_valid <= 1'b0;
            out_valid <= 1'b0;
            out_fraction_valid <= 1'b0;
            out_fraction <= 9'sd0;
        end else begin
            round_valid <= valid_q[8];
            out_valid <= round_valid;
            out_fraction_valid <= round_valid && round_metadata[35] && delta_in_range;
            out_fraction <= round_valid && round_metadata[35] && delta_in_range ?
                (round_metadata[34] ? -$signed(rounded_delta[8:0]) :
                                      $signed(rounded_delta[8:0])) : 9'sd0;
        end
        rounded_delta <= $signed({2'b00, fraction_q[8]}) +
            $signed({9'd0, fraction_round_up}) -
            (metadata_q[8][36] ? 10'sd256 : 10'sd0);
        round_metadata <= metadata_q[8];
        out_quotient <= round_metadata[31:0];
        out_error <= round_metadata[32];
        out_saturated <= round_metadata[33];
    end
endmodule
