`timescale 1ns / 1ps

// Compare the early culler with the existing rasterizer's signed 32-bit edge
// recurrence. The independent reference enumerates every pixel of the input
// rectangle instead of selecting the extrema corners used by the DUT.
module tb_mygpu_tile_coverage;
    // Independently specified architectural latencies. The multiplier has
    // magnitude, three DSP registers, partial sum, magnitude sum and sign.
    // Coverage then registers Ax+By, the addition of C and the decision.
    localparam integer MULTIPLY_STAGES = 7;
    localparam integer COVERAGE_STAGES = MULTIPLY_STAGES + 3;
    localparam integer SCOREBOARD_DEPTH = 32;

    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg resetn = 1'b0;
    reg in_valid = 1'b0;
    reg [10:0] min_x = 0, max_x = 15;
    reg [9:0] min_y = 0, max_y = 15;
    reg signed [31:0] a0 = 0, b0 = 0, c0 = 0;
    reg signed [31:0] a1 = 0, b1 = 0, c1 = 0;
    reg signed [31:0] a2 = 0, b2 = 0, c2 = 0;
    wire out_valid, reject;

    mygpu_tile_coverage dut (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .min_x(min_x), .max_x(max_x), .min_y(min_y), .max_y(max_y),
        .a0(a0), .b0(b0), .c0(c0),
        .a1(a1), .b1(b1), .c1(c1),
        .a2(a2), .b2(b2), .c2(c2),
        .out_valid(out_valid), .reject(reject)
    );

    wire dsp_x_valid, dsp_y_valid;
    wire signed [43:0] dsp_x_product;
    wire signed [42:0] dsp_y_product;
    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(12), .SIGNED_MULTIPLY(1),
        .POST_PRODUCT_SHREG_EXTRACT("no")
    ) dsp_x_latency (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .in_a(a0), .in_b({1'b0, min_x}),
        .out_valid(dsp_x_valid), .out_product(dsp_x_product)
    );
    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32), .B_WIDTH(11), .SIGNED_MULTIPLY(1),
        .POST_PRODUCT_SHREG_EXTRACT("no")
    ) dsp_y_latency (
        .clk(clk), .resetn(resetn), .in_valid(in_valid),
        .in_a(b0), .in_b({1'b0, min_y}),
        .out_valid(dsp_y_valid), .out_product(dsp_y_product)
    );

    reg setup_start = 0;
    reg signed [15:0] vx0 = 0, vy0 = 0, vx1 = 0, vy1 = 0;
    reg signed [15:0] vx2 = 0, vy2 = 0;
    reg [15:0] framebuffer_width = 64, framebuffer_height = 64;
    wire geometry_done, geometry_visible;
    wire [15:0] geometry_min_x, geometry_max_x;
    wire [15:0] geometry_min_y, geometry_max_y;
    wire signed [31:0] ga0, gb0, gc0, ga1, gb1, gc1, ga2, gb2, gc2;
    mygpu_triangle_setup geometry (
        .clk(clk), .resetn(resetn), .start(setup_start),
        .framebuffer_width(framebuffer_width),
        .framebuffer_height(framebuffer_height),
        .z_setup_mode(1'b0), .in_color(32'hffffffff),
        .in_x0(vx0), .in_y0(vy0), .in_z0(32'sd0),
        .in_x1(vx1), .in_y1(vy1), .in_z1(32'sd0),
        .in_x2(vx2), .in_y2(vy2), .in_z2(32'sd0),
        .in_z_dx(32'sd0), .in_z_dy(32'sd0), .in_z_c(32'sd0),
        .done(geometry_done), .visible(geometry_visible),
        .out_min_x(geometry_min_x), .out_max_x(geometry_max_x),
        .out_min_y(geometry_min_y), .out_max_y(geometry_max_y),
        .out_a0(ga0), .out_b0(gb0), .out_c0(gc0),
        .out_a1(ga1), .out_b1(gb1), .out_c1(gc1),
        .out_a2(ga2), .out_b2(gb2), .out_c2(gc2)
    );

    integer accepted = 0, checked = 0, culled = 0;
    integer covered_cases = 0, overflow_cases = 0, pixel_checks = 0;
    integer triangle_cases = 0, invisible_triangles = 0, flushed = 0;
    integer alignment_cases = 0, reset_cases = 0;
    integer dsp_checked = 0, dsp_pending = 0, dsp_flushed = 0;
    integer queue_read = 0, queue_write = 0;
    reg expected_reject [0:SCOREBOARD_DEPTH-1];
    reg expected_has_coverage [0:SCOREBOARD_DEPTH-1];
    integer expected_id [0:SCOREBOARD_DEPTH-1];
    reg [COVERAGE_STAGES-1:0] expected_valid = 0;
    reg [MULTIPLY_STAGES-1:0] expected_dsp_valid = 0;
    reg signed [43:0] expected_dsp_x [0:MULTIPLY_STAGES-1];
    reg signed [42:0] expected_dsp_y [0:MULTIPLY_STAGES-1];
    integer pipeline_stage;
    reg model_reject, model_has_coverage, model_has_overflow;

    function automatic signed [63:0] wide_edge(
        input signed [31:0] a, b, c,
        input integer x, y
    );
        reg signed [63:0] ax, by, offset;
        begin
            ax = $signed(a);
            by = $signed(b);
            offset = $signed(c);
            wide_edge = ax * x + by * y + offset;
        end
    endfunction

    task automatic reference_rectangle(
        output reg should_reject,
        output reg has_coverage,
        output reg has_overflow
    );
        integer x, y;
        reg signed [63:0] e0, e1, e2;
        reg signed [63:0] low0, low1, low2, high0, high1, high2;
        begin
            low0 = 64'sh7fff_ffff_ffff_ffff;
            low1 = low0;
            low2 = low0;
            high0 = -64'sh7fff_ffff_ffff_ffff;
            high1 = high0;
            high2 = high0;
            has_coverage = 0;
            has_overflow = 0;
            for (y = min_y; y <= max_y; y = y + 1) begin
                for (x = min_x; x <= max_x; x = x + 1) begin
                    e0 = wide_edge(a0, b0, c0, x, y);
                    e1 = wide_edge(a1, b1, c1, x, y);
                    e2 = wide_edge(a2, b2, c2, x, y);
                    if (e0 < low0) low0 = e0;
                    if (e1 < low1) low1 = e1;
                    if (e2 < low2) low2 = e2;
                    if (e0 > high0) high0 = e0;
                    if (e1 > high1) high1 = e1;
                    if (e2 > high2) high2 = e2;
                    // Plane evaluation and subsequent raster recurrence both
                    // keep the low 32 bits. C already contains sample-center
                    // bias from triangle_setup. Zero is inside the edge.
                    if (!e0[31] && !e1[31] && !e2[31])
                        has_coverage = 1;
                    if (e0 < -64'sd2147483648 || e0 > 64'sd2147483647 ||
                        e1 < -64'sd2147483648 || e1 > 64'sd2147483647 ||
                        e2 < -64'sd2147483648 || e2 > 64'sd2147483647)
                        has_overflow = 1;
                    pixel_checks = pixel_checks + 1;
                end
            end
            should_reject =
                (low0 >= -64'sd2147483648 && high0 < 0) ||
                (low1 >= -64'sd2147483648 && high1 < 0) ||
                (low2 >= -64'sd2147483648 && high2 < 0);
        end
    endtask

    // Push and retire at the same clock to check full-rate, ordered operation.
    // Capture at N, signed products at N+6, and final coverage at N+8.
    always @(posedge clk) begin
        if (!resetn) begin
            flushed = flushed + queue_write - queue_read;
            dsp_flushed = dsp_flushed + dsp_pending;
            dsp_pending = 0;
            queue_read = 0;
            queue_write = 0;
            expected_valid = 0;
            expected_dsp_valid = 0;
        end else begin
            expected_valid = {expected_valid[COVERAGE_STAGES-2:0], in_valid};
            expected_dsp_valid = {expected_dsp_valid[MULTIPLY_STAGES-2:0], in_valid};
            if (in_valid) begin
                if (queue_write - queue_read >= SCOREBOARD_DEPTH) begin
                    $display("FAIL scoreboard capacity exhausted");
                    $fatal;
                end
                reference_rectangle(model_reject, model_has_coverage,
                                    model_has_overflow);
                expected_reject[queue_write % SCOREBOARD_DEPTH] = model_reject;
                expected_has_coverage[queue_write % SCOREBOARD_DEPTH] = model_has_coverage;
                expected_id[queue_write % SCOREBOARD_DEPTH] = accepted;
                queue_write = queue_write + 1;
                accepted = accepted + 1;
                dsp_pending = dsp_pending + 1;
                if (model_has_coverage) covered_cases = covered_cases + 1;
                if (model_has_overflow) overflow_cases = overflow_cases + 1;
            end
        end
        for (pipeline_stage = MULTIPLY_STAGES-1;
             pipeline_stage > 0; pipeline_stage = pipeline_stage - 1) begin
            expected_dsp_x[pipeline_stage] = expected_dsp_x[pipeline_stage-1];
            expected_dsp_y[pipeline_stage] = expected_dsp_y[pipeline_stage-1];
        end
        expected_dsp_x[0] = wide_edge(a0, 0, 0, min_x, 0);
        expected_dsp_y[0] = wide_edge(0, b0, 0, 0, min_y);
        #0.1;
        if (dsp_x_valid !== expected_dsp_valid[MULTIPLY_STAGES-1] ||
            dsp_y_valid !== expected_dsp_valid[MULTIPLY_STAGES-1]) begin
            $display("FAIL signed DSP latency expected=%b x=%b y=%b", expected_dsp_valid, dsp_x_valid, dsp_y_valid);
            $fatal;
        end
        if (dsp_x_valid) begin
            if (dsp_x_product !== expected_dsp_x[MULTIPLY_STAGES-1] ||
                dsp_y_product !== expected_dsp_y[MULTIPLY_STAGES-1]) begin
                $display("FAIL signed DSP payload alignment");
                $fatal;
            end
            dsp_checked = dsp_checked + 1;
            dsp_pending = dsp_pending - 1;
        end
        if (out_valid !== expected_valid[COVERAGE_STAGES-1]) begin
            $display("FAIL valid pipeline expected=%b observed=%b", expected_valid, out_valid);
            $fatal;
        end
        if (!out_valid && reject !== 1'b0)
            $fatal(1, "reject leaked across a bubble or reset");
        if (out_valid) begin
            if (queue_read == queue_write) begin
                $display("FAIL output without accepted input");
                $fatal;
            end
            if (reject !== expected_reject[queue_read % SCOREBOARD_DEPTH]) begin
                $display("FAIL reject case=%0d expected=%b observed=%b", expected_id[queue_read % SCOREBOARD_DEPTH], expected_reject[queue_read % SCOREBOARD_DEPTH], reject);
                $fatal;
            end
            if (reject && expected_has_coverage[queue_read % SCOREBOARD_DEPTH]) begin
                $display("FAIL false rejection of covered pixel case=%0d", expected_id[queue_read % SCOREBOARD_DEPTH]);
                $fatal;
            end
            if (reject) culled = culled + 1;
            checked = checked + 1;
            queue_read = queue_read + 1;
        end
    end

    task automatic submit(
        input integer x0, x1, y0, y1,
        input signed [31:0] aa0, bb0, cc0,
        input signed [31:0] aa1, bb1, cc1,
        input signed [31:0] aa2, bb2, cc2
    );
        begin
            @(negedge clk);
            in_valid = 1;
            min_x = x0;
            max_x = x1;
            min_y = y0;
            max_y = y1;
            a0 = aa0; b0 = bb0; c0 = cc0;
            a1 = aa1; b1 = bb1; c1 = cc1;
            a2 = aa2; b2 = bb2; c2 = cc2;
        end
    endtask

    task automatic bubble;
        begin
            @(negedge clk);
            in_valid = 0;
            min_x = 11'h7ff;
            max_x = 0;
            min_y = 10'h3ff;
            max_y = 0;
            a0 = 32'hxxxxxxxx; b0 = 32'hxxxxxxxx; c0 = 32'hxxxxxxxx;
            a1 = 32'hxxxxxxxx; b1 = 32'hxxxxxxxx; c1 = 32'hxxxxxxxx;
            a2 = 32'hxxxxxxxx; b2 = 32'hxxxxxxxx; c2 = 32'hxxxxxxxx;
        end
    endtask

    task automatic triangle(
        input integer x0, y0, x1, y1, x2, y2,
        input integer width, height
    );
        integer timeout, tx, ty;
        begin
            bubble();
            vx0 = x0; vy0 = y0; vx1 = x1; vy1 = y1; vx2 = x2; vy2 = y2;
            framebuffer_width = width;
            framebuffer_height = height;
            setup_start = 1;
            @(negedge clk);
            setup_start = 0;
            timeout = 0;
            while (!geometry_done && timeout < 400) begin
                @(negedge clk);
                timeout = timeout + 1;
            end
            if (!geometry_done) begin
                $display("FAIL triangle setup timeout");
                $fatal;
            end
            triangle_cases = triangle_cases + 1;
            if (geometry_visible) begin
                for (ty = geometry_min_y >> 4; ty <= geometry_max_y >> 4; ty = ty + 1) begin
                    for (tx = geometry_min_x >> 4; tx <= geometry_max_x >> 4; tx = tx + 1) begin
                        submit(tx * 16, tx * 16 + 15, ty * 16, ty * 16 + 15,
                               ga0, gb0, gc0, ga1, gb1, gc1, ga2, gb2, gc2);
                    end
                end
            end else begin
                invisible_triangles = invisible_triangles + 1;
            end
        end
    endtask

    reg [31:0] random_state = 32'h82b371d5;
    function automatic [31:0] random_word;
        begin
            random_state = random_state ^ (random_state << 13);
            random_state = random_state ^ (random_state >> 17);
            random_state = random_state ^ (random_state << 5);
            random_word = random_state;
        end
    endfunction

    integer i, j, k, x, y, dx, dy, reset_delay;
    reg signed [31:0] small_values [0:4];
    reg signed [31:0] special_values [0:8];
    reg signed [31:0] ra0, rb0, rc0, ra1, rb1, rc1, ra2, rb2, rc2;
    initial begin
        small_values[0] = -4; small_values[1] = -1; small_values[2] = 0;
        small_values[3] = 1; small_values[4] = 4;
        special_values[0] = 32'sh80000000;
        special_values[1] = 32'sh80000001;
        special_values[2] = -65536;
        special_values[3] = -1;
        special_values[4] = 0;
        special_values[5] = 1;
        special_values[6] = 65536;
        special_values[7] = 32'sh7ffffffe;
        special_values[8] = 32'sh7fffffff;

        repeat (4) @(negedge clk);
        resetn = 1;

        // Equality at an edge is covered. Uniform negative edges are empty.
        submit(0, 15, 0, 15, 0, 0, 0, 0, 0, 0, 0, 0, 0);
        submit(0, 15, 0, 15, 0, 0, -1, 0, 0, 1, 0, 0, 1);
        submit(0, 15, 0, 15, 0, 0, 1, 0, 0, -1, 0, 0, 1);
        submit(0, 15, 0, 15, 0, 0, 1, 0, 0, 1, 0, 0, -1);
        submit(0, 15, 0, 15, 1, 0, -15, 0, 0, 1, 0, 0, 1);
        submit(0, 15, 0, 15, -1, 0, 0, 0, 0, 1, 0, 0, 1);

        // Below-INT32_MIN values may wrap into visible values. A wide
        // negative maximum by itself must never reject these rectangles.
        submit(16, 31, 16, 31, 32'sh80000000, 0, -1, 0, 0, 1, 0, 0, 1);
        submit(0, 15, 16, 31, 0, 32'sh80000000, -1, 0, 0, 1, 0, 0, 1);
        submit(0, 15, 0, 15, 32'sh7fffffff, 32'sh80000000, -1, 0, 0, 1, 0, 0, 1);
        submit(2040, 2047, 1016, 1023, 32'sh80000000, 32'sh7fffffff, 32'sh80000000,
               32'sh7fffffff, 32'sh80000000, 32'sh7fffffff, 0, 0, 1);

        // Keep all three pipeline edges occupied while products, coefficient
        // signs and C change. C places the maximum at -1, 0 or +1, so a stale
        // product or a C value from an adjacent transaction changes rejection.
        for (i = 0; i < 384; i = i + 1) begin
            x = 1 + i % 8;
            y = 3 + i % 13;
            ra0 = (i & 2) != 0 ? -11 : 7;
            rb0 = (i & 4) != 0 ? 13 : -5;
            rc0 = -(ra0 * (ra0 < 0 ? x : x + 15) +
                    rb0 * (rb0 < 0 ? y : y + 15)) + i % 3 - 1;
            case (i % 3)
                0: submit(x, x + 15, y, y + 15,
                          ra0, rb0, rc0, 0, 0, 1, 0, 0, 1);
                1: submit(x, x + 15, y, y + 15,
                          0, 0, 1, ra0, rb0, rc0, 0, 0, 1);
                2: submit(x, x + 15, y, y + 15,
                          0, 0, 1, 0, 0, 1, ra0, rb0, rc0);
            endcase
            alignment_cases = alignment_cases + 1;
        end
        for (i = 0; i < 128; i = i + 1) begin
            rc0 = (i & 1) != 0 ? 32'sh80000000 : 32'sh7fffffff;
            submit(0, 0, 0, 0, random_word(), random_word(), rc0,
                   0, 0, 1, 0, 0, 1);
            alignment_cases = alignment_cases + 1;
        end

        // Exhaust signed gradient and offset combinations at several origins.
        for (i = 0; i < 5; i = i + 1)
            for (j = 0; j < 5; j = j + 1)
                for (k = 0; k < 5; k = k + 1) begin
                    submit(0, 15, 0, 15, small_values[i], small_values[j], small_values[k], 0, 0, 1, 0, 0, 1);
                    submit(31, 46, 7, 22, 0, 0, 1, small_values[i], small_values[j], small_values[k], 0, 0, 1);
                    submit(1590, 1599, 894, 899, 0, 0, 1, 0, 0, 1, small_values[i], small_values[j], small_values[k]);
                end

        for (i = 0; i < 9; i = i + 1)
            for (j = 0; j < 9; j = j + 1)
                for (k = 0; k < 9; k = k + 1)
                    submit(1, 16, 1, 16, special_values[i], special_values[j], special_values[k],
                           special_values[k], special_values[i], special_values[j],
                           special_values[j], special_values[k], special_values[i]);

        for (i = 0; i < 10000; i = i + 1) begin
            x = random_word() % 2048;
            y = random_word() % 1024;
            dx = random_word() % 16;
            dy = random_word() % 16;
            if (x + dx > 2047) dx = 2047 - x;
            if (y + dy > 1023) dy = 1023 - y;
            ra0 = random_word(); rb0 = random_word(); rc0 = random_word();
            ra1 = random_word(); rb1 = random_word(); rc1 = random_word();
            ra2 = random_word(); rb2 = random_word(); rc2 = random_word();
            submit(x, x + dx, y, y + dy, ra0, rb0, rc0, ra1, rb1, rc1, ra2, rb2, rc2);
            if ((random_word() & 7) == 0) bubble();
        end

        // Flush work during magnitude, DSP, sign correction and both final
        // additions. A fresh isolated transaction after every reset also
        // checks that old products or C never acquire its new validity token.
        for (reset_delay = 1; reset_delay <= COVERAGE_STAGES;
             reset_delay = reset_delay + 1) begin
            submit(16, 31, 32, 47, 0, 0, -1, 0, 0, 1, 0, 0, 1);
            bubble();
            repeat (reset_delay - 1) bubble();
            @(negedge clk);
            resetn = 0;
            in_valid = 0;
            repeat (2) @(negedge clk);
            resetn = 1;
            repeat (COVERAGE_STAGES + 1) bubble();
            submit(1, 16, 1, 16, 1, 0, -16, 0, 0, 1, 0, 0, 1);
            bubble();
            repeat (COVERAGE_STAGES + 1) bubble();
            reset_cases = reset_cases + 1;
        end

        // Feed center-biased, normalized edges from the actual triangle setup.
        triangle(0, 0, 1024, 0, 0, 1024, 64, 64);
        triangle(0, 0, 0, 1024, 1024, 0, 64, 64);
        triangle(7, 7, 1023, 31, 15, 1007, 64, 64);
        triangle(-257, -17, 1023, 1, 17, 1023, 64, 64);
        triangle(0, 0, 128, 128, 256, 256, 64, 64);
        triangle(32, 32, 32, 32, 32, 32, 64, 64);
        triangle(-32000, -32000, -31000, -31000, -30000, -31000, 64, 64);
        triangle(-32768, -32768, 32767, -32768, 32767, 32767, 64, 64);
        triangle(0, 0, 10239, 0, 0, 7679, 640, 480);
        triangle(10239, 7679, 0, 7679, 10239, 0, 640, 480);
        for (i = 0; i < 192; i = i + 1) begin
            triangle((random_word() % 1536) - 256, (random_word() % 1536) - 256,
                     (random_word() % 1536) - 256, (random_word() % 1536) - 256,
                     (random_word() % 1536) - 256, (random_word() % 1536) - 256,
                     64, 64);
        end
        bubble();
        repeat (COVERAGE_STAGES + 2) @(negedge clk);
        if (queue_read != queue_write || checked + flushed != accepted ||
            checked < 10000 || culled < 100 || covered_cases == 0 ||
            overflow_cases == 0 || invisible_triangles < 2 || flushed == 0 ||
            alignment_cases != 512 || reset_cases != COVERAGE_STAGES ||
            dsp_pending != 0 || dsp_checked + dsp_flushed != accepted) begin
            $display("FAIL insufficient checks accepted=%0d checked=%0d flushed=%0d culled=%0d covered=%0d overflow=%0d invisible=%0d", accepted, checked, flushed, culled, covered_cases, overflow_cases, invisible_triangles);
            $fatal;
        end
        $display("PASS conservative tile coverage cases=%0d pixels=%0d culled=%0d covered=%0d overflow=%0d triangles=%0d invisible=%0d reset_flushed=%0d alignment=%0d reset_stages=%0d dsp_stages=%0d coverage_stages=%0d dsp_checked=%0d", checked, pixel_checks, culled, covered_cases, overflow_cases, triangle_cases, invisible_triangles, flushed, alignment_cases, reset_cases, MULTIPLY_STAGES, COVERAGE_STAGES, dsp_checked);
        $finish;
    end

    initial begin
        #10000000;
        $display("FAIL watchdog expired");
        $fatal;
    end
endmodule
