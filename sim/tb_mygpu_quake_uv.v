`timescale 1ns / 1ps

// One real Quake polygon, including left-plane clipping, with AXI and output
// backpressure. Numerical checks live in the independent Python oracle.
module tb_mygpu_quake_uv #(
    parameter integer VARYING_EXTRA_PRECISION = 0
);
    reg clk = 0;
    always #1.25 clk = ~clk;
    reg resetn = 0;
    reg start = 0;
    wire done, error, valid, ready;
    wire [1:0] kind;
    wire [255:0] data;
    wire [63:0] araddr;
    wire [7:0] arlen;
    wire arvalid, arready, rready;
    reg [127:0] rdata = 0;
    reg rvalid = 0;
    reg rlast = 0;
    reg [127:0] memory [0:2047];
    reg active = 0;
    reg [63:0] base;
    reg [7:0] length, beat;
    reg [15:0] lfsr = 16'hface;
    integer cycles = 0;
    integer tokens = 0;
    integer run = 0;
    integer i;
    reg stalled = 0;
    reg [257:0] held;
    reg finished = 0;
    reg [255:0] records [0:19];
    reg [255:0] vtx0, vtx1, vtx2;
    reg setup_start = 0;
    wire setup_done, setup_saturated, setup_precision_boost;
    wire signed [31:0] udx, udy, uc, vdx, vdy, vc, idx, idy, ic;
    reg pixel_valid = 0;
    reg signed [31:0] pixel_u, pixel_v, pixel_iw;
    wire pixel_done, pixel_error;
    wire signed [31:0] out_u, out_v;
    integer triangle, px, py, a, b;
    integer x0, x1, x2, y0, y1, y2;
    assign arready = !active && lfsr[0];
    assign ready = lfsr[3] && lfsr[4];

    mygpu_geometry_frontend #(
        .VARYING_EXTRA_PRECISION(VARYING_EXTRA_PRECISION)
    ) dut (
        .clk(clk), .resetn(resetn), .start(start),
        .source_vertex_base(64'h1000), .source_vertex_count(32'd5),
        .source_draw_base(64'h4000), .source_draw_count(32'd1),
        .expected_triangle_count(32'd3), .busy(), .done(done), .error(error),
        .stream_valid(valid), .stream_ready(ready),
        .stream_kind(kind), .stream_data(data),
        .m_axi_araddr(araddr), .m_axi_arlen(arlen),
        .m_axi_arvalid(arvalid), .m_axi_arready(arready),
        .m_axi_rid(4'hf), .m_axi_rdata(rdata), .m_axi_rresp(2'b0),
        .m_axi_rlast(rlast), .m_axi_rvalid(rvalid), .m_axi_rready(rready)
    );

    // This follows the production stream consumer, including the common
    // three-vertex gate. All selected varyings retain the same scale.
    wire fraction_valid =
        vtx0[255:244] == 12'hf81 && vtx0[243] &&
        vtx1[255:244] == 12'hf81 && vtx1[243] &&
        vtx2[255:244] == 12'hf81 && vtx2[243];
    mygpu_varying_setup #(
        .VARYING_FRACTION_BITS(8), .EXTRA_PRECISION(1),
        .INPUT_FRACTIONS(VARYING_EXTRA_PRECISION)
    ) setup (
        .clk(clk), .resetn(resetn), .start(setup_start), .texture_enable(1'b1),
        .in_varying_fraction_valid(fraction_valid),
        .in_u_over_w0_fraction(vtx0[208:192]),
        .in_v_over_w0_fraction(vtx0[225:209]),
        .in_inv_w0_fraction(vtx0[242:226]),
        .in_u_over_w1_fraction(vtx1[208:192]),
        .in_v_over_w1_fraction(vtx1[225:209]),
        .in_inv_w1_fraction(vtx1[242:226]),
        .in_u_over_w2_fraction(vtx2[208:192]),
        .in_v_over_w2_fraction(vtx2[225:209]),
        .in_inv_w2_fraction(vtx2[242:226]),
        .in_x0(vtx0[15:0]), .in_y0(vtx0[31:16]),
        .in_u_over_w0(vtx0[95:64]), .in_v_over_w0(vtx0[127:96]),
        .in_inv_w0(vtx0[159:128]), .in_color0(vtx0[191:160]),
        .in_x1(vtx1[15:0]), .in_y1(vtx1[31:16]),
        .in_u_over_w1(vtx1[95:64]), .in_v_over_w1(vtx1[127:96]),
        .in_inv_w1(vtx1[159:128]), .in_color1(vtx1[191:160]),
        .in_x2(vtx2[15:0]), .in_y2(vtx2[31:16]),
        .in_u_over_w2(vtx2[95:64]), .in_v_over_w2(vtx2[127:96]),
        .in_inv_w2(vtx2[159:128]), .in_color2(vtx2[191:160]),
        .out_u_dx(udx), .out_u_dy(udy), .out_u_c(uc),
        .out_v_dx(vdx), .out_v_dy(vdy), .out_v_c(vc),
        .out_inv_w_dx(idx), .out_inv_w_dy(idy), .out_inv_w_c(ic),
        .done(setup_done), .saturation_event(setup_saturated),
        .out_precision_boost(setup_precision_boost)
    );

    mygpu_perspective_pixel_pipeline perspective (
        .clk(clk), .resetn(resetn), .in_valid(pixel_valid),
        .in_u_over_w(pixel_u), .in_v_over_w(pixel_v), .in_inv_w(pixel_iw),
        .out_valid(pixel_done), .out_error(pixel_error),
        .out_u(out_u), .out_v(out_v)
    );

    always @(posedge clk) if (resetn) begin
        lfsr <= {lfsr[14:0], lfsr[15]^lfsr[13]^lfsr[12]^lfsr[10]};
        cycles <= cycles + 1;
        if (cycles > 1000000 || error || setup_saturated || pixel_error) begin
            $display("FAIL Quake geometry timeout/error");
            $finish;
        end
        if (arvalid && arready) begin
            if (araddr < 64'h1000 || araddr + (arlen + 1)*16 > 64'h4070) begin
                $display("FAIL fixture AXI address");
                $finish;
            end
            active <= 1;
            base <= araddr;
            length <= arlen;
            beat <= 0;
        end
        if (active && !rvalid && lfsr[5]) begin
            rdata <= memory[base[14:4] + beat];
            rvalid <= 1;
            rlast <= beat == length;
        end else if (rvalid && rready) begin
            rvalid <= 0;
            if (beat == length) active <= 0;
            else beat <= beat + 1;
        end
        if (stalled && (!valid || {kind,data} !== held)) begin
            $display("FAIL Quake stream changed under backpressure");
            $finish;
        end
        stalled <= valid && !ready;
        held <= {kind,data};
        if (valid && ready) begin
            if (kind !== tokens[1:0]) begin
                $display("FAIL Quake token order");
                $finish;
            end
            $display("TOKEN %0d %0d %h", run, tokens, data);
            records[tokens] <= data;
            tokens <= tokens + 1;
        end
        if (dut.clipped_view_start)
            $display("PROJECT %0d %0d %0d %0d %0d %0d %0d", run,
                $signed(dut.clipped_x_q), $signed(dut.clipped_y_q),
                $signed(dut.clipped_z_q), $signed(dut.clipped_w_q),
                $signed(dut.clipped_u_q), $signed(dut.clipped_v_q));
        if (dut.clipped_view_done) begin
            $display("PROJECT_RESULT %0d %0d %0d %0d", run,
                $signed(dut.clipped_inv_w), $signed(dut.clipped_u_over_w),
                $signed(dut.clipped_v_over_w));
            if (VARYING_EXTRA_PRECISION != 0)
                $display("PROJECT_FRACTION %0d %0d %0d %0d %0d", run,
                    $signed(dut.clipped_inv_w_fraction),
                    $signed(dut.clipped_u_over_w_fraction),
                    $signed(dut.clipped_v_over_w_fraction),
                    dut.clipped_varying_fraction_valid);
        end
        if (start) finished <= 0;
        else if (done) finished <= 1;
    end

    initial begin
        for (i=0; i<2048; i=i+1) memory[i] = 0;
        $readmemh("quake_draw16.mem", memory);
        repeat (8) @(negedge clk);
        resetn = 1;
        for (run=0; run<2; run=run+1) begin
            repeat (8) @(negedge clk);
            tokens = 0;
            finished = 0;
            start = 1;
            @(negedge clk); start = 0;
            wait(finished);
            repeat (8) @(negedge clk);
            if (tokens != 20) begin
                $display("FAIL expected five clipped triangles, tokens=%0d",tokens);
                $finish;
            end
            for (triangle=0; triangle<5; triangle=triangle+1) begin
                vtx0 = records[4*triangle+1];
                vtx1 = records[4*triangle+2];
                vtx2 = records[4*triangle+3];
                x0 = $signed(vtx0[15:0]); y0 = $signed(vtx0[31:16]);
                x1 = $signed(vtx1[15:0]); y1 = $signed(vtx1[31:16]);
                x2 = $signed(vtx2[15:0]); y2 = $signed(vtx2[31:16]);
                setup_start = 1;
                @(negedge clk); setup_start = 0;
                @(negedge clk);
                wait(setup_done);
                @(negedge clk);
                $display("PRECISION %0d %0d %0d", run, triangle,
                    setup_precision_boost ? 16 : 8);
                $display("PLANE %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d",
                    run, triangle, udx, udy, uc, vdx, vdy, vc, idx, idy, ic);
                for (a=1; a<10; a=a+1) begin
                    for (b=1; b<10-a; b=b+1) begin
                        // Interior barycentric grid snapped to pixel centres.
                        px = (a*x0 + b*x1 + (10-a-b)*x2)/160;
                        py = (a*y0 + b*y1 + (10-a-b)*y2)/160;
                        pixel_u = uc + udx*px + udy*py;
                        pixel_v = vc + vdx*px + vdy*py;
                        pixel_iw = ic + idx*px + idy*py;
                        pixel_valid = 1;
                        @(negedge clk); pixel_valid = 0;
                        wait(pixel_done);
                        @(negedge clk);
                        $display("PIXEL %0d %0d %0d %0d %0d %0d %0d %0d %0d",
                            run, triangle, px, py, pixel_u, pixel_v, pixel_iw,
                            out_u, out_v);
                    end
                end
            end
        end
        $display("PASS Quake polygon stream and consecutive launches");
        $finish;
    end
endmodule
