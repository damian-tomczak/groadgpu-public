`timescale 1ns / 1ps

module tb_mygpu_varying_setup;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    reg texture_enable = 1'b0;
    reg signed [15:0] x0;
    reg signed [15:0] y0;
    reg signed [15:0] x1;
    reg signed [15:0] y1;
    reg signed [15:0] x2;
    reg signed [15:0] y2;
    reg signed [31:0] u0;
    reg signed [31:0] v0;
    reg signed [31:0] iw0;
    reg [31:0] color0;
    reg signed [31:0] u1;
    reg signed [31:0] v1;
    reg signed [31:0] iw1;
    reg [31:0] color1;
    reg signed [31:0] u2;
    reg signed [31:0] v2;
    reg signed [31:0] iw2;
    reg [31:0] color2;

    wire dut_done;
    wire signed [31:0] dut_u_dx;
    wire signed [31:0] dut_u_dy;
    wire signed [31:0] dut_u_c;
    wire signed [31:0] dut_v_dx;
    wire signed [31:0] dut_v_dy;
    wire signed [31:0] dut_v_c;
    wire signed [31:0] dut_iw_dx;
    wire signed [31:0] dut_iw_dy;
    wire signed [31:0] dut_iw_c;
    wire signed [31:0] dut_a_dx;
    wire signed [31:0] dut_a_dy;
    wire signed [31:0] dut_a_c;
    wire signed [31:0] dut_r_dx;
    wire signed [31:0] dut_r_dy;
    wire signed [31:0] dut_r_c;
    wire signed [31:0] dut_g_dx;
    wire signed [31:0] dut_g_dy;
    wire signed [31:0] dut_g_c;
    wire signed [31:0] dut_b_dx;
    wire signed [31:0] dut_b_dy;
    wire signed [31:0] dut_b_c;
    wire dut_saturation_event;
    reg dut_saturation_seen = 1'b0;

    wire [6:0] ref_done;
    reg [6:0] ref_done_seen = 7'd0;
    wire signed [31:0] ref_u_dx;
    wire signed [31:0] ref_u_dy;
    wire signed [31:0] ref_u_c;
    wire signed [31:0] ref_v_dx;
    wire signed [31:0] ref_v_dy;
    wire signed [31:0] ref_v_c;
    wire signed [31:0] ref_iw_dx;
    wire signed [31:0] ref_iw_dy;
    wire signed [31:0] ref_iw_c;
    wire signed [31:0] ref_a_dx;
    wire signed [31:0] ref_a_dy;
    wire signed [31:0] ref_a_c;
    wire signed [31:0] ref_r_dx;
    wire signed [31:0] ref_r_dy;
    wire signed [31:0] ref_r_c;
    wire signed [31:0] ref_g_dx;
    wire signed [31:0] ref_g_dy;
    wire signed [31:0] ref_g_c;
    wire signed [31:0] ref_b_dx;
    wire signed [31:0] ref_b_dy;
    wire signed [31:0] ref_b_c;

    integer cycles;

    always #4 clk = ~clk;

    always @(posedge clk) begin
        if (!resetn) begin
            ref_done_seen <= 7'd0;
            dut_saturation_seen <= 1'b0;
        end else begin
            ref_done_seen <= ref_done_seen | ref_done;
            if (start)
                dut_saturation_seen <= 1'b0;
            else if (dut_saturation_event)
                dut_saturation_seen <= 1'b1;
        end
    end

    mygpu_varying_setup #(
        .VARYING_FRACTION_BITS(8),
        // This test intentionally retains the legacy integer color oracle.
        // tb_mygpu_color_precision separately checks fractional colors.
        .COLOR_PRECISION(0)
    ) dut (
        .clk(clk), .resetn(resetn), .start(start),
        .texture_enable(texture_enable),
        .in_x0(x0), .in_y0(y0), .in_u_over_w0(u0),
        .in_v_over_w0(v0), .in_inv_w0(iw0), .in_color0(color0),
        .in_x1(x1), .in_y1(y1), .in_u_over_w1(u1),
        .in_v_over_w1(v1), .in_inv_w1(iw1), .in_color1(color1),
        .in_x2(x2), .in_y2(y2), .in_u_over_w2(u2),
        .in_v_over_w2(v2), .in_inv_w2(iw2), .in_color2(color2),
        .busy(), .done(dut_done),
        .out_u_dx(dut_u_dx), .out_u_dy(dut_u_dy), .out_u_c(dut_u_c),
        .out_v_dx(dut_v_dx), .out_v_dy(dut_v_dy), .out_v_c(dut_v_c),
        .out_inv_w_dx(dut_iw_dx), .out_inv_w_dy(dut_iw_dy),
        .out_inv_w_c(dut_iw_c),
        .out_color_a_dx(dut_a_dx), .out_color_a_dy(dut_a_dy),
        .out_color_a_c(dut_a_c),
        .out_color_r_dx(dut_r_dx), .out_color_r_dy(dut_r_dy),
        .out_color_r_c(dut_r_c),
        .out_color_g_dx(dut_g_dx), .out_color_g_dy(dut_g_dy),
        .out_color_g_c(dut_g_c),
        .out_color_b_dx(dut_b_dx), .out_color_b_dy(dut_b_dy),
        .out_color_b_c(dut_b_c),
        .saturation_event(dut_saturation_event)
    );

    mygpu_attribute_setup #(
        .SCALE_UNORM16(0), .OUTPUT_FRACTION_BITS(8), .SAMPLE_CENTER(1)
    ) ref_u (
        .clk(clk), .resetn(resetn), .start(start),
        .enable(texture_enable),
        .in_x0(x0), .in_y0(y0), .in_attr0(u0),
        .in_x1(x1), .in_y1(y1), .in_attr1(u1),
        .in_x2(x2), .in_y2(y2), .in_attr2(u2),
        .busy(), .done(ref_done[0]), .out_dx(ref_u_dx),
        .out_dy(ref_u_dy), .out_c(ref_u_c)
    );

    mygpu_attribute_setup #(
        .SCALE_UNORM16(0), .OUTPUT_FRACTION_BITS(8), .SAMPLE_CENTER(1)
    ) ref_v (
        .clk(clk), .resetn(resetn), .start(start),
        .enable(texture_enable),
        .in_x0(x0), .in_y0(y0), .in_attr0(v0),
        .in_x1(x1), .in_y1(y1), .in_attr1(v1),
        .in_x2(x2), .in_y2(y2), .in_attr2(v2),
        .busy(), .done(ref_done[1]), .out_dx(ref_v_dx),
        .out_dy(ref_v_dy), .out_c(ref_v_c)
    );

    mygpu_attribute_setup #(
        .SCALE_UNORM16(0), .OUTPUT_FRACTION_BITS(8), .SAMPLE_CENTER(1)
    ) ref_iw (
        .clk(clk), .resetn(resetn), .start(start),
        .enable(texture_enable),
        .in_x0(x0), .in_y0(y0), .in_attr0(iw0),
        .in_x1(x1), .in_y1(y1), .in_attr1(iw1),
        .in_x2(x2), .in_y2(y2), .in_attr2(iw2),
        .busy(), .done(ref_done[2]), .out_dx(ref_iw_dx),
        .out_dy(ref_iw_dy), .out_c(ref_iw_c)
    );

    mygpu_attribute_setup #(.SCALE_UNORM16(0), .SAMPLE_CENTER(1)) ref_a (
        .clk(clk), .resetn(resetn), .start(start), .enable(1'b1),
        .in_x0(x0), .in_y0(y0), .in_attr0({24'd0, color0[31:24]}),
        .in_x1(x1), .in_y1(y1), .in_attr1({24'd0, color1[31:24]}),
        .in_x2(x2), .in_y2(y2), .in_attr2({24'd0, color2[31:24]}),
        .busy(), .done(ref_done[3]), .out_dx(ref_a_dx),
        .out_dy(ref_a_dy), .out_c(ref_a_c)
    );

    mygpu_attribute_setup #(.SCALE_UNORM16(0), .SAMPLE_CENTER(1)) ref_r (
        .clk(clk), .resetn(resetn), .start(start), .enable(1'b1),
        .in_x0(x0), .in_y0(y0), .in_attr0({24'd0, color0[23:16]}),
        .in_x1(x1), .in_y1(y1), .in_attr1({24'd0, color1[23:16]}),
        .in_x2(x2), .in_y2(y2), .in_attr2({24'd0, color2[23:16]}),
        .busy(), .done(ref_done[4]), .out_dx(ref_r_dx),
        .out_dy(ref_r_dy), .out_c(ref_r_c)
    );

    mygpu_attribute_setup #(.SCALE_UNORM16(0), .SAMPLE_CENTER(1)) ref_g (
        .clk(clk), .resetn(resetn), .start(start), .enable(1'b1),
        .in_x0(x0), .in_y0(y0), .in_attr0({24'd0, color0[15:8]}),
        .in_x1(x1), .in_y1(y1), .in_attr1({24'd0, color1[15:8]}),
        .in_x2(x2), .in_y2(y2), .in_attr2({24'd0, color2[15:8]}),
        .busy(), .done(ref_done[5]), .out_dx(ref_g_dx),
        .out_dy(ref_g_dy), .out_c(ref_g_c)
    );

    mygpu_attribute_setup #(.SCALE_UNORM16(0), .SAMPLE_CENTER(1)) ref_b (
        .clk(clk), .resetn(resetn), .start(start), .enable(1'b1),
        .in_x0(x0), .in_y0(y0), .in_attr0({24'd0, color0[7:0]}),
        .in_x1(x1), .in_y1(y1), .in_attr1({24'd0, color1[7:0]}),
        .in_x2(x2), .in_y2(y2), .in_attr2({24'd0, color2[7:0]}),
        .busy(), .done(ref_done[6]), .out_dx(ref_b_dx),
        .out_dy(ref_b_dy), .out_c(ref_b_c)
    );

    task fail;
        input [255:0] message;
        begin
            $display("FAIL: %0s", message);
            $finish;
        end
    endtask

    task compare_plane;
        input [63:0] name;
        input signed [31:0] dut_dx;
        input signed [31:0] dut_dy;
        input signed [31:0] dut_c;
        input signed [31:0] ref_dx;
        input signed [31:0] ref_dy;
        input signed [31:0] ref_c;
        begin
            if (dut_dx !== ref_dx || dut_dy !== ref_dy || dut_c !== ref_c) begin
                $display("%0s dut=(%0d,%0d,%0d) ref=(%0d,%0d,%0d)",
                         name, dut_dx, dut_dy, dut_c,
                         ref_dx, ref_dy, ref_c);
                fail("varying plane differs from reference setup");
            end
        end
    endtask

    task launch_and_compare;
        begin
            ref_done_seen = 7'd0;
            @(posedge clk);
            start <= 1'b1;
            @(posedge clk);
            start <= 1'b0;
            cycles = 0;
            while ((!dut_done || !(&(ref_done_seen | ref_done))) &&
                   cycles < 4000) begin
                @(posedge clk);
                cycles = cycles + 1;
            end
            if (!dut_done)
                fail("shared varying setup timeout");
            if (!(&(ref_done_seen | ref_done)))
                fail("reference varying setup timeout");
            compare_plane("u", dut_u_dx, dut_u_dy, dut_u_c,
                          ref_u_dx, ref_u_dy, ref_u_c);
            compare_plane("v", dut_v_dx, dut_v_dy, dut_v_c,
                          ref_v_dx, ref_v_dy, ref_v_c);
            compare_plane("inv_w", dut_iw_dx, dut_iw_dy, dut_iw_c,
                          ref_iw_dx, ref_iw_dy, ref_iw_c);
            compare_plane("alpha", dut_a_dx, dut_a_dy, dut_a_c,
                          ref_a_dx, ref_a_dy, ref_a_c);
            compare_plane("red", dut_r_dx, dut_r_dy, dut_r_c,
                          ref_r_dx, ref_r_dy, ref_r_c);
            compare_plane("green", dut_g_dx, dut_g_dy, dut_g_c,
                          ref_g_dx, ref_g_dy, ref_g_c);
            compare_plane("blue", dut_b_dx, dut_b_dy, dut_b_c,
                          ref_b_dx, ref_b_dy, ref_b_c);
            @(posedge clk);
        end
    endtask

    initial begin
        x0 = 16'sd160;
        y0 = 16'sd320;
        x1 = 16'sd1440;
        y1 = 16'sd448;
        x2 = 16'sd480;
        y2 = 16'sd1600;
        u0 = 32'sd4096;
        v0 = 32'sd8192;
        iw0 = 32'sd65536;
        color0 = 32'hff203060;
        u1 = 32'sd60000;
        v1 = 32'sd12000;
        iw1 = 32'sd49152;
        color1 = 32'hc0e04020;
        u2 = 32'sd24000;
        v2 = 32'sd62000;
        iw2 = 32'sd32768;
        color2 = 32'h8040d0f0;

        repeat (5) @(posedge clk);
        resetn <= 1'b1;
        repeat (2) @(posedge clk);

        texture_enable = 1'b1;
        launch_and_compare();
        if (dut_saturation_seen)
            fail("normal varying setup reported saturation");

        x1 = 16'sd480;
        y1 = 16'sd1600;
        x2 = 16'sd1440;
        y2 = 16'sd448;
        u1 = -32'sd2000;
        v2 = -32'sd3000;
        texture_enable = 1'b1;
        launch_and_compare();
        if (dut_saturation_seen)
            fail("signed UV varying setup reported saturation");

        texture_enable = 1'b0;
        launch_and_compare();
        if (dut_saturation_seen)
            fail("untextured varying setup reported saturation");

        // First textured polygon from the synchronized Quake trace. The
        // expected coefficients retain eight fractional bits and evaluate
        // varyings at the pixel center rather than at the integer corner.
        x0 = 16'sd7319;
        y0 = 16'sd4970;
        x1 = 16'sd7675;
        y1 = 16'sd3131;
        x2 = 16'sd7792;
        y2 = 16'sd5062;
        u0 = 32'sd91;
        v0 = -32'sd55;
        iw0 = 32'sd146;
        u1 = 32'sd11;
        v1 = -32'sd256;
        iw1 = 32'sd171;
        u2 = 32'sd11;
        v2 = -32'sd65;
        iw2 = 32'sd174;
        texture_enable = 1'b1;
        launch_and_compare();
        if (dut_saturation_seen)
            fail("Quake varying setup reported saturation");
        if (dut_u_dx !== -32'sd701 || dut_u_dy !== 32'sd42 ||
            dut_u_c !== 32'sd330583 ||
            dut_v_dx !== -32'sd167 || dut_v_dy !== 32'sd415 ||
            dut_v_c !== -32'sd66473 ||
            dut_iw_dx !== 32'sd244 || dut_iw_dy !== -32'sd8 ||
            dut_iw_c !== -32'sd71636) begin
            $display("FAIL Quake Q8 planes u=(%0d,%0d,%0d) v=(%0d,%0d,%0d) iw=(%0d,%0d,%0d)",
                     dut_u_dx, dut_u_dy, dut_u_c,
                     dut_v_dx, dut_v_dy, dut_v_c,
                     dut_iw_dx, dut_iw_dy, dut_iw_c);
            fail("Quake varying coefficients lost subpixel precision");
        end

        texture_enable = 1'b1;
        u0 = -32'sd2147483647 - 32'sd1;
        u1 = 32'sd2147483647;
        u2 = 32'sd0;
        launch_and_compare();
        if (!dut_saturation_seen)
            fail("overflowing varying setup missed saturation");

        $display("PASS Q8 center-sampled varying setup and saturation diagnostics");
        $finish;
    end
endmodule
