`timescale 1ns / 1ps

module tb_mygpu_dsp_mul_pipeline;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg in_valid = 1'b0;
    reg signed [31:0] in_a = 32'sd0;
    reg signed [31:0] in_b = 32'sd0;
    wire out_valid;
    wire signed [63:0] out_product;
    integer response_count = 0;
    integer cycles = 0;

    always #5 clk = ~clk;

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32),
        .B_WIDTH(32),
        .SIGNED_MULTIPLY(1)
    ) dut (
        .clk(clk),
        .resetn(resetn),
        .in_valid(in_valid),
        .in_a(in_a),
        .in_b(in_b),
        .out_valid(out_valid),
        .out_product(out_product)
    );

    always @(posedge clk) begin
        if (resetn) begin
            cycles <= cycles + 1;
            if (out_valid) begin
                case (response_count)
                    0: if (out_product !== -64'sd63) begin
                        $display("FAIL signed DSP product 0: %0d", out_product);
                        $finish;
                    end
                    1: if (out_product !== -64'sd827115) begin
                        $display("FAIL signed DSP product 1: %0d", out_product);
                        $finish;
                    end
                    2: if (out_product !== 64'sd2147483648) begin
                        $display("FAIL signed DSP product 2: %0d", out_product);
                        $finish;
                    end
                    default: begin
                        $display("FAIL unexpected signed DSP response");
                        $finish;
                    end
                endcase
                response_count <= response_count + 1;
            end
            if (cycles > 30) begin
                $display("FAIL signed DSP pipeline timeout");
                $finish;
            end
        end
    end

    initial begin
        repeat (3) @(posedge clk);
        resetn = 1'b1;

        @(negedge clk);
        in_valid = 1'b1;
        in_a = -32'sd7;
        in_b = 32'sd9;
        @(negedge clk);
        in_a = 32'sd12345;
        in_b = -32'sd67;
        @(negedge clk);
        in_a = 32'sd32768;
        in_b = 32'sd65536;
        @(negedge clk);
        in_valid = 1'b0;

        wait (response_count == 3);
        @(posedge clk);
        $display("PASS registered DSP input, MREG and PREG pipeline");
        $finish;
    end
endmodule

module tb_mygpu_dsp_mul_u16_pipeline;
    localparam integer LATENCY = 7;
    reg clk = 0;
    reg resetn = 0;
    reg in_valid = 0;
    reg [15:0] in_a = 0, in_b = 0;
    wire default_valid, ff_valid;
    wire [31:0] default_product, ff_product;
    reg [LATENCY-1:0] expected_valid = 0;
    reg [31:0] expected_product [0:LATENCY-1];
    integer received = 0;
    integer i, stage;
    integer seed = 32'h1957beef;

    always #5 clk = ~clk;

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(16), .B_WIDTH(16), .SIGNED_MULTIPLY(0)
    ) default_mapping (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .in_a(in_a), .in_b(in_b),
        .out_valid(default_valid), .out_product(default_product)
    );
    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(16), .B_WIDTH(16), .SIGNED_MULTIPLY(0),
        .POST_PRODUCT_SHREG_EXTRACT("no")
    ) ff_mapping (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .in_a(in_a), .in_b(in_b),
        .out_valid(ff_valid), .out_product(ff_product)
    );

    always @(posedge clk) begin
        if (!resetn)
            expected_valid <= 0;
        else
            expected_valid <= {expected_valid[LATENCY-2:0], in_valid};
        expected_product[0] <= {16'd0, in_a} * {16'd0, in_b};
        for (stage = 1; stage < LATENCY; stage = stage + 1)
            expected_product[stage] <= expected_product[stage-1];
        #1;
        if (default_valid !== expected_valid[LATENCY-1] ||
            ff_valid !== expected_valid[LATENCY-1])
            $fatal(1, "unsigned DSP valid/latency/reset mismatch");
        if (expected_valid[LATENCY-1]) begin
            if (ff_product !== expected_product[LATENCY-1] ||
                default_product !== expected_product[LATENCY-1])
                $fatal(1, "unsigned DSP expected %h got ff=%h default=%h",
                    expected_product[LATENCY-1], ff_product, default_product);
            received = received + 1;
        end
    end

    initial begin
        // The UNISIM run holds global startup reset for its first 100 ns.
        repeat (15) @(negedge clk);
        for (i = 0; i < 160; i = i + 1) begin
            @(negedge clk);
            // Reset with transactions in flight, then exercise bubbles and
            // back-to-back high-bit-set unsigned products used by LOD math.
            resetn = i != 50 && i != 51;
            in_valid = i < 40 || i % 5 != 0;
            case (i % 8)
                0: begin in_a = 16'hffff; in_b = 16'hffff; end
                1: begin in_a = 16'h8000; in_b = 16'h8000; end
                2: begin in_a = 16'h0000; in_b = 16'hffff; end
                3: begin in_a = 16'h0001; in_b = 16'hffff; end
                4: begin in_a = 16'h0100; in_b = 16'h00ff; end
                default: begin in_a = $random(seed); in_b = $random(seed); end
            endcase
        end
        @(negedge clk);
        in_valid = 0;
        repeat (LATENCY + 2) @(negedge clk);
        if (received < 100)
            $fatal(1, "insufficient unsigned DSP responses: %0d", received);
        $display("PASS unsigned DSP post-product FF mapping: 7-cycle latency, reset, bubbles and products");
        $finish;
    end

    initial begin
        #20000;
        $fatal(1, "unsigned DSP pipeline timeout");
    end
endmodule

module tb_mygpu_tile_raster_lane_texture_queue;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    wire texture_rsp_valid;
    reg response_started = 1'b0;
    wire texture_req_valid;
    wire tile_write_en0;
    wire [5:0] tile_write_addr0;
    wire [31:0] tile_write_color0;
    wire tile_write_en1;
    wire [5:0] tile_write_addr1;
    wire [31:0] tile_write_color1;
    wire tile_write_en2;
    wire tile_write_en3;
    wire busy;
    wire done;
    wire error;
    integer accepted = 0;
    integer writes = 0;
    integer cycles = 0;

    always #5 clk = ~clk;
    assign texture_rsp_valid =
        response_started && dut.texture_inflight_count != 0;

    mygpu_tile_raster_lane #(
        .PIPELINED_TEXTURE_QUEUE_READ(1)
    ) dut (
        .clk(clk), .resetn(resetn), .start(start),
        .setup_color(32'haabbccdd), .setup_texture_enable(1'b1),
        .setup_pipeline_state(23'h000793),
        .setup_clear_color(32'hff000000),
        .clip_min_x_abs(11'd0), .clip_max_x_abs(11'd15),
        .clip_min_y_abs(10'd0), .clip_max_y_abs(10'd2),
        .setup_a0(32'sd0), .setup_b0(32'sd0), .setup_c0(32'sd1),
        .setup_a1(32'sd0), .setup_b1(32'sd0), .setup_c1(32'sd1),
        .setup_a2(32'sd0), .setup_b2(32'sd0), .setup_c2(32'sd1),
        .setup_z_dx(32'sd1), .setup_z_dy(32'sd0), .setup_z_c(32'sd100),
        .setup_u_dx(32'sd1), .setup_u_dy(32'sd0), .setup_u_c(32'sd0),
        .setup_v_dx(32'sd0), .setup_v_dy(32'sd0), .setup_v_c(32'sd0),
        .setup_inv_w_dx(32'sd0), .setup_inv_w_dy(32'sd0),
        .setup_inv_w_c(32'sd65536),
        .setup_color_fractional(1'b0),
        .setup_color_a_dx(16'sd0), .setup_color_a_dy(16'sd0),
        .setup_color_a_c(32'sd170),
        .setup_color_r_dx(16'sd0), .setup_color_r_dy(16'sd0),
        .setup_color_r_c(32'sd187),
        .setup_color_g_dx(16'sd0), .setup_color_g_dy(16'sd0),
        .setup_color_g_c(32'sd204),
        .setup_color_b_dx(16'sd0), .setup_color_b_dy(16'sd0),
        .setup_color_b_c(32'sd221),
        .probe_enable(1'b0), .probe_x(11'd0), .probe_y(10'd0),
        .setup_triangle_index(32'd0),
        .setup_texture_index(12'd0),
        .texture_req_valid(texture_req_valid), .texture_req_ready(1'b1),
        .texture_req_u0(), .texture_req_v0(),
        .texture_req_u1(), .texture_req_v1(),
        .texture_req_u2(), .texture_req_v2(),
        .texture_req_u3(), .texture_req_v3(),
        .texture_req_mask(),
        .texture_rsp_valid(texture_rsp_valid), .texture_rsp_error(1'b0),
        .texture_rsp_texel0(32'hffff_ffff),
        .texture_rsp_texel1(32'hffff_ffff),
        .texture_rsp_texel2(32'hffff_ffff),
        .texture_rsp_texel3(32'hffff_ffff),
        .tile_read_addr0(), .tile_read_valid0(1'b0),
        .tile_read_depth0(32'sd0), .tile_read_color0(32'd0),
        .tile_read_addr1(), .tile_read_valid1(1'b0),
        .tile_read_depth1(32'sd0), .tile_read_color1(32'd0),
        .tile_read_addr2(), .tile_read_valid2(1'b0),
        .tile_read_depth2(32'sd0), .tile_read_color2(32'd0),
        .tile_read_addr3(), .tile_read_valid3(1'b0),
        .tile_read_depth3(32'sd0), .tile_read_color3(32'd0),
        .tile_write_en0(tile_write_en0),
        .tile_write_depth_en0(),
        .tile_write_addr0(tile_write_addr0), .tile_write_depth0(),
        .tile_write_color0(tile_write_color0),
        .tile_write_en1(tile_write_en1),
        .tile_write_depth_en1(),
        .tile_write_addr1(tile_write_addr1), .tile_write_depth1(),
        .tile_write_color1(tile_write_color1),
        .tile_write_en2(tile_write_en2), .tile_write_depth_en2(),
        .tile_write_addr2(),
        .tile_write_depth2(), .tile_write_color2(),
        .tile_write_en3(tile_write_en3), .tile_write_depth_en3(),
        .tile_write_addr3(),
        .tile_write_depth3(), .tile_write_color3(),
        .busy(busy), .done(done), .error(error)
    );

    always @(posedge clk) begin
        if (resetn) begin
            cycles = cycles + 1;
            if (texture_req_valid)
                accepted = accepted + 1;
            if (tile_write_en0 || tile_write_en1 ||
                tile_write_en2 || tile_write_en3) begin
                if (!response_started || !tile_write_en0 ||
                    !tile_write_en1 ||
                    tile_write_en2 != (writes < 8) ||
                    tile_write_en3 != (writes < 8) ||
                    tile_write_addr0 != writes ||
                    tile_write_addr1 != writes ||
                    tile_write_color0 != 32'haabbccdd ||
                    tile_write_color1 != 32'haabbccdd) begin
                    $display("FAIL texture queue write=%0d en=%b%b%b%b addr=%0d/%0d color=%h/%h",
                             writes, tile_write_en3, tile_write_en2,
                             tile_write_en1, tile_write_en0,
                             tile_write_addr0, tile_write_addr1,
                             tile_write_color0, tile_write_color1);
                    $finish;
                end
                writes = writes + 1;
            end
            if (cycles > 500) begin
                $display("FAIL texture queue timeout accepted=%0d writes=%0d",
                         accepted, writes);
                $finish;
            end
        end
    end

    initial begin
        repeat (3) @(posedge clk);
        resetn = 1'b1;
        @(negedge clk);
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;

        wait (accepted == 4 &&
              dut.quad_total_count == 8 &&
              dut.texture_inflight_count == 4);
        if (writes != 0 || done) begin
            $display("FAIL lane did not queue eight raster and four TMU quads");
            $finish;
        end

        @(negedge clk);
        response_started = 1'b1;

        wait (done);
        // done accompanies the final queued write; let the scoreboard count
        // that registered output before checking the total.
        @(posedge clk);
        #1;
        if (error || accepted != 16 || writes != 16) begin
            $display("FAIL queued texture lane accepted=%0d writes=%0d error=%0d",
                     accepted, writes, error);
            $finish;
        end
        $display("PASS raster lane tracks four concurrent TMU quads");
        $finish;
    end
endmodule

module tb_mygpu_tile_raster_lane_fragment_state;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    reg [22:0] setup_pipeline_state = 23'h20061e;
    reg [31:0] setup_triangle_index = 32'd7;
    wire tile_write_en0;
    wire tile_write_depth_en0;
    wire [5:0] tile_write_addr0;
    wire signed [31:0] tile_write_depth0;
    wire [31:0] tile_write_color0;
    wire tile_write_en1;
    wire tile_write_en2;
    wire tile_write_en3;
    wire probe_result_valid;
    wire [31:0] probe_result_status;
    wire probe_result_output_enabled;
    wire probe_result_textured;
    wire [1:0] probe_result_pixel;
    wire [31:0] probe_result_triangle;
    wire signed [31:0] probe_result_u_over_w;
    wire signed [31:0] probe_result_v_over_w;
    wire signed [31:0] probe_result_inv_w;
    wire signed [31:0] probe_result_u;
    wire signed [31:0] probe_result_v;
    wire [31:0] probe_result_texel;
    wire [31:0] probe_result_primary;
    wire [31:0] probe_result_destination;
    wire [31:0] probe_result_final;
    wire signed [31:0] probe_result_depth;
    wire [31:0] probe_result_pipeline_state;
    wire signed [31:0] probe_result_stored_depth;
    reg probe_seen = 1'b0;
    wire done;
    wire error;
    integer cycles = 0;

    always #5 clk = ~clk;

    mygpu_tile_raster_lane dut (
        .clk(clk), .resetn(resetn), .start(start),
        .setup_color(32'h80ff0000), .setup_texture_enable(1'b0),
        .setup_pipeline_state(setup_pipeline_state),
        .setup_clear_color(32'hff101010),
        .clip_min_x_abs(11'd0), .clip_max_x_abs(11'd0),
        .clip_min_y_abs(10'd0), .clip_max_y_abs(10'd0),
        .setup_a0(32'sd0), .setup_b0(32'sd0), .setup_c0(32'sd1),
        .setup_a1(32'sd0), .setup_b1(32'sd0), .setup_c1(32'sd1),
        .setup_a2(32'sd0), .setup_b2(32'sd0), .setup_c2(32'sd1),
        .setup_z_dx(32'sd0), .setup_z_dy(32'sd0), .setup_z_c(32'sd100),
        .setup_u_dx(32'sd0), .setup_u_dy(32'sd0), .setup_u_c(32'sd0),
        .setup_v_dx(32'sd0), .setup_v_dy(32'sd0), .setup_v_c(32'sd0),
        .setup_inv_w_dx(32'sd0), .setup_inv_w_dy(32'sd0),
        .setup_inv_w_c(32'sd65536),
        .setup_color_fractional(1'b0),
        .setup_color_a_dx(16'sd0), .setup_color_a_dy(16'sd0),
        .setup_color_a_c(32'sd128),
        .setup_color_r_dx(16'sd0), .setup_color_r_dy(16'sd0),
        .setup_color_r_c(32'sd255),
        .setup_color_g_dx(16'sd0), .setup_color_g_dy(16'sd0),
        .setup_color_g_c(32'sd0),
        .setup_color_b_dx(16'sd0), .setup_color_b_dy(16'sd0),
        .setup_color_b_c(32'sd0),
        .probe_enable(1'b1), .probe_x(11'd0), .probe_y(10'd0),
        .setup_triangle_index(setup_triangle_index),
        .setup_texture_index(12'd0),
        .texture_req_valid(), .texture_req_ready(1'b0),
        .texture_req_u0(), .texture_req_v0(),
        .texture_req_u1(), .texture_req_v1(),
        .texture_req_u2(), .texture_req_v2(),
        .texture_req_u3(), .texture_req_v3(),
        .texture_req_mask(),
        .texture_rsp_valid(1'b0), .texture_rsp_error(1'b0),
        .texture_rsp_texel0(32'd0), .texture_rsp_texel1(32'd0),
        .texture_rsp_texel2(32'd0), .texture_rsp_texel3(32'd0),
        .tile_read_addr0(), .tile_read_valid0(1'b1),
        .tile_read_depth0(32'sd50), .tile_read_color0(32'hff0000ff),
        .tile_read_addr1(), .tile_read_valid1(1'b1),
        .tile_read_depth1(32'sd50), .tile_read_color1(32'hff0000ff),
        .tile_read_addr2(), .tile_read_valid2(1'b1),
        .tile_read_depth2(32'sd50), .tile_read_color2(32'hff0000ff),
        .tile_read_addr3(), .tile_read_valid3(1'b1),
        .tile_read_depth3(32'sd50), .tile_read_color3(32'hff0000ff),
        .tile_write_en0(tile_write_en0),
        .tile_write_depth_en0(tile_write_depth_en0),
        .tile_write_addr0(tile_write_addr0),
        .tile_write_depth0(tile_write_depth0),
        .tile_write_color0(tile_write_color0),
        .tile_write_en1(tile_write_en1), .tile_write_depth_en1(),
        .tile_write_addr1(), .tile_write_depth1(), .tile_write_color1(),
        .tile_write_en2(tile_write_en2), .tile_write_depth_en2(),
        .tile_write_addr2(), .tile_write_depth2(), .tile_write_color2(),
        .tile_write_en3(tile_write_en3), .tile_write_depth_en3(),
        .tile_write_addr3(), .tile_write_depth3(), .tile_write_color3(),
        .probe_result_valid(probe_result_valid),
        .probe_result_status(probe_result_status),
        .probe_result_output_enabled(probe_result_output_enabled),
        .probe_result_textured(probe_result_textured),
        .probe_result_pixel(probe_result_pixel),
        .probe_result_triangle(probe_result_triangle),
        .probe_result_u_over_w(probe_result_u_over_w),
        .probe_result_v_over_w(probe_result_v_over_w),
        .probe_result_inv_w(probe_result_inv_w),
        .probe_result_u(probe_result_u),
        .probe_result_v(probe_result_v),
        .probe_result_texel(probe_result_texel),
        .probe_result_primary(probe_result_primary),
        .probe_result_destination(probe_result_destination),
        .probe_result_final(probe_result_final),
        .probe_result_depth(probe_result_depth),
        .probe_result_pipeline_state(probe_result_pipeline_state),
        .probe_result_stored_depth(probe_result_stored_depth),
        .busy(), .done(done), .error(error)
    );

    always @(posedge clk) begin
        if (probe_result_valid)
            probe_seen <= 1'b1;
        if (resetn && !done) begin
            cycles = cycles + 1;
            if (cycles > 120) begin
                $display("FAIL fragment-state raster timeout state=%h", dut.state);
                $finish;
            end
        end
    end

    initial begin
        repeat (3) @(posedge clk);
        resetn = 1'b1;
        @(negedge clk);
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;
        wait (done);
        #1;
        if (error || !tile_write_en0 || tile_write_depth_en0 ||
            tile_write_en1 || tile_write_en2 || tile_write_en3 ||
            tile_write_addr0 !== 6'd0 ||
            tile_write_depth0 !== 32'sd100 ||
            tile_write_color0 !== 32'hff80007f ||
            (!probe_seen && !probe_result_valid) ||
            !probe_result_output_enabled || probe_result_textured ||
            probe_result_pixel !== 2'd0 ||
            probe_result_triangle !== 32'd7 ||
            probe_result_u_over_w !== 32'sd0 ||
            probe_result_v_over_w !== 32'sd0 ||
            probe_result_inv_w !== 32'sd65536 ||
            probe_result_u !== 32'sd0 || probe_result_v !== 32'sd0 ||
            probe_result_texel !== 32'd0 ||
            probe_result_primary !== 32'h80ff0000 ||
            probe_result_destination !== 32'hff0000ff ||
            probe_result_final !== 32'hff80007f ||
            probe_result_depth !== 32'sd100 ||
            probe_result_pipeline_state !== 32'h0020061e ||
            probe_result_stored_depth !== 32'sd50) begin
            $display("FAIL fragment state en=%b zwrite=%b addr=%0d depth=%0d color=%h probe_seen=%b output=%b textured=%b pixel=%0d triangle=%0d uow=%0d vow=%0d invw=%0d u=%0d v=%0d texel=%h primary=%h dst=%h final=%h probe_depth=%0d",
                     tile_write_en0, tile_write_depth_en0,
                     tile_write_addr0, tile_write_depth0,
                     tile_write_color0, probe_seen,
                     probe_result_output_enabled, probe_result_textured,
                     probe_result_pixel, probe_result_triangle,
                     probe_result_u_over_w, probe_result_v_over_w,
                     probe_result_inv_w, probe_result_u, probe_result_v,
                     probe_result_texel, probe_result_primary,
                     probe_result_destination, probe_result_final,
                     probe_result_depth);
            $finish;
        end
        @(posedge clk);
        #1;
        if (probe_result_valid) begin
            $display("FAIL fragment probe valid did not pulse");
            $finish;
        end

        setup_pipeline_state = 23'h000033;
        setup_triangle_index = 32'd8;
        probe_seen = 1'b0;
        @(negedge clk);
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;
        wait (done);
        #1;
        if (error || tile_write_en0 || tile_write_en1 ||
            tile_write_en2 || tile_write_en3 || !probe_seen ||
            probe_result_output_enabled ||
            !(probe_result_status & 32'h0020_0000) ||
            (probe_result_status & 32'h0040_0000) ||
            probe_result_triangle !== 32'd8 ||
            probe_result_depth !== 32'sd100 ||
            probe_result_pipeline_state !== 32'h00000033 ||
            probe_result_stored_depth !== 32'sd50) begin
            $display("FAIL depth reject probe status=%h triangle=%0d incoming=%0d stored=%0d pipeline=%h",
                     probe_result_status, probe_result_triangle,
                     probe_result_depth, probe_result_stored_depth,
                     probe_result_pipeline_state);
            $finish;
        end
        $display("PASS raster lane depth-mask alpha-test and blend state");
        $finish;
    end
endmodule

module tb_mygpu_attribute_setup;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    wire busy;
    wire done;
    wire signed [31:0] out_dx;
    wire signed [31:0] out_dy;
    wire signed [31:0] out_c;
    integer cycles = 0;

    always #5 clk = ~clk;

    mygpu_attribute_setup dut (
        .clk(clk),
        .resetn(resetn),
        .start(start),
        .enable(1'b1),
        .in_x0(16'sd0),
        .in_y0(16'sd0),
        .in_attr0(32'd0),
        .in_x1(16'sd160),
        .in_y1(16'sd0),
        .in_attr1(32'd2000),
        .in_x2(16'sd0),
        .in_y2(16'sd160),
        .in_attr2(32'd4000),
        .busy(busy),
        .done(done),
        .out_dx(out_dx),
        .out_dy(out_dy),
        .out_c(out_c)
    );

    always @(posedge clk) begin
        if (resetn && !done) begin
            cycles <= cycles + 1;
            if (cycles > 400) begin
                $display("FAIL attribute setup timeout");
                $finish;
            end
        end
    end

    initial begin
        repeat (3) @(posedge clk);
        resetn = 1'b1;
        @(negedge clk);
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;
        wait (done);
        #1;
        if (out_dx !== 32'sd100 || out_dy !== 32'sd200 ||
            out_c !== 32'sd0) begin
            $display("FAIL attribute setup dx=%0d dy=%0d c=%0d",
                     out_dx, out_dy, out_c);
            $finish;
        end
        $display("PASS pipelined attribute setup");
        $finish;
    end
endmodule

module tb_mygpu_triangle_setup;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    reg z_setup_mode = 1'b0;
    reg signed [31:0] in_z0 = 32'sd0;
    reg signed [31:0] in_z1 = 32'sd0;
    reg signed [31:0] in_z2 = 32'sd0;
    wire busy;
    wire done;
    wire visible;
    wire [31:0] out_color;
    wire [15:0] out_min_x;
    wire [15:0] out_min_y;
    wire [15:0] out_max_x;
    wire [15:0] out_max_y;
    wire signed [31:0] out_a0;
    wire signed [31:0] out_b0;
    wire signed [31:0] out_c0;
    wire signed [31:0] out_a1;
    wire signed [31:0] out_b1;
    wire signed [31:0] out_c1;
    wire signed [31:0] out_a2;
    wire signed [31:0] out_b2;
    wire signed [31:0] out_c2;
    wire signed [31:0] out_z_dx;
    wire signed [31:0] out_z_dy;
    wire signed [31:0] out_z_c;
    integer cycles = 0;

    always #5 clk = ~clk;

    mygpu_triangle_setup dut (
        .clk(clk),
        .resetn(resetn),
        .start(start),
        .framebuffer_width(16'd1024),
        .framebuffer_height(16'd512),
        .z_setup_mode(z_setup_mode),
        .in_color(32'hff123456),
        .in_x0(16'sd160), .in_y0(16'sd160), .in_z0(in_z0),
        .in_x1(16'sd320), .in_y1(16'sd160), .in_z1(in_z1),
        .in_x2(16'sd160), .in_y2(16'sd320), .in_z2(in_z2),
        .in_z_dx(32'sd11), .in_z_dy(32'sd22), .in_z_c(32'sd33),
        .busy(busy), .done(done), .visible(visible),
        .out_color(out_color),
        .out_min_x(out_min_x), .out_min_y(out_min_y),
        .out_max_x(out_max_x), .out_max_y(out_max_y),
        .out_a0(out_a0), .out_b0(out_b0), .out_c0(out_c0),
        .out_a1(out_a1), .out_b1(out_b1), .out_c1(out_c1),
        .out_a2(out_a2), .out_b2(out_b2), .out_c2(out_c2),
        .out_z_dx(out_z_dx), .out_z_dy(out_z_dy), .out_z_c(out_z_c)
    );

    task pulse_start;
        begin
            @(negedge clk);
            start = 1'b1;
            @(negedge clk);
            start = 1'b0;
        end
    endtask

    task check_geometry;
        begin
            if (!visible || out_min_x !== 16'd10 || out_min_y !== 16'd10 ||
                out_max_x !== 16'd20 || out_max_y !== 16'd20 ||
                out_a0 !== -32'sd2560 || out_b0 !== -32'sd2560 ||
                out_c0 !== 32'sd74240 ||
                out_a1 !== 32'sd2560 || out_b1 !== 32'sd0 ||
                out_c1 !== -32'sd24320 ||
                out_a2 !== 32'sd0 || out_b2 !== 32'sd2560 ||
                out_c2 !== -32'sd24320) begin
                $display("FAIL triangle edge setup");
                $finish;
            end
        end
    endtask

    always @(posedge clk) begin
        if (resetn) begin
            cycles <= cycles + 1;
            if (cycles > 800) begin
                $display("FAIL triangle setup timeout");
                $finish;
            end
        end
    end

    initial begin
        repeat (3) @(posedge clk);
        resetn = 1'b1;
        z_setup_mode = 1'b0;
        pulse_start();
        wait (done);
        #1;
        check_geometry();
        if (out_z_dx !== 32'sd11 || out_z_dy !== 32'sd22 ||
            out_z_c !== 32'sd33) begin
            $display("FAIL triangle pass-through Z setup");
            $finish;
        end

        @(posedge clk);
        z_setup_mode = 1'b1;
        in_z0 = 32'sd1000;
        in_z1 = 32'sd2000;
        in_z2 = 32'sd3000;
        pulse_start();
        wait (done);
        #1;
        check_geometry();
        if (out_z_dx !== 32'sd100 || out_z_dy !== 32'sd200 ||
            out_z_c !== -32'sd1850) begin
            $display("FAIL triangle gradient Z dx=%0d dy=%0d c=%0d",
                     out_z_dx, out_z_dy, out_z_c);
            $finish;
        end
        $display("PASS pipelined triangle edge and Z setup");
        $finish;
    end
endmodule

module tb_mygpu_tile_raster_lane;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    wire [5:0] tile_read_addr0;
    wire [5:0] tile_read_addr1;
    wire [5:0] tile_read_addr2;
    wire [5:0] tile_read_addr3;
    wire tile_write_en0;
    wire [5:0] tile_write_addr0;
    wire signed [31:0] tile_write_depth0;
    wire [31:0] tile_write_color0;
    wire tile_write_en1;
    wire tile_write_en2;
    wire tile_write_en3;
    wire busy;
    wire done;
    wire error;
    integer cycles = 0;

    always #5 clk = ~clk;

    mygpu_tile_raster_lane dut (
        .clk(clk), .resetn(resetn), .start(start),
        .setup_color(32'haabbccdd), .setup_texture_enable(1'b0),
        .setup_pipeline_state(23'h000793),
        .setup_clear_color(32'hff000000),
        .clip_min_x_abs(11'd1278), .clip_max_x_abs(11'd1278),
        .clip_min_y_abs(10'd718), .clip_max_y_abs(10'd718),
        .setup_a0(32'sd1), .setup_b0(32'sd1), .setup_c0(32'sd1),
        .setup_a1(32'sd2), .setup_b1(32'sd1), .setup_c1(32'sd1),
        .setup_a2(32'sd1), .setup_b2(32'sd2), .setup_c2(32'sd1),
        .setup_z_dx(32'sd5), .setup_z_dy(32'sd7), .setup_z_c(32'sd100),
        .setup_u_dx(32'sd3), .setup_u_dy(32'sd4), .setup_u_c(32'sd5),
        .setup_v_dx(32'sd6), .setup_v_dy(32'sd7), .setup_v_c(32'sd8),
        .setup_inv_w_dx(32'sd0), .setup_inv_w_dy(32'sd0),
        .setup_inv_w_c(32'sd65536),
        .setup_color_fractional(1'b0),
        .setup_color_a_dx(16'sd0), .setup_color_a_dy(16'sd0),
        .setup_color_a_c(32'sd170),
        .setup_color_r_dx(16'sd0), .setup_color_r_dy(16'sd0),
        .setup_color_r_c(32'sd187),
        .setup_color_g_dx(16'sd0), .setup_color_g_dy(16'sd0),
        .setup_color_g_c(32'sd204),
        .setup_color_b_dx(16'sd0), .setup_color_b_dy(16'sd0),
        .setup_color_b_c(32'sd221),
        .probe_enable(1'b0), .probe_x(11'd0), .probe_y(10'd0),
        .setup_triangle_index(32'd0),
        .setup_texture_index(12'd0),
        .texture_req_valid(), .texture_req_ready(1'b0),
        .texture_req_u0(), .texture_req_v0(),
        .texture_req_u1(), .texture_req_v1(),
        .texture_req_u2(), .texture_req_v2(),
        .texture_req_u3(), .texture_req_v3(),
        .texture_req_mask(),
        .texture_rsp_valid(1'b0), .texture_rsp_error(1'b0),
        .texture_rsp_texel0(32'd0), .texture_rsp_texel1(32'd0),
        .texture_rsp_texel2(32'd0), .texture_rsp_texel3(32'd0),
        .tile_read_addr0(tile_read_addr0),
        .tile_read_valid0(1'b0), .tile_read_depth0(32'sd0),
        .tile_read_color0(32'd0),
        .tile_read_addr1(tile_read_addr1),
        .tile_read_valid1(1'b0), .tile_read_depth1(32'sd0),
        .tile_read_color1(32'd0),
        .tile_read_addr2(tile_read_addr2),
        .tile_read_valid2(1'b0), .tile_read_depth2(32'sd0),
        .tile_read_color2(32'd0),
        .tile_read_addr3(tile_read_addr3),
        .tile_read_valid3(1'b0), .tile_read_depth3(32'sd0),
        .tile_read_color3(32'd0),
        .tile_write_en0(tile_write_en0),
        .tile_write_depth_en0(),
        .tile_write_addr0(tile_write_addr0),
        .tile_write_depth0(tile_write_depth0),
        .tile_write_color0(tile_write_color0),
        .tile_write_en1(tile_write_en1), .tile_write_depth_en1(),
        .tile_write_addr1(),
        .tile_write_depth1(), .tile_write_color1(),
        .tile_write_en2(tile_write_en2), .tile_write_depth_en2(),
        .tile_write_addr2(),
        .tile_write_depth2(), .tile_write_color2(),
        .tile_write_en3(tile_write_en3), .tile_write_depth_en3(),
        .tile_write_addr3(),
        .tile_write_depth3(), .tile_write_color3(),
        .busy(busy), .done(done), .error(error)
    );

    always @(posedge clk) begin
        if (resetn) begin
            cycles <= cycles + 1;
            if (cycles > 80) begin
                $display(
                    "FAIL raster lane timeout state=%0d inflight=%0d",
                    dut.state, dut.fragment_inflight_count);
                $finish;
            end
        end
    end

    initial begin
        repeat (3) @(posedge clk);
        resetn = 1'b1;
        @(negedge clk);
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;
        wait (done);
        #1;
        if (error || !tile_write_en0 || tile_write_en1 ||
            tile_write_en2 || tile_write_en3 ||
            tile_write_addr0 !== 6'd63 ||
            tile_write_depth0 !== 32'sd11516 ||
            tile_write_color0 !== 32'haabbccdd) begin
            $display("FAIL raster lane write en=%b addr=%0d depth=%0d color=%h",
                     tile_write_en0, tile_write_addr0,
                     tile_write_depth0, tile_write_color0);
            $finish;
        end
        $display("PASS pipelined raster lane setup products");
        $finish;
    end
endmodule

module tb_mygpu_tile_raster_lane_perspective_color;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    reg texture_rsp_valid = 1'b0;
    reg response_pending = 1'b0;
    wire texture_req_valid;
    wire signed [31:0] texture_req_u0;
    wire signed [31:0] texture_req_v0;
    wire [3:0] texture_req_mask;
    wire tile_write_en0;
    wire [31:0] tile_write_color0;
    wire done;
    wire error;
    integer cycles = 0;
    reg saw_request = 1'b0;
    reg saw_write = 1'b0;

    always #5 clk = ~clk;

    mygpu_tile_raster_lane #(
        .VARYING_FRACTION_BITS(8)
    ) dut (
        .clk(clk), .resetn(resetn), .start(start),
        .setup_color(32'hffffffff), .setup_texture_enable(1'b1),
        .setup_pipeline_state(23'h000793),
        .setup_clear_color(32'hff000000),
        .clip_min_x_abs(11'd470), .clip_max_x_abs(11'd470),
        .clip_min_y_abs(10'd250), .clip_max_y_abs(10'd250),
        .setup_a0(32'sd0), .setup_b0(32'sd0), .setup_c0(32'sd1),
        .setup_a1(32'sd0), .setup_b1(32'sd0), .setup_c1(32'sd1),
        .setup_a2(32'sd0), .setup_b2(32'sd0), .setup_c2(32'sd1),
        .setup_z_dx(32'sd0), .setup_z_dy(32'sd0), .setup_z_c(32'sd1),
        .setup_u_dx(-32'sd701), .setup_u_dy(32'sd42),
        .setup_u_c(32'sd330583),
        .setup_v_dx(-32'sd167), .setup_v_dy(32'sd415),
        .setup_v_c(-32'sd66473),
        .setup_inv_w_dx(32'sd244), .setup_inv_w_dy(-32'sd8),
        .setup_inv_w_c(-32'sd71636),
        .setup_color_fractional(1'b0),
        .setup_color_a_dx(16'sd0), .setup_color_a_dy(16'sd0),
        .setup_color_a_c(32'sd10),
        .setup_color_r_dx(16'sd0), .setup_color_r_dy(16'sd0),
        .setup_color_r_c(32'sd20),
        .setup_color_g_dx(16'sd0), .setup_color_g_dy(16'sd0),
        .setup_color_g_c(32'sd30),
        .setup_color_b_dx(16'sd0), .setup_color_b_dy(16'sd0),
        .setup_color_b_c(32'sd40),
        .probe_enable(1'b0), .probe_x(11'd0), .probe_y(10'd0),
        .setup_triangle_index(32'd0),
        .setup_texture_index(12'd0),
        .texture_req_valid(texture_req_valid), .texture_req_ready(1'b1),
        .texture_req_u0(texture_req_u0), .texture_req_v0(texture_req_v0),
        .texture_req_u1(), .texture_req_v1(),
        .texture_req_u2(), .texture_req_v2(),
        .texture_req_u3(), .texture_req_v3(),
        .texture_req_mask(texture_req_mask),
        .texture_rsp_valid(texture_rsp_valid), .texture_rsp_error(1'b0),
        .texture_rsp_texel0(32'hffffffff),
        .texture_rsp_texel1(32'hffffffff),
        .texture_rsp_texel2(32'hffffffff),
        .texture_rsp_texel3(32'hffffffff),
        .tile_read_addr0(), .tile_read_valid0(1'b0),
        .tile_read_depth0(32'sd0), .tile_read_color0(32'd0),
        .tile_read_addr1(), .tile_read_valid1(1'b0),
        .tile_read_depth1(32'sd0), .tile_read_color1(32'd0),
        .tile_read_addr2(), .tile_read_valid2(1'b0),
        .tile_read_depth2(32'sd0), .tile_read_color2(32'd0),
        .tile_read_addr3(), .tile_read_valid3(1'b0),
        .tile_read_depth3(32'sd0), .tile_read_color3(32'd0),
        .tile_write_en0(tile_write_en0), .tile_write_depth_en0(),
        .tile_write_addr0(), .tile_write_depth0(),
        .tile_write_color0(tile_write_color0),
        .tile_write_en1(), .tile_write_depth_en1(), .tile_write_addr1(),
        .tile_write_depth1(), .tile_write_color1(),
        .tile_write_en2(), .tile_write_depth_en2(), .tile_write_addr2(),
        .tile_write_depth2(), .tile_write_color2(),
        .tile_write_en3(), .tile_write_depth_en3(), .tile_write_addr3(),
        .tile_write_depth3(), .tile_write_color3(),
        .busy(), .done(done), .error(error)
    );

    always @(posedge clk) begin
        texture_rsp_valid <= 1'b0;
        if (resetn) begin
            cycles = cycles + 1;
            if (texture_req_valid && !saw_request) begin
                if (texture_req_u0 !== 32'sd18543 ||
                    texture_req_v0 !== -32'sd65806 ||
                    texture_req_mask !== 4'b0001) begin
                    $display("FAIL perspective UV/mask u=%0d v=%0d mask=%b",
                             texture_req_u0, texture_req_v0,
                             texture_req_mask);
                    $finish;
                end
                saw_request <= 1'b1;
                response_pending <= 1'b1;
            end
            if (response_pending) begin
                texture_rsp_valid <= 1'b1;
                response_pending <= 1'b0;
            end
            if (tile_write_en0) begin
                if (tile_write_color0 !== 32'h0a141e28) begin
                    $display("FAIL interpolated color=%h",
                             tile_write_color0);
                    $finish;
                end
                saw_write <= 1'b1;
            end
            if (cycles > 400) begin
                $display("FAIL perspective/color raster timeout");
                $finish;
            end
        end
    end

    initial begin
        repeat (3) @(posedge clk);
        resetn = 1'b1;
        @(negedge clk);
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;
        wait (done);
        // The final fragment is registered on the edge that completes the
        // lane; let the scoreboard observe that nonblocking update first.
        @(posedge clk);
        #1;
        if (error || !saw_request || !saw_write) begin
            $display("FAIL perspective/color completion request=%0d write=%0d error=%0d",
                     saw_request, saw_write, error);
            $finish;
        end
        $display("PASS Quake Q8 perspective-correct UV and interpolated color");
        $finish;
    end
endmodule
