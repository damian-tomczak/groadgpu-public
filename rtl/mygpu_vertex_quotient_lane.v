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
