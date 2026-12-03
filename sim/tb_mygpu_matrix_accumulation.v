`timescale 1ns / 1ps

// End-to-end matrix checks use a 128-bit signed arithmetic oracle. The oracle
// neither reproduces carry-save compression nor shares DUT rounding logic.
module tb_mygpu_matrix_accumulation #(parameter integer COMPACT = 1);
    localparam signed [31:0] MAX32 = 32'sh7fffffff;
    localparam signed [31:0] MIN32 = 32'sh80000000;
    reg clk = 0, resetn = 0, in_valid = 0;
    wire in_ready;
    reg out_ready = 1;
    reg hold_output = 0, patterned_stalls = 0;
    reg [31:0] in_tag = 0;
    reg signed [31:0] in_x = 0, in_y = 0, in_z = 0;
    reg signed [31:0] in_u = 0, in_v = 0;
    reg [31:0] in_color = 0, in_flags = 0;
    reg [511:0] in_mvp = 0;
    wire out_valid, out_error, out_saturated, out_uv_saturated;
    wire [31:0] out_tag, out_color, out_flags;
    wire signed [31:0] out_u, out_v;
    wire signed [31:0] out_clip_x, out_clip_y, out_clip_z, out_clip_w;
    wire signed [31:0] out_screen_z, out_inv_w, out_u_over_w, out_v_over_w;
    wire signed [15:0] out_screen_x, out_screen_y;
    wire [5:0] out_outcode;
    wire [511:0] output_payload = {out_tag, out_color, out_flags, out_u, out_v,
        out_clip_x, out_clip_y, out_clip_z, out_clip_w, out_screen_x,
        out_screen_y, out_screen_z, out_inv_w, out_u_over_w, out_v_over_w,
        out_outcode, out_error, out_saturated, out_uv_saturated};
    reg stalled_valid = 0;
    reg [511:0] stalled_payload = 0;
    integer cycles = 0, accepted = 0, received = 0, total_checked = 0;
    integer input_stalls = 0, output_stalls = 0, bubble_cycles = 0;
    integer resets_with_pending = 0, tag_counter = 0;
    reg [127:0] expected_clip [0:2047];
    reg expected_saturated [0:2047];
    reg [159:0] expected_metadata [0:2047];
    integer row, k, n, seed = 32'h28a91057;
    reg signed [127:0] accumulator, rounded;
    reg [127:0] next_expected;
    reg next_saturated;

    always #4 clk = ~clk;
    generate if (COMPACT) begin : compact
        mygpu_vertex_transform_compact_stream dut (
        .clk(clk), .resetn(resetn),
        .in_valid(in_valid), .in_ready(in_ready), .in_tag(in_tag),
        .in_x_q16_16(in_x), .in_y_q16_16(in_y), .in_z_q16_16(in_z),
        .in_u_q17_15(in_u), .in_v_q17_15(in_v),
        .in_color(in_color), .in_flags(in_flags), .in_mvp_q16_16(in_mvp),
        .in_viewport_x(32'sd0), .in_viewport_y(32'sd0),
        .in_viewport_width(32'sd100), .in_viewport_height(32'sd100),
        .in_depth_range_near_q16_16(32'sd0),
        .in_depth_range_far_q16_16(32'sd65536),
        .out_valid(out_valid), .out_ready(out_ready), .out_tag(out_tag),
        .out_color(out_color), .out_flags(out_flags),
        .out_source_u(out_u), .out_source_v(out_v),
        .out_screen_x(out_screen_x), .out_screen_y(out_screen_y),
        .out_screen_z(out_screen_z), .out_clip_outcode(out_outcode),
        .out_clip_x(out_clip_x), .out_clip_y(out_clip_y),
        .out_clip_z(out_clip_z), .out_clip_w(out_clip_w),
        .out_inv_w(out_inv_w), .out_u_over_w(out_u_over_w),
        .out_v_over_w(out_v_over_w), .out_error(out_error),
        .out_clip_coord_saturation_event(out_saturated),
        .out_uv_saturation_event(out_uv_saturated)
        );
    end else begin : legacy
        mygpu_vertex_transform_stream dut (
        .clk(clk), .resetn(resetn),
        .in_valid(in_valid), .in_ready(in_ready), .in_tag(in_tag),
        .in_x_q16_16(in_x), .in_y_q16_16(in_y), .in_z_q16_16(in_z),
        .in_u_q17_15(in_u), .in_v_q17_15(in_v),
        .in_color(in_color), .in_flags(in_flags), .in_mvp_q16_16(in_mvp),
        .in_viewport_x(32'sd0), .in_viewport_y(32'sd0),
        .in_viewport_width(32'sd100), .in_viewport_height(32'sd100),
        .in_depth_range_near_q16_16(32'sd0),
        .in_depth_range_far_q16_16(32'sd65536),
        .out_valid(out_valid), .out_ready(out_ready), .out_tag(out_tag),
        .out_color(out_color), .out_flags(out_flags),
        .out_source_u(out_u), .out_source_v(out_v),
        .out_screen_x(out_screen_x), .out_screen_y(out_screen_y),
        .out_screen_z(out_screen_z), .out_clip_outcode(out_outcode),
        .out_clip_x(out_clip_x), .out_clip_y(out_clip_y),
        .out_clip_z(out_clip_z), .out_clip_w(out_clip_w),
        .out_inv_w(out_inv_w), .out_u_over_w(out_u_over_w),
        .out_v_over_w(out_v_over_w), .out_error(out_error),
        .out_clip_coord_saturation_event(out_saturated),
        .out_uv_saturation_event(out_uv_saturated)
        );
    end endgenerate

    function signed [127:0] matrix_sum;
        input signed [31:0] x, y, z;
        input [127:0] coefficients;
        reg signed [127:0] wx, wy, wz, a, b, c, d;
        begin
            wx = x; wy = y; wz = z;
            a = $signed(coefficients[31:0]);
            b = $signed(coefficients[63:32]);
            c = $signed(coefficients[95:64]);
            d = $signed(coefficients[127:96]);
            matrix_sum = wx * a + wy * b + wz * c + d * 128'sd65536;
        end
    endfunction

    function signed [127:0] rounded_q16;
        input signed [127:0] value;
        reg signed [127:0] magnitude;
        begin
            magnitude = value < 0 ? -value : value;
            magnitude = (magnitude + 128'sd32768) / 128'sd65536;
            rounded_q16 = value < 0 ? -magnitude : magnitude;
        end
    endfunction

    function signed [31:0] saturate;
        input signed [127:0] value;
        begin
            if (value > 128'sd2147483647) saturate = MAX32;
            else if (value < -128'sd2147483648) saturate = MIN32;
            else saturate = value[31:0];
        end
    endfunction

    always @(negedge clk) begin
        if (!resetn) out_ready = 0;
        else out_ready = !hold_output &&
            (!patterned_stalls || (cycles % 29 >= 9));
    end

    always @(posedge clk) begin
        cycles = cycles + 1;
        if (cycles > 30000) $fatal(1, "FAIL matrix accumulation timeout");
        if (!resetn) begin
            accepted = 0;
            received = 0;
            stalled_valid = 0;
        end else begin
            if (stalled_valid && (!out_valid || output_payload !== stalled_payload))
                $fatal(1, "FAIL matrix output changed under backpressure");
            stalled_valid = out_valid && !out_ready;
            if (stalled_valid) begin
                stalled_payload = output_payload;
                output_stalls = output_stalls + 1;
            end
            if (in_valid && !in_ready) input_stalls = input_stalls + 1;
            if (!in_valid) bubble_cycles = bubble_cycles + 1;
            if (in_valid && in_ready) begin
                next_saturated = 0;
                for (row = 0; row < 4; row = row + 1) begin
                    accumulator = matrix_sum(in_x, in_y, in_z,
                        in_mvp[row * 128 +: 128]);
                    rounded = rounded_q16(accumulator);
                    next_expected[row * 32 +: 32] = saturate(rounded);
                    // Preserve each path's existing event definition: both
                    // detect pre-round overflow; compact also detects a
                    // boundary crossed only by rounding.
                    next_saturated = next_saturated ||
                        accumulator > 128'sd140737488355327 ||
                        accumulator < -128'sd140737488355328 ||
                        (COMPACT && (rounded > 128'sd2147483647 ||
                                     rounded < -128'sd2147483648));
                end
                expected_clip[accepted] = next_expected;
                expected_saturated[accepted] = next_saturated;
                expected_metadata[accepted] =
                    {in_tag, in_color, in_flags, in_u, in_v};
                accepted = accepted + 1;
            end
            if (out_valid && out_ready) begin
                if (received >= accepted)
                    $fatal(1, "FAIL output without pending input (including reset leakage)");
                if (out_tag == 0)
                    $display("matrix overflow witness: compact=%0d clip_x=%0d (0x%08h), expected INT32_MAX=%0d",
                        COMPACT, out_clip_x, out_clip_x, MAX32);
                if ({out_clip_w, out_clip_z, out_clip_y, out_clip_x} !==
                    expected_clip[received]) begin
                    $display("FAIL matrix compact=%0d tag=%0d clip actual=%032h expected=%032h",
                        COMPACT, out_tag,
                        {out_clip_w, out_clip_z, out_clip_y, out_clip_x},
                        expected_clip[received]);
                    $fatal(1, "FAIL matrix accumulation wide oracle");
                end
                if ({out_tag, out_color, out_flags, out_u, out_v} !==
                    expected_metadata[received])
                    $fatal(1, "FAIL matrix metadata/order compact=%0d tag=%0d", COMPACT, out_tag);
                if (out_saturated !== expected_saturated[received])
                    $fatal(1, "FAIL matrix saturation event compact=%0d tag=%0d actual=%b expected=%b",
                        COMPACT, out_tag, out_saturated, expected_saturated[received]);
                received = received + 1;
                total_checked = total_checked + 1;
            end
        end
    end

    task set_row;
        input integer index;
        input signed [31:0] a, b, c, d;
        begin in_mvp[index * 128 +: 128] = {d, c, b, a}; end
    endtask

    task send_current;
        input integer bubbles;
        begin
            @(negedge clk);
            in_tag = tag_counter;
            in_color = 32'h12340000 ^ tag_counter;
            in_flags = 32'h87650000 ^ tag_counter;
            in_u = tag_counter * 13;
            in_v = -tag_counter * 17;
            in_valid = 1;
            @(posedge clk);
            while (!in_ready) @(posedge clk);
            @(negedge clk);
            in_valid = 0;
            tag_counter = tag_counter + 1;
            repeat (bubbles) @(negedge clk);
        end
    endtask

    task drain;
        begin
            wait (received == accepted);
            repeat (8) @(negedge clk);
        end
    endtask

    task reset_pending;
        begin
            if (accepted <= received) $fatal(1, "FAIL reset coverage: no pending vertices");
            resets_with_pending = resets_with_pending + 1;
            @(negedge clk);
            resetn = 0;
            in_valid = 0;
            repeat (8) @(negedge clk);
            resetn = 1;
            repeat (5) @(negedge clk);
        end
    endtask

    task witness;
        begin
            in_x = 32'sh7fff0000; in_y = in_x; in_z = in_x;
            in_mvp = 0;
            set_row(0, in_x, in_x, in_x, 0);
            set_row(3, 0, 0, 0, 65536);
            send_current(0);
        end
    endtask

    initial begin
        repeat (8) @(negedge clk);
        resetn = 1;
        repeat (5) @(negedge clk);
        witness();
        drain();

        // Hold results until all default result reservations are occupied. The
        // driver must then keep its unaccepted vertex stable for many cycles.
        hold_output = 1;
        patterned_stalls = 1;
        fork
            begin
                repeat (500) @(negedge clk);
                hold_output = 0;
            end
            begin
                for (n = 0; n < 80; n = n + 1) begin
                    in_x = n[0] ? MAX32 : MIN32;
                    in_y = in_x; in_z = in_x;
                    set_row(0, MIN32, MIN32, MIN32, MIN32);
                    set_row(1, MAX32, MAX32, MAX32, MAX32);
                    set_row(2, MIN32, MAX32, 0, 65536);
                    set_row(3, MAX32, MIN32, 0, -65536);
                    send_current(n % 4);
                end
            end
        join

        // All sign combinations, with exact cancellation leaving translation.
        for (n = 0; n < 8; n = n + 1) begin
            in_x = n[0] ? -32'sh7fff0000 : 32'sh7fff0000;
            in_y = n[1] ? -32'sh7fff0000 : 32'sh7fff0000;
            in_z = n[2] ? -32'sh7fff0000 : 32'sh7fff0000;
            set_row(0, MIN32, MAX32, MIN32, MAX32);
            set_row(1, MAX32, MIN32, MAX32, MIN32);
            set_row(2, in_y, -in_x, 0, 32'sd123456789);
            set_row(3, 0, in_z, -in_y, -32'sd123456789);
            send_current(3);
        end

        // Positive and negative half-way cases and their adjacent raw units.
        // Translation gives nonzero integer parts; rows exercise both signs.
        in_x = 1; in_y = 0; in_z = 0;
        for (n = 32767; n <= 32769; n = n + 1) begin
            set_row(0, n, 0, 0, 3);
            set_row(1, -n, 0, 0, -3);
            set_row(2, n, 0, 0, 0);
            set_row(3, -n, 0, 0, 0);
            send_current(2);
            set_row(0, n, 0, 0, MAX32);
            set_row(1, -n, 0, 0, MIN32);
            set_row(2, -n, 0, 0, MAX32);
            set_row(3, n, 0, 0, MIN32);
            send_current(0);
        end

        // Carry propagation around limb boundaries, cancellation to zero and
        // translation-only endpoints, without saturation masking errors.
        in_x = MAX32; in_y = MAX32; in_z = 65535;
        set_row(0, MIN32, 32'sh7fffffff, 32769, 65535);
        set_row(1, 65535, -65535, 1, -65536);
        set_row(2, 65536, -65536, 0, 0);
        set_row(3, 0, 0, 0, MAX32);
        send_current(1);
        in_x = MIN32; in_y = MAX32; in_z = 1;
        set_row(0, 65536, 65536, 65535, 1);
        set_row(1, 0, 0, 0, MIN32);
        set_row(2, MAX32, MAX32, MAX32, 0);
        set_row(3, MIN32, MIN32, MIN32, 65536);
        send_current(4);
        in_x = MIN32; in_y = MIN32; in_z = MIN32;
        set_row(0, MIN32, MAX32, 1, 0);
        set_row(1, MIN32, MAX32, 1, 1);
        set_row(2, MAX32, 1, MIN32, -1);
        set_row(3, 1, MIN32, MAX32, 65536);
        send_current(2);

        // Deterministic full-range vectors plus small values exercise both
        // overflow directions and useful unsaturated arithmetic.
        for (n = 0; n < 192; n = n + 1) begin
            in_x = $random(seed); in_y = $random(seed); in_z = $random(seed);
            if (n[0]) begin
                in_x = in_x >>> 17; in_y = in_y >>> 17; in_z = in_z >>> 17;
            end
            for (k = 0; k < 16; k = k + 1)
                in_mvp[k * 32 +: 32] = $random(seed);
            send_current(n % 5);
        end
        drain();

        // Reset with work in multiplication/accumulation, later normalization,
        // and with a held output plus newer vertices still in flight.
        hold_output = 1;
        witness();
        reset_pending();
        hold_output = 0;
        witness(); drain();
        hold_output = 1;
        witness();
        repeat (25) @(negedge clk);
        reset_pending();
        hold_output = 0;
        witness(); drain();
        hold_output = 1;
        witness();
        wait (out_valid);
        witness(); witness();
        reset_pending();
        hold_output = 0;
        for (n = 0; n < 24; n = n + 1) witness();
        drain();
        if (input_stalls < 100 || output_stalls < 100 || bubble_cycles < 10 ||
            resets_with_pending != 3)
            $fatal(1, "FAIL matrix coverage compact=%0d input_stalls=%0d output_stalls=%0d bubbles=%0d resets=%0d",
                COMPACT, input_stalls, output_stalls, bubble_cycles, resets_with_pending);
        $display("PASS matrix accumulation wide reference, stalls and reset compact=%0d checked=%0d input_stalls=%0d output_stalls=%0d resets=%0d",
            COMPACT, total_checked, input_stalls, output_stalls, resets_with_pending);
        $finish;
    end
endmodule

module tb_mygpu_matrix_accumulation_legacy;
    tb_mygpu_matrix_accumulation #(.COMPACT(0)) test();
endmodule
