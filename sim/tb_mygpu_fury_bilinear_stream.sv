`timescale 1ns / 1ps

module tb_mygpu_fury_bilinear_stream;
    reg clk = 0;
    always #4 clk = ~clk;
    reg resetn = 0;
    reg flush = 0;
    reg in_valid = 0;
    wire in_ready;
    reg in_linear = 0;
    reg [1:0] in_slot = 0;
    reg [1:0] in_pixel = 0;
    reg [7:0] in_frac_x = 0;
    reg [7:0] in_frac_y = 0;
    reg [31:0] in_tap0 = 0;
    reg [31:0] in_tap1 = 0;
    reg [31:0] in_tap2 = 0;
    reg [31:0] in_tap3 = 0;
    wire nearest_valid, linear_valid;
    wire [1:0] nearest_slot, nearest_pixel, linear_slot, linear_pixel;
    wire [31:0] nearest_texel, linear_texel;
    wire horizontal_active, vertical_active, any_active;
    integer cycle = 0;
    integer accepted = 0;
    integer checked = 0;
    integer canceled = 0;
    integer collisions_avoided = 0;
    integer linear_streak = 0;
    integer longest_linear_streak = 0;
    integer nearest_streak = 0;
    integer longest_nearest_streak = 0;
    integer flush_cases = 0;
    integer reset_cases = 0;
    integer expected_cycle [0:15];
    reg [31:0] expected_texel [0:15];
    reg [15:0] pending = 0;
    reg [15:0] expected_linear = 0;
    integer index;
    integer id;
    integer offset;
    integer kind;
    integer loops;
    integer count_before;

    mygpu_fury_bilinear_stream dut (.*);

    // Independent weighted sum, rather than the DUT's signed delta form.
    function automatic [31:0] reference_lerp(input [31:0] a,
        input [31:0] b, input integer fraction);
        integer channel;
        integer value;
        begin
            for (channel = 0; channel < 4; channel = channel + 1) begin
                value = a[channel*8 +: 8] * (256-fraction) +
                        b[channel*8 +: 8] * fraction + 128;
                if (value < 0)
                    reference_lerp[channel*8 +: 8] = 0;
                else if (value > 65535)
                    reference_lerp[channel*8 +: 8] = 255;
                else
                    reference_lerp[channel*8 +: 8] = value >> 8;
            end
        end
    endfunction

    task automatic fail(input string reason);
        begin
            $display("FAIL Fury bilinear stream cycle=%0d %s", cycle, reason);
            $fatal(1);
        end
    endtask

    always @(posedge clk) begin
        cycle = cycle + 1;
        if (!resetn || flush) begin
            for (integer canceled_id = 0; canceled_id < 16;
                 canceled_id = canceled_id + 1)
                if (pending[canceled_id]) canceled = canceled + 1;
            pending = 0;
            linear_streak = 0;
            nearest_streak = 0;
        end else begin
            if (in_valid && !in_linear && !in_ready)
                collisions_avoided = collisions_avoided + 1;
            if (in_valid && in_ready) begin
                index = {in_slot, in_pixel};
                if (pending[index]) fail("duplicate live tag");
                pending[index] = 1;
                expected_linear[index] = in_linear;
                expected_cycle[index] = cycle + (in_linear ? 15 : 1);
                expected_texel[index] = in_linear ?
                    reference_lerp(reference_lerp(in_tap0, in_tap1, in_frac_x),
                                   reference_lerp(in_tap2, in_tap3, in_frac_x),
                                   in_frac_y) : in_tap0;
                accepted = accepted + 1;
                if (in_linear) begin
                    linear_streak = linear_streak + 1;
                    nearest_streak = 0;
                    if (linear_streak > longest_linear_streak)
                        longest_linear_streak = linear_streak;
                end else begin
                    nearest_streak = nearest_streak + 1;
                    linear_streak = 0;
                    if (nearest_streak > longest_nearest_streak)
                        longest_nearest_streak = nearest_streak;
                end
            end else begin
                linear_streak = 0;
                nearest_streak = 0;
            end
        end
        #1;
        if (!resetn || flush) begin
            if (nearest_valid || linear_valid || any_active)
                fail("stale filter valid after reset/flush");
        end else begin
            if (nearest_valid && linear_valid) fail("single commit port collision");
            if (nearest_valid || linear_valid) begin
                index = linear_valid ? {linear_slot, linear_pixel} :
                                       {nearest_slot, nearest_pixel};
                if (!pending[index]) fail("unknown or canceled result tag");
                if (expected_linear[index] !== linear_valid)
                    fail("wrong result kind");
                if (expected_cycle[index] != cycle) begin
                    $display("Expected cycle=%0d kind=%0d tag=%0d",
                             expected_cycle[index], linear_valid, index);
                    fail("fixed latency changed");
                end
                if ((linear_valid ? linear_texel : nearest_texel) !==
                    expected_texel[index]) begin
                    $display("Expected=%08x got=%08x tag=%0d",
                             expected_texel[index],
                             linear_valid ? linear_texel : nearest_texel,
                             index);
                    fail("rounded bilinear color mismatch");
                end
                pending[index] = 0;
                checked = checked + 1;
            end
        end
        if (cycle > 20000) fail("timeout");
    end

    task automatic send(input integer identity, input integer linear_filter);
        begin
            @(negedge clk);
            in_valid = 1;
            in_linear = linear_filter;
            {in_slot, in_pixel} = identity % 16;
            // Exercise opposite channel slopes, ties, extrema and fractions.
            in_tap0 = 32'h00ff_017f ^ (32'h1723_3547 * identity);
            in_tap1 = 32'hff00_fe80 ^ (32'h6329_173b * identity);
            in_tap2 = 32'hff80_00ff ^ (32'h1b4d_2737 * identity);
            in_tap3 = 32'h007f_ff00 ^ (32'h3521_534b * identity);
            case (identity % 6)
                0: in_frac_x = 0;
                1: in_frac_x = 1;
                2: in_frac_x = 127;
                3: in_frac_x = 128;
                4: in_frac_x = 255;
                default: in_frac_x = identity * 53;
            endcase
            in_frac_y = 255 - in_frac_x;
            @(posedge clk);
            while (!in_ready) @(posedge clk);
        end
    endtask

    task automatic drain;
        begin
            @(negedge clk);
            in_valid = 0;
            while (pending != 0) @(negedge clk);
            repeat (3) @(negedge clk);
            if (any_active) fail("filter occupancy did not drain");
        end
    endtask

    task automatic invalidate(input integer use_reset);
        begin
            @(negedge clk);
            in_valid = 0;
            if (use_reset != 0) resetn = 0;
            else flush = 1;
            @(negedge clk);
            resetn = 1;
            flush = 0;
            count_before = checked;
            repeat (20) @(negedge clk);
            if (checked != count_before) fail("canceled token completed later");
            if (use_reset != 0) reset_cases = reset_cases + 1;
            else flush_cases = flush_cases + 1;
        end
    endtask

    initial begin
        // The DSP48E2 primitive run includes glbl's 100 ns startup GSR.
        // Keep tokens invalid until that device-wide reset has completed.
        repeat (20) @(negedge clk);
        resetn = 1;
        for (id = 0; id < 96; id = id + 1) send(id, 1);
        drain();
        for (id = 0; id < 96; id = id + 1) send(id, 0);
        drain();
        // Every sparse bilinear result is followed by nearest tokens exactly
        // when its V output would collide without the predictive guard.
        for (loops = 0; loops < 8; loops = loops + 1) begin
            send(0, 1);
            @(negedge clk);
            in_valid = 0;
            repeat (11) @(negedge clk);
            for (id = 1; id < 8; id = id + 1) send(id, 0);
            drain();
        end
        for (id = 0; id < 192; id = id + 1)
            send(id, ((id * 37 + id / 7) % 5) > 1);
        drain();
        // Cancel each ingress/H/V/output age, then prove immediate recovery.
        for (kind = 0; kind < 2; kind = kind + 1)
            for (offset = 0; offset < 17; offset = offset + 1) begin
                send(offset, 1);
                @(negedge clk);
                in_valid = 0;
                repeat (offset) @(negedge clk);
                invalidate(kind);
                send(offset + 1, 0);
                send(offset + 2, 1);
                drain();
            end
        if (longest_linear_streak < 32 || longest_nearest_streak < 32)
            fail("II=1 stream not exercised");
        if (collisions_avoided == 0) fail("nearest collision guard not exercised");
        if (accepted != checked + canceled) fail("filter token accounting");
        $display("PASS Fury bilinear stream accepted=%0d checked=%0d canceled=%0d linear_II1=%0d nearest_II1=%0d blocked_collisions=%0d flush=%0d reset=%0d",
                 accepted, checked, canceled, longest_linear_streak,
                 longest_nearest_streak, collisions_avoided,
                 flush_cases, reset_cases);
        $finish;
    end
endmodule
