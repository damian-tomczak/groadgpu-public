`timescale 1ns / 1ps

// Directed dynamic-range and recovery cases. The Python checker computes
// exact rational planes from the printed inputs; no second RTL is the oracle.
module tb_mygpu_varying_precision;
    reg clk = 0;
    always #1.25 clk = ~clk;
    reg resetn = 0, start = 0, texture_enable = 1;
    reg signed [15:0] x0, y0, x1, y1, x2, y2;
    reg signed [31:0] u0, u1, u2, v0, v1, v2, w0, w1, w2;
    reg [31:0] color0, color1, color2;
    reg fractions_valid;
    reg signed [16:0] uf0,uf1,uf2,vf0,vf1,vf2,wf0,wf1,wf2;
    wire done, busy, saturated, boosted;
    wire signed [31:0] udx, udy, uc, vdx, vdy, vc, wdx, wdy, wc;
    wire color_fractional;
    wire signed [31:0] adx, ady, ac, rdx, rdy, rc;
    wire signed [31:0] gdx, gdy, gc, bdx, bdy, bc;
    integer cycles, case_id;
    reg saturation_seen;
    mygpu_varying_setup #(
        .VARYING_FRACTION_BITS(8), .EXTRA_PRECISION(1), .INPUT_FRACTIONS(1)
    ) dut (
        .clk(clk), .resetn(resetn), .start(start),
        .texture_enable(texture_enable),
        .in_varying_fraction_valid(fractions_valid),
        .in_u_over_w0_fraction(uf0), .in_u_over_w1_fraction(uf1), .in_u_over_w2_fraction(uf2),
        .in_v_over_w0_fraction(vf0), .in_v_over_w1_fraction(vf1), .in_v_over_w2_fraction(vf2),
        .in_inv_w0_fraction(wf0), .in_inv_w1_fraction(wf1), .in_inv_w2_fraction(wf2),
        .in_x0(x0), .in_y0(y0), .in_x1(x1), .in_y1(y1),
        .in_x2(x2), .in_y2(y2),
        .in_u_over_w0(u0), .in_u_over_w1(u1), .in_u_over_w2(u2),
        .in_v_over_w0(v0), .in_v_over_w1(v1), .in_v_over_w2(v2),
        .in_inv_w0(w0), .in_inv_w1(w1), .in_inv_w2(w2),
        .in_color0(color0), .in_color1(color1),
        .in_color2(color2), .done(done), .busy(busy),
        .saturation_event(saturated), .out_precision_boost(boosted),
        .out_color_fractional(color_fractional),
        .out_color_a_dx(adx), .out_color_a_dy(ady), .out_color_a_c(ac),
        .out_color_r_dx(rdx), .out_color_r_dy(rdy), .out_color_r_c(rc),
        .out_color_g_dx(gdx), .out_color_g_dy(gdy), .out_color_g_c(gc),
        .out_color_b_dx(bdx), .out_color_b_dy(bdy), .out_color_b_c(bc),
        .out_u_dx(udx), .out_u_dy(udy), .out_u_c(uc),
        .out_v_dx(vdx), .out_v_dy(vdy), .out_v_c(vc),
        .out_inv_w_dx(wdx), .out_inv_w_dy(wdy), .out_inv_w_c(wc)
    );

    task defaults;
        begin
            texture_enable = 1;
            fractions_valid=0;
            uf0=0;uf1=0;uf2=0;vf0=0;vf1=0;vf2=0;wf0=0;wf1=0;wf2=0;
            x0=0; y0=0; x1=16; y1=0; x2=0; y2=16;
            u0=0; u1=1; u2=1;
            v0=0; v1=-1; v2=-1;
            w0=1024; w1=1024; w2=1024;
            color0=32'hffffffff; color1=color0; color2=color0;
        end
    endtask

    task run_case;
        input integer identifier;
        begin
            case_id = identifier;
            $display("CASE %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d",
                case_id, texture_enable, x0,y0,x1,y1,x2,y2,
                u0,u1,u2,v0,v1,v2,w0,w1,w2);
            $display("FRACTIONS %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d",
                case_id, fractions_valid, uf0,uf1,uf2,vf0,vf1,vf2,wf0,wf1,wf2);
            $display("COLORCASE %0d %0d %0d %0d", case_id, color0,color1,color2);
            start=1;
            @(negedge clk); start=0;
            cycles=0; saturation_seen=0;
            while (!done && cycles<2000) begin
                @(negedge clk);
                cycles=cycles+1;
                saturation_seen=saturation_seen || saturated;
            end
            if (!done || busy) begin
                $display("FAIL precision completion case %0d", case_id);
                $finish;
            end
            $display("RESULT %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d",
                case_id, boosted, saturation_seen, cycles,
                udx,udy,uc,vdx,vdy,vc,wdx,wdy,wc);
            $display("COLORRESULT %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d",
                case_id, color_fractional, adx,ady,ac,rdx,rdy,rc,gdx,gdy,gc,bdx,bdy,bc);
            @(negedge clk);
            if (done || saturated) begin
                $display("FAIL completion flags must pulse case %0d",case_id);
                $finish;
            end
        end
    endtask

    initial begin
        defaults();
        repeat(5) @(negedge clk);
        resetn=1;
        run_case(0); // Full precision, positive and negative gradients.
        defaults(); w0=65536;w1=65536;w2=65536;
        run_case(1); // W=1 skips candidate without losing the valid Q8 plane.
        defaults(); u1=20;
        run_case(2); // x corner overflows although every coefficient fits.
        defaults(); u1=12;u2=12;
        run_case(3); // x/y corners fit individually; combined corner fails.
        defaults(); v1=0;v2=-40;
        run_case(4); // Negative y corner and second plane are checked.
        defaults(); w0=1;w1=21;w2=1;
        run_case(5); // Reciprocal-W plane is checked as well.
        defaults(); x0=0;y0=0;x1=1;y1=0;
        x2=0;y2=1;u0=0;u1=32767;u2=0;
        run_case(6); // Worker saturation rejects a candidate, retries cleanly.
        defaults(); u0=32767;u1=32767;u2=32767;
        v0=-32768;v1=-32768;v2=-32768;w0=1;w1=1;w2=1;
        run_case(7); // Signed boundary constants still fit exactly.
        defaults(); texture_enable=0;
        run_case(8); // Untextured planes retain the original zero behavior.
        defaults(); u0=32768;u1=32768;u2=32768;
        run_case(9); // First positive constant outside the candidate range.
        defaults(); u0=-32769;u1=-32769;u2=-32769;
        run_case(10); // Negative candidate-range boundary.
        // Reset in a candidate's in-flight setup, then reuse without a stale
        // range-adder response or stale precision/saturation flag.
        defaults(); start=1;
        @(negedge clk);start=0;
        repeat(25) @(negedge clk);
        resetn=0;
        repeat(5) @(negedge clk);
        resetn=1;
        run_case(11);
        defaults(); fractions_valid=1;
        uf0=127;uf1=-128;uf2=128;vf0=-128;vf1=128;vf2=-127;
        wf0=5;wf1=-9;wf2=15;
        run_case(12); // Corrections alter the actual planes, all nine at once.
        fractions_valid=0;
        run_case(13); // Invalid/mixed vertex marker ignores ALL corrections.
        defaults(); fractions_valid=1;u0=-32768;u1=-32768;u2=-32768;
        uf0=-128;uf1=-128;uf2=-128;
        run_case(14); // Negative signed boundary requires legacy fallback.
        defaults(); fractions_valid=1;u0=32767;u1=32767;u2=32767;
        uf0=128;uf1=128;uf2=128;
        run_case(15); // Positive boundary candidate remains representable.
        defaults(); fractions_valid=1;u1=20;uf1=127;vf2=-128;wf2=128;
        run_case(16); // Plane fits but viewport corner rejects; no delta leak.
        defaults(); fractions_valid=1;w0=65536;w1=65536;w2=65536;
        uf0=127;uf1=-128;uf2=128;
        run_case(17); // Input range rejects candidate before plane setup.
        defaults(); fractions_valid=1;
        uf0=65535;uf1=-65536;uf2=128;vf0=-65000;vf1=64000;vf2=-32769;
        wf0=155;wf1=-509;wf2=915;
        x1=1600;y2=1600;
        run_case(18); // Full signed17 transport, including a negative >9-bit residual.
        defaults(); fractions_valid=1;u0=-32768;u1=-32768;u2=-32768;
        uf0=-65536;uf1=-65536;uf2=-65536;
        run_case(19); // Expanded residual saturates candidate but not old fallback.

        // Exercise both independent representations in consecutive jobs.
        // The UV inputs reuse cases0/2, so the reference and previous results
        // can both detect any cross-contamination from a color retry.
        defaults(); color0=32'h80402010; color1=color0; color2=color0;
        run_case(20); // Flat Q8 colors and accepted UV precision boost.
        defaults(); color0=32'hff000000; color1=32'h00ffffff; color2=color0;
        run_case(21); // Color Q0 retry while the UV Q16 candidate stays accepted.
        u1=20;
        run_case(22); // UV range retry and color range retry in the same job.
        defaults(); color0=32'h80402010; color1=color0; color2=color0;
        run_case(23); // Return to both fractional modes without resetting.
        $display("PASS varying precision fallback and reset");
        $finish;
    end
endmodule
