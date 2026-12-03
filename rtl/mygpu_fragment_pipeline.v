`timescale 1ns / 1ps

// Fixed-function fragment/ROP pipeline for one pixel.  The texture combine
// and framebuffer blend equations deliberately use registered DSP products;
// four instances form the 2x2 quad datapath in each raster lane.
module mygpu_fragment_pipeline (
    input wire clk,
    input wire resetn,
    input wire flush,

    input wire in_valid,
    input wire in_enable,
    input wire in_probe,
    input wire in_texture_enable,
    input wire [31:0] in_primary,
    input wire [31:0] in_texel,
    input wire [31:0] in_destination,
    input wire [1:0] in_texture_env,
    input wire in_alpha_test_enable,
    input wire [2:0] in_alpha_func,
    input wire [7:0] in_alpha_ref,
    input wire in_blend_enable,
    input wire [2:0] in_blend_mode,
    input wire in_depth_write_enable,
    input wire [5:0] in_addr,
    input wire signed [31:0] in_depth,

    output reg out_valid,
    output reg out_enable,
    output reg out_probe,
    output reg out_depth_write_enable,
    output reg [5:0] out_addr,
    output reg signed [31:0] out_depth,
    output reg [31:0] out_color
);

    function [7:0] product_div255;
        input [15:0] product;
        reg [16:0] rounded;
        begin
            rounded = {1'b0, product} + 17'd128;
            product_div255 = (rounded + (rounded >> 8)) >> 8;
        end
    endfunction

    function [7:0] saturating_add_channel;
        input [7:0] a;
        input [7:0] b;
        reg [8:0] sum;
        begin
            sum = {1'b0, a} + {1'b0, b};
            saturating_add_channel = sum[8] ? 8'hff : sum[7:0];
        end
    endfunction

    function compare_alpha;
        input [2:0] compare_code;
        input [7:0] incoming;
        input [7:0] reference;
        begin
            case (compare_code)
                3'd0: compare_alpha = 1'b0;
                3'd1: compare_alpha = incoming < reference;
                3'd2: compare_alpha = incoming == reference;
                3'd3: compare_alpha = incoming <= reference;
                3'd4: compare_alpha = incoming > reference;
                3'd5: compare_alpha = incoming != reference;
                3'd6: compare_alpha = incoming >= reference;
                default: compare_alpha = 1'b1;
            endcase
        end
    endfunction

    reg texture_passthrough;
    reg texture_alpha_passthrough;
    reg [31:0] texture_passthrough_color;
    reg [7:0] texture_term0_a;
    reg [7:0] texture_factor0_a;
    reg [7:0] texture_term0_r;
    reg [7:0] texture_factor0_r;
    reg [7:0] texture_term1_r;
    reg [7:0] texture_factor1_r;
    reg [7:0] texture_term0_g;
    reg [7:0] texture_factor0_g;
    reg [7:0] texture_term1_g;
    reg [7:0] texture_factor1_g;
    reg [7:0] texture_term0_b;
    reg [7:0] texture_factor0_b;
    reg [7:0] texture_term1_b;
    reg [7:0] texture_factor1_b;

    always @* begin
        texture_passthrough = 1'b0;
        texture_alpha_passthrough = 1'b0;
        texture_passthrough_color = in_primary;
        texture_term0_a = in_primary[31:24];
        texture_factor0_a = in_texel[31:24];
        texture_term0_r = in_primary[23:16];
        texture_factor0_r = in_texel[23:16];
        texture_term1_r = 8'd0;
        texture_factor1_r = 8'd0;
        texture_term0_g = in_primary[15:8];
        texture_factor0_g = in_texel[15:8];
        texture_term1_g = 8'd0;
        texture_factor1_g = 8'd0;
        texture_term0_b = in_primary[7:0];
        texture_factor0_b = in_texel[7:0];
        texture_term1_b = 8'd0;
        texture_factor1_b = 8'd0;

        if (!in_texture_enable) begin
            texture_passthrough = 1'b1;
            texture_passthrough_color = in_primary;
        end else begin
            case (in_texture_env)
                2'd0: begin
                    texture_passthrough = 1'b1;
                    texture_passthrough_color = in_texel;
                end
                2'd2: begin
                    texture_alpha_passthrough = 1'b1;
                    texture_term0_a = 8'd0;
                    texture_factor0_a = 8'd0;
                    texture_term0_r = in_texel[23:16];
                    texture_factor0_r = in_texel[31:24];
                    texture_term1_r = in_primary[23:16];
                    texture_factor1_r = 8'hff - in_texel[31:24];
                    texture_term0_g = in_texel[15:8];
                    texture_factor0_g = in_texel[31:24];
                    texture_term1_g = in_primary[15:8];
                    texture_factor1_g = 8'hff - in_texel[31:24];
                    texture_term0_b = in_texel[7:0];
                    texture_factor0_b = in_texel[31:24];
                    texture_term1_b = in_primary[7:0];
                    texture_factor1_b = 8'hff - in_texel[31:24];
                end
                2'd3: begin
                    texture_term0_a = in_primary[31:24];
                    texture_factor0_a = in_texel[31:24];
                    texture_term0_r = in_primary[23:16];
                    texture_factor0_r = 8'hff - in_texel[23:16];
                    texture_term0_g = in_primary[15:8];
                    texture_factor0_g = 8'hff - in_texel[15:8];
                    texture_term0_b = in_primary[7:0];
                    texture_factor0_b = 8'hff - in_texel[7:0];
                end
                default: begin
                    // MODULATE operands are the defaults above.
                end
            endcase
        end
    end

    // Keep the fault/start flush out of the high-fanout DSP reset network.
    // Each pixel pipeline captures it locally; synthesis may replicate this
    // register close to the consumers without extending the fault datapath.
    (* max_fanout = 32 *) reg pipeline_flush_q;
    always @(posedge clk) begin
        if (!resetn) begin
            pipeline_flush_q <= 1'b1;
        end else begin
            pipeline_flush_q <= flush;
        end
    end

    wire pipeline_resetn = resetn && !pipeline_flush_q;
    wire texture_valid_a;
    wire texture_valid_r0;
    wire texture_valid_r1;
    wire texture_valid_g0;
    wire texture_valid_g1;
    wire texture_valid_b0;
    wire texture_valid_b1;
    wire [15:0] texture_product_a;
    wire [15:0] texture_product_r0;
    wire [15:0] texture_product_r1;
    wire [15:0] texture_product_g0;
    wire [15:0] texture_product_g1;
    wire [15:0] texture_product_b0;
    wire [15:0] texture_product_b1;

    mygpu_dsp_mul_chunk #(.A_WIDTH(8), .B_WIDTH(8)) texture_mul_a (
        .clk(clk), .resetn(pipeline_resetn), .in_valid(in_valid),
        .in_a(texture_term0_a), .in_b(texture_factor0_a),
        .out_valid(texture_valid_a), .out_product(texture_product_a)
    );
    mygpu_dsp_mul_chunk #(.A_WIDTH(8), .B_WIDTH(8)) texture_mul_r0 (
        .clk(clk), .resetn(pipeline_resetn), .in_valid(in_valid),
        .in_a(texture_term0_r), .in_b(texture_factor0_r),
        .out_valid(texture_valid_r0), .out_product(texture_product_r0)
    );
    mygpu_dsp_mul_chunk #(.A_WIDTH(8), .B_WIDTH(8)) texture_mul_r1 (
        .clk(clk), .resetn(pipeline_resetn), .in_valid(in_valid),
        .in_a(texture_term1_r), .in_b(texture_factor1_r),
        .out_valid(texture_valid_r1), .out_product(texture_product_r1)
    );
    mygpu_dsp_mul_chunk #(.A_WIDTH(8), .B_WIDTH(8)) texture_mul_g0 (
        .clk(clk), .resetn(pipeline_resetn), .in_valid(in_valid),
        .in_a(texture_term0_g), .in_b(texture_factor0_g),
        .out_valid(texture_valid_g0), .out_product(texture_product_g0)
    );
    mygpu_dsp_mul_chunk #(.A_WIDTH(8), .B_WIDTH(8)) texture_mul_g1 (
        .clk(clk), .resetn(pipeline_resetn), .in_valid(in_valid),
        .in_a(texture_term1_g), .in_b(texture_factor1_g),
        .out_valid(texture_valid_g1), .out_product(texture_product_g1)
    );
    mygpu_dsp_mul_chunk #(.A_WIDTH(8), .B_WIDTH(8)) texture_mul_b0 (
        .clk(clk), .resetn(pipeline_resetn), .in_valid(in_valid),
        .in_a(texture_term0_b), .in_b(texture_factor0_b),
        .out_valid(texture_valid_b0), .out_product(texture_product_b0)
    );
    mygpu_dsp_mul_chunk #(.A_WIDTH(8), .B_WIDTH(8)) texture_mul_b1 (
        .clk(clk), .resetn(pipeline_resetn), .in_valid(in_valid),
        .in_a(texture_term1_b), .in_b(texture_factor1_b),
        .out_valid(texture_valid_b1), .out_product(texture_product_b1)
    );

    wire texture_products_valid =
        texture_valid_a && texture_valid_r0 && texture_valid_r1 &&
        texture_valid_g0 && texture_valid_g1 &&
        texture_valid_b0 && texture_valid_b1;

    // Validity remains in resettable FFs. Payload-only three-cycle delays
    // expose only their final tap, so SRLs remove replicated FF routing while
    // preserving the fixed fragment latency and one-pixel-per-cycle rate.
    (* shreg_extract = "no" *) reg [2:0] texture_meta_valid;
    (* shreg_extract = "yes" *) reg [2:0] texture_passthrough_q;
    (* shreg_extract = "yes" *) reg [2:0] texture_alpha_passthrough_q;
    (* shreg_extract = "yes" *) reg [31:0] texture_passthrough_color_q [0:2];
    (* shreg_extract = "yes" *) reg [31:0] texture_primary_q [0:2];
    (* shreg_extract = "yes" *) reg [31:0] texture_destination_q [0:2];
    (* shreg_extract = "yes" *) reg [2:0] texture_alpha_test_enable_q;
    (* shreg_extract = "yes" *) reg [2:0] texture_alpha_func_q [0:2];
    (* shreg_extract = "yes" *) reg [7:0] texture_alpha_ref_q [0:2];
    (* shreg_extract = "yes" *) reg [2:0] texture_blend_enable_q;
    (* shreg_extract = "yes" *) reg [2:0] texture_blend_mode_q [0:2];
    (* shreg_extract = "yes" *) reg [2:0] texture_depth_write_enable_q;
    (* shreg_extract = "yes" *) reg [2:0] texture_fragment_enable_q;
    (* shreg_extract = "yes" *) reg [2:0] texture_probe_q;
    (* shreg_extract = "yes" *) reg [5:0] texture_addr_q [0:2];
    (* shreg_extract = "yes" *) reg signed [31:0] texture_depth_q [0:2];

    integer texture_meta_index;
    always @(posedge clk) begin
        if (!resetn || pipeline_flush_q) begin
            texture_meta_valid <= 3'b000;
        end else begin
            texture_meta_valid <= {texture_meta_valid[1:0], in_valid};
        end
    end

    // Valid state is the sole visibility guard for this metadata pipeline.
    // Keep reset/flush off the replicated payload clock enables.
    always @(posedge clk) begin
        texture_passthrough_q <=
            {texture_passthrough_q[1:0], texture_passthrough};
        texture_alpha_passthrough_q <= {
            texture_alpha_passthrough_q[1:0],
            texture_alpha_passthrough
        };
        texture_alpha_test_enable_q <= {
            texture_alpha_test_enable_q[1:0],
            in_alpha_test_enable
        };
        texture_blend_enable_q <=
            {texture_blend_enable_q[1:0], in_blend_enable};
        texture_depth_write_enable_q <= {
            texture_depth_write_enable_q[1:0],
            in_depth_write_enable
        };
        texture_fragment_enable_q <=
            {texture_fragment_enable_q[1:0], in_enable};
        texture_probe_q <= {texture_probe_q[1:0], in_probe};

        texture_passthrough_color_q[0] <= texture_passthrough_color;
        texture_primary_q[0] <= in_primary;
        texture_destination_q[0] <= in_destination;
        texture_alpha_func_q[0] <= in_alpha_func;
        texture_alpha_ref_q[0] <= in_alpha_ref;
        texture_blend_mode_q[0] <= in_blend_mode;
        texture_addr_q[0] <= in_addr;
        texture_depth_q[0] <= in_depth;
        for (texture_meta_index = 1; texture_meta_index < 3;
             texture_meta_index = texture_meta_index + 1) begin
            texture_passthrough_color_q[texture_meta_index] <=
                texture_passthrough_color_q[texture_meta_index - 1];
            texture_primary_q[texture_meta_index] <=
                texture_primary_q[texture_meta_index - 1];
            texture_destination_q[texture_meta_index] <=
                texture_destination_q[texture_meta_index - 1];
            texture_alpha_func_q[texture_meta_index] <=
                texture_alpha_func_q[texture_meta_index - 1];
            texture_alpha_ref_q[texture_meta_index] <=
                texture_alpha_ref_q[texture_meta_index - 1];
            texture_blend_mode_q[texture_meta_index] <=
                texture_blend_mode_q[texture_meta_index - 1];
            texture_addr_q[texture_meta_index] <=
                texture_addr_q[texture_meta_index - 1];
            texture_depth_q[texture_meta_index] <=
                texture_depth_q[texture_meta_index - 1];
        end
    end

    // Keep the DSP output boundary explicit.  At 400 MHz the product
    // normalization and saturating add cannot share a cycle with the DSP
    // PREG clock-to-out and the following ROP register.  This stage remains
    // fully pipelined: it adds one cycle of latency but still accepts one
    // fragment every cycle.
    reg texture_result_stage_valid;
    reg [15:0] texture_result_stage_product_a;
    reg [15:0] texture_result_stage_product_r0;
    reg [15:0] texture_result_stage_product_r1;
    reg [15:0] texture_result_stage_product_g0;
    reg [15:0] texture_result_stage_product_g1;
    reg [15:0] texture_result_stage_product_b0;
    reg [15:0] texture_result_stage_product_b1;
    (* shreg_extract = "no" *) reg texture_result_stage_passthrough;
    (* shreg_extract = "no" *) reg texture_result_stage_alpha_passthrough;
    (* shreg_extract = "no" *) reg [31:0] texture_result_stage_passthrough_color;
    (* shreg_extract = "no" *) reg [31:0] texture_result_stage_primary;
    (* shreg_extract = "no" *) reg [31:0] texture_result_stage_destination;
    (* shreg_extract = "no" *) reg texture_result_stage_alpha_test_enable;
    (* shreg_extract = "no" *) reg [2:0] texture_result_stage_alpha_func;
    (* shreg_extract = "no" *) reg [7:0] texture_result_stage_alpha_ref;
    (* shreg_extract = "no" *) reg texture_result_stage_blend_enable;
    (* shreg_extract = "no" *) reg [2:0] texture_result_stage_blend_mode;
    (* shreg_extract = "no" *) reg texture_result_stage_depth_write_enable;
    (* shreg_extract = "no" *) reg texture_result_stage_fragment_enable;
    (* shreg_extract = "no" *) reg texture_result_stage_probe;
    (* shreg_extract = "no" *) reg [5:0] texture_result_stage_addr;
    (* shreg_extract = "no" *) reg signed [31:0] texture_result_stage_depth;

    always @(posedge clk) begin
        if (!resetn || pipeline_flush_q) begin
            texture_result_stage_valid <= 1'b0;
        end else begin
            texture_result_stage_valid <=
                texture_products_valid && texture_meta_valid[2];
        end
    end

    always @(posedge clk) begin
        texture_result_stage_product_a <= texture_product_a;
        texture_result_stage_product_r0 <= texture_product_r0;
        texture_result_stage_product_r1 <= texture_product_r1;
        texture_result_stage_product_g0 <= texture_product_g0;
        texture_result_stage_product_g1 <= texture_product_g1;
        texture_result_stage_product_b0 <= texture_product_b0;
        texture_result_stage_product_b1 <= texture_product_b1;
        texture_result_stage_passthrough <= texture_passthrough_q[2];
        texture_result_stage_alpha_passthrough <=
            texture_alpha_passthrough_q[2];
        texture_result_stage_passthrough_color <=
            texture_passthrough_color_q[2];
        texture_result_stage_primary <= texture_primary_q[2];
        texture_result_stage_destination <= texture_destination_q[2];
        texture_result_stage_alpha_test_enable <=
            texture_alpha_test_enable_q[2];
        texture_result_stage_alpha_func <= texture_alpha_func_q[2];
        texture_result_stage_alpha_ref <= texture_alpha_ref_q[2];
        texture_result_stage_blend_enable <= texture_blend_enable_q[2];
        texture_result_stage_blend_mode <= texture_blend_mode_q[2];
        texture_result_stage_depth_write_enable <=
            texture_depth_write_enable_q[2];
        texture_result_stage_fragment_enable <=
            texture_fragment_enable_q[2];
        texture_result_stage_probe <= texture_probe_q[2];
        texture_result_stage_addr <= texture_addr_q[2];
        texture_result_stage_depth <= texture_depth_q[2];
    end

    // Normalize the seven DSP products in their own stage.  The routed Fury
    // build showed that div255 followed by the saturating channel add cannot
    // close at 400 MHz.  Keeping the two operations on opposite sides of this
    // boundary preserves one-fragment-per-cycle throughput.
    reg texture_normalize_stage_valid;
    reg [7:0] texture_normalize_stage_a;
    reg [7:0] texture_normalize_stage_r0;
    reg [7:0] texture_normalize_stage_r1;
    reg [7:0] texture_normalize_stage_g0;
    reg [7:0] texture_normalize_stage_g1;
    reg [7:0] texture_normalize_stage_b0;
    reg [7:0] texture_normalize_stage_b1;
    (* shreg_extract = "no" *) reg texture_normalize_stage_passthrough;
    (* shreg_extract = "no" *) reg [31:0] texture_normalize_stage_passthrough_color;
    (* shreg_extract = "no" *) reg [31:0] texture_normalize_stage_destination;
    (* shreg_extract = "no" *) reg texture_normalize_stage_alpha_test_enable;
    (* shreg_extract = "no" *) reg [2:0] texture_normalize_stage_alpha_func;
    (* shreg_extract = "no" *) reg [7:0] texture_normalize_stage_alpha_ref;
    (* shreg_extract = "no" *) reg texture_normalize_stage_blend_enable;
    (* shreg_extract = "no" *) reg [2:0] texture_normalize_stage_blend_mode;
    (* shreg_extract = "no" *) reg texture_normalize_stage_depth_write_enable;
    (* shreg_extract = "no" *) reg texture_normalize_stage_fragment_enable;
    (* shreg_extract = "no" *) reg texture_normalize_stage_probe;
    (* shreg_extract = "no" *) reg [5:0] texture_normalize_stage_addr;
    (* shreg_extract = "no" *) reg signed [31:0] texture_normalize_stage_depth;

    always @(posedge clk) begin
        if (!resetn || pipeline_flush_q) begin
            texture_normalize_stage_valid <= 1'b0;
        end else begin
            texture_normalize_stage_valid <= texture_result_stage_valid;
        end
    end

    always @(posedge clk) begin
        texture_normalize_stage_a <=
            texture_result_stage_alpha_passthrough ?
            texture_result_stage_primary[31:24] :
            product_div255(texture_result_stage_product_a);
        texture_normalize_stage_r0 <=
            product_div255(texture_result_stage_product_r0);
        texture_normalize_stage_r1 <=
            product_div255(texture_result_stage_product_r1);
        texture_normalize_stage_g0 <=
            product_div255(texture_result_stage_product_g0);
        texture_normalize_stage_g1 <=
            product_div255(texture_result_stage_product_g1);
        texture_normalize_stage_b0 <=
            product_div255(texture_result_stage_product_b0);
        texture_normalize_stage_b1 <=
            product_div255(texture_result_stage_product_b1);
        texture_normalize_stage_passthrough <=
            texture_result_stage_passthrough;
        texture_normalize_stage_passthrough_color <=
            texture_result_stage_passthrough_color;
        texture_normalize_stage_destination <=
            texture_result_stage_destination;
        texture_normalize_stage_alpha_test_enable <=
            texture_result_stage_alpha_test_enable;
        texture_normalize_stage_alpha_func <=
            texture_result_stage_alpha_func;
        texture_normalize_stage_alpha_ref <=
            texture_result_stage_alpha_ref;
        texture_normalize_stage_blend_enable <=
            texture_result_stage_blend_enable;
        texture_normalize_stage_blend_mode <=
            texture_result_stage_blend_mode;
        texture_normalize_stage_depth_write_enable <=
            texture_result_stage_depth_write_enable;
        texture_normalize_stage_fragment_enable <=
            texture_result_stage_fragment_enable;
        texture_normalize_stage_probe <= texture_result_stage_probe;
        texture_normalize_stage_addr <= texture_result_stage_addr;
        texture_normalize_stage_depth <= texture_result_stage_depth;
    end

    // Capture the texture-combine additions before saturation and source
    // selection.  This removes the add/saturate/mux chain seen between the
    // normalize and ROP stages in the routed Fury build while retaining one
    // fragment per clock.
    reg texture_add_stage_valid;
    reg [7:0] texture_add_stage_a;
    reg [8:0] texture_add_stage_r;
    reg [8:0] texture_add_stage_g;
    reg [8:0] texture_add_stage_b;
    (* shreg_extract = "no" *) reg texture_add_stage_passthrough;
    (* shreg_extract = "no" *) reg [31:0] texture_add_stage_passthrough_color;
    (* shreg_extract = "no" *) reg [31:0] texture_add_stage_destination;
    (* shreg_extract = "no" *) reg texture_add_stage_alpha_test_enable;
    (* shreg_extract = "no" *) reg [2:0] texture_add_stage_alpha_func;
    (* shreg_extract = "no" *) reg [7:0] texture_add_stage_alpha_ref;
    (* shreg_extract = "no" *) reg texture_add_stage_blend_enable;
    (* shreg_extract = "no" *) reg [2:0] texture_add_stage_blend_mode;
    (* shreg_extract = "no" *) reg texture_add_stage_depth_write_enable;
    (* shreg_extract = "no" *) reg texture_add_stage_fragment_enable;
    (* shreg_extract = "no" *) reg texture_add_stage_probe;
    (* shreg_extract = "no" *) reg [5:0] texture_add_stage_addr;
    (* shreg_extract = "no" *) reg signed [31:0] texture_add_stage_depth;

    always @(posedge clk) begin
        if (!resetn || pipeline_flush_q) begin
            texture_add_stage_valid <= 1'b0;
        end else begin
            texture_add_stage_valid <= texture_normalize_stage_valid;
        end
    end

    always @(posedge clk) begin
        texture_add_stage_a <= texture_normalize_stage_a;
        texture_add_stage_r <=
            {1'b0, texture_normalize_stage_r0} +
            {1'b0, texture_normalize_stage_r1};
        texture_add_stage_g <=
            {1'b0, texture_normalize_stage_g0} +
            {1'b0, texture_normalize_stage_g1};
        texture_add_stage_b <=
            {1'b0, texture_normalize_stage_b0} +
            {1'b0, texture_normalize_stage_b1};
        texture_add_stage_passthrough <=
            texture_normalize_stage_passthrough;
        texture_add_stage_passthrough_color <=
            texture_normalize_stage_passthrough_color;
        texture_add_stage_destination <=
            texture_normalize_stage_destination;
        texture_add_stage_alpha_test_enable <=
            texture_normalize_stage_alpha_test_enable;
        texture_add_stage_alpha_func <=
            texture_normalize_stage_alpha_func;
        texture_add_stage_alpha_ref <=
            texture_normalize_stage_alpha_ref;
        texture_add_stage_blend_enable <=
            texture_normalize_stage_blend_enable;
        texture_add_stage_blend_mode <=
            texture_normalize_stage_blend_mode;
        texture_add_stage_depth_write_enable <=
            texture_normalize_stage_depth_write_enable;
        texture_add_stage_fragment_enable <=
            texture_normalize_stage_fragment_enable;
        texture_add_stage_probe <= texture_normalize_stage_probe;
        texture_add_stage_addr <= texture_normalize_stage_addr;
        texture_add_stage_depth <= texture_normalize_stage_depth;
    end

    wire [7:0] texture_result_r = texture_add_stage_r[8] ?
        8'hff : texture_add_stage_r[7:0];
    wire [7:0] texture_result_g = texture_add_stage_g[8] ?
        8'hff : texture_add_stage_g[7:0];
    wire [7:0] texture_result_b = texture_add_stage_b[8] ?
        8'hff : texture_add_stage_b[7:0];
    wire [31:0] texture_source = texture_add_stage_passthrough ?
        texture_add_stage_passthrough_color : {
            texture_add_stage_a, texture_result_r,
            texture_result_g, texture_result_b
        };

    // Register the texture-combine result before the ROP.  Besides matching
    // the natural fixed-function pipeline boundary, this keeps the div255
    // carry chains out of the blend DSP input path without reducing issue
    // throughput.
    reg blend_stage_valid;
    (* shreg_extract = "no" *) reg [31:0] blend_stage_source;
    (* shreg_extract = "no" *) reg [31:0] blend_stage_destination;
    (* shreg_extract = "no" *) reg blend_stage_alpha_test_enable;
    (* shreg_extract = "no" *) reg [2:0] blend_stage_alpha_func;
    (* shreg_extract = "no" *) reg [7:0] blend_stage_alpha_ref;
    (* shreg_extract = "no" *) reg blend_stage_enable;
    (* shreg_extract = "no" *) reg [2:0] blend_stage_mode;
    (* shreg_extract = "no" *) reg blend_stage_fragment_enable;
    (* shreg_extract = "no" *) reg blend_stage_probe;
    (* shreg_extract = "no" *) reg blend_stage_depth_write_enable;
    (* shreg_extract = "no" *) reg [5:0] blend_stage_addr;
    (* shreg_extract = "no" *) reg signed [31:0] blend_stage_depth;

    always @(posedge clk) begin
        if (!resetn || pipeline_flush_q) begin
            blend_stage_valid <= 1'b0;
        end else begin
            blend_stage_valid <= texture_add_stage_valid;
        end
    end

    always @(posedge clk) begin
        blend_stage_source <= texture_source;
        blend_stage_destination <= texture_add_stage_destination;
        blend_stage_alpha_test_enable <=
            texture_add_stage_alpha_test_enable;
        blend_stage_alpha_func <= texture_add_stage_alpha_func;
        blend_stage_alpha_ref <= texture_add_stage_alpha_ref;
        blend_stage_enable <= texture_add_stage_blend_enable;
        blend_stage_mode <= texture_add_stage_blend_mode;
        blend_stage_fragment_enable <=
            texture_add_stage_fragment_enable;
        blend_stage_probe <= texture_add_stage_probe;
        blend_stage_depth_write_enable <=
            texture_add_stage_depth_write_enable;
        blend_stage_addr <= texture_add_stage_addr;
        blend_stage_depth <= texture_add_stage_depth;
    end

    wire blend_stage_alpha_pass =
        !blend_stage_alpha_test_enable ||
        compare_alpha(blend_stage_alpha_func, blend_stage_source[31:24],
                      blend_stage_alpha_ref);

    reg blend_passthrough;
    reg blend_additive;
    reg [7:0] blend_term0_r;
    reg [7:0] blend_factor0_r;
    reg [7:0] blend_term1_r;
    reg [7:0] blend_factor1_r;
    reg [7:0] blend_term0_g;
    reg [7:0] blend_factor0_g;
    reg [7:0] blend_term1_g;
    reg [7:0] blend_factor1_g;
    reg [7:0] blend_term0_b;
    reg [7:0] blend_factor0_b;
    reg [7:0] blend_term1_b;
    reg [7:0] blend_factor1_b;

    always @* begin
        blend_passthrough = !blend_stage_enable;
        blend_additive = 1'b0;
        blend_term0_r = blend_stage_source[23:16];
        blend_factor0_r = blend_stage_source[31:24];
        blend_term1_r = blend_stage_destination[23:16];
        blend_factor1_r = 8'hff - blend_stage_source[31:24];
        blend_term0_g = blend_stage_source[15:8];
        blend_factor0_g = blend_stage_source[31:24];
        blend_term1_g = blend_stage_destination[15:8];
        blend_factor1_g = 8'hff - blend_stage_source[31:24];
        blend_term0_b = blend_stage_source[7:0];
        blend_factor0_b = blend_stage_source[31:24];
        blend_term1_b = blend_stage_destination[7:0];
        blend_factor1_b = 8'hff - blend_stage_source[31:24];

        if (blend_stage_enable) begin
            case (blend_stage_mode)
                3'd1: begin
                    blend_additive = 1'b1;
                    blend_term0_r = 8'd0;
                    blend_factor0_r = 8'd0;
                    blend_term1_r = 8'd0;
                    blend_factor1_r = 8'd0;
                    blend_term0_g = 8'd0;
                    blend_factor0_g = 8'd0;
                    blend_term1_g = 8'd0;
                    blend_factor1_g = 8'd0;
                    blend_term0_b = 8'd0;
                    blend_factor0_b = 8'd0;
                    blend_term1_b = 8'd0;
                    blend_factor1_b = 8'd0;
                end
                3'd2: begin
                    blend_term0_r = blend_stage_destination[23:16];
                    blend_factor0_r = 8'hff - blend_stage_source[23:16];
                    blend_term1_r = 8'd0;
                    blend_factor1_r = 8'd0;
                    blend_term0_g = blend_stage_destination[15:8];
                    blend_factor0_g = 8'hff - blend_stage_source[15:8];
                    blend_term1_g = 8'd0;
                    blend_factor1_g = 8'd0;
                    blend_term0_b = blend_stage_destination[7:0];
                    blend_factor0_b = 8'hff - blend_stage_source[7:0];
                    blend_term1_b = 8'd0;
                    blend_factor1_b = 8'd0;
                end
                3'd3: begin
                    blend_term0_r = blend_stage_source[23:16];
                    blend_factor0_r = blend_stage_destination[23:16];
                    blend_term1_r = blend_stage_destination[23:16];
                    blend_factor1_r = 8'hff - blend_stage_source[31:24];
                    blend_term0_g = blend_stage_source[15:8];
                    blend_factor0_g = blend_stage_destination[15:8];
                    blend_term1_g = blend_stage_destination[15:8];
                    blend_factor1_g = 8'hff - blend_stage_source[31:24];
                    blend_term0_b = blend_stage_source[7:0];
                    blend_factor0_b = blend_stage_destination[7:0];
                    blend_term1_b = blend_stage_destination[7:0];
                    blend_factor1_b = 8'hff - blend_stage_source[31:24];
                end
                default: begin
                    // SRC_ALPHA, ONE_MINUS_SRC_ALPHA operands are defaults.
                end
            endcase
        end
    end

    wire blend_valid_r0;
    wire blend_valid_r1;
    wire blend_valid_g0;
    wire blend_valid_g1;
    wire blend_valid_b0;
    wire blend_valid_b1;
    wire [15:0] blend_product_r0;
    wire [15:0] blend_product_r1;
    wire [15:0] blend_product_g0;
    wire [15:0] blend_product_g1;
    wire [15:0] blend_product_b0;
    wire [15:0] blend_product_b1;

    mygpu_dsp_mul_chunk #(.A_WIDTH(8), .B_WIDTH(8)) blend_mul_r0 (
        .clk(clk), .resetn(pipeline_resetn), .in_valid(blend_stage_valid),
        .in_a(blend_term0_r), .in_b(blend_factor0_r),
        .out_valid(blend_valid_r0), .out_product(blend_product_r0)
    );
    mygpu_dsp_mul_chunk #(.A_WIDTH(8), .B_WIDTH(8)) blend_mul_r1 (
        .clk(clk), .resetn(pipeline_resetn), .in_valid(blend_stage_valid),
        .in_a(blend_term1_r), .in_b(blend_factor1_r),
        .out_valid(blend_valid_r1), .out_product(blend_product_r1)
    );
    mygpu_dsp_mul_chunk #(.A_WIDTH(8), .B_WIDTH(8)) blend_mul_g0 (
        .clk(clk), .resetn(pipeline_resetn), .in_valid(blend_stage_valid),
        .in_a(blend_term0_g), .in_b(blend_factor0_g),
        .out_valid(blend_valid_g0), .out_product(blend_product_g0)
    );
    mygpu_dsp_mul_chunk #(.A_WIDTH(8), .B_WIDTH(8)) blend_mul_g1 (
        .clk(clk), .resetn(pipeline_resetn), .in_valid(blend_stage_valid),
        .in_a(blend_term1_g), .in_b(blend_factor1_g),
        .out_valid(blend_valid_g1), .out_product(blend_product_g1)
    );
    mygpu_dsp_mul_chunk #(.A_WIDTH(8), .B_WIDTH(8)) blend_mul_b0 (
        .clk(clk), .resetn(pipeline_resetn), .in_valid(blend_stage_valid),
        .in_a(blend_term0_b), .in_b(blend_factor0_b),
        .out_valid(blend_valid_b0), .out_product(blend_product_b0)
    );
    mygpu_dsp_mul_chunk #(.A_WIDTH(8), .B_WIDTH(8)) blend_mul_b1 (
        .clk(clk), .resetn(pipeline_resetn), .in_valid(blend_stage_valid),
        .in_a(blend_term1_b), .in_b(blend_factor1_b),
        .out_valid(blend_valid_b1), .out_product(blend_product_b1)
    );

    wire blend_products_valid =
        blend_valid_r0 && blend_valid_r1 &&
        blend_valid_g0 && blend_valid_g1 &&
        blend_valid_b0 && blend_valid_b1;

    (* shreg_extract = "no" *) reg [2:0] blend_meta_valid;
    (* shreg_extract = "yes" *) reg [2:0] blend_passthrough_q;
    (* shreg_extract = "yes" *) reg [2:0] blend_additive_q;
    (* shreg_extract = "yes" *) reg [31:0] blend_source_q [0:2];
    (* shreg_extract = "yes" *) reg [31:0] blend_destination_q [0:2];
    (* shreg_extract = "yes" *) reg [2:0] blend_fragment_enable_q;
    (* shreg_extract = "yes" *) reg [2:0] blend_probe_q;
    (* shreg_extract = "yes" *) reg [2:0] blend_depth_write_enable_q;
    (* shreg_extract = "yes" *) reg [5:0] blend_addr_q [0:2];
    (* shreg_extract = "yes" *) reg signed [31:0] blend_depth_q [0:2];

    integer blend_meta_index;
    always @(posedge clk) begin
        if (!resetn || pipeline_flush_q) begin
            blend_meta_valid <= 3'b000;
        end else begin
            blend_meta_valid <= {blend_meta_valid[1:0], blend_stage_valid};
        end
    end

    always @(posedge clk) begin
        blend_passthrough_q <=
            {blend_passthrough_q[1:0], blend_passthrough};
        blend_additive_q <=
            {blend_additive_q[1:0], blend_additive};
        blend_fragment_enable_q <= {
            blend_fragment_enable_q[1:0],
            blend_stage_fragment_enable && blend_stage_alpha_pass
        };
        blend_probe_q <= {blend_probe_q[1:0], blend_stage_probe};
        blend_depth_write_enable_q <= {
            blend_depth_write_enable_q[1:0],
            blend_stage_depth_write_enable
        };

        blend_source_q[0] <= blend_stage_source;
        blend_destination_q[0] <= blend_stage_destination;
        blend_addr_q[0] <= blend_stage_addr;
        blend_depth_q[0] <= blend_stage_depth;
        for (blend_meta_index = 1; blend_meta_index < 3;
             blend_meta_index = blend_meta_index + 1) begin
            blend_source_q[blend_meta_index] <=
                blend_source_q[blend_meta_index - 1];
            blend_destination_q[blend_meta_index] <=
                blend_destination_q[blend_meta_index - 1];
            blend_addr_q[blend_meta_index] <=
                blend_addr_q[blend_meta_index - 1];
            blend_depth_q[blend_meta_index] <=
                blend_depth_q[blend_meta_index - 1];
        end
    end

    // Split product normalization from the final ROP add/mux.  This keeps
    // one fragment per cycle while shortening the post-DSP color path.
    reg blend_result_stage_valid;
    reg [7:0] blend_result_stage_r0;
    reg [7:0] blend_result_stage_r1;
    reg [7:0] blend_result_stage_g0;
    reg [7:0] blend_result_stage_g1;
    reg [7:0] blend_result_stage_b0;
    reg [7:0] blend_result_stage_b1;
    reg blend_result_stage_passthrough;
    reg blend_result_stage_additive;
    reg [31:0] blend_result_stage_source;
    reg [31:0] blend_result_stage_destination;
    reg blend_result_stage_fragment_enable;
    reg blend_result_stage_probe;
    reg blend_result_stage_depth_write_enable;
    reg [5:0] blend_result_stage_addr;
    reg signed [31:0] blend_result_stage_depth;

    always @(posedge clk) begin
        if (!resetn || pipeline_flush_q) begin
            blend_result_stage_valid <= 1'b0;
        end else begin
            blend_result_stage_valid <=
                blend_products_valid && blend_meta_valid[2];
        end
    end

    always @(posedge clk) begin
        blend_result_stage_r0 <= product_div255(blend_product_r0);
        blend_result_stage_r1 <= product_div255(blend_product_r1);
        blend_result_stage_g0 <= product_div255(blend_product_g0);
        blend_result_stage_g1 <= product_div255(blend_product_g1);
        blend_result_stage_b0 <= product_div255(blend_product_b0);
        blend_result_stage_b1 <= product_div255(blend_product_b1);
        blend_result_stage_passthrough <= blend_passthrough_q[2];
        blend_result_stage_additive <= blend_additive_q[2];
        blend_result_stage_source <= blend_source_q[2];
        blend_result_stage_destination <= blend_destination_q[2];
        blend_result_stage_fragment_enable <=
            blend_fragment_enable_q[2];
        blend_result_stage_probe <= blend_probe_q[2];
        blend_result_stage_depth_write_enable <=
            blend_depth_write_enable_q[2];
        blend_result_stage_addr <= blend_addr_q[2];
        blend_result_stage_depth <= blend_depth_q[2];
    end

    // Register both possible ROP additions before saturation and output
    // selection.  The normal and additive equations stay parallel, so the
    // extra boundary changes latency only and cannot reduce issue rate.
    reg blend_add_stage_valid;
    reg [8:0] blend_add_stage_r;
    reg [8:0] blend_add_stage_g;
    reg [8:0] blend_add_stage_b;
    reg [8:0] blend_add_stage_additive_r;
    reg [8:0] blend_add_stage_additive_g;
    reg [8:0] blend_add_stage_additive_b;
    reg blend_add_stage_passthrough;
    reg blend_add_stage_additive;
    reg [31:0] blend_add_stage_source;
    reg blend_add_stage_fragment_enable;
    reg blend_add_stage_probe;
    reg blend_add_stage_depth_write_enable;
    reg [5:0] blend_add_stage_addr;
    reg signed [31:0] blend_add_stage_depth;

    always @(posedge clk) begin
        if (!resetn || pipeline_flush_q) begin
            blend_add_stage_valid <= 1'b0;
        end else begin
            blend_add_stage_valid <= blend_result_stage_valid;
        end
    end

    always @(posedge clk) begin
        blend_add_stage_r <=
            {1'b0, blend_result_stage_r0} +
            {1'b0, blend_result_stage_r1};
        blend_add_stage_g <=
            {1'b0, blend_result_stage_g0} +
            {1'b0, blend_result_stage_g1};
        blend_add_stage_b <=
            {1'b0, blend_result_stage_b0} +
            {1'b0, blend_result_stage_b1};
        blend_add_stage_additive_r <=
            {1'b0, blend_result_stage_source[23:16]} +
            {1'b0, blend_result_stage_destination[23:16]};
        blend_add_stage_additive_g <=
            {1'b0, blend_result_stage_source[15:8]} +
            {1'b0, blend_result_stage_destination[15:8]};
        blend_add_stage_additive_b <=
            {1'b0, blend_result_stage_source[7:0]} +
            {1'b0, blend_result_stage_destination[7:0]};
        blend_add_stage_passthrough <= blend_result_stage_passthrough;
        blend_add_stage_additive <= blend_result_stage_additive;
        blend_add_stage_source <= blend_result_stage_source;
        blend_add_stage_fragment_enable <=
            blend_result_stage_fragment_enable;
        blend_add_stage_probe <= blend_result_stage_probe;
        blend_add_stage_depth_write_enable <=
            blend_result_stage_depth_write_enable;
        blend_add_stage_addr <= blend_result_stage_addr;
        blend_add_stage_depth <= blend_result_stage_depth;
    end

    wire [7:0] blend_result_r = blend_add_stage_r[8] ?
        8'hff : blend_add_stage_r[7:0];
    wire [7:0] blend_result_g = blend_add_stage_g[8] ?
        8'hff : blend_add_stage_g[7:0];
    wire [7:0] blend_result_b = blend_add_stage_b[8] ?
        8'hff : blend_add_stage_b[7:0];
    wire [7:0] blend_additive_r = blend_add_stage_additive_r[8] ?
        8'hff : blend_add_stage_additive_r[7:0];
    wire [7:0] blend_additive_g = blend_add_stage_additive_g[8] ?
        8'hff : blend_add_stage_additive_g[7:0];
    wire [7:0] blend_additive_b = blend_add_stage_additive_b[8] ?
        8'hff : blend_add_stage_additive_b[7:0];
    wire [31:0] blended_color = blend_add_stage_passthrough ?
        blend_add_stage_source : blend_add_stage_additive ? {
            8'hff,
            blend_additive_r, blend_additive_g, blend_additive_b
        } : {8'hff, blend_result_r, blend_result_g, blend_result_b};

    always @(posedge clk) begin
        if (!resetn || pipeline_flush_q) begin
            out_valid <= 1'b0;
        end else begin
            out_valid <= blend_add_stage_valid;
        end
    end


    always @(posedge clk) begin
        out_enable <= blend_add_stage_fragment_enable;
        out_probe <= blend_add_stage_probe;
        out_depth_write_enable <=
            blend_add_stage_depth_write_enable;
        out_addr <= blend_add_stage_addr;
        out_depth <= blend_add_stage_depth;
        out_color <= blended_color;
    end

endmodule
