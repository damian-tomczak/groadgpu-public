`timescale 1ns / 1ps

/*
 * Short-limb arithmetic used by the 400 MHz perspective divider.  Each
 * carry/borrow chain is at most 17 bits wide; throughput remains one token
 * per cycle even though latency is deliberately increased.
 */

module mygpu_perspective_input_normalize_pipeline (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire signed [31:0] in_u,
    input wire signed [31:0] in_v,
    input wire signed [31:0] in_denominator,
    output reg out_valid,
    output wire out_error,
    output wire out_u_negative,
    output wire out_v_negative,
    output wire [4:0] out_exponent,
    output wire [31:0] out_denominator,
    output wire [31:0] out_u_magnitude,
    output wire [31:0] out_v_magnitude,
    output reg [31:0] out_normalized_x
);

    localparam integer META_WIDTH = 104;

    function [2:0] leading_one_index8;
        input [7:0] value;
        integer bit_index;
        begin
            leading_one_index8 = 3'd0;
            for (bit_index = 0; bit_index < 8;
                 bit_index = bit_index + 1)
                if (value[bit_index])
                    leading_one_index8 = bit_index[2:0];
        end
    endfunction

    wire input_error = in_denominator <= 32'sd0;
    wire [31:0] input_den = in_denominator[31:0];
    wire input_u_negative = in_u[31];
    wire input_v_negative = in_v[31];
    wire [16:0] input_u_low_next =
        {1'b0, input_u_negative ? ~in_u[15:0] : in_u[15:0]} +
        {{16{1'b0}}, input_u_negative};
    wire [16:0] input_v_low_next =
        {1'b0, input_v_negative ? ~in_v[15:0] : in_v[15:0]} +
        {{16{1'b0}}, input_v_negative};

    reg stage0_valid;
    reg stage0_error;
    reg stage0_u_negative;
    reg stage0_v_negative;
    reg [31:0] stage0_den;
    reg [3:0] stage0_group_valid;
    reg [2:0] stage0_group_index0;
    reg [2:0] stage0_group_index1;
    reg [2:0] stage0_group_index2;
    reg [2:0] stage0_group_index3;
    reg [15:0] stage0_u_low;
    reg [15:0] stage0_v_low;
    reg stage0_u_carry;
    reg stage0_v_carry;
    reg [15:0] stage0_u_high;
    reg [15:0] stage0_v_high;

    wire [16:0] stage1_u_high_next =
        {1'b0, stage0_u_high} + {{16{1'b0}}, stage0_u_carry};
    wire [16:0] stage1_v_high_next =
        {1'b0, stage0_v_high} + {{16{1'b0}}, stage0_v_carry};
    reg [4:0] selected_exponent;
    always @* begin
        if (stage0_group_valid[3])
            selected_exponent = 5'd24 + stage0_group_index3;
        else if (stage0_group_valid[2])
            selected_exponent = 5'd16 + stage0_group_index2;
        else if (stage0_group_valid[1])
            selected_exponent = 5'd8 + stage0_group_index1;
        else
            selected_exponent = {2'd0, stage0_group_index0};
    end

    reg stage1_valid;
    reg [31:0] stage1_value;
    reg [4:0] stage1_shift;
    // Keep the wide safe-value mux behind the stage-0 registers.  When it
    // was driven directly by input_error, Vivado implemented the mux as the
    // reset input of all 32 denominator flops, creating a long routed reset
    // path at 400 MHz.
    wire [31:0] stage0_safe_den = stage0_error ? 32'd1 : stage0_den;
    wire [4:0] stage0_safe_exponent =
        stage0_error ? 5'd0 : selected_exponent;
    wire [META_WIDTH-1:0] stage1_meta = {
        stage0_error, stage0_v_negative, stage0_u_negative,
        stage0_safe_exponent, stage0_safe_den,
        stage1_v_high_next[15:0], stage0_v_low,
        stage1_u_high_next[15:0], stage0_u_low
    };
    wire [META_WIDTH-1:0] output_meta;
    mygpu_pipeline_delay #(
        .WIDTH(META_WIDTH), .DEPTH(6), .USE_SRL(0)
    ) normalize_meta_delay (
        .clk(clk), .in_data(stage1_meta), .out_data(output_meta)
    );

    reg stage2_valid;
    reg [31:0] stage2_value;
    reg [3:0] stage2_shift;
    reg stage3_valid;
    reg [31:0] stage3_value;
    reg [2:0] stage3_shift;
    reg stage4_valid;
    reg [31:0] stage4_value;
    reg [1:0] stage4_shift;
    reg stage5_valid;
    reg [31:0] stage5_value;
    reg stage5_shift;

    always @(posedge clk) begin
        if (!resetn) begin
            stage0_valid <= 1'b0;
            stage1_valid <= 1'b0;
            stage2_valid <= 1'b0;
            stage3_valid <= 1'b0;
            stage4_valid <= 1'b0;
            stage5_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            stage0_valid <= in_valid;
            stage1_valid <= stage0_valid;
            stage2_valid <= stage1_valid;
            stage3_valid <= stage2_valid;
            stage4_valid <= stage3_valid;
            stage5_valid <= stage4_valid;
            out_valid <= stage5_valid;
        end

        if (in_valid) begin
            stage0_error <= input_error;
            stage0_u_negative <= input_u_negative;
            stage0_v_negative <= input_v_negative;
            stage0_den <= input_den;
            stage0_group_valid <= {
                |input_den[30:24], |input_den[23:16],
                |input_den[15:8], |input_den[7:0]
            };
            stage0_group_index0 <= leading_one_index8(input_den[7:0]);
            stage0_group_index1 <= leading_one_index8(input_den[15:8]);
            stage0_group_index2 <= leading_one_index8(input_den[23:16]);
            stage0_group_index3 <=
                leading_one_index8({1'b0, input_den[30:24]});
            stage0_u_low <= input_u_low_next[15:0];
            stage0_v_low <= input_v_low_next[15:0];
            stage0_u_carry <= input_u_low_next[16];
            stage0_v_carry <= input_v_low_next[16];
            stage0_u_high <= input_u_negative ? ~in_u[31:16] : in_u[31:16];
            stage0_v_high <= input_v_negative ? ~in_v[31:16] : in_v[31:16];
        end

        if (stage0_valid) begin
            stage1_value <= stage0_safe_den;
            stage1_shift <= 5'd31 - stage0_safe_exponent;
        end
        if (stage1_valid) begin
            stage2_value <= stage1_shift[0] ?
                (stage1_value << 1) : stage1_value;
            stage2_shift <= stage1_shift[4:1];
        end
        if (stage2_valid) begin
            stage3_value <= stage2_shift[0] ?
                (stage2_value << 2) : stage2_value;
            stage3_shift <= stage2_shift[3:1];
        end
        if (stage3_valid) begin
            stage4_value <= stage3_shift[0] ?
                (stage3_value << 4) : stage3_value;
            stage4_shift <= stage3_shift[2:1];
        end
        if (stage4_valid) begin
            stage5_value <= stage4_shift[0] ?
                (stage4_value << 8) : stage4_value;
            stage5_shift <= stage4_shift[1];
        end
        if (stage5_valid)
            out_normalized_x <= stage5_shift ?
                (stage5_value << 16) : stage5_value;
    end

    assign out_u_magnitude = output_meta[31:0];
    assign out_v_magnitude = output_meta[63:32];
    assign out_denominator = output_meta[95:64];
    assign out_exponent = output_meta[100:96];
    assign out_u_negative = output_meta[101];
    assign out_v_negative = output_meta[102];
    assign out_error = output_meta[103];

endmodule

module mygpu_round_shift_33_pipeline #(
    parameter integer SHIFT = 32
) (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire [65:0] in_product,
    output reg out_valid,
    output reg [32:0] out_value
);

    wire [32:0] unrounded = in_product[SHIFT+32:SHIFT];
    wire round_up = in_product[SHIFT-1];
    wire [16:0] low_sum_next =
        {1'b0, unrounded[15:0]} + {{16{1'b0}}, round_up};

    reg stage0_valid;
    reg [15:0] stage0_low;
    reg stage0_carry;
    reg [16:0] stage0_high;
    wire [17:0] high_sum_next =
        {1'b0, stage0_high} + {{17{1'b0}}, stage0_carry};

    always @(posedge clk) begin
        if (!resetn) begin
            stage0_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            stage0_valid <= in_valid;
            out_valid <= stage0_valid;
        end

        if (in_valid) begin
            stage0_low <= low_sum_next[15:0];
            stage0_carry <= low_sum_next[16];
            stage0_high <= unrounded[32:16];
        end

        if (stage0_valid)
            out_value <= {high_sum_next[16:0], stage0_low};
    end

endmodule

module mygpu_reciprocal_error_pipeline (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire [32:0] in_approximation,
    output reg out_valid,
    output reg [32:0] out_error
);

    // Low 33 bits of (2^33 - approximation) are the 33-bit two's
    // complement of approximation.
    wire [16:0] low_sum_next =
        {1'b0, ~in_approximation[15:0]} + 17'd1;
    reg stage0_valid;
    reg [15:0] stage0_low;
    reg stage0_carry;
    reg [16:0] stage0_high_inverted;
    wire [17:0] high_sum_next =
        {1'b0, stage0_high_inverted} +
        {{17{1'b0}}, stage0_carry};

    always @(posedge clk) begin
        if (!resetn) begin
            stage0_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            stage0_valid <= in_valid;
            out_valid <= stage0_valid;
        end

        if (in_valid) begin
            stage0_low <= low_sum_next[15:0];
            stage0_carry <= low_sum_next[16];
            stage0_high_inverted <= ~in_approximation[32:16];
        end

        if (stage0_valid)
            out_error <= {high_sum_next[16:0], stage0_low};
    end

endmodule

module mygpu_quotient_shift_pipeline (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire [64:0] in_product,
    input wire [4:0] in_exponent,
    output reg out_valid,
    output reg [31:0] out_quotient,
    output reg out_overflow
);

    reg stage0_valid;
    reg [50:0] stage0_value;
    reg [4:0] stage0_shift;
    reg stage1_valid;
    reg [50:0] stage1_value;
    reg [3:0] stage1_shift;
    reg stage2_valid;
    reg [50:0] stage2_value;
    reg [2:0] stage2_shift;
    reg stage3_valid;
    reg [50:0] stage3_value;
    reg [1:0] stage3_shift;
    reg stage4_valid;
    reg [50:0] stage4_value;
    reg stage4_shift;
    reg stage5_valid;
    reg [50:0] stage5_value;
    reg stage6_valid;
    reg [15:0] stage6_low;
    reg stage6_carry;
    reg [15:0] stage6_high;
    reg stage6_overflow;

    wire [16:0] rounded_low_next =
        {1'b0, stage5_value[16:1]} +
        {{16{1'b0}}, stage5_value[0]};
    wire [16:0] rounded_high_next =
        {1'b0, stage6_high} + {{16{1'b0}}, stage6_carry};

    always @(posedge clk) begin
        if (!resetn) begin
            stage0_valid <= 1'b0;
            stage1_valid <= 1'b0;
            stage2_valid <= 1'b0;
            stage3_valid <= 1'b0;
            stage4_valid <= 1'b0;
            stage5_valid <= 1'b0;
            stage6_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            stage0_valid <= in_valid;
            stage1_valid <= stage0_valid;
            stage2_valid <= stage1_valid;
            stage3_valid <= stage2_valid;
            stage4_valid <= stage3_valid;
            stage5_valid <= stage4_valid;
            stage6_valid <= stage5_valid;
            out_valid <= stage6_valid;
        end

        if (in_valid) begin
            // The fixed 16-bit part of the shift is removed here.  Bit zero
            // is retained as the eventual rounding bit.
            stage0_value <= {1'b0, in_product[64:15]};
            stage0_shift <= in_exponent;
        end
        if (stage0_valid) begin
            stage1_value <= stage0_shift[0] ?
                (stage0_value >> 1) : stage0_value;
            stage1_shift <= stage0_shift[4:1];
        end
        if (stage1_valid) begin
            stage2_value <= stage1_shift[0] ?
                (stage1_value >> 2) : stage1_value;
            stage2_shift <= stage1_shift[3:1];
        end
        if (stage2_valid) begin
            stage3_value <= stage2_shift[0] ?
                (stage2_value >> 4) : stage2_value;
            stage3_shift <= stage2_shift[2:1];
        end
        if (stage3_valid) begin
            stage4_value <= stage3_shift[0] ?
                (stage3_value >> 8) : stage3_value;
            stage4_shift <= stage3_shift[1];
        end
        if (stage4_valid)
            stage5_value <= stage4_shift ?
                (stage4_value >> 16) : stage4_value;

        if (stage5_valid) begin
            stage6_low <= rounded_low_next[15:0];
            stage6_carry <= rounded_low_next[16];
            stage6_high <= stage5_value[32:17];
            stage6_overflow <= |stage5_value[50:33];
        end

        if (stage6_valid) begin
            out_quotient <= {rounded_high_next[15:0], stage6_low};
            out_overflow <= stage6_overflow || rounded_high_next[16];
        end
    end

endmodule

module mygpu_perspective_correction_pipeline (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire [31:0] in_source_u,
    input wire [31:0] in_source_v,
    input wire [63:0] in_product_u,
    input wire [63:0] in_product_v,
    input wire [31:0] in_quotient_u,
    input wire [31:0] in_quotient_v,
    input wire [31:0] in_denominator,
    input wire in_u_negative,
    input wire in_v_negative,
    input wire in_force_u,
    input wire in_force_v,
    input wire in_error,
    output reg out_valid,
    output reg signed [31:0] out_u,
    output reg signed [31:0] out_v,
    output reg out_error
);

    localparam integer META_WIDTH = 101;
    localparam integer DECISION_META_DELAY = 13;

    wire [META_WIDTH-1:0] meta_in = {
        in_error, in_force_v, in_force_u, in_v_negative, in_u_negative,
        in_denominator, in_quotient_v, in_quotient_u
    };
    wire [META_WIDTH-1:0] decision_meta;
    mygpu_pipeline_delay #(
        .WIDTH(META_WIDTH), .DEPTH(DECISION_META_DELAY), .USE_SRL(0)
    ) decision_meta_delay (
        .clk(clk), .in_data(meta_in), .out_data(decision_meta)
    );

    wire [31:0] compare_meta_q_u = decision_meta[31:0];
    wire [31:0] compare_meta_q_v = decision_meta[63:32];
    wire [31:0] compare_meta_den = decision_meta[95:64];
    wire compare_meta_u_negative = decision_meta[96];
    wire compare_meta_v_negative = decision_meta[97];
    wire compare_meta_force_u = decision_meta[98];
    wire compare_meta_force_v = decision_meta[99];
    wire compare_meta_error = decision_meta[100];

    wire [16:0] target_word1_u_next =
        {1'b0, in_source_u[15:0]} + {2'b00, in_denominator[31:17]};
    wire [16:0] target_word1_v_next =
        {1'b0, in_source_v[15:0]} + {2'b00, in_denominator[31:17]};

    reg target0_valid;
    reg [15:0] target0_word0;
    reg [15:0] target0_word1_u;
    reg [15:0] target0_word1_v;
    reg target0_carry_u;
    reg target0_carry_v;
    reg [15:0] target0_source_hi_u;
    reg [15:0] target0_source_hi_v;
    reg [63:0] target0_product_u;
    reg [63:0] target0_product_v;

    wire [16:0] target_word2_u_next =
        {1'b0, target0_source_hi_u} +
        {{16{1'b0}}, target0_carry_u};
    wire [16:0] target_word2_v_next =
        {1'b0, target0_source_hi_v} +
        {{16{1'b0}}, target0_carry_v};

    reg target1_valid;
    reg [15:0] target1_word0;
    reg [15:0] target1_word1_u;
    reg [15:0] target1_word1_v;
    reg [15:0] target1_word2_u;
    reg [15:0] target1_word2_v;
    reg target1_word3_u;
    reg target1_word3_v;
    reg [63:0] target1_product_u;
    reg [63:0] target1_product_v;

    wire [16:0] delta_word0_u_next =
        {1'b0, target1_word0} - {1'b0, target1_product_u[15:0]};
    wire [16:0] delta_word0_v_next =
        {1'b0, target1_word0} - {1'b0, target1_product_v[15:0]};

    reg delta0_valid;
    reg [15:0] delta0_word0_u;
    reg [15:0] delta0_word0_v;
    reg delta0_borrow_u;
    reg delta0_borrow_v;
    reg [15:0] delta0_target_word1_u;
    reg [15:0] delta0_target_word1_v;
    reg [15:0] delta0_target_word2_u;
    reg [15:0] delta0_target_word2_v;
    reg delta0_target_word3_u;
    reg delta0_target_word3_v;
    reg [63:16] delta0_product_u;
    reg [63:16] delta0_product_v;

    wire [16:0] delta_word1_u_next =
        {1'b0, delta0_target_word1_u} -
        {1'b0, delta0_product_u[31:16]} -
        {{16{1'b0}}, delta0_borrow_u};
    wire [16:0] delta_word1_v_next =
        {1'b0, delta0_target_word1_v} -
        {1'b0, delta0_product_v[31:16]} -
        {{16{1'b0}}, delta0_borrow_v};

    reg delta1_valid;
    reg [15:0] delta1_word0_u;
    reg [15:0] delta1_word0_v;
    reg [15:0] delta1_word1_u;
    reg [15:0] delta1_word1_v;
    reg delta1_borrow_u;
    reg delta1_borrow_v;
    reg [15:0] delta1_target_word2_u;
    reg [15:0] delta1_target_word2_v;
    reg delta1_target_word3_u;
    reg delta1_target_word3_v;
    reg [63:32] delta1_product_u;
    reg [63:32] delta1_product_v;

    wire [16:0] delta_word2_u_next =
        {1'b0, delta1_target_word2_u} -
        {1'b0, delta1_product_u} -
        {{16{1'b0}}, delta1_borrow_u};
    wire [16:0] delta_word2_v_next =
        {1'b0, delta1_target_word2_v} -
        {1'b0, delta1_product_v} -
        {{16{1'b0}}, delta1_borrow_v};

    reg delta2_valid;
    reg [15:0] delta2_word0_u;
    reg [15:0] delta2_word0_v;
    reg [15:0] delta2_word1_u;
    reg [15:0] delta2_word1_v;
    reg [15:0] delta2_word2_u;
    reg [15:0] delta2_word2_v;
    reg delta2_borrow_u;
    reg delta2_borrow_v;
    reg delta2_target_word3_u;
    reg delta2_target_word3_v;
    reg [63:48] delta2_product_u;
    reg [63:48] delta2_product_v;

    wire [16:0] delta_word3_u_next =
        {16'd0, delta2_target_word3_u} -
        {1'b0, delta2_product_u} -
        {{16{1'b0}}, delta2_borrow_u};
    wire [16:0] delta_word3_v_next =
        {16'd0, delta2_target_word3_v} -
        {1'b0, delta2_product_v} -
        {{16{1'b0}}, delta2_borrow_v};

    reg delta3_valid;
    reg [15:0] delta3_word0_u;
    reg [15:0] delta3_word0_v;
    reg [15:0] delta3_word1_u;
    reg [15:0] delta3_word1_v;
    reg [15:0] delta3_word2_u;
    reg [15:0] delta3_word2_v;
    reg [15:0] delta3_word3_u;
    reg [15:0] delta3_word3_v;
    reg delta3_borrow_u;
    reg delta3_borrow_v;

    wire [1:0] delta_word4_u_next =
        2'd0 - {1'b0, delta3_borrow_u};
    wire [1:0] delta_word4_v_next =
        2'd0 - {1'b0, delta3_borrow_v};

    reg delta4_valid;
    reg [15:0] delta4_word0_u;
    reg [15:0] delta4_word0_v;
    reg [15:0] delta4_word1_u;
    reg [15:0] delta4_word1_v;
    reg [15:0] delta4_word2_u;
    reg [15:0] delta4_word2_v;
    reg [15:0] delta4_word3_u;
    reg [15:0] delta4_word3_v;
    reg delta4_word4_u;
    reg delta4_word4_v;
    reg delta4_negative_u;
    reg delta4_negative_v;

    wire [16:0] magnitude_word0_u_next = delta4_negative_u ?
        ({1'b0, ~delta4_word0_u} + 17'd1) :
        {1'b0, delta4_word0_u};
    wire [16:0] magnitude_word0_v_next = delta4_negative_v ?
        ({1'b0, ~delta4_word0_v} + 17'd1) :
        {1'b0, delta4_word0_v};

    reg magnitude0_valid;
    reg [15:0] magnitude0_word0_u;
    reg [15:0] magnitude0_word0_v;
    reg magnitude0_carry_u;
    reg magnitude0_carry_v;
    reg [15:0] magnitude0_word1_u;
    reg [15:0] magnitude0_word1_v;
    reg [15:0] magnitude0_word2_u;
    reg [15:0] magnitude0_word2_v;
    reg [15:0] magnitude0_word3_u;
    reg [15:0] magnitude0_word3_v;
    reg magnitude0_word4_u;
    reg magnitude0_word4_v;
    reg magnitude0_negative_u;
    reg magnitude0_negative_v;

    // Relay the complete token before the next carry limb.  In a dense
    // implementation this lets the dedicated carry copy sit beside the
    // word-1 CARRY8 chain without forcing the other magnitude registers to
    // share that placement.  Latency grows by one cycle; throughput remains
    // one token per cycle.
    reg magnitude0_relay_valid;
    reg [15:0] magnitude0_relay_word0_u;
    reg [15:0] magnitude0_relay_word0_v;
    reg magnitude0_relay_carry_u;
    reg magnitude0_relay_carry_v;
    reg [15:0] magnitude0_relay_word1_u;
    reg [15:0] magnitude0_relay_word1_v;
    reg [15:0] magnitude0_relay_word2_u;
    reg [15:0] magnitude0_relay_word2_v;
    reg [15:0] magnitude0_relay_word3_u;
    reg [15:0] magnitude0_relay_word3_v;
    reg magnitude0_relay_word4_u;
    reg magnitude0_relay_word4_v;
    reg magnitude0_relay_negative_u;
    reg magnitude0_relay_negative_v;

    wire [16:0] magnitude_word1_u_next = magnitude0_relay_negative_u ?
        ({1'b0, ~magnitude0_relay_word1_u} +
         {{16{1'b0}}, magnitude0_relay_carry_u}) :
        {1'b0, magnitude0_relay_word1_u};
    wire [16:0] magnitude_word1_v_next = magnitude0_relay_negative_v ?
        ({1'b0, ~magnitude0_relay_word1_v} +
         {{16{1'b0}}, magnitude0_relay_carry_v}) :
        {1'b0, magnitude0_relay_word1_v};

    reg magnitude1_valid;
    reg [15:0] magnitude1_word0_u;
    reg [15:0] magnitude1_word0_v;
    reg [15:0] magnitude1_word1_u;
    reg [15:0] magnitude1_word1_v;
    reg magnitude1_carry_u;
    reg magnitude1_carry_v;
    reg [15:0] magnitude1_word2_u;
    reg [15:0] magnitude1_word2_v;
    reg [15:0] magnitude1_word3_u;
    reg [15:0] magnitude1_word3_v;
    reg magnitude1_word4_u;
    reg magnitude1_word4_v;
    reg magnitude1_negative_u;
    reg magnitude1_negative_v;

    wire [16:0] magnitude_word2_u_next = magnitude1_negative_u ?
        ({1'b0, ~magnitude1_word2_u} +
         {{16{1'b0}}, magnitude1_carry_u}) :
        {1'b0, magnitude1_word2_u};
    wire [16:0] magnitude_word2_v_next = magnitude1_negative_v ?
        ({1'b0, ~magnitude1_word2_v} +
         {{16{1'b0}}, magnitude1_carry_v}) :
        {1'b0, magnitude1_word2_v};

    reg magnitude2_valid;
    reg [15:0] magnitude2_word0_u;
    reg [15:0] magnitude2_word0_v;
    reg [15:0] magnitude2_word1_u;
    reg [15:0] magnitude2_word1_v;
    reg [15:0] magnitude2_word2_u;
    reg [15:0] magnitude2_word2_v;
    reg magnitude2_carry_u;
    reg magnitude2_carry_v;
    reg [15:0] magnitude2_word3_u;
    reg [15:0] magnitude2_word3_v;
    reg magnitude2_word4_u;
    reg magnitude2_word4_v;
    reg magnitude2_negative_u;
    reg magnitude2_negative_v;

    wire [16:0] magnitude_word3_u_next = magnitude2_negative_u ?
        ({1'b0, ~magnitude2_word3_u} +
         {{16{1'b0}}, magnitude2_carry_u}) :
        {1'b0, magnitude2_word3_u};
    wire [16:0] magnitude_word3_v_next = magnitude2_negative_v ?
        ({1'b0, ~magnitude2_word3_v} +
         {{16{1'b0}}, magnitude2_carry_v}) :
        {1'b0, magnitude2_word3_v};

    reg magnitude3_valid;
    reg [15:0] magnitude3_word0_u;
    reg [15:0] magnitude3_word0_v;
    reg [15:0] magnitude3_word1_u;
    reg [15:0] magnitude3_word1_v;
    reg [15:0] magnitude3_word2_u;
    reg [15:0] magnitude3_word2_v;
    reg [15:0] magnitude3_word3_u;
    reg [15:0] magnitude3_word3_v;
    reg magnitude3_carry_u;
    reg magnitude3_carry_v;
    reg magnitude3_word4_u;
    reg magnitude3_word4_v;
    reg magnitude3_negative_u;
    reg magnitude3_negative_v;

    wire [1:0] magnitude_word4_u_next = magnitude3_negative_u ?
        ({1'b0, ~magnitude3_word4_u} +
         {1'b0, magnitude3_carry_u}) :
        {1'b0, magnitude3_word4_u};
    wire [1:0] magnitude_word4_v_next = magnitude3_negative_v ?
        ({1'b0, ~magnitude3_word4_v} +
         {1'b0, magnitude3_carry_v}) :
        {1'b0, magnitude3_word4_v};

    reg magnitude4_valid;
    reg [15:0] magnitude4_word0_u;
    reg [15:0] magnitude4_word0_v;
    reg [15:0] magnitude4_word1_u;
    reg [15:0] magnitude4_word1_v;
    reg [15:0] magnitude4_word2_u;
    reg [15:0] magnitude4_word2_v;
    reg [15:0] magnitude4_word3_u;
    reg [15:0] magnitude4_word3_v;
    reg magnitude4_word4_u;
    reg magnitude4_word4_v;
    reg magnitude4_negative_u;
    reg magnitude4_negative_v;

    wire magnitude_u_above_den_width = magnitude4_word4_u ||
        |magnitude4_word3_u || |magnitude4_word2_u;
    wire magnitude_v_above_den_width = magnitude4_word4_v ||
        |magnitude4_word3_v || |magnitude4_word2_v;
    wire magnitude_u_above_twice_width = magnitude4_word4_u ||
        |magnitude4_word3_u || |magnitude4_word2_u[15:1];
    wire magnitude_v_above_twice_width = magnitude4_word4_v ||
        |magnitude4_word3_v || |magnitude4_word2_v[15:1];

    wire [16:0] magnitude_u_twice_hi =
        {magnitude4_word2_u[0], magnitude4_word1_u};
    wire [16:0] magnitude_v_twice_hi =
        {magnitude4_word2_v[0], magnitude4_word1_v};
    wire [16:0] denominator_twice_hi =
        {compare_meta_den[31:15]};
    wire [15:0] denominator_twice_lo =
        {compare_meta_den[14:0], 1'b0};

    reg compare0_valid;
    reg compare0_negative_u;
    reg compare0_negative_v;
    reg compare0_q_nonzero_u;
    reg compare0_q_nonzero_v;
    reg compare0_gt_den_u;
    reg compare0_gt_den_v;
    reg compare0_ge_den_u;
    reg compare0_ge_den_v;
    reg compare0_ge_twice_u;
    reg compare0_ge_twice_v;
    reg compare0_force_u;
    reg compare0_force_v;
    reg compare0_u_negative;
    reg compare0_v_negative;
    reg compare0_error;
    reg [31:0] compare0_q_u;
    reg [31:0] compare0_q_v;

    reg decision_valid;
    reg decision_adjust_down_u;
    reg decision_adjust_down_v;
    reg decision_adjust_up_u;
    reg decision_adjust_up_v;
    reg decision_bound_u;
    reg decision_bound_v;
    reg decision_force_u;
    reg decision_force_v;
    reg decision_u_negative;
    reg decision_v_negative;
    reg decision_error;
    reg [31:0] decision_q_reg_u;
    reg [31:0] decision_q_reg_v;

    wire [16:0] adjusted_low_u_next =
        {1'b0, decision_q_reg_u[15:0]} +
        (decision_adjust_up_u ? 17'd1 :
         decision_adjust_down_u ? 17'h1ffff : 17'd0);
    wire [16:0] adjusted_low_v_next =
        {1'b0, decision_q_reg_v[15:0]} +
        (decision_adjust_up_v ? 17'd1 :
         decision_adjust_down_v ? 17'h1ffff : 17'd0);

    reg adjust0_valid;
    reg [15:0] adjust0_low_u;
    reg [15:0] adjust0_low_v;
    reg adjust0_carry_u;
    reg adjust0_carry_v;
    reg [15:0] adjust0_high_u;
    reg [15:0] adjust0_high_v;
    reg adjust0_adjust_up_u;
    reg adjust0_adjust_up_v;
    reg adjust0_adjust_down_u;
    reg adjust0_adjust_down_v;
    reg adjust0_bound_u;
    reg adjust0_bound_v;
    reg adjust0_force_u;
    reg adjust0_force_v;
    reg adjust0_u_negative;
    reg adjust0_v_negative;
    reg adjust0_error;

    wire [16:0] adjusted_high_u_next =
        {1'b0, adjust0_high_u} +
        (adjust0_adjust_up_u ? {{16{1'b0}}, adjust0_carry_u} :
         (adjust0_adjust_down_u && adjust0_carry_u) ? 17'h1ffff :
         17'd0);
    wire [16:0] adjusted_high_v_next =
        {1'b0, adjust0_high_v} +
        (adjust0_adjust_up_v ? {{16{1'b0}}, adjust0_carry_v} :
         (adjust0_adjust_down_v && adjust0_carry_v) ? 17'h1ffff :
         17'd0);

    reg adjust1_valid;
    reg [31:0] adjust1_magnitude_u;
    reg [31:0] adjust1_magnitude_v;
    reg adjust1_overflow_u;
    reg adjust1_overflow_v;
    reg adjust1_u_negative;
    reg adjust1_v_negative;
    reg adjust1_error;

    wire clamp_u = adjust1_overflow_u ||
        (adjust1_u_negative ?
            (adjust1_magnitude_u[31] && |adjust1_magnitude_u[30:0]) :
            adjust1_magnitude_u[31]);
    wire clamp_v = adjust1_overflow_v ||
        (adjust1_v_negative ?
            (adjust1_magnitude_v[31] && |adjust1_magnitude_v[30:0]) :
            adjust1_magnitude_v[31]);
    wire [31:0] clamped_u = clamp_u ?
        (adjust1_u_negative ? 32'h8000_0000 : 32'h7fff_ffff) :
        adjust1_magnitude_u;
    wire [31:0] clamped_v = clamp_v ?
        (adjust1_v_negative ? 32'h8000_0000 : 32'h7fff_ffff) :
        adjust1_magnitude_v;
    wire [16:0] signed_low_u_next = adjust1_u_negative ?
        ({1'b0, ~clamped_u[15:0]} + 17'd1) :
        {1'b0, clamped_u[15:0]};
    wire [16:0] signed_low_v_next = adjust1_v_negative ?
        ({1'b0, ~clamped_v[15:0]} + 17'd1) :
        {1'b0, clamped_v[15:0]};

    reg sign0_valid;
    reg [15:0] sign0_low_u;
    reg [15:0] sign0_low_v;
    reg sign0_carry_u;
    reg sign0_carry_v;
    reg [15:0] sign0_high_u;
    reg [15:0] sign0_high_v;
    reg sign0_negative_u;
    reg sign0_negative_v;
    reg sign0_error;

    wire [16:0] signed_high_u_next = sign0_negative_u ?
        ({1'b0, ~sign0_high_u} + {{16{1'b0}}, sign0_carry_u}) :
        {1'b0, sign0_high_u};
    wire [16:0] signed_high_v_next = sign0_negative_v ?
        ({1'b0, ~sign0_high_v} + {{16{1'b0}}, sign0_carry_v}) :
        {1'b0, sign0_high_v};

    always @(posedge clk) begin
        if (!resetn) begin
            target0_valid <= 1'b0;
            target1_valid <= 1'b0;
            delta0_valid <= 1'b0;
            delta1_valid <= 1'b0;
            delta2_valid <= 1'b0;
            delta3_valid <= 1'b0;
            delta4_valid <= 1'b0;
            magnitude0_valid <= 1'b0;
            magnitude0_relay_valid <= 1'b0;
            magnitude1_valid <= 1'b0;
            magnitude2_valid <= 1'b0;
            magnitude3_valid <= 1'b0;
            magnitude4_valid <= 1'b0;
            compare0_valid <= 1'b0;
            decision_valid <= 1'b0;
            adjust0_valid <= 1'b0;
            adjust1_valid <= 1'b0;
            sign0_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            target0_valid <= in_valid;
            target1_valid <= target0_valid;
            delta0_valid <= target1_valid;
            delta1_valid <= delta0_valid;
            delta2_valid <= delta1_valid;
            delta3_valid <= delta2_valid;
            delta4_valid <= delta3_valid;
            magnitude0_valid <= delta4_valid;
            magnitude0_relay_valid <= magnitude0_valid;
            magnitude1_valid <= magnitude0_relay_valid;
            magnitude2_valid <= magnitude1_valid;
            magnitude3_valid <= magnitude2_valid;
            magnitude4_valid <= magnitude3_valid;
            compare0_valid <= magnitude4_valid;
            decision_valid <= compare0_valid;
            adjust0_valid <= decision_valid;
            adjust1_valid <= adjust0_valid;
            sign0_valid <= adjust1_valid;
            out_valid <= sign0_valid;
        end

        // Valid bits carry visibility; payload advances unconditionally so
        // the wide arithmetic stages do not consume routed clock enables.
        target0_word0 <= in_denominator[16:1];
        target0_word1_u <= target_word1_u_next[15:0];
        target0_word1_v <= target_word1_v_next[15:0];
        target0_carry_u <= target_word1_u_next[16];
        target0_carry_v <= target_word1_v_next[16];
        target0_source_hi_u <= in_source_u[31:16];
        target0_source_hi_v <= in_source_v[31:16];
        target0_product_u <= in_product_u;
        target0_product_v <= in_product_v;

        target1_word0 <= target0_word0;
        target1_word1_u <= target0_word1_u;
        target1_word1_v <= target0_word1_v;
        target1_word2_u <= target_word2_u_next[15:0];
        target1_word2_v <= target_word2_v_next[15:0];
        target1_word3_u <= target_word2_u_next[16];
        target1_word3_v <= target_word2_v_next[16];
        target1_product_u <= target0_product_u;
        target1_product_v <= target0_product_v;

        delta0_word0_u <= delta_word0_u_next[15:0];
        delta0_word0_v <= delta_word0_v_next[15:0];
        delta0_borrow_u <= delta_word0_u_next[16];
        delta0_borrow_v <= delta_word0_v_next[16];
        delta0_target_word1_u <= target1_word1_u;
        delta0_target_word1_v <= target1_word1_v;
        delta0_target_word2_u <= target1_word2_u;
        delta0_target_word2_v <= target1_word2_v;
        delta0_target_word3_u <= target1_word3_u;
        delta0_target_word3_v <= target1_word3_v;
        delta0_product_u <= target1_product_u[63:16];
        delta0_product_v <= target1_product_v[63:16];

        delta1_word0_u <= delta0_word0_u;
        delta1_word0_v <= delta0_word0_v;
        delta1_word1_u <= delta_word1_u_next[15:0];
        delta1_word1_v <= delta_word1_v_next[15:0];
        delta1_borrow_u <= delta_word1_u_next[16];
        delta1_borrow_v <= delta_word1_v_next[16];
        delta1_target_word2_u <= delta0_target_word2_u;
        delta1_target_word2_v <= delta0_target_word2_v;
        delta1_target_word3_u <= delta0_target_word3_u;
        delta1_target_word3_v <= delta0_target_word3_v;
        delta1_product_u <= delta0_product_u[63:32];
        delta1_product_v <= delta0_product_v[63:32];

        delta2_word0_u <= delta1_word0_u;
        delta2_word0_v <= delta1_word0_v;
        delta2_word1_u <= delta1_word1_u;
        delta2_word1_v <= delta1_word1_v;
        delta2_word2_u <= delta_word2_u_next[15:0];
        delta2_word2_v <= delta_word2_v_next[15:0];
        delta2_borrow_u <= delta_word2_u_next[16];
        delta2_borrow_v <= delta_word2_v_next[16];
        delta2_target_word3_u <= delta1_target_word3_u;
        delta2_target_word3_v <= delta1_target_word3_v;
        delta2_product_u <= delta1_product_u[63:48];
        delta2_product_v <= delta1_product_v[63:48];

        delta3_word0_u <= delta2_word0_u;
        delta3_word0_v <= delta2_word0_v;
        delta3_word1_u <= delta2_word1_u;
        delta3_word1_v <= delta2_word1_v;
        delta3_word2_u <= delta2_word2_u;
        delta3_word2_v <= delta2_word2_v;
        delta3_word3_u <= delta_word3_u_next[15:0];
        delta3_word3_v <= delta_word3_v_next[15:0];
        delta3_borrow_u <= delta_word3_u_next[16];
        delta3_borrow_v <= delta_word3_v_next[16];

        delta4_word0_u <= delta3_word0_u;
        delta4_word0_v <= delta3_word0_v;
        delta4_word1_u <= delta3_word1_u;
        delta4_word1_v <= delta3_word1_v;
        delta4_word2_u <= delta3_word2_u;
        delta4_word2_v <= delta3_word2_v;
        delta4_word3_u <= delta3_word3_u;
        delta4_word3_v <= delta3_word3_v;
        delta4_word4_u <= delta_word4_u_next[0];
        delta4_word4_v <= delta_word4_v_next[0];
        delta4_negative_u <= delta3_borrow_u;
        delta4_negative_v <= delta3_borrow_v;

        magnitude0_word0_u <= magnitude_word0_u_next[15:0];
        magnitude0_word0_v <= magnitude_word0_v_next[15:0];
        magnitude0_carry_u <= magnitude_word0_u_next[16];
        magnitude0_carry_v <= magnitude_word0_v_next[16];
        magnitude0_word1_u <= delta4_word1_u;
        magnitude0_word1_v <= delta4_word1_v;
        magnitude0_word2_u <= delta4_word2_u;
        magnitude0_word2_v <= delta4_word2_v;
        magnitude0_word3_u <= delta4_word3_u;
        magnitude0_word3_v <= delta4_word3_v;
        magnitude0_word4_u <= delta4_word4_u;
        magnitude0_word4_v <= delta4_word4_v;
        magnitude0_negative_u <= delta4_negative_u;
        magnitude0_negative_v <= delta4_negative_v;

        magnitude0_relay_word0_u <= magnitude0_word0_u;
        magnitude0_relay_word0_v <= magnitude0_word0_v;
        magnitude0_relay_carry_u <= magnitude0_carry_u;
        magnitude0_relay_carry_v <= magnitude0_carry_v;
        magnitude0_relay_word1_u <= magnitude0_word1_u;
        magnitude0_relay_word1_v <= magnitude0_word1_v;
        magnitude0_relay_word2_u <= magnitude0_word2_u;
        magnitude0_relay_word2_v <= magnitude0_word2_v;
        magnitude0_relay_word3_u <= magnitude0_word3_u;
        magnitude0_relay_word3_v <= magnitude0_word3_v;
        magnitude0_relay_word4_u <= magnitude0_word4_u;
        magnitude0_relay_word4_v <= magnitude0_word4_v;
        magnitude0_relay_negative_u <= magnitude0_negative_u;
        magnitude0_relay_negative_v <= magnitude0_negative_v;

        magnitude1_word0_u <= magnitude0_relay_word0_u;
        magnitude1_word0_v <= magnitude0_relay_word0_v;
        magnitude1_word1_u <= magnitude_word1_u_next[15:0];
        magnitude1_word1_v <= magnitude_word1_v_next[15:0];
        magnitude1_carry_u <= magnitude_word1_u_next[16];
        magnitude1_carry_v <= magnitude_word1_v_next[16];
        magnitude1_word2_u <= magnitude0_relay_word2_u;
        magnitude1_word2_v <= magnitude0_relay_word2_v;
        magnitude1_word3_u <= magnitude0_relay_word3_u;
        magnitude1_word3_v <= magnitude0_relay_word3_v;
        magnitude1_word4_u <= magnitude0_relay_word4_u;
        magnitude1_word4_v <= magnitude0_relay_word4_v;
        magnitude1_negative_u <= magnitude0_relay_negative_u;
        magnitude1_negative_v <= magnitude0_relay_negative_v;

        magnitude2_word0_u <= magnitude1_word0_u;
        magnitude2_word0_v <= magnitude1_word0_v;
        magnitude2_word1_u <= magnitude1_word1_u;
        magnitude2_word1_v <= magnitude1_word1_v;
        magnitude2_word2_u <= magnitude_word2_u_next[15:0];
        magnitude2_word2_v <= magnitude_word2_v_next[15:0];
        magnitude2_carry_u <= magnitude_word2_u_next[16];
        magnitude2_carry_v <= magnitude_word2_v_next[16];
        magnitude2_word3_u <= magnitude1_word3_u;
        magnitude2_word3_v <= magnitude1_word3_v;
        magnitude2_word4_u <= magnitude1_word4_u;
        magnitude2_word4_v <= magnitude1_word4_v;
        magnitude2_negative_u <= magnitude1_negative_u;
        magnitude2_negative_v <= magnitude1_negative_v;

        magnitude3_word0_u <= magnitude2_word0_u;
        magnitude3_word0_v <= magnitude2_word0_v;
        magnitude3_word1_u <= magnitude2_word1_u;
        magnitude3_word1_v <= magnitude2_word1_v;
        magnitude3_word2_u <= magnitude2_word2_u;
        magnitude3_word2_v <= magnitude2_word2_v;
        magnitude3_word3_u <= magnitude_word3_u_next[15:0];
        magnitude3_word3_v <= magnitude_word3_v_next[15:0];
        magnitude3_carry_u <= magnitude_word3_u_next[16];
        magnitude3_carry_v <= magnitude_word3_v_next[16];
        magnitude3_word4_u <= magnitude2_word4_u;
        magnitude3_word4_v <= magnitude2_word4_v;
        magnitude3_negative_u <= magnitude2_negative_u;
        magnitude3_negative_v <= magnitude2_negative_v;

        magnitude4_word0_u <= magnitude3_word0_u;
        magnitude4_word0_v <= magnitude3_word0_v;
        magnitude4_word1_u <= magnitude3_word1_u;
        magnitude4_word1_v <= magnitude3_word1_v;
        magnitude4_word2_u <= magnitude3_word2_u;
        magnitude4_word2_v <= magnitude3_word2_v;
        magnitude4_word3_u <= magnitude3_word3_u;
        magnitude4_word3_v <= magnitude3_word3_v;
        magnitude4_word4_u <= magnitude_word4_u_next[0];
        magnitude4_word4_v <= magnitude_word4_v_next[0];
        magnitude4_negative_u <= magnitude3_negative_u;
        magnitude4_negative_v <= magnitude3_negative_v;

        compare0_negative_u <= magnitude4_negative_u;
        compare0_negative_v <= magnitude4_negative_v;
        compare0_q_nonzero_u <= compare_meta_q_u != 32'd0;
        compare0_q_nonzero_v <= compare_meta_q_v != 32'd0;
        compare0_gt_den_u <= magnitude_u_above_den_width ||
            (magnitude4_word1_u > compare_meta_den[31:16]) ||
            ((magnitude4_word1_u == compare_meta_den[31:16]) &&
             (magnitude4_word0_u > compare_meta_den[15:0]));
        compare0_gt_den_v <= magnitude_v_above_den_width ||
            (magnitude4_word1_v > compare_meta_den[31:16]) ||
            ((magnitude4_word1_v == compare_meta_den[31:16]) &&
             (magnitude4_word0_v > compare_meta_den[15:0]));
        compare0_ge_den_u <= magnitude_u_above_den_width ||
            (magnitude4_word1_u > compare_meta_den[31:16]) ||
            ((magnitude4_word1_u == compare_meta_den[31:16]) &&
             (magnitude4_word0_u >= compare_meta_den[15:0]));
        compare0_ge_den_v <= magnitude_v_above_den_width ||
            (magnitude4_word1_v > compare_meta_den[31:16]) ||
            ((magnitude4_word1_v == compare_meta_den[31:16]) &&
             (magnitude4_word0_v >= compare_meta_den[15:0]));
        compare0_ge_twice_u <= magnitude_u_above_twice_width ||
            (magnitude_u_twice_hi > denominator_twice_hi) ||
            ((magnitude_u_twice_hi == denominator_twice_hi) &&
             (magnitude4_word0_u >= denominator_twice_lo));
        compare0_ge_twice_v <= magnitude_v_above_twice_width ||
            (magnitude_v_twice_hi > denominator_twice_hi) ||
            ((magnitude_v_twice_hi == denominator_twice_hi) &&
             (magnitude4_word0_v >= denominator_twice_lo));
        compare0_force_u <= compare_meta_force_u;
        compare0_force_v <= compare_meta_force_v;
        compare0_u_negative <= compare_meta_u_negative;
        compare0_v_negative <= compare_meta_v_negative;
        compare0_error <= compare_meta_error;
        compare0_q_u <= compare_meta_q_u;
        compare0_q_v <= compare_meta_q_v;

        decision_adjust_down_u <= compare0_negative_u &&
            compare0_q_nonzero_u;
        decision_adjust_down_v <= compare0_negative_v &&
            compare0_q_nonzero_v;
        decision_adjust_up_u <= !compare0_negative_u &&
            compare0_ge_den_u;
        decision_adjust_up_v <= !compare0_negative_v &&
            compare0_ge_den_v;
        decision_bound_u <= compare0_negative_u ?
            compare0_gt_den_u : compare0_ge_twice_u;
        decision_bound_v <= compare0_negative_v ?
            compare0_gt_den_v : compare0_ge_twice_v;
        decision_force_u <= compare0_force_u;
        decision_force_v <= compare0_force_v;
        decision_u_negative <= compare0_u_negative;
        decision_v_negative <= compare0_v_negative;
        decision_error <= compare0_error;
        decision_q_reg_u <= compare0_q_u;
        decision_q_reg_v <= compare0_q_v;

        adjust0_low_u <= adjusted_low_u_next[15:0];
        adjust0_low_v <= adjusted_low_v_next[15:0];
        adjust0_carry_u <= adjusted_low_u_next[16];
        adjust0_carry_v <= adjusted_low_v_next[16];
        adjust0_high_u <= decision_q_reg_u[31:16];
        adjust0_high_v <= decision_q_reg_v[31:16];
        adjust0_adjust_up_u <= decision_adjust_up_u;
        adjust0_adjust_up_v <= decision_adjust_up_v;
        adjust0_adjust_down_u <= decision_adjust_down_u;
        adjust0_adjust_down_v <= decision_adjust_down_v;
        adjust0_bound_u <= decision_bound_u;
        adjust0_bound_v <= decision_bound_v;
        adjust0_force_u <= decision_force_u;
        adjust0_force_v <= decision_force_v;
        adjust0_u_negative <= decision_u_negative;
        adjust0_v_negative <= decision_v_negative;
        adjust0_error <= decision_error;

        adjust1_magnitude_u <= {
            adjusted_high_u_next[15:0], adjust0_low_u
        };
        adjust1_magnitude_v <= {
            adjusted_high_v_next[15:0], adjust0_low_v
        };
        adjust1_overflow_u <= adjust0_force_u || adjust0_bound_u ||
            adjusted_high_u_next[16];
        adjust1_overflow_v <= adjust0_force_v || adjust0_bound_v ||
            adjusted_high_v_next[16];
        adjust1_u_negative <= adjust0_u_negative;
        adjust1_v_negative <= adjust0_v_negative;
        adjust1_error <= adjust0_error ||
            (!adjust0_force_u &&
             (adjust0_bound_u || adjusted_high_u_next[16])) ||
            (!adjust0_force_v &&
             (adjust0_bound_v || adjusted_high_v_next[16]));

        sign0_low_u <= signed_low_u_next[15:0];
        sign0_low_v <= signed_low_v_next[15:0];
        sign0_carry_u <= signed_low_u_next[16];
        sign0_carry_v <= signed_low_v_next[16];
        sign0_high_u <= clamped_u[31:16];
        sign0_high_v <= clamped_v[31:16];
        sign0_negative_u <= adjust1_u_negative;
        sign0_negative_v <= adjust1_v_negative;
        sign0_error <= adjust1_error;

        out_u <= {signed_high_u_next[15:0], sign0_low_u};
        out_v <= {signed_high_v_next[15:0], sign0_low_v};
        out_error <= sign0_error;
    end

endmodule
