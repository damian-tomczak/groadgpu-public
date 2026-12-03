`timescale 1ns / 1ps

// Production producers are tested independently of their reciprocal/divider
// algorithms. Python checks exact rational quotients from the input fixture.
module varying_precision_compact_probe #(
    parameter integer ENABLED = 1
) (output reg finished = 0);
    reg clk = 0;
    always #1.25 clk = ~clk;
    reg resetn = 0, in_valid = 0, out_ready = 0, hold_output = 0;
    wire in_ready, out_valid, error, fraction_valid;
    reg [31:0] tag = 0;
    wire [31:0] out_tag;
    reg signed [31:0] x = 0, y = 0, z = 0, u = 0, v = 0;
    reg signed [31:0] vx = 0, vy = 0, width = 1600, height = 900;
    reg [511:0] matrix = 0;
    wire signed [31:0] iw, uw, vw, cx, cy, cz, cw;
    wire signed [8:0] fiw, fuw, fvw;
    wire [31:0] color, flags, source_u, source_v;
    wire [15:0] sx, sy;
    wire [31:0] sz;
    wire [5:0] outcode;
    wire coord_saturated, uv_saturated;
    wire [539:0] payload = {out_tag, color, flags, source_u, source_v,
        sx, sy, sz, outcode, cx, cy, cz, cw, iw, uw, vw,
        fiw, fuw, fvw, fraction_valid, error, coord_saturated, uv_saturated};
    reg [539:0] held;
    reg stalled = 0;
    reg [31:0] memory [0:16384];
    reg [31:0] queue [0:1023];
    reg [127:0] expected_clip [0:1023];
    integer count, fd, scan, i, j, base, epoch = 0;
    integer accepted = 0, received = 0, cycles = 0;
    integer input_stalls = 0, output_stalls = 0, bubbles = 0, resets = 0;
    integer checked = 0;

    mygpu_vertex_transform_compact_stream #(
        .VARYING_EXTRA_PRECISION(ENABLED)
    ) dut (
        .clk(clk), .resetn(resetn), .in_valid(in_valid), .in_ready(in_ready),
        .in_tag(tag), .in_x_q16_16(x), .in_y_q16_16(y), .in_z_q16_16(z),
        .in_u_q17_15(u), .in_v_q17_15(v), .in_color(32'h12340000 ^ tag),
        .in_flags(32'h56780000 ^ tag), .in_mvp_q16_16(matrix),
        .in_viewport_x(vx), .in_viewport_y(vy),
        .in_viewport_width(width), .in_viewport_height(height),
        .in_depth_range_near_q16_16(32'sd0),
        .in_depth_range_far_q16_16(32'sd65536),
        .out_valid(out_valid), .out_ready(out_ready), .out_tag(out_tag),
        .out_color(color), .out_flags(flags), .out_source_u(source_u),
        .out_source_v(source_v), .out_screen_x(sx), .out_screen_y(sy),
        .out_screen_z(sz), .out_clip_outcode(outcode),
        .out_clip_x(cx), .out_clip_y(cy), .out_clip_z(cz), .out_clip_w(cw),
        .out_inv_w(iw), .out_u_over_w(uw), .out_v_over_w(vw),
        .out_inv_w_fraction(fiw), .out_u_over_w_fraction(fuw),
        .out_v_over_w_fraction(fvw), .out_varying_fraction_valid(fraction_valid),
        .out_error(error), .out_clip_coord_saturation_event(coord_saturated),
        .out_uv_saturation_event(uv_saturated)
    );

    always @(negedge clk)
        out_ready = resetn && !hold_output && cycles % 31 >= 11;

    always @(posedge clk) begin
        cycles = cycles + 1;
        if (!finished && cycles > 100000) $fatal(1, "FAIL compact precision timeout");
        if (!resetn) begin
            accepted = 0; received = 0; stalled = 0;
        end else begin
            if (stalled && (!out_valid || payload !== held))
                $fatal(1, "FAIL fraction payload changed under backpressure enabled=%0d", ENABLED);
            stalled = out_valid && !out_ready;
            if (stalled) begin held = payload; output_stalls = output_stalls + 1; end
            if (in_valid && !in_ready) input_stalls = input_stalls + 1;
            if (!in_valid) bubbles = bubbles + 1;
            if (in_valid && in_ready) begin
                queue[accepted] = tag;
                expected_clip[accepted] = {memory[base+30], memory[base+29],
                                          memory[base+28], memory[base+27]};
                accepted = accepted + 1;
            end
            if (out_valid && out_ready) begin
                if (received >= accepted || out_tag !== queue[received])
                    $fatal(1, "FAIL fraction result order/reset leakage enabled=%0d tag=%0d", ENABLED, out_tag);
                if ({cw,cz,cy,cx} !== expected_clip[received])
                    $fatal(1, "FAIL fraction fixture matrix transform enabled=%0d tag=%0d", ENABLED, out_tag);
                if (cw <= 0 && (outcode !== 6'h3f || {iw,uw,vw} !== 96'd0 || fraction_valid))
                    $fatal(1, "FAIL compact nonpositive-W clipping contract");
                if (color !== (32'h12340000 ^ out_tag) || flags !== (32'h56780000 ^ out_tag))
                    $fatal(1, "FAIL fraction context metadata enabled=%0d", ENABLED);
                $display("COMPACT %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d",
                    ENABLED, out_tag >> 16, out_tag & 65535, error, fraction_valid,
                    iw, uw, vw, fiw, fuw, fvw);
                $display("SCREEN %0d %0d %0d %0d %0d", ENABLED,
                    out_tag >> 16, out_tag & 65535, $signed(sx), $signed(sy));
                received = received + 1;
                checked = checked + 1;
            end
        end
    end

    task send_case(input integer index);
        begin
            @(negedge clk);
            base = 1 + index * 32;
            x = memory[base]; y = memory[base+1]; z = memory[base+2];
            u = memory[base+3]; v = memory[base+4];
            for (j = 0; j < 16; j = j + 1) matrix[j*32 +: 32] = memory[base+5+j];
            vx = memory[base+21]; vy = memory[base+22];
            width = memory[base+23]; height = memory[base+24];
            tag = (epoch << 16) | index;
            in_valid = 1;
            @(posedge clk);
            while (!in_ready) @(posedge clk);
            @(negedge clk); in_valid = 0;
            if (index % 7 == 0) repeat(5) @(negedge clk);
        end
    endtask

    initial begin
        fd = $fopen("varying_precision_cases.mem", "r");
        if (!fd) $fatal(1, "FAIL precision fixture missing");
        scan = $fscanf(fd, "%h", count); $fclose(fd);
        if (scan != 1 || count < 100 || count > 500) $fatal(1, "FAIL fixture count");
        $readmemh("varying_precision_cases.mem", memory, 0, count*32);
        repeat(5) @(negedge clk); resetn = 1;
        hold_output = 1;
        fork
            begin repeat(750) @(negedge clk); hold_output = 0; end
            begin for (i=0; i<count; i=i+1) send_case(i); end
        join
        wait(received == accepted);
        repeat(10) @(negedge clk);
        // Abort several different in-flight pipeline depths with output held.
        // An epoch that is deliberately discarded must never reach stdout.
        epoch = 9;
        for (integer abort_phase=0; abort_phase<3; abort_phase=abort_phase+1) begin
            hold_output = 1;
            for (i=0; i<8; i=i+1) send_case(i);
            repeat(20 + 100*abort_phase) @(negedge clk);
            if (accepted <= received) $fatal(1, "FAIL reset without pending quotient");
            resetn = 0; resets = resets + 1;
            repeat(5) @(negedge clk); resetn = 1;
            repeat(400) begin
                @(negedge clk);
                if (out_valid) $fatal(1, "FAIL stale fraction after reset");
            end
        end
        epoch = 1; hold_output = 0;
        for (i=0; i<count; i=i+1) send_case(i);
        wait(received == accepted);
        repeat(20) @(negedge clk);
        if (checked != 2*count || input_stalls == 0 || output_stalls == 0 || resets != 3)
            $fatal(1, "FAIL precision flow coverage");
        $display("COVERAGE compact enabled=%0d checked=%0d input_stalls=%0d output_stalls=%0d bubbles=%0d resets=%0d",
            ENABLED, checked, input_stalls, output_stalls, bubbles, resets);
        finished = 1;
    end
endmodule

module varying_precision_viewport_probe #(
    parameter integer ENABLED = 1
) (output reg finished = 0);
    reg clk = 0;
    always #1.25 clk = ~clk;
    reg resetn = 0, start = 0;
    reg signed [31:0] x = 0, y = 0, z = 0, w = 65536, u = 0, v = 0;
    reg signed [31:0] vx = 0, vy = 0, width = 1600, height = 900;
    wire busy, done, error, fraction_valid;
    wire signed [31:0] iw, uw, vw;
    wire signed [16:0] fiw, fuw, fvw;
    reg [31:0] memory [0:16384];
    integer count, fd, scan, index, base, epoch, cycles = 0;

    mygpu_viewport_transform #(.VARYING_EXTRA_PRECISION(ENABLED)) dut (
        .clk(clk), .resetn(resetn), .start(start), .clip_x(x), .clip_y(y),
        .clip_z(z), .clip_w(w), .u_q17_15(u), .v_q17_15(v),
        .viewport_x(vx), .viewport_y(vy), .viewport_width(width), .viewport_height(height),
        .depth_range_near_q16_16(32'sd0), .depth_range_far_q16_16(32'sd65536),
        .busy(busy), .done(done), .error(error), .inv_w(iw), .u_over_w(uw), .v_over_w(vw),
        .screen_x(), .screen_y(), .screen_z(), .uv_saturation_event(),
        .inv_w_fraction(fiw), .u_over_w_fraction(fuw), .v_over_w_fraction(fvw),
        .varying_fraction_valid(fraction_valid)
    );

    always @(posedge clk) begin
        cycles = cycles + 1;
        if (cycles > 1000000) $fatal(1, "FAIL viewport precision timeout");
    end

    task load_case(input integer number);
        begin
            base = 1 + 32 * number;
            x = memory[base+27]; y = memory[base+28];
            z = memory[base+29]; w = memory[base+30];
            u = memory[base+3]; v = memory[base+4];
            vx = memory[base+21]; vy = memory[base+22];
            width = memory[base+23]; height = memory[base+24];
        end
    endtask

    initial begin
        fd = $fopen("varying_precision_cases.mem", "r");
        if (!fd) $fatal(1, "FAIL precision fixture missing");
        scan = $fscanf(fd, "%h", count); $fclose(fd);
        if (scan != 1 || count < 100 || count > 500) $fatal(1, "FAIL fixture count");
        $readmemh("varying_precision_cases.mem", memory, 0, count*32);
        repeat(5) @(negedge clk); resetn = 1;
        for (epoch=0; epoch<2; epoch=epoch+1) begin
            for (index=0; index<count; index=index+1) begin
                @(negedge clk); load_case(index); start = 1;
                @(negedge clk); start = 0;
                wait(done);
                @(negedge clk);
                if (busy) $fatal(1, "FAIL viewport done while busy");
                $display("VIEWPORT %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d",
                    ENABLED, epoch, index, error, fraction_valid, iw, uw, vw, fiw, fuw, fvw);
                repeat(3) @(negedge clk);
            end
            if (epoch == 0) begin
                for (integer abort_phase=0; abort_phase<4; abort_phase=abort_phase+1) begin
                    @(negedge clk); load_case(0); start = 1;
                    @(negedge clk); start = 0;
                    repeat(15 + (ENABLED ? 95 : 60)*abort_phase) @(negedge clk);
                    if (!busy) $fatal(1, "FAIL viewport reset not in flight");
                    resetn = 0;
                    repeat(5) @(negedge clk); resetn = 1;
                    repeat(500) begin
                        @(negedge clk);
                        if (done || busy || fraction_valid)
                            $fatal(1, "FAIL stale viewport fraction after reset");
                    end
                end
            end
        end
        $display("COVERAGE viewport enabled=%0d checked=%0d resets=4", ENABLED, 2*count);
        finished = 1;
    end
endmodule

module tb_mygpu_vertex_varying_precision;
    wire [3:0] finished;
    varying_precision_compact_probe #(.ENABLED(0)) legacy_compact (finished[0]);
    varying_precision_compact_probe #(.ENABLED(1)) precise_compact (finished[1]);
    varying_precision_viewport_probe #(.ENABLED(0)) legacy_viewport (finished[2]);
    varying_precision_viewport_probe #(.ENABLED(1)) precise_viewport (finished[3]);
    initial begin
        wait (&finished);
        $display("PASS vertex varying precision producers, legacy compatibility, stalls and resets");
        $finish;
    end
endmodule
