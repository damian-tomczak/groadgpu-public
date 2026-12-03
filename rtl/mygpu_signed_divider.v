`timescale 1ns / 1ps

module mygpu_signed_divider #(
    parameter integer EXTRA_PRECISION = 0
) (
    input wire clk,
    input wire resetn,
    input wire start,
    input wire signed [31:0] numerator_q16_16,
    input wire signed [31:0] denominator_q16_16,
    output reg busy,
    output reg done,
    output reg error,
    output reg saturated,
    output reg signed [31:0] quotient_q16_16,
    output reg signed [8:0] quotient_fraction
);

    localparam integer FRACTION_BITS = EXTRA_PRECISION != 0 ? 8 : 0;
    localparam integer DIVIDEND_BITS = 48 + FRACTION_BITS;
    reg negative_result;
    reg prep_active;
    reg round_active;
    reg [5:0] bit_count;
    reg [DIVIDEND_BITS-1:0] dividend;
    reg [32:0] divisor;
    reg [32:0] remainder;
    reg [DIVIDEND_BITS-1:0] quotient;
    reg round_pending;
    reg final_negative;
    reg [32:0] final_remainder;
    reg [DIVIDEND_BITS-1:0] final_quotient;

    wire input_abs_valid;
    wire [63:0] input_numerator_magnitude;
    wire [63:0] input_denominator_magnitude;
    wire input_negative_result;
    mygpu_abs_pair_pipeline input_magnitude_pipeline (
        .clk(clk),
        .resetn(resetn),
        .in_valid(start && !busy && denominator_q16_16 != 32'sd0),
        .in_a({{32{numerator_q16_16[31]}}, numerator_q16_16}),
        .in_b({{32{denominator_q16_16[31]}}, denominator_q16_16}),
        .out_valid(input_abs_valid),
        .out_abs_a(input_numerator_magnitude),
        .out_abs_b(input_denominator_magnitude),
        .out_sign_xor(input_negative_result)
    );
    // The restoring remainder is always smaller than the 32-bit divisor.
    // Extra fractional dividend bits do not require a wider remainder;
    // one guard bit is sufficient and shortens the per-bit compare/subtract.
    wire [32:0] shifted_remainder =
        {remainder[31:0], dividend[DIVIDEND_BITS-1]};
    wire subtract_divisor = shifted_remainder >= divisor;
    wire [32:0] next_remainder = subtract_divisor ?
        shifted_remainder - divisor : shifted_remainder;
    wire [DIVIDEND_BITS-1:0] next_quotient =
        {quotient[DIVIDEND_BITS-2:0], subtract_divisor};
    wire [33:0] doubled_final_remainder = {final_remainder, 1'b0};
    wire [33:0] extended_divisor = {1'b0, divisor};
    wire round_final_quotient =
        doubled_final_remainder >= extended_divisor;
    // Preserve the original Q16 rounding directly from the exact division,
    // not by rounding the already-rounded Q24 candidate a second time.
    wire round_legacy_quotient = EXTRA_PRECISION != 0 ?
        final_quotient[7] : round_final_quotient;
    wire [47:0] legacy_quotient =
        final_quotient[DIVIDEND_BITS-1:FRACTION_BITS];
    wire signed [9:0] fraction_magnitude_delta =
        $signed({2'b00, final_quotient[7:0]}) +
        $signed({9'd0, round_final_quotient}) -
        (final_quotient[7] ? 10'sd256 : 10'sd0);
    wire signed [9:0] fraction_signed_delta = final_negative ?
        -fraction_magnitude_delta : fraction_magnitude_delta;

    wire rounded_add_valid;
    wire [63:0] rounded_add_result;
    wire [48:0] rounded_quotient_magnitude;
    mygpu_s64_add_pipeline quotient_round_pipeline (
        .clk(clk),
        .resetn(resetn),
        .in_valid(round_pending),
        .in_a({16'd0, legacy_quotient}),
        .in_b({63'd0, round_legacy_quotient}),
        .out_valid(rounded_add_valid),
        .out_value(rounded_add_result)
    );
    assign rounded_quotient_magnitude = rounded_add_result[48:0];
    wire final_rounded_saturated =
        (!final_negative &&
         rounded_quotient_magnitude > 49'h0_7fff_ffff) ||
        (final_negative &&
         rounded_quotient_magnitude > 49'h0_8000_0000);

    function signed [31:0] saturate_quotient;
        input [48:0] magnitude;
        input negative;
        begin
            if (!negative && magnitude > 49'h0_7fff_ffff) begin
                saturate_quotient = 32'sh7fff_ffff;
            end else if (negative && magnitude > 49'h0_8000_0000) begin
                saturate_quotient = 32'sh8000_0000;
            end else if (negative) begin
                saturate_quotient = -$signed(magnitude[31:0]);
            end else begin
                saturate_quotient = $signed(magnitude[31:0]);
            end
        end
    endfunction

    // Busy/pending state is the sole visibility guard for divider payload.
    // Keep the wide iterative datapath and final result off the reset tree.
    always @(posedge clk) begin
        if (start && !busy) begin
            if (denominator_q16_16 == 32'sd0) begin
                quotient_q16_16 <= 32'sd0;
                quotient_fraction <= 9'sd0;
            end
        end else if (input_abs_valid) begin
            negative_result <= input_negative_result;
            dividend <= {input_numerator_magnitude[31:0],
                         {(16 + FRACTION_BITS){1'b0}}};
            divisor <= {1'b0, input_denominator_magnitude[31:0]};
            remainder <= 33'd0;
            quotient <= {DIVIDEND_BITS{1'b0}};
        end else if (rounded_add_valid) begin
            quotient_q16_16 <= saturate_quotient(
                rounded_quotient_magnitude, final_negative);
            quotient_fraction <= EXTRA_PRECISION != 0 &&
                !final_rounded_saturated ? fraction_signed_delta[8:0] :
                                          9'sd0;
        end else if (busy && !prep_active && !round_active) begin
            dividend <= {dividend[DIVIDEND_BITS-2:0], 1'b0};
            remainder <= next_remainder;
            quotient <= next_quotient;
            if (bit_count == 6'd1) begin
                final_remainder <= next_remainder;
                final_quotient <= next_quotient;
                final_negative <= negative_result;
            end
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            busy <= 1'b0;
            done <= 1'b0;
            error <= 1'b0;
            saturated <= 1'b0;
            bit_count <= 6'd0;
            prep_active <= 1'b0;
            round_pending <= 1'b0;
            round_active <= 1'b0;
        end else begin
            done <= 1'b0;
            round_pending <= 1'b0;
            if (start && !busy) begin
                error <= denominator_q16_16 == 32'sd0;
                saturated <= 1'b0;
                if (denominator_q16_16 == 32'sd0) begin
                    done <= 1'b1;
                end else begin
                    busy <= 1'b1;
                    prep_active <= 1'b1;
                    round_active <= 1'b0;
                end
            end else if (input_abs_valid) begin
                prep_active <= 1'b0;
                bit_count <= DIVIDEND_BITS;
            end else if (rounded_add_valid) begin
                busy <= 1'b0;
                done <= 1'b1;
                error <= 1'b0;
                saturated <= final_rounded_saturated;
                round_active <= 1'b0;
            end else if (busy && !prep_active && !round_active) begin
                bit_count <= bit_count - 6'd1;
                if (bit_count == 6'd1) begin
                    round_pending <= 1'b1;
                    round_active <= 1'b1;
                end
            end
        end
    end

endmodule
