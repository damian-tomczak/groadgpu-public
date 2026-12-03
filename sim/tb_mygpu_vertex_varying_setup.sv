`timescale 1ns / 1ps

module varying_fraction_setup_probe #(parameter integer INPUT_ENABLED = 1)
    (output reg finished = 0);
    reg clk = 0;
    always #1.25 clk = ~clk;
    reg resetn = 0, start = 0, texture_enable = 1, fractions_valid = 1;
    reg signed [15:0] x [0:2], y [0:2];
    reg signed [31:0] attrs [0:8];
    reg signed [16:0] fractions [0:8];
    wire busy, done, saturated, boosted;
    wire signed [31:0] coeff [0:8];
    reg saturation_seen = 0;
    reg pixel_start = 0;
    reg signed [31:0] pixel_u = 0, pixel_v = 0, pixel_w = 1;
    wire pixel_done, pixel_error;
    wire signed [31:0] out_u, out_v;
    reg [31:0] memory [0:4096];
    integer count, fd, scan, base, j, index, epoch, cycles = 0;
    integer sample, px, py;

    mygpu_varying_setup #(.VARYING_FRACTION_BITS(8), .EXTRA_PRECISION(1),
                          .INPUT_FRACTIONS(INPUT_ENABLED)) dut (
        .clk(clk), .resetn(resetn), .start(start), .texture_enable(texture_enable),
        .in_varying_fraction_valid(fractions_valid),
        .in_x0(x[0]), .in_y0(y[0]), .in_x1(x[1]), .in_y1(y[1]),
        .in_x2(x[2]), .in_y2(y[2]),
        .in_u_over_w0(attrs[0]), .in_u_over_w1(attrs[1]), .in_u_over_w2(attrs[2]),
        .in_v_over_w0(attrs[3]), .in_v_over_w1(attrs[4]), .in_v_over_w2(attrs[5]),
        .in_inv_w0(attrs[6]), .in_inv_w1(attrs[7]), .in_inv_w2(attrs[8]),
        .in_u_over_w0_fraction(fractions[0]), .in_u_over_w1_fraction(fractions[1]),
        .in_u_over_w2_fraction(fractions[2]), .in_v_over_w0_fraction(fractions[3]),
        .in_v_over_w1_fraction(fractions[4]), .in_v_over_w2_fraction(fractions[5]),
        .in_inv_w0_fraction(fractions[6]), .in_inv_w1_fraction(fractions[7]),
        .in_inv_w2_fraction(fractions[8]),
        .in_color0(32'hffffffff), .in_color1(32'hffffffff), .in_color2(32'hffffffff),
        .busy(busy), .done(done), .saturation_event(saturated), .out_precision_boost(boosted),
        .out_u_dx(coeff[0]), .out_u_dy(coeff[1]), .out_u_c(coeff[2]),
        .out_v_dx(coeff[3]), .out_v_dy(coeff[4]), .out_v_c(coeff[5]),
        .out_inv_w_dx(coeff[6]), .out_inv_w_dy(coeff[7]), .out_inv_w_c(coeff[8]),
        .out_color_a_dx(), .out_color_a_dy(), .out_color_a_c(),
        .out_color_r_dx(), .out_color_r_dy(), .out_color_r_c(),
        .out_color_g_dx(), .out_color_g_dy(), .out_color_g_c(),
        .out_color_b_dx(), .out_color_b_dy(), .out_color_b_c()
    );
    mygpu_perspective_pixel_pipeline perspective (
        .clk(clk), .resetn(resetn), .in_valid(pixel_start),
        .in_u_over_w(pixel_u), .in_v_over_w(pixel_v), .in_inv_w(pixel_w),
        .out_valid(pixel_done), .out_error(pixel_error), .out_u(out_u), .out_v(out_v),
        .out_reciprocal_valid(), .out_reciprocal_q32(),
        .out_denominator(), .out_denominator_exponent()
    );

    always @(posedge clk) begin
        cycles = cycles + 1;
        if (!finished && cycles > 100000) $fatal(1, "FAIL fraction setup timeout");
        if (!resetn || start) saturation_seen = 0;
        else if (saturated) saturation_seen = 1;
    end

    task load_case(input integer number);
        begin
            base = 1 + 32*number;
            for (j=0; j<3; j=j+1) begin
                x[j] = memory[base+2*j]; y[j] = memory[base+2*j+1];
            end
            for (j=0; j<9; j=j+1) begin
                attrs[j] = memory[base+6+j]; fractions[j] = memory[base+15+j];
            end
            fractions_valid = memory[base+24]; texture_enable = memory[base+25];
        end
    endtask

    initial begin
        fd = $fopen("varying_fraction_setup.mem", "r");
        if (!fd) $fatal(1, "FAIL missing producer setup fixture");
        scan = $fscanf(fd, "%h", count); $fclose(fd);
        if (scan != 1 || count != 12) $fatal(1, "FAIL setup fixture count");
        $readmemh("varying_fraction_setup.mem", memory, 0, count*32);
        repeat(5) @(negedge clk); resetn = 1;
        for (epoch=0; epoch<2; epoch=epoch+1) begin
            for (index=0; index<count; index=index+1) begin
                @(negedge clk); load_case(index); start = 1;
                @(negedge clk); start = 0;
                wait(done);
                @(negedge clk);
                if (busy) $fatal(1, "FAIL setup done while busy");
                $display("SETUP %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d",
                    INPUT_ENABLED, epoch, index, boosted, saturation_seen,
                    coeff[0], coeff[1], coeff[2], coeff[3], coeff[4], coeff[5],
                    coeff[6], coeff[7], coeff[8]);
                // Complete pixel perspective checks on the actual producer
                // cases; fallback and signed-range fixtures check setup only.
                if (index < 7) begin
                    for (sample=0; sample<3; sample=sample+1) begin
                        px = sample == 0 ? 0 : (sample == 1 ? 64 : 1599);
                        py = sample == 0 ? 0 : (sample == 1 ? 32 : 899);
                        @(negedge clk);
                        pixel_u = coeff[2] + coeff[0]*px + coeff[1]*py;
                        pixel_v = coeff[5] + coeff[3]*px + coeff[4]*py;
                        pixel_w = coeff[8] + coeff[6]*px + coeff[7]*py;
                        if (pixel_w <= 0) $fatal(1, "FAIL fixture perspective W");
                        pixel_start = 1;
                        @(negedge clk); pixel_start = 0;
                        wait(pixel_done);
                        @(negedge clk);
                        if (pixel_error) $fatal(1, "FAIL producer setup perspective error");
                        $display("SETUP_PIXEL %0d %0d %0d %0d %0d %0d %0d",
                            INPUT_ENABLED, epoch, index, px, py, out_u, out_v);
                    end
                end
            end
            if (epoch == 0) begin
                // Discard an in-flight fractional setup, then verify every
                // result again to catch stale boost/delta/range-adder state.
                @(negedge clk); load_case(9); start = 1;
                @(negedge clk); start = 0;
                repeat(70) @(negedge clk);
                if (!busy) $fatal(1, "FAIL setup reset not in flight");
                resetn = 0;
                repeat(5) @(negedge clk); resetn = 1;
                repeat(500) begin
                    @(negedge clk);
                    if (done || busy || saturated) $fatal(1, "FAIL stale setup after reset");
                end
            end
        end
        finished = 1;
    end
endmodule

module tb_mygpu_vertex_varying_setup;
    wire [1:0] finished;
    varying_fraction_setup_probe #(.INPUT_ENABLED(0)) legacy (finished[0]);
    varying_fraction_setup_probe #(.INPUT_ENABLED(1)) precise (finished[1]);
    initial begin
        wait (&finished);
        $display("PASS producer fractions survive varying setup, fallback and perspective");
        $finish;
    end
endmodule
