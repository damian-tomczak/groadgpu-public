`timescale 1ns / 1ps

module mygpu_vertex_quotient_lane #(
    parameter integer EXTRA_PRECISION = 0
) (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire signed [31:0] in_numerator,
    input wire [32:0] in_reciprocal_q32,
    input wire [31:0] in_denominator,
    input wire [4:0] in_denominator_exponent,
    output wire out_valid,
    output wire out_error,
    output wire out_saturated,
    output wire signed [31:0] out_quotient,
    output wire signed [8:0] out_fraction,
    output wire out_fraction_valid
);

    localparam integer MUL_LATENCY = 7;

    wire numerator_negative = in_numerator[31];
    wire [31:0] numerator_magnitude = numerator_negative ?
        (~in_numerator + 32'd1) : in_numerator;

    wire approximate_valid;
    wire [64:0] approximate_product;
    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32),
        .B_WIDTH(33),
        .SIGNED_MULTIPLY(0)
    ) approximate_multiply (
        .clk(clk),
        .resetn(resetn),
        .in_valid(in_valid),
        .in_a(numerator_magnitude),
        .in_b(in_reciprocal_q32),
        .out_valid(approximate_valid),
        .out_product(approximate_product)
    );

    wire [69:0] approximate_meta_in = {
        numerator_negative, in_denominator_exponent,
        in_denominator, numerator_magnitude
    };
    wire [69:0] approximate_meta_out;
    mygpu_pipeline_delay #(
        .WIDTH(70),
        .DEPTH(MUL_LATENCY)
    ) approximate_meta_delay (
        .clk(clk),
        .in_data(approximate_meta_in),
        .out_data(approximate_meta_out)
    );

    wire [31:0] approximate_meta_numerator =
        approximate_meta_out[31:0];
    wire [31:0] approximate_meta_denominator =
        approximate_meta_out[63:32];
    wire [4:0] approximate_meta_exponent =
        approximate_meta_out[68:64];
    wire approximate_meta_negative = approximate_meta_out[69];
    wire [32:0] positive_limit_plus_one = 33'h080000000;
    wire [32:0] negative_limit_plus_one = 33'h080000001;

    // Q16 rounding used to be expressed as one variable 66-bit add followed
    // by a barrel shift. Split the identity
    //   (product + 2^(shift-1)) >> shift
    // into a low/high barrel shift and a final one-bit increment. This keeps
    // every arithmetic boundary short enough for the 400 MHz geometry clock.
    wire [49:0] approximate_pre_shift_next = approximate_product >>
        (6'd15 + {3'd0, approximate_meta_exponent[2:0]});
    reg approximate_pre_valid;
    reg [49:0] approximate_pre_shift;
    reg [1:0] approximate_pre_exponent_high;
    reg [31:0] approximate_pre_numerator;
    reg [31:0] approximate_pre_denominator;
    reg approximate_pre_negative;

    wire [49:0] approximate_base_shift_next = approximate_pre_shift >>
        {approximate_pre_exponent_high, 3'b000};
    reg approximate_base_valid;
    reg [31:0] approximate_base_magnitude;
    reg approximate_base_overflow;
    reg approximate_base_round_up;
    reg [31:0] approximate_base_numerator;
    reg [31:0] approximate_base_denominator;
    reg approximate_base_negative;

    wire [32:0] approximate_rounded_next =
        {1'b0, approximate_base_magnitude} +
        {{32{1'b0}}, approximate_base_round_up};
    reg approximate_stage_valid;
    reg [31:0] approximate_stage_magnitude;
    reg approximate_stage_overflow;
    reg [31:0] approximate_stage_numerator;
    reg [31:0] approximate_stage_denominator;
    reg approximate_stage_negative;

    wire approximate_stage_force_next = approximate_stage_overflow ||
        {1'b0, approximate_stage_magnitude} >
        (approximate_stage_negative ?
            negative_limit_plus_one : positive_limit_plus_one);

    reg correction_issue_valid;
    reg [32:0] correction_issue_value;
    reg [31:0] correction_issue_numerator;
    reg [31:0] correction_issue_denominator;
    reg correction_issue_negative;
    reg correction_issue_force;

    wire correction_valid;
    wire [63:0] correction_product;
    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32),
        .B_WIDTH(32),
        .SIGNED_MULTIPLY(0)
    ) correction_multiply (
        .clk(clk),
        .resetn(resetn),
        .in_valid(correction_issue_valid),
        .in_a(correction_issue_value[31:0]),
        .in_b(correction_issue_denominator),
        .out_valid(correction_valid),
        .out_product(correction_product)
    );

    wire [97:0] correction_meta_in = {
        correction_issue_force, correction_issue_negative,
        correction_issue_denominator, correction_issue_numerator,
        correction_issue_value[31:0]
    };
    wire [97:0] correction_meta_out;
    mygpu_pipeline_delay #(
        .WIDTH(98),
        .DEPTH(MUL_LATENCY)
    ) correction_meta_delay (
        .clk(clk),
        .in_data(correction_meta_in),
        .out_data(correction_meta_out)
    );

    wire [31:0] correction_meta_approximate =
        correction_meta_out[31:0];
    wire [31:0] correction_meta_numerator =
        correction_meta_out[63:32];
    wire [31:0] correction_meta_denominator =
        correction_meta_out[95:64];
    wire correction_meta_negative = correction_meta_out[96];
    wire correction_meta_force = correction_meta_out[97];
    /*
     * Compare product against the rounded target without a 65/66-bit carry
     * chain.  The target is numerator*2^16 + denominator/2.  Build it in
     * 16-bit limbs, then form both unsigned differences one limb per cycle.
     * The resulting magnitude only needs 16/17-bit comparisons against D and
     * 2*D.  This is deliberately deeper but remains one token per clock.
     */
    wire [16:0] correction_target_limb1_next =
        {1'b0, correction_meta_numerator[15:0]} +
        {2'b00, correction_meta_denominator[31:17]};
    wire [65:0] correction_meta_payload = {
        correction_meta_force,
        correction_meta_negative,
        correction_meta_denominator,
        correction_meta_approximate
    };

    reg correction_target_low_valid;
    reg [63:0] correction_target_low_product;
    reg [15:0] correction_target_low_limb0;
    reg [16:0] correction_target_low_limb1;
    reg [15:0] correction_target_low_numerator_high;
    reg [65:0] correction_target_low_meta;

    wire [16:0] correction_target_limb2_next =
        {1'b0, correction_target_low_numerator_high} +
        {16'd0, correction_target_low_limb1[16]};
    wire [63:0] correction_target_next = {
        15'd0,
        correction_target_limb2_next,
        correction_target_low_limb1[15:0],
        correction_target_low_limb0
    };

    reg correction_target_valid;
    reg [63:0] correction_target;
    reg [63:0] correction_target_product;
    reg [65:0] correction_target_meta;

    wire [16:0] correction_pmt_limb0_next =
        {1'b0, correction_target_product[15:0]} -
        {1'b0, correction_target[15:0]};
    wire [16:0] correction_tmp_limb0_next =
        {1'b0, correction_target[15:0]} -
        {1'b0, correction_target_product[15:0]};
    reg correction_diff0_valid;
    reg [15:0] correction_diff0_pmt_low;
    reg correction_diff0_pmt_borrow;
    reg [15:0] correction_diff0_tmp_low;
    reg correction_diff0_tmp_borrow;
    reg [47:0] correction_diff0_product_high;
    reg [47:0] correction_diff0_target_high;
    reg [65:0] correction_diff0_meta;

    wire [16:0] correction_pmt_limb1_next =
        {1'b0, correction_diff0_product_high[15:0]} -
        {1'b0, correction_diff0_target_high[15:0]} -
        correction_diff0_pmt_borrow;
    wire [16:0] correction_tmp_limb1_next =
        {1'b0, correction_diff0_target_high[15:0]} -
        {1'b0, correction_diff0_product_high[15:0]} -
        correction_diff0_tmp_borrow;
    reg correction_diff1_valid;
    reg [31:0] correction_diff1_pmt_low;
    reg correction_diff1_pmt_borrow;
    reg [31:0] correction_diff1_tmp_low;
    reg correction_diff1_tmp_borrow;
    reg [31:0] correction_diff1_product_high;
    reg [31:0] correction_diff1_target_high;
    reg [65:0] correction_diff1_meta;

    wire [16:0] correction_pmt_limb2_next =
        {1'b0, correction_diff1_product_high[15:0]} -
        {1'b0, correction_diff1_target_high[15:0]} -
        correction_diff1_pmt_borrow;
    wire [16:0] correction_tmp_limb2_next =
        {1'b0, correction_diff1_target_high[15:0]} -
        {1'b0, correction_diff1_product_high[15:0]} -
        correction_diff1_tmp_borrow;
    reg correction_diff2_valid;
    reg [47:0] correction_diff2_pmt_low;
    reg correction_diff2_pmt_borrow;
    reg [47:0] correction_diff2_tmp_low;
    reg correction_diff2_tmp_borrow;
    reg [15:0] correction_diff2_product_high;
    reg [15:0] correction_diff2_target_high;
    reg [65:0] correction_diff2_meta;

    wire [16:0] correction_pmt_limb3_next =
        {1'b0, correction_diff2_product_high} -
        {1'b0, correction_diff2_target_high} -
        correction_diff2_pmt_borrow;
    wire [16:0] correction_tmp_limb3_next =
        {1'b0, correction_diff2_target_high} -
        {1'b0, correction_diff2_product_high} -
        correction_diff2_tmp_borrow;
    reg correction_diff3_valid;
    reg [63:0] correction_diff3_pmt;
    reg [63:0] correction_diff3_tmp;
    reg correction_diff3_product_less;
    reg [65:0] correction_diff3_meta;

    reg correction_magnitude_valid;
    reg [63:0] correction_magnitude;
    reg correction_product_less;
    reg [65:0] correction_magnitude_meta;

    wire [31:0] correction_magnitude_denominator =
        correction_magnitude_meta[63:32];
    wire correction_magnitude_nonzero = |correction_magnitude;
    wire correction_magnitude_gt_denominator =
        |correction_magnitude[63:32] ||
        correction_magnitude[31:16] >
            correction_magnitude_denominator[31:16] ||
        (correction_magnitude[31:16] ==
             correction_magnitude_denominator[31:16] &&
         correction_magnitude[15:0] >
             correction_magnitude_denominator[15:0]);
    wire correction_magnitude_ge_denominator =
        correction_magnitude_gt_denominator ||
        (correction_magnitude[63:32] == 32'd0 &&
         correction_magnitude[31:0] == correction_magnitude_denominator);
    wire [32:0] correction_two_denominators =
        {correction_magnitude_denominator, 1'b0};
    wire correction_magnitude_ge_two_denominators =
        |correction_magnitude[63:33] ||
        correction_magnitude[32:16] >
            correction_two_denominators[32:16] ||
        (correction_magnitude[32:16] ==
             correction_two_denominators[32:16] &&
         correction_magnitude[15:0] >=
             correction_two_denominators[15:0]);
    wire correction_adjust_down =
        !correction_product_less && correction_magnitude_nonzero;
    wire correction_adjust_up =
        correction_product_less && correction_magnitude_ge_denominator;
    wire correction_bound_error = correction_adjust_down ?
        correction_magnitude_gt_denominator :
        correction_adjust_up && correction_magnitude_ge_two_denominators;

    reg correction_decision_valid;
    reg correction_decision_adjust_down;
    reg correction_decision_adjust_up;
    reg correction_decision_bound_error;
    reg [31:0] correction_decision_approximate;
    reg correction_decision_negative;
    reg correction_decision_force;
    reg [31:0] correction_decision_rounded_remainder;
    reg [31:0] correction_decision_denominator;

    wire [32:0] correction_adjusted_next = correction_decision_force ?
        {1'b1, 32'hffff_ffff} :
        correction_decision_adjust_down ?
            (correction_decision_approximate == 32'd0 ? 33'd0 :
                {1'b0, correction_decision_approximate} - 33'd1) :
        correction_decision_adjust_up ?
            {1'b0, correction_decision_approximate} + 33'd1 :
            {1'b0, correction_decision_approximate};

    reg correction_adjust_valid;
    reg [32:0] correction_adjusted;
    reg correction_adjust_error;
    reg correction_adjust_negative;
    reg correction_adjust_force;
    reg [31:0] correction_adjust_rounded_remainder;
    reg [31:0] correction_adjust_denominator;

    reg correction_clamp_valid;
    reg [31:0] correction_clamp_magnitude;
    reg correction_clamp_negative;
    reg correction_clamp_error;
    reg correction_clamp_saturated;
    reg [31:0] correction_clamp_rounded_remainder;
    reg [31:0] correction_clamp_denominator;

    reg result_valid;
    reg result_error;
    reg result_saturated;
    reg signed [31:0] result_quotient;
    reg [31:0] result_rounded_remainder;
    reg [31:0] result_denominator;
    reg result_negative;
    wire [32:0] correction_signed_limit = correction_adjust_negative ?
        33'h080000000 : 33'h07fffffff;

    always @(posedge clk) begin
        if (!resetn) begin
            approximate_pre_valid <= 1'b0;
            approximate_base_valid <= 1'b0;
            approximate_stage_valid <= 1'b0;
            correction_issue_valid <= 1'b0;
            correction_target_low_valid <= 1'b0;
            correction_target_valid <= 1'b0;
            correction_diff0_valid <= 1'b0;
            correction_diff1_valid <= 1'b0;
            correction_diff2_valid <= 1'b0;
            correction_diff3_valid <= 1'b0;
            correction_magnitude_valid <= 1'b0;
            correction_decision_valid <= 1'b0;
            correction_adjust_valid <= 1'b0;
            correction_clamp_valid <= 1'b0;
            result_valid <= 1'b0;
        end else begin
            approximate_pre_valid <= approximate_valid;
            approximate_base_valid <= approximate_pre_valid;
            approximate_stage_valid <= approximate_base_valid;
            correction_issue_valid <= approximate_stage_valid;
            correction_target_low_valid <= correction_valid;
            correction_target_valid <= correction_target_low_valid;
            correction_diff0_valid <= correction_target_valid;
            correction_diff1_valid <= correction_diff0_valid;
            correction_diff2_valid <= correction_diff1_valid;
            correction_diff3_valid <= correction_diff2_valid;
            correction_magnitude_valid <= correction_diff3_valid;
            correction_decision_valid <= correction_magnitude_valid;
            correction_adjust_valid <= correction_decision_valid;
            correction_clamp_valid <= correction_adjust_valid;
            result_valid <= correction_clamp_valid;
        end
    end

    // Quotient payload is meaningful only with its matching valid bit. Keep
    // these wide registers independent of reset so the local reset tree drives
    // seven control bits rather than every correction datapath register.
    always @(posedge clk) begin
        approximate_pre_shift <= approximate_pre_shift_next;
        approximate_pre_exponent_high <= approximate_meta_exponent[4:3];
        approximate_pre_numerator <= approximate_meta_numerator;
        approximate_pre_denominator <= approximate_meta_denominator;
        approximate_pre_negative <= approximate_meta_negative;

        approximate_base_magnitude <= approximate_base_shift_next[32:1];
        approximate_base_overflow <=
            |approximate_base_shift_next[49:33];
        approximate_base_round_up <= approximate_base_shift_next[0];
        approximate_base_numerator <= approximate_pre_numerator;
        approximate_base_denominator <= approximate_pre_denominator;
        approximate_base_negative <= approximate_pre_negative;

        approximate_stage_magnitude <= approximate_rounded_next[31:0];
        approximate_stage_overflow <= approximate_base_overflow ||
            approximate_rounded_next[32];
        approximate_stage_numerator <= approximate_base_numerator;
        approximate_stage_denominator <= approximate_base_denominator;
        approximate_stage_negative <= approximate_base_negative;

        if (approximate_stage_valid) begin
            correction_issue_value <= {
                approximate_stage_overflow, approximate_stage_magnitude
            };
            correction_issue_numerator <= approximate_stage_numerator;
            correction_issue_denominator <= approximate_stage_denominator;
            correction_issue_negative <= approximate_stage_negative;
            correction_issue_force <= approximate_stage_force_next;
        end

        if (correction_valid) begin
            correction_target_low_product <= correction_product;
            correction_target_low_limb0 <=
                correction_meta_denominator[16:1];
            correction_target_low_limb1 <=
                correction_target_limb1_next;
            correction_target_low_numerator_high <=
                correction_meta_numerator[31:16];
            correction_target_low_meta <= correction_meta_payload;
        end

        if (correction_target_low_valid) begin
            correction_target <= correction_target_next;
            correction_target_product <= correction_target_low_product;
            correction_target_meta <= correction_target_low_meta;
        end

        if (correction_target_valid) begin
            correction_diff0_pmt_low <= correction_pmt_limb0_next[15:0];
            correction_diff0_pmt_borrow <= correction_pmt_limb0_next[16];
            correction_diff0_tmp_low <= correction_tmp_limb0_next[15:0];
            correction_diff0_tmp_borrow <= correction_tmp_limb0_next[16];
            correction_diff0_product_high <= correction_target_product[63:16];
            correction_diff0_target_high <= correction_target[63:16];
            correction_diff0_meta <= correction_target_meta;
        end

        if (correction_diff0_valid) begin
            correction_diff1_pmt_low <= {
                correction_pmt_limb1_next[15:0],
                correction_diff0_pmt_low
            };
            correction_diff1_pmt_borrow <= correction_pmt_limb1_next[16];
            correction_diff1_tmp_low <= {
                correction_tmp_limb1_next[15:0],
                correction_diff0_tmp_low
            };
            correction_diff1_tmp_borrow <= correction_tmp_limb1_next[16];
            correction_diff1_product_high <=
                correction_diff0_product_high[47:16];
            correction_diff1_target_high <=
                correction_diff0_target_high[47:16];
            correction_diff1_meta <= correction_diff0_meta;
        end

        if (correction_diff1_valid) begin
            correction_diff2_pmt_low <= {
                correction_pmt_limb2_next[15:0],
                correction_diff1_pmt_low
            };
            correction_diff2_pmt_borrow <= correction_pmt_limb2_next[16];
            correction_diff2_tmp_low <= {
                correction_tmp_limb2_next[15:0],
                correction_diff1_tmp_low
            };
            correction_diff2_tmp_borrow <= correction_tmp_limb2_next[16];
            correction_diff2_product_high <=
                correction_diff1_product_high[31:16];
            correction_diff2_target_high <=
                correction_diff1_target_high[31:16];
            correction_diff2_meta <= correction_diff1_meta;
        end

        if (correction_diff2_valid) begin
            correction_diff3_pmt <= {
                correction_pmt_limb3_next[15:0],
                correction_diff2_pmt_low
            };
            correction_diff3_tmp <= {
                correction_tmp_limb3_next[15:0],
                correction_diff2_tmp_low
            };
            correction_diff3_product_less <=
                correction_pmt_limb3_next[16];
            correction_diff3_meta <= correction_diff2_meta;
        end

        if (correction_diff3_valid) begin
            correction_magnitude <= correction_diff3_product_less ?
                correction_diff3_tmp : correction_diff3_pmt;
            correction_product_less <= correction_diff3_product_less;
            correction_magnitude_meta <= correction_diff3_meta;
        end

        if (correction_magnitude_valid) begin
            correction_decision_adjust_down <= correction_adjust_down;
            correction_decision_adjust_up <= correction_adjust_up;
            correction_decision_bound_error <= correction_bound_error;
            correction_decision_approximate <=
                correction_magnitude_meta[31:0];
            correction_decision_negative <= correction_magnitude_meta[64];
            correction_decision_force <= correction_magnitude_meta[65];
            // T = abs(N)*2^16 + floor(D/2), m = round(abs(N)*2^16/D).
            // After the existing +/-1 correction, T-m*D is in [0,D).
            // Recover that remainder without another quotient*D multiply.
            // Failed/forced corrections are never exposed as extra precision.
            correction_decision_rounded_remainder <= correction_adjust_down ?
                correction_magnitude_denominator - correction_magnitude[31:0] :
                correction_adjust_up ?
                    correction_magnitude[31:0] - correction_magnitude_denominator :
                    correction_magnitude[31:0];
            correction_decision_denominator <= correction_magnitude_denominator;
        end

        if (correction_decision_valid) begin
            correction_adjusted <= {
                correction_decision_bound_error ||
                    correction_adjusted_next[32],
                correction_adjusted_next[31:0]
            };
            correction_adjust_error <=
                !correction_decision_force &&
                correction_decision_bound_error;
            correction_adjust_negative <= correction_decision_negative;
            correction_adjust_force <= correction_decision_force;
            correction_adjust_rounded_remainder <=
                correction_decision_rounded_remainder;
            correction_adjust_denominator <= correction_decision_denominator;
        end

        if (correction_adjust_valid) begin
            correction_clamp_error <= !correction_adjust_force &&
                (correction_adjust_error || correction_adjusted[32]);
            correction_clamp_saturated <= correction_adjust_force ||
                correction_adjusted > correction_signed_limit;
            correction_clamp_magnitude <=
                correction_adjusted > correction_signed_limit ?
                    correction_signed_limit[31:0] :
                    correction_adjusted[31:0];
            correction_clamp_negative <= correction_adjust_negative;
            correction_clamp_rounded_remainder <=
                correction_adjust_rounded_remainder;
            correction_clamp_denominator <= correction_adjust_denominator;
        end

        if (correction_clamp_valid) begin
            result_error <= correction_clamp_error;
            result_saturated <= correction_clamp_saturated;
            result_quotient <= correction_clamp_negative ?
                -$signed(correction_clamp_magnitude) :
                $signed(correction_clamp_magnitude);
            result_rounded_remainder <= correction_clamp_rounded_remainder;
            result_denominator <= correction_clamp_denominator;
            result_negative <= correction_clamp_negative;
        end
    end

    generate
        if (EXTRA_PRECISION != 0) begin : extended_quotient
            // Eleven additional clocks; the legacy result and its status
            // travel with the fraction. Total enabled lane latency is 40.
            mygpu_vertex_quotient_fraction fraction_pipeline (
                .clk(clk), .resetn(resetn), .in_valid(result_valid),
                .in_quotient(result_quotient), .in_error(result_error),
                .in_saturated(result_saturated), .in_negative(result_negative),
                .in_rounded_remainder(result_rounded_remainder),
                .in_denominator(result_denominator),
                .out_valid(out_valid), .out_quotient(out_quotient),
                .out_error(out_error), .out_saturated(out_saturated),
                .out_fraction(out_fraction), .out_fraction_valid(out_fraction_valid)
            );
        end else begin : legacy_quotient
            assign out_valid = result_valid;
            assign out_error = result_error;
            assign out_saturated = result_saturated;
            assign out_quotient = result_quotient;
            assign out_fraction = 9'sd0;
            assign out_fraction_valid = 1'b0;
        end
    endgenerate

endmodule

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

module mygpu_vertex_transform_stream #(
    parameter integer RESULT_FIFO_DEPTH = 64,
    parameter integer RESULT_PTR_WIDTH = $clog2(RESULT_FIFO_DEPTH),
    parameter integer RESULT_COUNT_WIDTH = $clog2(RESULT_FIFO_DEPTH + 1)
) (
    input wire clk,
    input wire resetn,

    input wire in_valid,
    output wire in_ready,
    input wire [31:0] in_tag,
    input wire signed [31:0] in_x_q16_16,
    input wire signed [31:0] in_y_q16_16,
    input wire signed [31:0] in_z_q16_16,
    input wire signed [31:0] in_u_q17_15,
    input wire signed [31:0] in_v_q17_15,
    input wire [31:0] in_color,
    input wire [31:0] in_flags,
    input wire [511:0] in_mvp_q16_16,
    input wire signed [31:0] in_viewport_x,
    input wire signed [31:0] in_viewport_y,
    input wire signed [31:0] in_viewport_width,
    input wire signed [31:0] in_viewport_height,
    input wire signed [31:0] in_depth_range_near_q16_16,
    input wire signed [31:0] in_depth_range_far_q16_16,

    output wire out_valid,
    input wire out_ready,
    output wire [31:0] out_tag,
    output wire [31:0] out_color,
    output wire [31:0] out_flags,
    output wire signed [31:0] out_source_u,
    output wire signed [31:0] out_source_v,
    output wire signed [15:0] out_screen_x,
    output wire signed [15:0] out_screen_y,
    output wire signed [31:0] out_screen_z,
    output wire [5:0] out_clip_outcode,
    output wire signed [31:0] out_clip_x,
    output wire signed [31:0] out_clip_y,
    output wire signed [31:0] out_clip_z,
    output wire signed [31:0] out_clip_w,
    output wire signed [31:0] out_inv_w,
    output wire signed [31:0] out_u_over_w,
    output wire signed [31:0] out_v_over_w,
    output wire out_error,
    output wire out_clip_coord_saturation_event,
    output wire out_uv_saturation_event
);

    // Local reset release keeps the vertex/reciprocal BRAM controls off the
    // device-wide GPU reset net. Functional data remains hidden until the
    // local valid state is released two clocks later.
    reg reset_release_q;
    (* max_fanout = 128 *) reg resetn_local_q;
    wire resetn_local = resetn_local_q;

    always @(posedge clk) begin
        if (!resetn) begin
            reset_release_q <= 1'b0;
            resetn_local_q <= 1'b0;
        end else begin
            reset_release_q <= 1'b1;
            resetn_local_q <= reset_release_q;
        end
    end

    localparam integer SCREEN_FRACTION_BITS = 4;
    localparam integer MATRIX_META_DEPTH = 8;
    localparam integer RECIP_META_DEPTH = 32;
    localparam integer QUOTIENT_META_DEPTH = 16;
    localparam integer TERM_FIFO_DEPTH = 16;

    function signed [31:0] q32_to_q16_saturated;
        input signed [64:0] value;
        reg [65:0] magnitude;
        reg [65:0] rounded_magnitude;
        begin
            magnitude = value[64] ?
                (~{value[64], value} + 66'd1) : {1'b0, value};
            rounded_magnitude = (magnitude + 66'd32768) >> 16;
            if (!value[64] &&
                rounded_magnitude > 66'h0_0000_0000_7fff_ffff)
                q32_to_q16_saturated = 32'sh7fff_ffff;
            else if (value[64] &&
                     rounded_magnitude > 66'h0_0000_0000_8000_0000)
                q32_to_q16_saturated = 32'sh8000_0000;
            else if (value[64])
                q32_to_q16_saturated =
                    -$signed(rounded_magnitude[31:0]);
            else
                q32_to_q16_saturated =
                    $signed(rounded_magnitude[31:0]);
        end
    endfunction

    function signed [63:0] round_shift_13;
        input signed [63:0] value;
        reg [64:0] magnitude;
        reg [64:0] rounded_magnitude;
        begin
            magnitude = value[63] ?
                (~{value[63], value} + 65'd1) : {1'b0, value};
            rounded_magnitude = (magnitude + 65'd4096) >> 13;
            round_shift_13 = value[63] ?
                -$signed(rounded_magnitude[63:0]) :
                $signed(rounded_magnitude[63:0]);
        end
    endfunction

    function signed [63:0] round_shift_8;
        input signed [63:0] value;
        reg [64:0] magnitude;
        reg [64:0] rounded_magnitude;
        begin
            magnitude = value[63] ?
                (~{value[63], value} + 65'd1) : {1'b0, value};
            rounded_magnitude = (magnitude + 65'd128) >> 8;
            round_shift_8 = value[63] ?
                -$signed(rounded_magnitude[63:0]) :
                $signed(rounded_magnitude[63:0]);
        end
    endfunction

    function signed [15:0] screen_coord_saturated;
        input signed [63:0] value;
        begin
            if (value > 64'sd32767)
                screen_coord_saturated = 16'sh7fff;
            else if (value < -64'sd32768)
                screen_coord_saturated = 16'sh8000;
            else
                screen_coord_saturated = value[15:0];
        end
    endfunction

    function signed [31:0] depth_coord_saturated;
        input signed [63:0] value;
        begin
            if (value > 64'sh0000_0000_7fff_ffff)
                depth_coord_saturated = 32'sh7fff_ffff;
            else if (value < -64'sh0000_0000_8000_0000)
                depth_coord_saturated = 32'sh8000_0000;
            else
                depth_coord_saturated = value[31:0];
        end
    endfunction

    function [5:0] clip_outcode_for;
        input signed [31:0] clip_x;
        input signed [31:0] clip_y;
        input signed [31:0] clip_z;
        input signed [31:0] clip_w;
        reg signed [31:0] negative_w;
        begin
            negative_w = -clip_w;
            clip_outcode_for = {
                clip_z > clip_w,
                clip_z < negative_w,
                clip_y > clip_w,
                clip_y < negative_w,
                clip_x > clip_w,
                clip_x < negative_w
            };
        end
    endfunction

    reg issue_active;
    reg [1:0] issue_term;
    reg signed [31:0] issue_x;
    reg signed [31:0] issue_y;
    reg signed [31:0] issue_z;
    reg [511:0] issue_mvp;
    reg [RESULT_COUNT_WIDTH-1:0] reserved_count;

    wire result_pop;
    wire accept = in_valid && in_ready;
    wire result_capacity =
        reserved_count < RESULT_FIFO_DEPTH;
    assign in_ready = resetn_local && result_capacity &&
        (!issue_active || issue_term == 2'd2);

    reg signed [31:0] matrix_coord;
    reg signed [31:0] matrix_coefficient0;
    reg signed [31:0] matrix_coefficient1;
    reg signed [31:0] matrix_coefficient2;
    reg signed [31:0] matrix_coefficient3;
    always @* begin
        case (issue_term)
            2'd0: begin
                matrix_coord = issue_x;
                matrix_coefficient0 = issue_mvp[0 * 32 +: 32];
                matrix_coefficient1 = issue_mvp[4 * 32 +: 32];
                matrix_coefficient2 = issue_mvp[8 * 32 +: 32];
                matrix_coefficient3 = issue_mvp[12 * 32 +: 32];
            end
            2'd1: begin
                matrix_coord = issue_y;
                matrix_coefficient0 = issue_mvp[1 * 32 +: 32];
                matrix_coefficient1 = issue_mvp[5 * 32 +: 32];
                matrix_coefficient2 = issue_mvp[9 * 32 +: 32];
                matrix_coefficient3 = issue_mvp[13 * 32 +: 32];
            end
            default: begin
                matrix_coord = issue_z;
                matrix_coefficient0 = issue_mvp[2 * 32 +: 32];
                matrix_coefficient1 = issue_mvp[6 * 32 +: 32];
                matrix_coefficient2 = issue_mvp[10 * 32 +: 32];
                matrix_coefficient3 = issue_mvp[14 * 32 +: 32];
            end
        endcase
    end

    wire matrix_issue_valid = issue_active;
    wire matrix_product_valid0;
    wire matrix_product_valid1;
    wire matrix_product_valid2;
    wire matrix_product_valid3;
    wire [63:0] matrix_product0;
    wire [63:0] matrix_product1;
    wire [63:0] matrix_product2;
    wire [63:0] matrix_product3;

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(32), .SIGNED_MULTIPLY(1)
    ) matrix_multiply0 (
        .clk(clk), .resetn(resetn_local), .in_valid(matrix_issue_valid),
        .in_a(matrix_coord), .in_b(matrix_coefficient0),
        .out_valid(matrix_product_valid0), .out_product(matrix_product0)
    );
    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(32), .SIGNED_MULTIPLY(1)
    ) matrix_multiply1 (
        .clk(clk), .resetn(resetn_local), .in_valid(matrix_issue_valid),
        .in_a(matrix_coord), .in_b(matrix_coefficient1),
        .out_valid(matrix_product_valid1), .out_product(matrix_product1)
    );
    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(32), .SIGNED_MULTIPLY(1)
    ) matrix_multiply2 (
        .clk(clk), .resetn(resetn_local), .in_valid(matrix_issue_valid),
        .in_a(matrix_coord), .in_b(matrix_coefficient2),
        .out_valid(matrix_product_valid2), .out_product(matrix_product2)
    );
    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(32), .SIGNED_MULTIPLY(1)
    ) matrix_multiply3 (
        .clk(clk), .resetn(resetn_local), .in_valid(matrix_issue_valid),
        .in_a(matrix_coord), .in_b(matrix_coefficient3),
        .out_valid(matrix_product_valid3), .out_product(matrix_product3)
    );

    wire matrix_products_valid =
        matrix_product_valid0 && matrix_product_valid1 &&
        matrix_product_valid2 && matrix_product_valid3;
    wire signed [64:0] signed_matrix_product0 =
        $signed({matrix_product0[63], matrix_product0});
    wire signed [64:0] signed_matrix_product1 =
        $signed({matrix_product1[63], matrix_product1});
    wire signed [64:0] signed_matrix_product2 =
        $signed({matrix_product2[63], matrix_product2});
    wire signed [64:0] signed_matrix_product3 =
        $signed({matrix_product3[63], matrix_product3});

    reg [1:0] term_fifo [0:TERM_FIFO_DEPTH-1];
    reg [3:0] term_write_ptr;
    reg [3:0] term_read_ptr;
    wire [1:0] completed_term = term_fifo[term_read_ptr];

    reg [479:0] matrix_meta_fifo [0:MATRIX_META_DEPTH-1];
    reg [2:0] matrix_meta_write_ptr;
    reg [2:0] matrix_meta_read_ptr;
    wire [479:0] matrix_meta_head =
        matrix_meta_fifo[matrix_meta_read_ptr];

    wire [479:0] accepted_matrix_meta = {
        in_tag,
        in_flags,
        in_color,
        in_depth_range_far_q16_16,
        in_depth_range_near_q16_16,
        in_viewport_height,
        in_viewport_width,
        in_viewport_y,
        in_viewport_x,
        in_v_q17_15,
        in_u_q17_15,
        in_mvp_q16_16[15 * 32 +: 32],
        in_mvp_q16_16[11 * 32 +: 32],
        in_mvp_q16_16[7 * 32 +: 32],
        in_mvp_q16_16[3 * 32 +: 32]
    };

    wire signed [31:0] matrix_meta_translation0 =
        matrix_meta_head[31:0];
    wire signed [31:0] matrix_meta_translation1 =
        matrix_meta_head[63:32];
    wire signed [31:0] matrix_meta_translation2 =
        matrix_meta_head[95:64];
    wire signed [31:0] matrix_meta_translation3 =
        matrix_meta_head[127:96];

    // Same signed65 row bound as the compact CSA implementation.
    reg signed [64:0] dot_accumulator0;
    reg signed [64:0] dot_accumulator1;
    reg signed [64:0] dot_accumulator2;
    reg signed [64:0] dot_accumulator3;

    wire signed [64:0] matrix_final0 =
        dot_accumulator0 + signed_matrix_product0 +
        ($signed({{33{matrix_meta_translation0[31]}},
                  matrix_meta_translation0}) <<< 16);
    wire signed [64:0] matrix_final1 =
        dot_accumulator1 + signed_matrix_product1 +
        ($signed({{33{matrix_meta_translation1[31]}},
                  matrix_meta_translation1}) <<< 16);
    wire signed [64:0] matrix_final2 =
        dot_accumulator2 + signed_matrix_product2 +
        ($signed({{33{matrix_meta_translation2[31]}},
                  matrix_meta_translation2}) <<< 16);
    wire signed [64:0] matrix_final3 =
        dot_accumulator3 + signed_matrix_product3 +
        ($signed({{33{matrix_meta_translation3[31]}},
                  matrix_meta_translation3}) <<< 16);
    wire matrix_final_saturated =
        matrix_final0 > 65'sh0000_7fff_ffff_ffff ||
        matrix_final0 < -65'sh0000_8000_0000_0000 ||
        matrix_final1 > 65'sh0000_7fff_ffff_ffff ||
        matrix_final1 < -65'sh0000_8000_0000_0000 ||
        matrix_final2 > 65'sh0000_7fff_ffff_ffff ||
        matrix_final2 < -65'sh0000_8000_0000_0000 ||
        matrix_final3 > 65'sh0000_7fff_ffff_ffff ||
        matrix_final3 < -65'sh0000_8000_0000_0000;

    reg matrix_result_valid;
    reg signed [31:0] matrix_clip_x;
    reg signed [31:0] matrix_clip_y;
    reg signed [31:0] matrix_clip_z;
    reg signed [31:0] matrix_clip_w;
    reg [351:0] matrix_result_meta;
    reg matrix_result_clip_saturated;

    always @(posedge clk) begin
        if (!resetn_local) begin
            issue_active <= 1'b0;
            issue_term <= 2'd0;
            matrix_meta_write_ptr <= 3'd0;
        end else begin
            if (accept) begin
                matrix_meta_write_ptr <= matrix_meta_write_ptr + 3'd1;
            end

            if (issue_active) begin
                if (issue_term == 2'd2) begin
                    if (accept) begin
                        issue_active <= 1'b1;
                        issue_term <= 2'd0;
                    end else begin
                        issue_active <= 1'b0;
                        issue_term <= 2'd0;
                    end
                end else begin
                    issue_term <= issue_term + 2'd1;
                end
            end else if (accept) begin
                issue_active <= 1'b1;
                issue_term <= 2'd0;
            end
        end
    end

    // Reset the transaction state, not the 608-bit accepted payload. The
    // payload and metadata RAM are unreachable until issue_active/valid state
    // is set by a post-reset accept.
    always @(posedge clk) begin
        if (accept) begin
            issue_x <= in_x_q16_16;
            issue_y <= in_y_q16_16;
            issue_z <= in_z_q16_16;
            issue_mvp <= in_mvp_q16_16;
            matrix_meta_fifo[matrix_meta_write_ptr] <= accepted_matrix_meta;
        end
    end

    always @(posedge clk) begin
        if (!resetn_local) begin
            term_write_ptr <= 4'd0;
            term_read_ptr <= 4'd0;
        end else begin
            if (matrix_issue_valid)
                term_write_ptr <= term_write_ptr + 4'd1;
            if (matrix_products_valid)
                term_read_ptr <= term_read_ptr + 4'd1;
        end
    end

    always @(posedge clk) begin
        if (matrix_issue_valid)
            term_fifo[term_write_ptr] <= issue_term;
    end

    always @(posedge clk) begin
        if (!resetn_local) begin
            matrix_result_valid <= 1'b0;
            matrix_meta_read_ptr <= 3'd0;
        end else begin
            matrix_result_valid <= 1'b0;
            if (matrix_products_valid) begin
                if (completed_term == 2'd2) begin
                    matrix_result_valid <= 1'b1;
                    matrix_meta_read_ptr <= matrix_meta_read_ptr + 3'd1;
                end
            end
        end
    end

    always @(posedge clk) begin
        if (matrix_products_valid) begin
            case (completed_term)
                2'd0: begin
                    dot_accumulator0 <= signed_matrix_product0;
                    dot_accumulator1 <= signed_matrix_product1;
                    dot_accumulator2 <= signed_matrix_product2;
                    dot_accumulator3 <= signed_matrix_product3;
                end
                2'd1: begin
                    dot_accumulator0 <=
                        dot_accumulator0 + signed_matrix_product0;
                    dot_accumulator1 <=
                        dot_accumulator1 + signed_matrix_product1;
                    dot_accumulator2 <=
                        dot_accumulator2 + signed_matrix_product2;
                    dot_accumulator3 <=
                        dot_accumulator3 + signed_matrix_product3;
                end
                default: begin
                    matrix_clip_x <= q32_to_q16_saturated(matrix_final0);
                    matrix_clip_y <= q32_to_q16_saturated(matrix_final1);
                    matrix_clip_z <= q32_to_q16_saturated(matrix_final2);
                    matrix_clip_w <= q32_to_q16_saturated(matrix_final3);
                    matrix_result_meta <= matrix_meta_head[479:128];
                    matrix_result_clip_saturated <= matrix_final_saturated;
                end
            endcase
        end
    end

    wire base_div_valid;
    wire base_div_error;
    wire signed [31:0] base_ndc_x;
    wire signed [31:0] base_ndc_y;
    wire [32:0] base_reciprocal_q32;
    wire [31:0] base_denominator;
    wire [4:0] base_denominator_exponent;

    mygpu_perspective_pixel_pipeline base_divide_pipeline (
        .clk(clk),
        .resetn(resetn_local),
        .in_valid(matrix_result_valid),
        .in_u_over_w(matrix_clip_x),
        .in_v_over_w(matrix_clip_y),
        .in_inv_w(matrix_clip_w),
        .out_valid(base_div_valid),
        .out_error(base_div_error),
        .out_u(base_ndc_x),
        .out_v(base_ndc_y),
        .out_reciprocal_q32(base_reciprocal_q32),
        .out_denominator(base_denominator),
        .out_denominator_exponent(base_denominator_exponent)
    );

    reg [511:0] reciprocal_meta_fifo [0:RECIP_META_DEPTH-1];
    reg [4:0] reciprocal_meta_write_ptr;
    reg [4:0] reciprocal_meta_read_ptr;
    wire [511:0] reciprocal_meta_head =
        reciprocal_meta_fifo[reciprocal_meta_read_ptr];
    wire [511:0] reciprocal_meta_input = {
        31'd0,
        matrix_result_clip_saturated,
        matrix_result_meta,
        matrix_clip_w,
        matrix_clip_z,
        matrix_clip_y,
        matrix_clip_x
    };

    always @(posedge clk) begin
        if (!resetn_local) begin
            reciprocal_meta_write_ptr <= 5'd0;
            reciprocal_meta_read_ptr <= 5'd0;
        end else begin
            if (matrix_result_valid)
                reciprocal_meta_write_ptr <=
                    reciprocal_meta_write_ptr + 5'd1;
            if (base_div_valid)
                reciprocal_meta_read_ptr <=
                    reciprocal_meta_read_ptr + 5'd1;
        end
    end

    always @(posedge clk) begin
        if (matrix_result_valid)
            reciprocal_meta_fifo[reciprocal_meta_write_ptr] <=
                reciprocal_meta_input;
    end

    wire signed [31:0] reciprocal_meta_clip_x =
        reciprocal_meta_head[31:0];
    wire signed [31:0] reciprocal_meta_clip_y =
        reciprocal_meta_head[63:32];
    wire signed [31:0] reciprocal_meta_clip_z =
        reciprocal_meta_head[95:64];
    wire signed [31:0] reciprocal_meta_clip_w =
        reciprocal_meta_head[127:96];
    wire signed [31:0] reciprocal_meta_u =
        reciprocal_meta_head[159:128];
    wire signed [31:0] reciprocal_meta_v =
        reciprocal_meta_head[191:160];
    wire signed [31:0] reciprocal_meta_viewport_x =
        reciprocal_meta_head[223:192];
    wire signed [31:0] reciprocal_meta_viewport_y =
        reciprocal_meta_head[255:224];
    wire signed [31:0] reciprocal_meta_viewport_width =
        reciprocal_meta_head[287:256];
    wire signed [31:0] reciprocal_meta_viewport_height =
        reciprocal_meta_head[319:288];
    wire signed [31:0] reciprocal_meta_depth_near =
        reciprocal_meta_head[351:320];
    wire signed [31:0] reciprocal_meta_depth_far =
        reciprocal_meta_head[383:352];
    wire [31:0] reciprocal_meta_color =
        reciprocal_meta_head[415:384];
    wire [31:0] reciprocal_meta_flags =
        reciprocal_meta_head[447:416];
    wire [31:0] reciprocal_meta_tag =
        reciprocal_meta_head[479:448];
    wire reciprocal_meta_clip_saturated = reciprocal_meta_head[480];

    wire quotient_z_valid;
    wire quotient_inv_w_valid;
    wire quotient_u_valid;
    wire quotient_v_valid;
    wire quotient_z_error;
    wire quotient_inv_w_error;
    wire quotient_u_error;
    wire quotient_v_error;
    wire quotient_z_saturated;
    wire quotient_inv_w_saturated;
    wire quotient_u_saturated;
    wire quotient_v_saturated;
    wire signed [31:0] quotient_z;
    wire signed [31:0] quotient_inv_w;
    wire signed [31:0] quotient_u;
    wire signed [31:0] quotient_v;

    mygpu_vertex_quotient_lane quotient_z_lane (
        .clk(clk), .resetn(resetn_local), .in_valid(base_div_valid),
        .in_numerator(reciprocal_meta_clip_z),
        .in_reciprocal_q32(base_reciprocal_q32),
        .in_denominator(base_denominator),
        .in_denominator_exponent(base_denominator_exponent),
        .out_valid(quotient_z_valid), .out_error(quotient_z_error),
        .out_saturated(quotient_z_saturated),
        .out_quotient(quotient_z)
    );
    mygpu_vertex_quotient_lane quotient_inv_w_lane (
        .clk(clk), .resetn(resetn_local), .in_valid(base_div_valid),
        .in_numerator(32'sd65536),
        .in_reciprocal_q32(base_reciprocal_q32),
        .in_denominator(base_denominator),
        .in_denominator_exponent(base_denominator_exponent),
        .out_valid(quotient_inv_w_valid),
        .out_error(quotient_inv_w_error),
        .out_saturated(quotient_inv_w_saturated),
        .out_quotient(quotient_inv_w)
    );
    mygpu_vertex_quotient_lane quotient_u_lane (
        .clk(clk), .resetn(resetn_local), .in_valid(base_div_valid),
        .in_numerator(reciprocal_meta_u),
        .in_reciprocal_q32(base_reciprocal_q32),
        .in_denominator(base_denominator),
        .in_denominator_exponent(base_denominator_exponent),
        .out_valid(quotient_u_valid), .out_error(quotient_u_error),
        .out_saturated(quotient_u_saturated),
        .out_quotient(quotient_u)
    );
    mygpu_vertex_quotient_lane quotient_v_lane (
        .clk(clk), .resetn(resetn_local), .in_valid(base_div_valid),
        .in_numerator(reciprocal_meta_v),
        .in_reciprocal_q32(base_reciprocal_q32),
        .in_denominator(base_denominator),
        .in_denominator_exponent(base_denominator_exponent),
        .out_valid(quotient_v_valid), .out_error(quotient_v_error),
        .out_saturated(quotient_v_saturated),
        .out_quotient(quotient_v)
    );

    reg [545:0] quotient_meta_fifo [0:QUOTIENT_META_DEPTH-1];
    reg [3:0] quotient_meta_write_ptr;
    reg [3:0] quotient_meta_read_ptr;
    wire [545:0] quotient_meta_head =
        quotient_meta_fifo[quotient_meta_read_ptr];
    wire [545:0] quotient_meta_input = {
        base_div_error,
        reciprocal_meta_clip_saturated,
        reciprocal_meta_tag,
        reciprocal_meta_flags,
        reciprocal_meta_color,
        reciprocal_meta_depth_far,
        reciprocal_meta_depth_near,
        reciprocal_meta_viewport_height,
        reciprocal_meta_viewport_width,
        reciprocal_meta_viewport_y,
        reciprocal_meta_viewport_x,
        reciprocal_meta_v,
        reciprocal_meta_u,
        reciprocal_meta_clip_w,
        reciprocal_meta_clip_z,
        reciprocal_meta_clip_y,
        reciprocal_meta_clip_x,
        base_ndc_y,
        base_ndc_x
    };
    wire quotient_valid =
        quotient_z_valid && quotient_inv_w_valid &&
        quotient_u_valid && quotient_v_valid;

    always @(posedge clk) begin
        if (!resetn_local) begin
            quotient_meta_write_ptr <= 4'd0;
            quotient_meta_read_ptr <= 4'd0;
        end else begin
            if (base_div_valid)
                quotient_meta_write_ptr <=
                    quotient_meta_write_ptr + 4'd1;
            if (quotient_valid)
                quotient_meta_read_ptr <=
                    quotient_meta_read_ptr + 4'd1;
        end
    end

    always @(posedge clk) begin
        if (base_div_valid)
            quotient_meta_fifo[quotient_meta_write_ptr] <=
                quotient_meta_input;
    end

    wire signed [31:0] quotient_meta_ndc_x =
        quotient_meta_head[31:0];
    wire signed [31:0] quotient_meta_ndc_y =
        quotient_meta_head[63:32];
    wire signed [31:0] quotient_meta_clip_x =
        quotient_meta_head[95:64];
    wire signed [31:0] quotient_meta_clip_y =
        quotient_meta_head[127:96];
    wire signed [31:0] quotient_meta_clip_z =
        quotient_meta_head[159:128];
    wire signed [31:0] quotient_meta_clip_w =
        quotient_meta_head[191:160];
    wire signed [31:0] quotient_meta_source_u =
        quotient_meta_head[223:192];
    wire signed [31:0] quotient_meta_source_v =
        quotient_meta_head[255:224];
    wire signed [31:0] quotient_meta_viewport_x =
        quotient_meta_head[287:256];
    wire signed [31:0] quotient_meta_viewport_y =
        quotient_meta_head[319:288];
    wire signed [31:0] quotient_meta_viewport_width =
        quotient_meta_head[351:320];
    wire signed [31:0] quotient_meta_viewport_height =
        quotient_meta_head[383:352];
    wire signed [31:0] quotient_meta_depth_near =
        quotient_meta_head[415:384];
    wire signed [31:0] quotient_meta_depth_far =
        quotient_meta_head[447:416];
    wire [31:0] quotient_meta_color =
        quotient_meta_head[479:448];
    wire [31:0] quotient_meta_flags =
        quotient_meta_head[511:480];
    wire [31:0] quotient_meta_tag =
        quotient_meta_head[543:512];
    wire quotient_meta_clip_saturated = quotient_meta_head[544];
    wire quotient_meta_base_error = quotient_meta_head[545];
    wire quotient_w_nonpositive = quotient_meta_clip_w <= 32'sd0;

    wire signed [31:0] clamped_ndc_x =
        quotient_meta_ndc_x < -32'sd65536 ? -32'sd65536 :
        (quotient_meta_ndc_x > 32'sd65536 ?
            32'sd65536 : quotient_meta_ndc_x);
    wire signed [31:0] clamped_ndc_y =
        quotient_meta_ndc_y < -32'sd65536 ? -32'sd65536 :
        (quotient_meta_ndc_y > 32'sd65536 ?
            32'sd65536 : quotient_meta_ndc_y);
    wire signed [31:0] depth_scale =
        ($signed(quotient_meta_depth_far) -
         $signed(quotient_meta_depth_near)) >>> 1;
    wire signed [31:0] depth_bias =
        ($signed(quotient_meta_depth_far) +
         $signed(quotient_meta_depth_near)) >>> 1;

    wire map_x_valid;
    wire map_y_valid;
    wire map_z_valid;
    wire [63:0] map_x_product;
    wire [63:0] map_y_product;
    wire [63:0] map_z_product;

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(32), .SIGNED_MULTIPLY(1)
    ) map_x_multiply (
        .clk(clk), .resetn(resetn_local), .in_valid(quotient_valid),
        .in_a(clamped_ndc_x + 32'sd65536),
        .in_b(quotient_meta_viewport_width),
        .out_valid(map_x_valid), .out_product(map_x_product)
    );
    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(32), .SIGNED_MULTIPLY(1)
    ) map_y_multiply (
        .clk(clk), .resetn(resetn_local), .in_valid(quotient_valid),
        .in_a(32'sd65536 - clamped_ndc_y),
        .in_b(quotient_meta_viewport_height),
        .out_valid(map_y_valid), .out_product(map_y_product)
    );
    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(32), .SIGNED_MULTIPLY(1)
    ) map_z_multiply (
        .clk(clk), .resetn(resetn_local), .in_valid(quotient_valid),
        .in_a(quotient_z), .in_b(depth_scale),
        .out_valid(map_z_valid), .out_product(map_z_product)
    );

    wire [5:0] quotient_clip_outcode = clip_outcode_for(
        quotient_meta_clip_x,
        quotient_meta_clip_y,
        quotient_meta_clip_z,
        quotient_meta_clip_w);
    wire quotient_error = !quotient_w_nonpositive && (
        quotient_meta_base_error ||
        quotient_z_error || quotient_inv_w_error ||
        quotient_u_error || quotient_v_error);
    wire quotient_uv_saturated = !quotient_w_nonpositive &&
        (quotient_u_saturated || quotient_v_saturated);
    wire [489:0] map_meta_in = {
        quotient_w_nonpositive,
        quotient_error,
        quotient_uv_saturated,
        quotient_meta_clip_saturated,
        quotient_clip_outcode,
        quotient_meta_tag,
        quotient_meta_flags,
        quotient_meta_color,
        quotient_meta_source_v,
        quotient_meta_source_u,
        quotient_v,
        quotient_u,
        quotient_inv_w,
        quotient_meta_clip_w,
        quotient_meta_clip_z,
        quotient_meta_clip_y,
        quotient_meta_clip_x,
        depth_bias,
        quotient_meta_viewport_y,
        quotient_meta_viewport_x
    };
    wire [489:0] map_meta_out;
    mygpu_pipeline_delay #(
        .WIDTH(490),
        .DEPTH(7)
    ) map_meta_delay (
        .clk(clk),
        .in_data(map_meta_in),
        .out_data(map_meta_out)
    );

    wire signed [31:0] map_meta_viewport_x = map_meta_out[31:0];
    wire signed [31:0] map_meta_viewport_y = map_meta_out[63:32];
    wire signed [31:0] map_meta_depth_bias = map_meta_out[95:64];
    wire signed [31:0] map_meta_clip_x = map_meta_out[127:96];
    wire signed [31:0] map_meta_clip_y = map_meta_out[159:128];
    wire signed [31:0] map_meta_clip_z = map_meta_out[191:160];
    wire signed [31:0] map_meta_clip_w = map_meta_out[223:192];
    wire signed [31:0] map_meta_inv_w = map_meta_out[255:224];
    wire signed [31:0] map_meta_u_over_w = map_meta_out[287:256];
    wire signed [31:0] map_meta_v_over_w = map_meta_out[319:288];
    wire signed [31:0] map_meta_source_u = map_meta_out[351:320];
    wire signed [31:0] map_meta_source_v = map_meta_out[383:352];
    wire [31:0] map_meta_color = map_meta_out[415:384];
    wire [31:0] map_meta_flags = map_meta_out[447:416];
    wire [31:0] map_meta_tag = map_meta_out[479:448];
    wire [5:0] map_meta_clip_outcode = map_meta_out[485:480];
    wire map_meta_clip_saturated = map_meta_out[486];
    wire map_meta_uv_saturated = map_meta_out[487];
    wire map_meta_error = map_meta_out[488];
    wire map_meta_w_nonpositive = map_meta_out[489];

    wire map_valid = map_x_valid && map_y_valid && map_z_valid;
    wire signed [63:0] signed_map_x_product = $signed(map_x_product);
    wire signed [63:0] signed_map_y_product = $signed(map_y_product);
    wire signed [63:0] signed_map_z_product = $signed(map_z_product);
    wire signed [63:0] mapped_depth_q32 =
        signed_map_z_product +
        ($signed({{32{map_meta_depth_bias[31]}},
                  map_meta_depth_bias}) <<< 16);
    wire signed [15:0] calculated_screen_x =
        screen_coord_saturated(
            ($signed({{32{map_meta_viewport_x[31]}},
                      map_meta_viewport_x}) <<<
             SCREEN_FRACTION_BITS) +
            round_shift_13(signed_map_x_product));
    wire signed [15:0] calculated_screen_y =
        screen_coord_saturated(
            ($signed({{32{map_meta_viewport_y[31]}},
                      map_meta_viewport_y}) <<<
             SCREEN_FRACTION_BITS) +
            round_shift_13(signed_map_y_product));
    wire signed [31:0] calculated_screen_z =
        depth_coord_saturated(round_shift_8(mapped_depth_q32));

    wire signed [15:0] final_screen_x =
        map_meta_w_nonpositive ? 16'sd0 : calculated_screen_x;
    wire signed [15:0] final_screen_y =
        map_meta_w_nonpositive ? 16'sd0 : calculated_screen_y;
    wire signed [31:0] final_screen_z =
        map_meta_w_nonpositive ? 32'sh7fff_ffff : calculated_screen_z;
    wire [5:0] final_clip_outcode =
        map_meta_w_nonpositive ? 6'h3f : map_meta_clip_outcode;
    wire signed [31:0] final_inv_w =
        map_meta_w_nonpositive ? 32'sd0 : map_meta_inv_w;
    wire signed [31:0] final_u_over_w =
        map_meta_w_nonpositive ? 32'sd0 : map_meta_u_over_w;
    wire signed [31:0] final_v_over_w =
        map_meta_w_nonpositive ? 32'sd0 : map_meta_v_over_w;
    wire final_error = map_meta_w_nonpositive ? 1'b0 : map_meta_error;
    wire [31:0] final_control = {
        23'd0,
        map_meta_uv_saturated,
        map_meta_clip_saturated,
        final_error,
        final_clip_outcode
    };
    wire [511:0] result_input = {
        final_control,
        final_v_over_w,
        final_u_over_w,
        final_inv_w,
        map_meta_clip_w,
        map_meta_clip_z,
        map_meta_clip_y,
        map_meta_clip_x,
        final_screen_z,
        {{16{final_screen_y[15]}}, final_screen_y},
        {{16{final_screen_x[15]}}, final_screen_x},
        map_meta_source_v,
        map_meta_source_u,
        map_meta_flags,
        map_meta_color,
        map_meta_tag
    };

    reg [511:0] result_fifo [0:RESULT_FIFO_DEPTH-1];
    reg [RESULT_PTR_WIDTH-1:0] result_write_ptr;
    reg [RESULT_PTR_WIDTH-1:0] result_read_ptr;
    reg [RESULT_COUNT_WIDTH-1:0] result_count;
    wire [511:0] result_head = result_fifo[result_read_ptr];

    assign out_valid = result_count != 0;
    assign result_pop = out_valid && out_ready;
    assign out_tag = result_head[31:0];
    assign out_color = result_head[63:32];
    assign out_flags = result_head[95:64];
    assign out_source_u = result_head[127:96];
    assign out_source_v = result_head[159:128];
    assign out_screen_x = result_head[175:160];
    assign out_screen_y = result_head[207:192];
    assign out_screen_z = result_head[255:224];
    assign out_clip_x = result_head[287:256];
    assign out_clip_y = result_head[319:288];
    assign out_clip_z = result_head[351:320];
    assign out_clip_w = result_head[383:352];
    assign out_inv_w = result_head[415:384];
    assign out_u_over_w = result_head[447:416];
    assign out_v_over_w = result_head[479:448];
    assign out_clip_outcode = result_head[485:480];
    assign out_error = result_head[486];
    assign out_clip_coord_saturation_event = result_head[487];
    assign out_uv_saturation_event = result_head[488];

    always @(posedge clk) begin
        if (!resetn_local) begin
            result_write_ptr <= {RESULT_PTR_WIDTH{1'b0}};
            result_read_ptr <= {RESULT_PTR_WIDTH{1'b0}};
            result_count <= {RESULT_COUNT_WIDTH{1'b0}};
            reserved_count <= {RESULT_COUNT_WIDTH{1'b0}};
        end else begin
            if (map_valid)
                result_write_ptr <= result_write_ptr + 1'b1;
            if (result_pop)
                result_read_ptr <= result_read_ptr + 1'b1;

            case ({map_valid, result_pop})
                2'b10: result_count <= result_count + 1'b1;
                2'b01: result_count <= result_count - 1'b1;
                default: result_count <= result_count;
            endcase

            case ({accept, result_pop})
                2'b10: reserved_count <= reserved_count + 1'b1;
                2'b01: reserved_count <= reserved_count - 1'b1;
                default: reserved_count <= reserved_count;
            endcase
        end
    end

    always @(posedge clk) begin
        if (map_valid)
            result_fifo[result_write_ptr] <= result_input;
    end

endmodule
