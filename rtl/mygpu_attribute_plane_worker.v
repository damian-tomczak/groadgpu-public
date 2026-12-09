`timescale 1ns / 1ps

module mygpu_attribute_plane_worker #(
    parameter integer FRACTION_BITS = 8,
    parameter integer SCREEN_FRACTION_BITS = 4
) (
    input wire clk,
    input wire resetn,
    input wire start,
    input wire enable,
    input wire fractional_enable,
    input wire signed [31:0] x0,
    input wire signed [31:0] y0,
    input wire signed [31:0] dx10,
    input wire signed [31:0] dy10,
    input wire signed [31:0] dx20,
    input wire signed [31:0] dy20,
    input wire signed [63:0] denominator,
    input wire signed [31:0] attr0,
    input wire signed [31:0] attr1,
    input wire signed [31:0] attr2,
    output reg busy,
    output reg done,
    output reg signed [31:0] out_dx,
    output reg signed [31:0] out_dy,
    output reg signed [31:0] out_c,
    output reg saturated,
    output reg color_fits_q8
);

    localparam [4:0] ST_IDLE = 5'd0;
    localparam [4:0] ST_DX_A = 5'd1;
    localparam [4:0] ST_DX_B = 5'd2;
    localparam [4:0] ST_DY_A = 5'd3;
    localparam [4:0] ST_DY_B = 5'd4;
    localparam [4:0] ST_MUL_DONE = 5'd5;
    localparam [4:0] ST_DIV_START = 5'd6;
    localparam [4:0] ST_DX_DIV = 5'd7;
    localparam [4:0] ST_DY_DIV = 5'd8;
    localparam [4:0] ST_C_MUL_X = 5'd9;
    localparam [4:0] ST_C_MUL_Y = 5'd10;
    localparam [4:0] ST_C_MUL_DONE = 5'd11;
    localparam [4:0] ST_STORE = 5'd12;
    localparam [4:0] ST_C_ROUND = 5'd13;
    localparam [4:0] ST_C_BIAS = 5'd14;
    localparam [4:0] ST_C_CLAMP = 5'd15;
    localparam [4:0] ST_DIV_PREP_ABS = 5'd16;
    localparam [4:0] ST_DIV_PREP_LIMIT = 5'd17;
    localparam [4:0] ST_DIV_PREP_CHECK = 5'd18;
    localparam [4:0] ST_DIV_PREP_ROUND = 5'd19;
    localparam [4:0] ST_DELTA_CAPTURE = 5'd20;
    localparam [4:0] ST_DIV_PREP_ABS_WAIT = 5'd21;
    localparam [4:0] ST_DIV_PREP_ROUND_HIGH = 5'd22;
    localparam [4:0] ST_C_ROUND_WAIT = 5'd23;
    localparam [4:0] ST_C_BIAS_WAIT = 5'd24;
    localparam [4:0] ST_DX_SUB_WAIT = 5'd25;
    localparam [4:0] ST_DY_ISSUE = 5'd26;
    localparam [4:0] ST_DY_SUB_WAIT = 5'd27;
    localparam [4:0] ST_C_X_SUB_WAIT = 5'd28;
    localparam [4:0] ST_C_Y_ISSUE = 5'd29;
    localparam [4:0] ST_C_Y_SUB_WAIT = 5'd30;

    reg [4:0] state;
    reg signed [31:0] x0_reg;
    reg signed [31:0] y0_reg;
    reg signed [31:0] dx10_reg;
    reg signed [31:0] dy10_reg;
    reg signed [31:0] dx20_reg;
    reg signed [31:0] dy20_reg;
    reg signed [31:0] attr0_reg;
    reg signed [32:0] da10_wide_reg;
    reg signed [32:0] da20_wide_reg;
    reg signed [31:0] da10_reg;
    reg signed [31:0] da20_reg;
    reg signed [63:0] denominator_reg;
    reg signed [63:0] dx_num_reg;
    reg signed [63:0] dy_num_reg;
    reg signed [63:0] c_acc_reg;
    reg signed [31:0] dx_reg;
    reg signed [31:0] dy_reg;
    reg signed [31:0] c_reg;
    // Signed16 gradients fit the setup record. A signed30 C keeps
    // |C + 128 + dx*x + dy*y| below 2^31 even at x,y = 4096.
    wire color_coefficients_fit = dx_reg[31:15] == {17{dx_reg[15]}} &&
                                  dy_reg[31:15] == {17{dy_reg[15]}} &&
                                  c_reg[31:29] == {3{c_reg[29]}};
    reg signed [32:0] gradient_sum_reg;
    reg signed [63:0] c_subpixel_reg;
    reg signed [63:0] c_center_bias_reg;
    reg signed [63:0] c_rounded_reg;
    reg fractional_enable_reg;

    reg mul_in_valid;
    reg signed [31:0] mul_in_a;
    reg signed [31:0] mul_in_b;
    wire mul_out_valid;
    wire [63:0] mul_out_product;

    reg [63:0] div_abs_num;
    reg [32:0] div_abs_den;
    reg [63:0] div_quot;
    reg [33:0] div_rem;
    reg [6:0] div_count;
    reg div_negative;
    reg signed [63:0] div_prep_num;
    reg [63:0] div_prep_abs_num;
    reg [63:0] div_prep_scaled_num;
    reg div_prep_fractional;
    reg div_prep_overflow;
    reg [4:0] div_prep_target_state;
    reg [31:0] div_round_low_reg;
    reg div_round_carry_reg;

    wire div_abs_pipeline_valid;
    wire [63:0] div_abs_pipeline_num;
    wire [63:0] div_abs_pipeline_den;
    wire div_abs_pipeline_negative;
    wire c_round_valid;
    wire signed [63:0] c_round_value;
    wire c_add_valid;
    wire signed [31:0] c_add_value;
    wire c_add_saturated;
    wire wide_sub_valid;
    wire signed [63:0] wide_sub_value;

    // The denominator is a cross product of signed 16-bit screen
    // coordinates and therefore has at most 33 magnitude bits. Keep the
    // 64-bit dividend, but make the iterative compare/subtract only 34 bits.
    wire [33:0] div_abs_den_ext = {1'b0, div_abs_den};
    wire [33:0] div_trial_rem =
        {div_rem[32:0], div_abs_num[63]};
    wire div_take = div_trial_rem >= div_abs_den_ext;
    wire signed [31:0] div_result_s32 =
        signed_div_result(div_negative, div_quot);
    wire div_result_overflow = div_negative ?
        (|div_quot[63:32] ||
         (div_quot[31] && |div_quot[30:0])) :
        |div_quot[63:31];
    wire [32:0] div_half_den = div_abs_den >> 1;
    wire [32:0] div_round_low_sum =
        {1'b0, div_prep_scaled_num[31:0]} +
        {1'b0, div_half_den[31:0]};
    wire [32:0] div_round_high_sum =
        {1'b0, div_prep_scaled_num[63:32]} +
        {32'd0, div_half_den[32]} +
        {32'd0, div_round_carry_reg};
    wire signed [32:0] attr1_delta_wide =
        {attr1[31], attr1} - {attr0[31], attr0};
    wire signed [32:0] attr2_delta_wide =
        {attr2[31], attr2} - {attr0[31], attr0};
    wire captured_attr_delta_overflow =
        da10_wide_reg[32] != da10_wide_reg[31] ||
        da20_wide_reg[32] != da20_wide_reg[31];
    wire signed [32:0] gradient_sum =
        {dx_reg[31], dx_reg} + {dy_reg[31], dy_reg};
    wire signed [32:0] center_bias = half_round_s33(gradient_sum_reg);
    wire signed [63:0] center_bias_s64 =
        {{31{center_bias[32]}}, center_bias};
    wire signed [63:0] attr0_s64 =
        {{32{attr0_reg[31]}}, attr0_reg};
    wire signed [63:0] attr0_scaled_s64 =
        (fractional_enable_reg ?
            (attr0_s64 <<< FRACTION_BITS) : attr0_s64) <<<
        SCREEN_FRACTION_BITS;
    wire wide_sub_in_valid = mul_out_valid &&
        (state == ST_DY_A || state == ST_MUL_DONE ||
         state == ST_C_MUL_Y || state == ST_C_MUL_DONE);
    wire signed [63:0] wide_sub_a =
        (state == ST_DY_A) ? dx_num_reg :
        (state == ST_MUL_DONE) ? dy_num_reg :
        (state == ST_C_MUL_Y) ? attr0_scaled_s64 : c_acc_reg;

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32),
        .B_WIDTH(32),
        .SIGNED_MULTIPLY(1)
    ) attribute_multiply (
        .clk(clk),
        .resetn(resetn),
        .in_valid(mul_in_valid),
        .in_a(mul_in_a),
        .in_b(mul_in_b),
        .out_valid(mul_out_valid),
        .out_product(mul_out_product)
    );

    mygpu_abs_pair_pipeline divide_abs_pipeline (
        .clk(clk),
        .resetn(resetn),
        .in_valid(state == ST_DIV_PREP_ABS),
        .in_a(div_prep_num),
        .in_b(denominator_reg),
        .out_valid(div_abs_pipeline_valid),
        .out_abs_a(div_abs_pipeline_num),
        .out_abs_b(div_abs_pipeline_den),
        .out_sign_xor(div_abs_pipeline_negative)
    );

    mygpu_signed_round_shift_pipeline #(
        .SHIFT(SCREEN_FRACTION_BITS)
    ) c_round_pipeline (
        .clk(clk), .resetn(resetn),
        .in_valid(state == ST_C_ROUND),
        .in_value(c_subpixel_reg),
        .out_valid(c_round_valid), .out_value(c_round_value)
    );

    mygpu_s64_add_saturate_s32_pipeline c_add_pipeline (
        .clk(clk), .resetn(resetn),
        .in_valid(state == ST_C_BIAS),
        .in_a(c_rounded_reg), .in_b(c_center_bias_reg),
        .out_valid(c_add_valid), .out_value(c_add_value),
        .out_saturated(c_add_saturated)
    );

    mygpu_s64_sub_pipeline wide_sub_pipeline (
        .clk(clk), .resetn(resetn),
        .in_valid(wide_sub_in_valid),
        .in_a(wide_sub_a), .in_b($signed(mul_out_product)),
        .out_valid(wide_sub_valid), .out_value(wide_sub_value)
    );

    function signed [31:0] signed_div_result;
        input negative;
        input [63:0] quotient;
        begin
            if (!negative)
                signed_div_result = |quotient[63:31] ?
                    32'sh7fff_ffff : {1'b0, quotient[30:0]};
            else
                signed_div_result = |quotient[63:31] ?
                    32'sh8000_0000 : -$signed({1'b0, quotient[30:0]});
        end
    endfunction

    function signed [32:0] half_round_s33;
        input signed [32:0] value;
        reg signed [33:0] adjusted_value;
        begin
            // Divide by two and round odd values away from zero. For negative
            // two's-complement values an arithmetic shift already has that
            // behavior; positive values need a one-bit rounding bias.
            adjusted_value = $signed({value[32], value}) +
                (value[32] ? 34'sd0 : 34'sd1);
            half_round_s33 = adjusted_value >>> 1;
        end
    endfunction

    always @* begin
        mul_in_valid = 1'b0;
        mul_in_a = 32'sd0;
        mul_in_b = 32'sd0;
        case (state)
            ST_DX_A: begin
                mul_in_valid = 1'b1;
                mul_in_a = da10_reg;
                mul_in_b = dy20_reg;
            end
            ST_DX_B: begin
                if (mul_out_valid) begin
                    mul_in_valid = 1'b1;
                    mul_in_a = da20_reg;
                    mul_in_b = dy10_reg;
                end
            end
            ST_DY_A: begin
                mul_in_valid = 1'b0;
            end
            ST_DY_ISSUE: begin
                mul_in_valid = 1'b1;
                mul_in_a = dx10_reg;
                mul_in_b = da20_reg;
            end
            ST_DY_B: begin
                if (mul_out_valid) begin
                    mul_in_valid = 1'b1;
                    mul_in_a = dx20_reg;
                    mul_in_b = da10_reg;
                end
            end
            ST_C_MUL_X: begin
                mul_in_valid = 1'b1;
                mul_in_a = dx_reg;
                mul_in_b = x0_reg;
            end
            ST_C_MUL_Y: begin
                mul_in_valid = 1'b0;
            end
            ST_C_Y_ISSUE: begin
                mul_in_valid = 1'b1;
                mul_in_a = dy_reg;
                mul_in_b = y0_reg;
            end
            default: begin
                mul_in_valid = 1'b0;
            end
        endcase
    end

    always @(posedge clk) begin
        if (!resetn) begin
            state <= ST_IDLE;
            busy <= 1'b0;
            done <= 1'b0;
            out_dx <= 32'sd0;
            out_dy <= 32'sd0;
            out_c <= 32'sd0;
            color_fits_q8 <= 1'b1;
            x0_reg <= 32'sd0;
            y0_reg <= 32'sd0;
            dx10_reg <= 32'sd0;
            dy10_reg <= 32'sd0;
            dx20_reg <= 32'sd0;
            dy20_reg <= 32'sd0;
            attr0_reg <= 32'sd0;
            da10_wide_reg <= 33'sd0;
            da20_wide_reg <= 33'sd0;
            da10_reg <= 32'sd0;
            da20_reg <= 32'sd0;
            denominator_reg <= 64'sd0;
            dx_num_reg <= 64'sd0;
            dy_num_reg <= 64'sd0;
            c_acc_reg <= 64'sd0;
            dx_reg <= 32'sd0;
            dy_reg <= 32'sd0;
            c_reg <= 32'sd0;
            gradient_sum_reg <= 33'sd0;
            c_subpixel_reg <= 64'sd0;
            c_center_bias_reg <= 64'sd0;
            c_rounded_reg <= 64'sd0;
            fractional_enable_reg <= 1'b0;
            saturated <= 1'b0;
            div_abs_num <= 64'd0;
            div_abs_den <= 33'd1;
            div_quot <= 64'd0;
            div_rem <= 34'd0;
            div_count <= 7'd0;
            div_negative <= 1'b0;
            div_prep_num <= 64'sd0;
            div_prep_abs_num <= 64'd0;
            div_prep_scaled_num <= 64'd0;
            div_prep_fractional <= 1'b0;
            div_prep_overflow <= 1'b0;
            div_prep_target_state <= ST_DX_DIV;
            div_round_low_reg <= 32'd0;
            div_round_carry_reg <= 1'b0;
        end else begin
            done <= 1'b0;
            case (state)
                ST_IDLE: begin
                    busy <= 1'b0;
                    if (start) begin
                        x0_reg <= x0;
                        y0_reg <= y0;
                        dx10_reg <= dx10;
                        dy10_reg <= dy10;
                        dx20_reg <= dx20;
                        dy20_reg <= dy20;
                        attr0_reg <= attr0;
                        da10_wide_reg <= attr1_delta_wide;
                        da20_wide_reg <= attr2_delta_wide;
                        denominator_reg <= denominator;
                        fractional_enable_reg <= fractional_enable;
                        saturated <= 1'b0;
                        if (enable) begin
                            busy <= 1'b1;
                            state <= ST_DELTA_CAPTURE;
                        end else begin
                            out_dx <= 32'sd0;
                            out_dy <= 32'sd0;
                            out_c <= 32'sd0;
                            color_fits_q8 <= 1'b1;
                            done <= 1'b1;
                        end
                    end
                end

                ST_DELTA_CAPTURE: begin
                    da10_reg <= da10_wide_reg[31:0];
                    da20_reg <= da20_wide_reg[31:0];
                    saturated <= captured_attr_delta_overflow;
                    state <= ST_DX_A;
                end

                ST_DX_A: begin
                    state <= ST_DX_B;
                end

                ST_DX_B: begin
                    if (mul_out_valid) begin
                        dx_num_reg <= $signed(mul_out_product);
                        state <= ST_DY_A;
                    end
                end

                ST_DY_A: begin
                    if (mul_out_valid) begin
                        state <= ST_DX_SUB_WAIT;
                    end
                end

                ST_DX_SUB_WAIT: begin
                    if (wide_sub_valid) begin
                        dx_num_reg <= wide_sub_value;
                        state <= ST_DY_ISSUE;
                    end
                end

                ST_DY_ISSUE: state <= ST_DY_B;

                ST_DY_B: begin
                    if (mul_out_valid) begin
                        dy_num_reg <= $signed(mul_out_product);
                        state <= ST_MUL_DONE;
                    end
                end

                ST_MUL_DONE: begin
                    if (mul_out_valid) begin
                        state <= ST_DY_SUB_WAIT;
                    end
                end

                ST_DY_SUB_WAIT: begin
                    if (wide_sub_valid) begin
                        dy_num_reg <= wide_sub_value;
                        state <= ST_DIV_START;
                    end
                end

                ST_DIV_START: begin
                    if (denominator_reg == 64'sd0) begin
                        dx_reg <= 32'sd0;
                        dy_reg <= 32'sd0;
                        c_reg <= 32'sd0;
                        state <= ST_STORE;
                    end else begin
                        div_prep_num <= dx_num_reg;
                        div_prep_fractional <= fractional_enable_reg;
                        div_prep_target_state <= ST_DX_DIV;
                        state <= ST_DIV_PREP_ABS;
                    end
                end

                // Divider setup is deliberately staged. At 400 MHz a single
                // cycle containing signed absolute value, saturation limit,
                // scaling and rounding forms several chained 64-bit carries.
                ST_DIV_PREP_ABS: begin
                    state <= ST_DIV_PREP_ABS_WAIT;
                end

                ST_DIV_PREP_ABS_WAIT: begin
                    if (div_abs_pipeline_valid) begin
                        div_prep_abs_num <= div_abs_pipeline_num;
                        div_abs_den <= div_abs_pipeline_den[32:0];
                        div_negative <= div_abs_pipeline_negative;
                        state <= ST_DIV_PREP_CHECK;
                    end
                end

                ST_DIV_PREP_LIMIT: begin
                    // Retained state number for waveform compatibility. New
                    // work goes directly through the split fixed-shift path.
                    state <= ST_DIV_PREP_CHECK;
                end

                ST_DIV_PREP_CHECK: begin
                    if (div_prep_fractional) begin
                        div_prep_overflow <=
                            |div_prep_abs_num[63:
                                64-(FRACTION_BITS+SCREEN_FRACTION_BITS)];
                        div_prep_scaled_num <=
                            div_prep_abs_num <<
                            (FRACTION_BITS + SCREEN_FRACTION_BITS);
                    end else begin
                        div_prep_overflow <=
                            |div_prep_abs_num[63:
                                64-SCREEN_FRACTION_BITS];
                        div_prep_scaled_num <=
                            div_prep_abs_num << SCREEN_FRACTION_BITS;
                    end
                    state <= ST_DIV_PREP_ROUND;
                end

                ST_DIV_PREP_ROUND: begin
                    div_round_low_reg <= div_round_low_sum[31:0];
                    div_round_carry_reg <= div_round_low_sum[32];
                    state <= ST_DIV_PREP_ROUND_HIGH;
                end

                ST_DIV_PREP_ROUND_HIGH: begin
                    if (div_prep_overflow || div_round_high_sum[32]) begin
                        div_abs_num <= 64'hffff_ffff_ffff_ffff;
                        saturated <= 1'b1;
                    end else begin
                        div_abs_num <=
                            {div_round_high_sum[31:0], div_round_low_reg};
                    end
                    div_quot <= 64'd0;
                    div_rem <= 34'd0;
                    // For effective D>0, zero numerator rounds to floor(D/2)
                    // and the exact quotient is zero. Keep the original path
                    // when the 64-bit denominator truncates to effective D=0.
                    if (div_prep_abs_num == 64'd0 && div_abs_den != 33'd0)
                        div_count <= 7'd0;
                    else
                        div_count <= 7'd64;
                    state <= div_prep_target_state;
                end

                ST_DX_DIV: begin
                    if (div_count != 7'd0) begin
                        div_abs_num <= {div_abs_num[62:0], 1'b0};
                        div_quot <= {div_quot[62:0], div_take};
                        if (div_take) begin
                            div_rem <= div_trial_rem - div_abs_den_ext;
                        end else begin
                            div_rem <= div_trial_rem;
                        end
                        div_count <= div_count - 7'd1;
                    end else begin
                        dx_reg <= div_result_s32;
                        if (div_result_overflow)
                            saturated <= 1'b1;
                        div_prep_num <= dy_num_reg;
                        div_prep_fractional <= fractional_enable_reg;
                        div_prep_target_state <= ST_DY_DIV;
                        state <= ST_DIV_PREP_ABS;
                    end
                end

                ST_DY_DIV: begin
                    if (div_count != 7'd0) begin
                        div_abs_num <= {div_abs_num[62:0], 1'b0};
                        div_quot <= {div_quot[62:0], div_take};
                        if (div_take) begin
                            div_rem <= div_trial_rem - div_abs_den_ext;
                        end else begin
                            div_rem <= div_trial_rem;
                        end
                        div_count <= div_count - 7'd1;
                    end else begin
                        dy_reg <= div_result_s32;
                        if (div_result_overflow)
                            saturated <= 1'b1;
                        state <= ST_C_MUL_X;
                    end
                end

                ST_C_MUL_X: begin
                    // Register the gradient sum while the first C product is
                    // entering the DSP. This removes an 11-level carry chain
                    // from the 400 MHz C-bias write without adding a cycle.
                    gradient_sum_reg <= gradient_sum;
                    state <= ST_C_MUL_Y;
                end

                ST_C_MUL_Y: begin
                    c_center_bias_reg <= center_bias_s64;
                    if (mul_out_valid) begin
                        state <= ST_C_X_SUB_WAIT;
                    end
                end

                ST_C_X_SUB_WAIT: begin
                    if (wide_sub_valid) begin
                        c_acc_reg <= wide_sub_value;
                        state <= ST_C_Y_ISSUE;
                    end
                end

                ST_C_Y_ISSUE: state <= ST_C_MUL_DONE;

                ST_C_MUL_DONE: begin
                    if (mul_out_valid) begin
                        state <= ST_C_Y_SUB_WAIT;
                    end
                end

                ST_C_Y_SUB_WAIT: begin
                    if (wide_sub_valid) begin
                        c_subpixel_reg <= wide_sub_value;
                        state <= ST_C_ROUND;
                    end
                end

                ST_C_ROUND: begin
                    state <= ST_C_ROUND_WAIT;
                end

                ST_C_ROUND_WAIT: begin
                    if (c_round_valid) begin
                        c_rounded_reg <= c_round_value;
                        state <= ST_C_BIAS;
                    end
                end

                ST_C_BIAS: begin
                    state <= ST_C_BIAS_WAIT;
                end

                ST_C_BIAS_WAIT: begin
                    if (c_add_valid) begin
                        c_reg <= c_add_value;
                        if (c_add_saturated)
                            saturated <= 1'b1;
                        state <= ST_STORE;
                    end
                end

                ST_C_CLAMP: begin
                    // Retained state number for waveform compatibility.
                    state <= ST_STORE;
                end

                ST_STORE: begin
                    out_dx <= dx_reg;
                    out_dy <= dy_reg;
                    out_c <= c_reg;
                    color_fits_q8 <= !saturated && color_coefficients_fit;
                    busy <= 1'b0;
                    done <= 1'b1;
                    state <= ST_IDLE;
                end

                default: begin
                    busy <= 1'b0;
                    state <= ST_IDLE;
                end
            endcase
        end
    end

endmodule
