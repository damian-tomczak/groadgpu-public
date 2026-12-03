`timescale 1ns / 1ps

// Color setup through the real four-pixel raster/fragment datapath. Expected
// colors below come from exact barycentric interpolation, not another RTL
// setup implementation. Coverage is forced on here to isolate color transport;
// this is a functional regression, not a whole-frame or timing validation.
module tb_mygpu_color_precision;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    always #5 clk = ~clk;
    reg setup_start = 1'b0;
    reg lane_start = 1'b0;
    reg textured = 1'b0;
    reg signed [15:0] x0, y0, x1, y1, x2, y2;
    reg [31:0] color0, color1, color2;
    reg [10:0] clip_x0, clip_x1;
    reg [9:0] clip_y0, clip_y1;
    reg [22:0] pipeline = 23'd0;
    reg [31:0] destination = 32'd0;
    wire setup_busy, setup_done, fractional, saturation;
    wire signed [31:0] adx, ady, ac, rdx, rdy, rc;
    wire signed [31:0] gdx, gdy, gc, bdx, bdy, bc;
    wire signed [31:0] udx, udy, uc, vdx, vdy, vc, idx, idy, ic;
    wire lane_done, lane_busy, lane_error;
    wire [3:0] writes;
    wire [31:0] result0, result1, result2, result3;
    wire texture_req_valid;
    wire [3:0] texture_req_mask;
    reg texture_req_ready = 1'b0;
    reg texture_rsp_valid = 1'b0;
    reg block_texture = 1'b0;
    integer request_wait = 0;
    integer response_wait = 0;
    integer accepted_requests = 0;
    integer response_count = 0;
    integer cycles, setup_cycles, fallback_cycles;
    integer test_id = 0;
    integer channel;
    reg saturation_seen = 1'b0;
    reg [3:0] expected_mask = 4'd0;
    reg [3:0] seen = 4'd0;
    reg [31:0] expected0, expected1, expected2, expected3;

    mygpu_varying_setup #(.COLOR_PRECISION(1)) setup_dut (
        .clk(clk), .resetn(resetn), .start(setup_start),
        .texture_enable(textured), .in_varying_fraction_valid(1'b0),
        .in_x0(x0), .in_y0(y0), .in_color0(color0),
        .in_x1(x1), .in_y1(y1), .in_color1(color1),
        .in_x2(x2), .in_y2(y2), .in_color2(color2),
        .in_u_over_w0(32'sd0), .in_v_over_w0(32'sd0),
        .in_inv_w0(32'sd65536),
        .in_u_over_w1(32'sd0), .in_v_over_w1(32'sd0),
        .in_inv_w1(32'sd65536),
        .in_u_over_w2(32'sd0), .in_v_over_w2(32'sd0),
        .in_inv_w2(32'sd65536),
        .busy(setup_busy), .done(setup_done),
        .out_color_fractional(fractional), .saturation_event(saturation),
        .out_color_a_dx(adx), .out_color_a_dy(ady), .out_color_a_c(ac),
        .out_color_r_dx(rdx), .out_color_r_dy(rdy), .out_color_r_c(rc),
        .out_color_g_dx(gdx), .out_color_g_dy(gdy), .out_color_g_c(gc),
        .out_color_b_dx(bdx), .out_color_b_dy(bdy), .out_color_b_c(bc),
        .out_u_dx(udx), .out_u_dy(udy), .out_u_c(uc),
        .out_v_dx(vdx), .out_v_dy(vdy), .out_v_c(vc),
        .out_inv_w_dx(idx), .out_inv_w_dy(idy), .out_inv_w_c(ic)
    );

    mygpu_tile_raster_lane #(.VARYING_FRACTION_BITS(8)) lane (
        .clk(clk), .resetn(resetn), .start(lane_start),
        .setup_color(color0), .setup_texture_enable(textured),
        .setup_pipeline_state(pipeline), .setup_clear_color(destination),
        .clip_min_x_abs(clip_x0), .clip_max_x_abs(clip_x1),
        .clip_min_y_abs(clip_y0), .clip_max_y_abs(clip_y1),
        .setup_a0(32'sd0), .setup_b0(32'sd0), .setup_c0(32'sd1),
        .setup_a1(32'sd0), .setup_b1(32'sd0), .setup_c1(32'sd1),
        .setup_a2(32'sd0), .setup_b2(32'sd0), .setup_c2(32'sd1),
        .setup_z_dx(32'sd0), .setup_z_dy(32'sd0), .setup_z_c(32'sd1),
        .setup_precision_boost(1'b0), .setup_color_fractional(fractional),
        .setup_color_a_dx(adx[15:0]), .setup_color_a_dy(ady[15:0]),
        .setup_color_a_c(ac),
        .setup_color_r_dx(rdx[15:0]), .setup_color_r_dy(rdy[15:0]),
        .setup_color_r_c(rc),
        .setup_color_g_dx(gdx[15:0]), .setup_color_g_dy(gdy[15:0]),
        .setup_color_g_c(gc),
        .setup_color_b_dx(bdx[15:0]), .setup_color_b_dy(bdy[15:0]),
        .setup_color_b_c(bc),
        .setup_u_dx(udx), .setup_u_dy(udy), .setup_u_c(uc),
        .setup_v_dx(vdx), .setup_v_dy(vdy), .setup_v_c(vc),
        .setup_inv_w_dx(idx), .setup_inv_w_dy(idy), .setup_inv_w_c(ic),
        .probe_enable(1'b0), .probe_x(11'd0), .probe_y(10'd0),
        .write_watch_enable(1'b0), .write_watch_bank(2'd0),
        .write_watch_addr(6'd0), .setup_triangle_index(32'd2037),
        .setup_texture_index(12'd0), .texture_req_valid(texture_req_valid),
        .texture_req_ready(texture_req_ready),
        .texture_req_mask(texture_req_mask),
        .texture_rsp_valid(texture_rsp_valid), .texture_rsp_error(1'b0),
        .texture_rsp_texel0(32'hffffffff),
        .texture_rsp_texel1(32'hffffffff),
        .texture_rsp_texel2(32'hffffffff),
        .texture_rsp_texel3(32'hffffffff), .texture_rsp_debug(32'd0),
        .tile_read_valid0(1'b1), .tile_read_depth0(32'sd100),
        .tile_read_color0(destination),
        .tile_read_valid1(1'b1), .tile_read_depth1(32'sd100),
        .tile_read_color1(destination),
        .tile_read_valid2(1'b1), .tile_read_depth2(32'sd100),
        .tile_read_color2(destination),
        .tile_read_valid3(1'b1), .tile_read_depth3(32'sd100),
        .tile_read_color3(destination),
        .tile_write_en0(writes[0]), .tile_write_color0(result0),
        .tile_write_en1(writes[1]), .tile_write_color1(result1),
        .tile_write_en2(writes[2]), .tile_write_color2(result2),
        .tile_write_en3(writes[3]), .tile_write_color3(result3),
        .busy(lane_busy), .done(lane_done), .error(lane_error)
    );

    task fail;
        input [511:0] message;
        begin
            $display("FAIL color precision case=%0d: %0s", test_id, message);
            $finish;
        end
    endtask

    // Real ready/valid backpressure followed by a delayed white texture reply.
    // Both modes must preserve the saved primary RGBA through the queue.
    always @(posedge clk) begin
        if (!resetn || lane_start) begin
            texture_req_ready <= 1'b0;
            texture_rsp_valid <= 1'b0;
            request_wait <= 0;
            response_wait <= 0;
            accepted_requests <= 0;
            response_count <= 0;
        end else begin
            texture_rsp_valid <= 1'b0;
            if (texture_req_valid && !texture_req_ready && !block_texture) begin
                request_wait <= request_wait + 1;
                if (request_wait == 7)
                    texture_req_ready <= 1'b1;
            end
            if (texture_req_valid && texture_req_ready) begin
                texture_req_ready <= 1'b0;
                accepted_requests <= accepted_requests + 1;
                response_wait <= 9;
            end else if (response_wait != 0) begin
                response_wait <= response_wait - 1;
                if (response_wait == 1) begin
                    texture_rsp_valid <= 1'b1;
                    response_count <= response_count + 1;
                end
            end
        end
    end

    always @(posedge clk) begin
        if (!resetn)
            saturation_seen <= 1'b0;
        else if (setup_start)
            saturation_seen <= 1'b0;
        else if (saturation)
            saturation_seen <= 1'b1;
        if (resetn) begin
            if ((writes & ~expected_mask) != 0 || (writes & seen) != 0)
                fail("unexpected or duplicate fragment write");
            if (writes[0] && result0 !== expected0) begin
                $display("pixel0 expected=%08x actual=%08x", expected0, result0);
                fail("wrong quad pixel 0");
            end
            if (writes[1] && result1 !== expected1) begin
                $display("pixel1 expected=%08x actual=%08x", expected1, result1);
                fail("wrong quad pixel 1");
            end
            if (writes[2] && result2 !== expected2) begin
                $display("pixel2 expected=%08x actual=%08x", expected2, result2);
                fail("wrong quad pixel 2");
            end
            if (writes[3] && result3 !== expected3) begin
                $display("pixel3 expected=%08x actual=%08x", expected3, result3);
                fail("wrong quad pixel 3");
            end
            seen <= seen | writes;
        end
    end

    task prepare_lava;
        begin
            // Preserved trace SHA256 2c2d6f3f514c98a1e7e298250ab19e1ef
            // 5e026e58bbb2a2f5a72f52513b11ba0, draw2037 triangle6.
            x0=8083; y0=2159; x1=7404; y1=2568; x2=7289; y2=2396;
            color0=32'hb2331a0d; color1=32'hff000000; color2=color1;
            clip_x0=464; clip_x1=465; clip_y0=150; clip_y1=151;
            expected0=32'hf4070402; expected1=32'hf3080402;
            expected2=32'hf5070302; expected3=32'hf4080402;
            expected_mask=4'b1111;
            textured=0; pipeline=0; destination=0;
        end
    endtask

    task prepare_steep;
        begin
            // Exact midpoint127; slopes +/-2032 exceed signed16 in Q8,
            // but remain representable without truncation in the Q0 retry.
            x0=7; y0=7; x1=9; y1=7; x2=7; y2=9;
            color0=32'hfe00fe00; color1=32'h00fe00fe; color2=color0;
            clip_x0=0; clip_x1=0; clip_y0=0; clip_y1=0;
            expected0=32'h7f7f7f7f; expected_mask=4'b0001;
            textured=0; pipeline=0; destination=0;
        end
    endtask

    task run_setup;
        input expected_fractional;
        begin
            @(negedge clk); setup_start=1;
            @(negedge clk); setup_start=0;
            setup_cycles=0;
            while (!setup_done && setup_cycles < 4000) begin
                @(negedge clk); setup_cycles=setup_cycles+1;
            end
            if (!setup_done) fail("setup timeout");
            if (fractional !== expected_fractional)
                fail("wrong color representation or stale format flag");
            if (saturation_seen || saturation)
                fail("discarded candidate leaked a saturation diagnostic");
            $display("COLOR case=%0d fractional=%0d cycles=%0d A=(%0d,%0d,%0d) R=(%0d,%0d,%0d)",
                test_id, fractional, setup_cycles, adx,ady,ac,rdx,rdy,rc);
            repeat(3) @(negedge clk);
        end
    endtask

    task run_lane;
        begin
            seen=0;
            @(negedge clk); lane_start=1;
            @(negedge clk); lane_start=0;
            cycles=0;
            while (!lane_done && cycles < 1500) begin
                @(negedge clk); cycles=cycles+1;
            end
            if (!lane_done || lane_error) fail("raster timeout/error");
            repeat(3) @(negedge clk);
            if (seen !== expected_mask) fail("missing fragment writes");
            if (textured && (accepted_requests != 1 || response_count != 1))
                fail("textured test did not exercise one delayed quad reply");
            expected_mask=0;
        end
    endtask

    task reset_all;
        begin
            @(negedge clk); resetn=0; setup_start=0; lane_start=0;
            repeat(4) @(negedge clk);
            seen=0; expected_mask=0; block_texture=0;
            resetn=1;
            repeat(35) @(negedge clk);
            if (setup_busy || lane_busy || setup_done || lane_done)
                fail("stale job survived reset");
        end
    endtask

    initial begin
        prepare_lava;
        reset_all;
        prepare_lava;
        run_setup(1); run_lane;

        // Same real fan with ONE/ONE blending as gl_flashblend uses.
        test_id=1; prepare_lava;
        pipeline=23'h001008; destination=32'hff100804;
        expected0=32'hff170c06; expected1=32'hff180c06;
        expected2=32'hff170b06; expected3=32'hff180c06;
        run_setup(1); run_lane;

        test_id=2; prepare_steep;
        run_setup(0); fallback_cycles=setup_cycles; run_lane;

        // Large origin/c terms cancel exactly at the last legal screen pixel.
        test_id=3; prepare_steep;
        x0=32759; x1=32761; x2=32759;
        y0=16375; y1=16375; y2=16377;
        clip_x0=2047; clip_x1=2047; clip_y0=1023; clip_y1=1023;
        expected3=32'h7f7f7f7f; expected_mask=4'b1000;
        run_setup(0); run_lane;

        // Q0->Q8 switch, flat values including midrange alpha remain exact.
        test_id=4; prepare_lava;
        color0=32'h80402010; color1=color0; color2=color0;
        expected0=color0; expected1=color0; expected2=color0; expected3=color0;
        run_setup(1); run_lane;

        // Alpha below one unit/pixel survives the delayed white texture path.
        test_id=5;
        x0=0; y0=0; x1=256; y1=0; x2=0; y2=256;
        color0=32'h00ff8001; color1=32'h04ff8001; color2=32'h08ff8001;
        clip_x0=4; clip_x1=5; clip_y0=4; clip_y1=5;
        expected0=32'h03ff8001; expected1=32'h04ff8001;
        expected2=32'h04ff8001; expected3=32'h04ff8001;
        expected_mask=15; textured=1; pipeline=23'h000400;
        run_setup(1); run_lane;

        // Alpha test must use the rounded fractional alpha, including equality.
        test_id=6; expected_mask=4'b1110;
        pipeline=23'h018604; // alpha>3, texture MODULATE
        run_setup(1); run_lane;

        // Both signs and saturation at the signed16 Q8 slope boundary.
        // Some forced samples are outside this synthetic triangle on purpose.
        test_id=7; textured=0; pipeline=0;
        x0=0; y0=0; x1=16; y1=0; x2=0; y2=16;
        color0=32'h80808080; color1=32'hff0000ff; color2=32'h00ffff00;
        clip_x0=0; clip_x1=1; clip_y0=0; clip_y1=1;
        expected0=32'h80808080; expected1=32'hff0000ff;
        expected2=32'h00ffff00; expected3=32'h7f7f7f7f;
        expected_mask=15;
        run_setup(1); run_lane;

        // Reset in an active candidate must not publish stale planes/flags.
        test_id=8; prepare_lava;
        @(negedge clk); setup_start=1;
        @(negedge clk); setup_start=0;
        repeat(30) @(negedge clk);
        if (!setup_busy) fail("candidate reset was not exercised while busy");
        reset_all; prepare_lava; run_setup(1); run_lane;

        // Reset near the end of a known two-wave Q0 retry, then use Q8 again.
        test_id=9; prepare_steep;
        @(negedge clk); setup_start=1;
        @(negedge clk); setup_start=0;
        repeat(fallback_cycles-20) @(negedge clk);
        if (!setup_busy) fail("retry reset was not exercised while busy");
        reset_all; prepare_lava; run_setup(1); run_lane;

        // Abort with a texture request stalled; no old fragment may emerge.
        test_id=10; prepare_lava; textured=1; pipeline=23'h000400;
        run_setup(1); expected_mask=0; seen=0; block_texture=1;
        @(negedge clk); lane_start=1;
        @(negedge clk); lane_start=0;
        cycles=0;
        while (!texture_req_valid && cycles<500) begin
            @(negedge clk); cycles=cycles+1;
        end
        if (!texture_req_valid) fail("no stalled texture request before reset");
        repeat(8) @(negedge clk);
        reset_all; prepare_lava; run_setup(1); run_lane;

        // +32768 is the first Q8 gradient that does not fit signed16.
        // Unlike -32768 in case7, it must retry rather than wrap its sign.
        test_id=11; textured=0; pipeline=0;
        x0=0; y0=0; x1=16; y1=0; x2=0; y2=16;
        color0=32'h7f7f7f7f; color1=32'hffffffff; color2=32'h00000000;
        clip_x0=0; clip_x1=1; clip_y0=0; clip_y1=1;
        expected0=32'h80808080; expected1=32'hffffffff;
        expected2=32'h01010101; expected3=32'h81818181;
        expected_mask=15;
        run_setup(0); run_lane;

        // Reject +32768 from any one channel, including the alpha plane
        // saved from the first wave. A following valid primitive must use Q8.
        for (channel=0; channel<4; channel=channel+1) begin
            test_id=12+2*channel;
            color0=0; color2=0;
            color1=32'h80 << (8*channel);
            run_setup(0);
            test_id=test_id+1;
            color1=32'h7f << (8*channel);
            run_setup(1);
        end
        $display("PASS fractional RGBA setup/raster lava, fallback, alpha, stalls and reset");
        $finish;
    end
    initial begin
        #1000000;
        fail("global timeout");
    end
endmodule
