`timescale 1ns / 1ps

module tb_mygpu_fragment_pipeline;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg flush = 1'b0;
    reg in_valid = 1'b0;
    reg in_enable = 1'b1;
    reg in_texture_enable = 1'b0;
    reg [31:0] in_primary = 32'd0;
    reg [31:0] in_texel = 32'd0;
    reg [31:0] in_destination = 32'd0;
    reg [1:0] in_texture_env = 2'd0;
    reg in_alpha_test_enable = 1'b0;
    reg [2:0] in_alpha_func = 3'd7;
    reg [7:0] in_alpha_ref = 8'd0;
    reg in_blend_enable = 1'b0;
    reg [2:0] in_blend_mode = 3'd0;
    reg in_depth_write_enable = 1'b1;
    reg in_probe = 1'b0;
    reg [5:0] in_addr = 6'd17;
    reg signed [31:0] in_depth = 32'sd1234;
    wire out_valid;
    wire out_enable;
    wire out_depth_write_enable;
    wire out_probe;
    wire [5:0] out_addr;
    wire signed [31:0] out_depth;
    wire [31:0] out_color;

    always #5 clk = ~clk;

    mygpu_fragment_pipeline dut (
        .clk(clk), .resetn(resetn), .flush(flush),
        .in_valid(in_valid), .in_enable(in_enable),
        .in_texture_enable(in_texture_enable),
        .in_primary(in_primary), .in_texel(in_texel),
        .in_destination(in_destination), .in_texture_env(in_texture_env),
        .in_alpha_test_enable(in_alpha_test_enable),
        .in_alpha_func(in_alpha_func), .in_alpha_ref(in_alpha_ref),
        .in_blend_enable(in_blend_enable), .in_blend_mode(in_blend_mode),
        .in_depth_write_enable(in_depth_write_enable),
        .in_probe(in_probe),
        .in_addr(in_addr), .in_depth(in_depth),
        .out_valid(out_valid), .out_enable(out_enable),
        .out_depth_write_enable(out_depth_write_enable),
        .out_probe(out_probe),
        .out_addr(out_addr), .out_depth(out_depth), .out_color(out_color)
    );

    function [7:0] modulate_channel;
        input [7:0] channel;
        input [7:0] scale;
        reg [16:0] rounded;
        begin
            rounded = channel * scale + 17'd128;
            modulate_channel = (rounded + (rounded >> 8)) >> 8;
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

    function [31:0] combine_texture;
        input [31:0] primary;
        input [31:0] texel;
        input [1:0] mode;
        reg [7:0] out_a;
        reg [7:0] out_r;
        reg [7:0] out_g;
        reg [7:0] out_b;
        begin
            case (mode)
                2'd0: begin
                    out_a = texel[31:24];
                    out_r = texel[23:16];
                    out_g = texel[15:8];
                    out_b = texel[7:0];
                end
                2'd2: begin
                    out_a = primary[31:24];
                    out_r = saturating_add_channel(
                        modulate_channel(texel[23:16], texel[31:24]),
                        modulate_channel(primary[23:16],
                                         8'hff - texel[31:24]));
                    out_g = saturating_add_channel(
                        modulate_channel(texel[15:8], texel[31:24]),
                        modulate_channel(primary[15:8],
                                         8'hff - texel[31:24]));
                    out_b = saturating_add_channel(
                        modulate_channel(texel[7:0], texel[31:24]),
                        modulate_channel(primary[7:0],
                                         8'hff - texel[31:24]));
                end
                2'd3: begin
                    out_a = modulate_channel(primary[31:24],
                                             texel[31:24]);
                    out_r = modulate_channel(primary[23:16],
                                             8'hff - texel[23:16]);
                    out_g = modulate_channel(primary[15:8],
                                             8'hff - texel[15:8]);
                    out_b = modulate_channel(primary[7:0],
                                             8'hff - texel[7:0]);
                end
                default: begin
                    out_a = modulate_channel(primary[31:24],
                                             texel[31:24]);
                    out_r = modulate_channel(primary[23:16],
                                             texel[23:16]);
                    out_g = modulate_channel(primary[15:8],
                                             texel[15:8]);
                    out_b = modulate_channel(primary[7:0], texel[7:0]);
                end
            endcase
            combine_texture = {out_a, out_r, out_g, out_b};
        end
    endfunction

    function [31:0] blend_fragment;
        input [31:0] source;
        input [31:0] destination;
        input [2:0] mode;
        reg [7:0] out_r;
        reg [7:0] out_g;
        reg [7:0] out_b;
        begin
            case (mode)
                3'd1: begin
                    out_r = saturating_add_channel(source[23:16],
                                                   destination[23:16]);
                    out_g = saturating_add_channel(source[15:8],
                                                   destination[15:8]);
                    out_b = saturating_add_channel(source[7:0],
                                                   destination[7:0]);
                end
                3'd2: begin
                    out_r = modulate_channel(destination[23:16],
                                             8'hff - source[23:16]);
                    out_g = modulate_channel(destination[15:8],
                                             8'hff - source[15:8]);
                    out_b = modulate_channel(destination[7:0],
                                             8'hff - source[7:0]);
                end
                3'd3: begin
                    out_r = saturating_add_channel(
                        modulate_channel(source[23:16],
                                         destination[23:16]),
                        modulate_channel(destination[23:16],
                                         8'hff - source[31:24]));
                    out_g = saturating_add_channel(
                        modulate_channel(source[15:8], destination[15:8]),
                        modulate_channel(destination[15:8],
                                         8'hff - source[31:24]));
                    out_b = saturating_add_channel(
                        modulate_channel(source[7:0], destination[7:0]),
                        modulate_channel(destination[7:0],
                                         8'hff - source[31:24]));
                end
                default: begin
                    out_r = saturating_add_channel(
                        modulate_channel(source[23:16], source[31:24]),
                        modulate_channel(destination[23:16],
                                         8'hff - source[31:24]));
                    out_g = saturating_add_channel(
                        modulate_channel(source[15:8], source[31:24]),
                        modulate_channel(destination[15:8],
                                         8'hff - source[31:24]));
                    out_b = saturating_add_channel(
                        modulate_channel(source[7:0], source[31:24]),
                        modulate_channel(destination[7:0],
                                         8'hff - source[31:24]));
                end
            endcase
            blend_fragment = {8'hff, out_r, out_g, out_b};
        end
    endfunction

    task run_case;
        input texture_enable;
        input [1:0] texture_env;
        input blend_enable;
        input [2:0] blend_mode;
        input alpha_test_enable;
        input [2:0] alpha_func;
        input [7:0] alpha_ref;
        input [31:0] primary;
        input [31:0] texel;
        input [31:0] destination;
        reg [31:0] expected_source;
        reg [31:0] expected_color;
        reg expected_enable;
        integer timeout;
        begin
            expected_source = texture_enable ?
                combine_texture(primary, texel, texture_env) : primary;
            expected_color = blend_enable ?
                blend_fragment(expected_source, destination, blend_mode) :
                expected_source;
            expected_enable = !alpha_test_enable ||
                compare_alpha(alpha_func, expected_source[31:24], alpha_ref);

            @(negedge clk);
            in_texture_enable = texture_enable;
            in_texture_env = texture_env;
            in_blend_enable = blend_enable;
            in_blend_mode = blend_mode;
            in_alpha_test_enable = alpha_test_enable;
            in_alpha_func = alpha_func;
            in_alpha_ref = alpha_ref;
            in_probe = texture_enable;
            in_primary = primary;
            in_texel = texel;
            in_destination = destination;
            in_valid = 1'b1;
            @(negedge clk);
            in_valid = 1'b0;

            timeout = 0;
            while (!out_valid && timeout < 40) begin
                @(posedge clk);
                timeout = timeout + 1;
            end
            if (!out_valid) begin
                $display("FAIL fragment pipeline timeout");
                $finish;
            end
            if (out_color !== expected_color ||
                out_enable !== expected_enable ||
                out_depth_write_enable !== 1'b1 ||
                out_probe !== texture_enable ||
                out_addr !== 6'd17 || out_depth !== 32'sd1234) begin
                $display("FAIL fragment pipeline tex=%0d env=%0d blend=%0d/%0d alpha=%0d got color=%h en=%0d depth_en=%0d probe=%0d addr=%0d depth=%0d expected color=%h en=%0d probe=%0d",
                         texture_enable, texture_env, blend_enable,
                         blend_mode, alpha_test_enable, out_color,
                         out_enable, out_depth_write_enable, out_probe,
                         out_addr, out_depth, expected_color,
                         expected_enable, texture_enable);
                $finish;
            end
            @(posedge clk);
        end
    endtask

    initial begin
        repeat (4) @(posedge clk);
        // Release synchronous reset away from the sampling edge. run_case
        // waits another negedge, leaving one idle clock for the local flush.
        @(negedge clk);
        resetn = 1'b1;

        run_case(1'b0, 2'd0, 1'b0, 3'd0, 1'b0, 3'd7, 8'd0,
                 32'h80ff0000, 32'h00000000, 32'hff0000ff);
        run_case(1'b0, 2'd0, 1'b1, 3'd0, 1'b0, 3'd7, 8'd0,
                 32'h80ff0000, 32'h00000000, 32'hff0000ff);
        run_case(1'b1, 2'd0, 1'b0, 3'd0, 1'b0, 3'd7, 8'd0,
                 32'h80402010, 32'hc01080f0, 32'hff203040);
        run_case(1'b1, 2'd1, 1'b1, 3'd1, 1'b0, 3'd7, 8'd0,
                 32'h80402010, 32'hc01080f0, 32'hff203040);
        run_case(1'b1, 2'd2, 1'b1, 3'd2, 1'b0, 3'd7, 8'd0,
                 32'h80402010, 32'hc01080f0, 32'hff203040);
        run_case(1'b1, 2'd3, 1'b1, 3'd3, 1'b0, 3'd7, 8'd0,
                 32'h80402010, 32'hc01080f0, 32'hff203040);
        run_case(1'b1, 2'd1, 1'b1, 3'd0, 1'b1, 3'd4, 8'he0,
                 32'h40402010, 32'h801080f0, 32'hff203040);

        $display("PASS DSP fragment pipeline texture alpha and blend state");
        $finish;
    end
endmodule
