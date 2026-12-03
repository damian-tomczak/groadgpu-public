`timescale 1ns / 1ps

module mygpu_attribute_setup #(
    parameter integer SCALE_UNORM16 = 1,
    parameter integer OUTPUT_FRACTION_BITS = 0,
    parameter integer SAMPLE_CENTER = 0,
    parameter integer SCREEN_FRACTION_BITS = 4
) (
    input wire clk,
    input wire resetn,
    input wire start,
    input wire enable,
    input wire signed [15:0] in_x0,
    input wire signed [15:0] in_y0,
    input wire [31:0] in_attr0,
    input wire signed [15:0] in_x1,
    input wire signed [15:0] in_y1,
    input wire [31:0] in_attr1,
    input wire signed [15:0] in_x2,
    input wire signed [15:0] in_y2,
    input wire [31:0] in_attr2,
    output reg busy,
    output reg done,
    output reg signed [31:0] out_dx,
    output reg signed [31:0] out_dy,
    output reg signed [31:0] out_c
);

    localparam [4:0] ST_IDLE = 5'd0;
    localparam [4:0] ST_PREP = 5'd1;
    localparam [4:0] ST_DEN_A = 5'd2;
    localparam [4:0] ST_DEN_B = 5'd3;
    localparam [4:0] ST_DX_A = 5'd4;
    localparam [4:0] ST_DX_B = 5'd5;
    localparam [4:0] ST_DY_A = 5'd6;
    localparam [4:0] ST_DY_B = 5'd7;
    localparam [4:0] ST_MUL_DONE = 5'd8;
    localparam [4:0] ST_DIV_START = 5'd9;
    localparam [4:0] ST_DX_DIV = 5'd10;
    localparam [4:0] ST_DY_DIV = 5'd11;
    localparam [4:0] ST_C_MUL_X = 5'd12;
    localparam [4:0] ST_C_MUL_Y = 5'd13;
    localparam [4:0] ST_STORE = 5'd14;
    localparam [4:0] ST_C_MUL_DONE = 5'd15;
    localparam [4:0] ST_C_ROUND = 5'd16;
    localparam [4:0] ST_C_FINALIZE = 5'd17;
    localparam [4:0] ST_C_BIAS = 5'd18;

    reg [4:0] state;
    reg signed [31:0] x0_reg;
    reg signed [31:0] y0_reg;
    reg signed [31:0] attr0_reg;
    reg signed [31:0] x1_reg;
    reg signed [31:0] y1_reg;
    reg signed [31:0] attr1_reg;
    reg signed [31:0] x2_reg;
    reg signed [31:0] y2_reg;
    reg signed [31:0] attr2_reg;
    reg signed [31:0] dx10_reg;
    reg signed [31:0] dy10_reg;
    reg signed [31:0] dx20_reg;
    reg signed [31:0] dy20_reg;
    reg signed [31:0] da10_reg;
    reg signed [31:0] da20_reg;
    reg signed [63:0] den_reg;
    reg signed [63:0] dx_num_reg;
    reg signed [63:0] dy_num_reg;
    reg signed [63:0] c_acc_reg;
    reg signed [63:0] c_center_bias_reg;
    reg signed [63:0] c_rounded_reg;
    reg signed [31:0] dx_reg;
    reg signed [31:0] dy_reg;
    reg signed [31:0] c_reg;
    reg signed [32:0] gradient_sum_reg;
    reg mul_in_valid;
    reg signed [31:0] mul_in_a;
    reg signed [31:0] mul_in_b;
    reg mul_issue_valid;
    reg signed [31:0] mul_issue_a;
    reg signed [31:0] mul_issue_b;
    wire mul_out_valid;
    wire [63:0] mul_out_product;
    reg [63:0] div_abs_num;
    reg [63:0] div_abs_den;
    reg [63:0] div_quot;
    reg [64:0] div_rem;
    reg [6:0] div_count;
    reg div_negative;

    wire [64:0] div_abs_den_ext = {1'b0, div_abs_den};
    wire [64:0] div_trial_rem =
        {div_rem[63:0], div_abs_num[63]};
    wire div_take = div_trial_rem >= div_abs_den_ext;
    wire signed [31:0] div_result_s32 =
        signed_div_result(div_negative, div_quot);
    wire signed [32:0] gradient_sum =
        {dx_reg[31], dx_reg} + {dy_reg[31], dy_reg};
    wire signed [32:0] center_bias = SAMPLE_CENTER != 0 ?
        half_round_s33(gradient_sum_reg) : 33'sd0;
    wire signed [63:0] center_bias_s64 =
        {{31{center_bias[32]}}, center_bias};
    wire signed [63:0] c_subpixel_wide =
        c_acc_reg - $signed(mul_out_product);
    wire signed [63:0] c_result_wide =
        c_rounded_reg + c_center_bias_reg;

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32),
        .B_WIDTH(32),
        .SIGNED_MULTIPLY(1)
    ) attribute_multiply (
        .clk(clk),
        .resetn(resetn),
        .in_valid(mul_issue_valid),
        .in_a(mul_issue_a),
        .in_b(mul_issue_b),
        .out_valid(mul_out_valid),
        .out_product(mul_out_product)
    );

    // Isolate state decode and operand selection from the multiplier input.
    // The valid token guards the reset-independent operand payload.
    always @(posedge clk) begin
        if (!resetn) begin
            mul_issue_valid <= 1'b0;
        end else begin
            mul_issue_valid <= mul_in_valid;
        end
    end

    always @(posedge clk) begin
        mul_issue_a <= mul_in_a;
        mul_issue_b <= mul_in_b;
    end

    always @* begin
        mul_in_valid = 1'b0;
        mul_in_a = 32'sd0;
        mul_in_b = 32'sd0;

        case (state)
            ST_DEN_A: begin
                mul_in_valid = 1'b1;
                mul_in_a = dx10_reg;
                mul_in_b = dy20_reg;
            end
            ST_DEN_B: begin
                if (mul_out_valid) begin
                    mul_in_valid = 1'b1;
                    mul_in_a = dx20_reg;
                    mul_in_b = dy10_reg;
                end
            end
            ST_DX_A: begin
                if (mul_out_valid) begin
                    mul_in_valid = 1'b1;
                    mul_in_a = da10_reg;
                    mul_in_b = dy20_reg;
                end
            end
            ST_DX_B: begin
                if (mul_out_valid) begin
                    mul_in_valid = 1'b1;
                    mul_in_a = da20_reg;
                    mul_in_b = dy10_reg;
                end
            end
            ST_DY_A: begin
                if (mul_out_valid) begin
                    mul_in_valid = 1'b1;
                    mul_in_a = dx10_reg;
                    mul_in_b = da20_reg;
                end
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
                if (mul_out_valid) begin
                    mul_in_valid = 1'b1;
                    mul_in_a = dy_reg;
                    mul_in_b = y0_reg;
                end
            end
            default: begin
                mul_in_valid = 1'b0;
            end
        endcase
    end

    function [63:0] abs_s64;
        input signed [63:0] value;
        begin
            abs_s64 = value < 0 ? -value : value;
        end
    endfunction

    function signed [31:0] scale_attribute;
        input [31:0] value;
        begin
            if (SCALE_UNORM16 != 0)
                scale_attribute = $signed({1'b0, value[15:1]});
            else
                scale_attribute = $signed(value);
        end
    endfunction

    function signed [31:0] clamp_s64_to_s32;
        input signed [63:0] value;
        begin
            if (value > 64'sd2147483647) begin
                clamp_s64_to_s32 = 32'sh7fff_ffff;
            end else if (value < (-64'sd2147483647 - 64'sd1)) begin
                clamp_s64_to_s32 = 32'sh8000_0000;
            end else begin
                clamp_s64_to_s32 = value[31:0];
            end
        end
    endfunction

    function signed [31:0] signed_div_result;
        input negative;
        input [63:0] quotient;
        begin
            if (!negative) begin
                signed_div_result = quotient > 64'd2147483647 ?
                    32'sh7fff_ffff : {1'b0, quotient[30:0]};
            end else begin
                signed_div_result = quotient >= 64'd2147483648 ?
                    32'sh8000_0000 : -$signed({1'b0, quotient[30:0]});
            end
        end
    endfunction

    function signed [32:0] half_round_s33;
        input signed [32:0] value;
        reg signed [32:0] biased_value;
        begin
            // Arithmetic shift already rounds negative odd values away from
            // zero. Positive odd values need a one-LSB bias first.
            biased_value = value + (value[32] ? 33'sd0 : 33'sd1);
            half_round_s33 = biased_value >>> 1;
        end
    endfunction

    function signed [63:0] round_subpixel_s64;
        input signed [63:0] value;
        reg [64:0] magnitude;
        reg [64:0] rounded_magnitude;
        begin
            magnitude = value[63] ?
                (~{value[63], value} + 65'd1) : {1'b0, value};
            rounded_magnitude =
                (magnitude + (65'd1 <<< (SCREEN_FRACTION_BITS - 1))) >>
                SCREEN_FRACTION_BITS;
            round_subpixel_s64 = value[63] ?
                -$signed(rounded_magnitude[63:0]) :
                $signed(rounded_magnitude[63:0]);
        end
    endfunction

    task start_signed_div_round;
        input signed [63:0] numerator;
        input signed [63:0] denominator;
        reg [63:0] abs_num;
        reg [63:0] abs_den;
        begin
            abs_num = abs_s64(numerator);
            abs_den = abs_s64(denominator);
            div_abs_den <= abs_den;
            div_abs_num <=
                (abs_num << (OUTPUT_FRACTION_BITS + SCREEN_FRACTION_BITS)) +
                (abs_den >> 1);
            div_quot <= 64'd0;
            div_rem <= 65'd0;
            div_count <= 7'd64;
            div_negative <= numerator[63] ^ denominator[63];
        end
    endtask

    // `done` is the visibility token for setup results. Keep result payload
    // reset-independent and capture it at the original completion boundary.
    always @(posedge clk) begin
        if (state == ST_IDLE && start && !enable) begin
            out_dx <= 32'sd0;
            out_dy <= 32'sd0;
            out_c <= 32'sd0;
        end else if (state == ST_STORE) begin
            out_dx <= dx_reg;
            out_dy <= dy_reg;
            out_c <= c_reg;
        end
    end

    // Source attributes are visible only after a request is accepted in
    // ST_IDLE. They remain stable for the complete setup operation.
    always @(posedge clk) begin
        if (state == ST_IDLE && start) begin
            x0_reg <= {{16{in_x0[15]}}, in_x0};
            y0_reg <= {{16{in_y0[15]}}, in_y0};
            attr0_reg <= scale_attribute(in_attr0);
            x1_reg <= {{16{in_x1[15]}}, in_x1};
            y1_reg <= {{16{in_y1[15]}}, in_y1};
            attr1_reg <= scale_attribute(in_attr1);
            x2_reg <= {{16{in_x2[15]}}, in_x2};
            y2_reg <= {{16{in_y2[15]}}, in_y2};
            attr2_reg <= scale_attribute(in_attr2);
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            state <= ST_IDLE;
            busy <= 1'b0;
            done <= 1'b0;
            dx10_reg <= 32'sd0;
            dy10_reg <= 32'sd0;
            dx20_reg <= 32'sd0;
            dy20_reg <= 32'sd0;
            da10_reg <= 32'sd0;
            da20_reg <= 32'sd0;
            den_reg <= 64'sd0;
            dx_num_reg <= 64'sd0;
            dy_num_reg <= 64'sd0;
            c_acc_reg <= 64'sd0;
            c_center_bias_reg <= 64'sd0;
            c_rounded_reg <= 64'sd0;
            dx_reg <= 32'sd0;
            dy_reg <= 32'sd0;
            c_reg <= 32'sd0;
            gradient_sum_reg <= 33'sd0;
            div_abs_num <= 64'd0;
            div_abs_den <= 64'd1;
            div_quot <= 64'd0;
            div_rem <= 65'd0;
            div_count <= 7'd0;
            div_negative <= 1'b0;
        end else begin
            done <= 1'b0;
            case (state)
                ST_IDLE: begin
                    busy <= 1'b0;
                    if (start) begin
                        if (enable) begin
                            busy <= 1'b1;
                            state <= ST_PREP;
                        end else begin
                            done <= 1'b1;
                        end
                    end
                end

                ST_PREP: begin
                    dx10_reg <= x1_reg - x0_reg;
                    dy10_reg <= y1_reg - y0_reg;
                    dx20_reg <= x2_reg - x0_reg;
                    dy20_reg <= y2_reg - y0_reg;
                    da10_reg <= attr1_reg - attr0_reg;
                    da20_reg <= attr2_reg - attr0_reg;
                    state <= ST_DEN_A;
                end

                ST_DEN_A: begin
                    state <= ST_DEN_B;
                end

                ST_DEN_B: begin
                    if (mul_out_valid) begin
                        den_reg <= $signed(mul_out_product);
                        state <= ST_DX_A;
                    end
                end

                ST_DX_A: begin
                    if (mul_out_valid) begin
                        den_reg <= den_reg - $signed(mul_out_product);
                        state <= ST_DX_B;
                    end
                end

                ST_DX_B: begin
                    if (mul_out_valid) begin
                        dx_num_reg <= $signed(mul_out_product);
                        state <= ST_DY_A;
                    end
                end

                ST_DY_A: begin
                    if (mul_out_valid) begin
                        dx_num_reg <=
                            dx_num_reg - $signed(mul_out_product);
                        state <= ST_DY_B;
                    end
                end

                ST_DY_B: begin
                    if (mul_out_valid) begin
                        dy_num_reg <= $signed(mul_out_product);
                        state <= ST_MUL_DONE;
                    end
                end

                ST_MUL_DONE: begin
                    if (mul_out_valid) begin
                        dy_num_reg <=
                            dy_num_reg - $signed(mul_out_product);
                        state <= ST_DIV_START;
                    end
                end

                ST_DIV_START: begin
                    if (den_reg == 64'sd0) begin
                        dx_reg <= 32'sd0;
                        dy_reg <= 32'sd0;
                        c_reg <= 32'sd0;
                        state <= ST_STORE;
                    end else begin
                        start_signed_div_round(dx_num_reg, den_reg);
                        state <= ST_DX_DIV;
                    end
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
                        start_signed_div_round(dy_num_reg, den_reg);
                        state <= ST_DY_DIV;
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
                        state <= ST_C_MUL_X;
                    end
                end

                ST_C_MUL_X: begin
                    state <= ST_C_MUL_Y;
                end

                ST_C_MUL_Y: begin
                    if (mul_out_valid) begin
                        c_acc_reg <=
                            (($signed({{32{attr0_reg[31]}}, attr0_reg}) <<<
                              OUTPUT_FRACTION_BITS) <<<
                             SCREEN_FRACTION_BITS) -
                            $signed(mul_out_product);
                        state <= ST_C_MUL_DONE;
                    end
                end

                ST_C_MUL_DONE: begin
                    if (mul_out_valid) begin
                        c_acc_reg <= c_subpixel_wide;
                        gradient_sum_reg <= gradient_sum;
                        state <= ST_C_BIAS;
                    end
                end

                ST_C_BIAS: begin
                    c_center_bias_reg <= center_bias_s64;
                    state <= ST_C_ROUND;
                end

                ST_C_ROUND: begin
                    c_rounded_reg <= round_subpixel_s64(c_acc_reg);
                    state <= ST_C_FINALIZE;
                end

                ST_C_FINALIZE: begin
                    c_reg <= clamp_s64_to_s32(c_result_wide);
                    state <= ST_STORE;
                end

                ST_STORE: begin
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
