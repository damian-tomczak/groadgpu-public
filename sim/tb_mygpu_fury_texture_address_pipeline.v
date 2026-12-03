`timescale 1ns / 1ps

module tb_mygpu_fury_texture_address_pipeline;
    localparam integer MAX_TOKENS = 8192;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg flush = 1'b0;
    reg in_valid = 1'b0;
    wire in_ready;
    reg [1:0] in_slot;
    reg [1:0] in_pixel;
    reg in_last;
    reg [31:0] in_base_addr;
    reg [17:0] in_mip_tile_offset;
    reg in_indexed;
    reg [3:0] in_width_log2;
    reg [3:0] in_height_log2;
    reg [3:0] in_level;
    reg [1:0] in_wrap_s;
    reg [1:0] in_wrap_t;
    reg in_linear;
    reg signed [31:0] in_u;
    reg signed [31:0] in_v;

    wire out_valid;
    reg out_ready = 1'b0;
    wire [1:0] out_slot;
    wire [1:0] out_pixel;
    wire out_last;
    wire out_linear;
    wire [7:0] out_frac_x;
    wire [7:0] out_frac_y;
    wire [127:0] out_addr;

    reg [1:0] expected_slot [0:MAX_TOKENS-1];
    reg [1:0] expected_pixel [0:MAX_TOKENS-1];
    reg expected_last [0:MAX_TOKENS-1];
    reg expected_linear [0:MAX_TOKENS-1];
    reg [7:0] expected_frac_x [0:MAX_TOKENS-1];
    reg [7:0] expected_frac_y [0:MAX_TOKENS-1];
    reg [31:0] expected_addr [0:MAX_TOKENS*4-1];

    integer received = 0;
    integer issued = 0;
    integer discarded = 0;
    integer cycle_count = 0;
    integer base_log2;
    integer level_value;
    integer format_value;
    integer wrap_value;
    integer filter_value;
    integer coordinate_case;
    integer width;
    integer height;
    integer sample_u;
    integer sample_v;
    reg automated_stalls = 1'b0;
    reg was_blocked = 1'b0;
    integer tap;
    integer wait_cycles;
    reg [1:0] held_slot;
    reg [1:0] held_pixel;
    reg held_last;
    reg held_linear;
    reg [7:0] held_frac_x;
    reg [7:0] held_frac_y;
    reg [127:0] held_addr;

    always #5 clk = ~clk;

    mygpu_fury_texture_address_pipeline dut (
        .clk(clk), .resetn(resetn), .flush(flush),
        .in_valid(in_valid), .in_ready(in_ready),
        .in_slot(in_slot), .in_pixel(in_pixel), .in_last(in_last),
        .in_base_addr(in_base_addr),
        .in_mip_tile_offset(in_mip_tile_offset),
        .in_indexed(in_indexed), .in_width_log2(in_width_log2),
        .in_height_log2(in_height_log2), .in_level(in_level),
        .in_wrap_s(in_wrap_s), .in_wrap_t(in_wrap_t),
        .in_linear(in_linear), .in_u(in_u), .in_v(in_v),
        .out_valid(out_valid), .out_ready(out_ready),
        .out_slot(out_slot), .out_pixel(out_pixel), .out_last(out_last),
        .out_linear(out_linear), .out_frac_x(out_frac_x),
        .out_frac_y(out_frac_y), .out_addr(out_addr)
    );

    // Independent arithmetic oracle: evaluate normalized coordinates using
    // integer multiplication, mathematical floor, and modulo/clamp per tap.
    // Do not reproduce the DUT's bit slicing or half-texel borrow mechanism.
    function signed [63:0] floor_divide;
        input signed [63:0] numerator;
        input signed [63:0] denominator;
        begin
            floor_divide = numerator / denominator;
            if (numerator % denominator < 0)
                floor_divide = floor_divide - 1;
        end
    endfunction

    function integer mip_dimension;
        input integer base_log2;
        input integer level;
        begin
            mip_dimension = base_log2 > level ?
                (2 ** (base_log2 - level)) : 1;
        end
    endfunction

    function signed [63:0] scaled_coordinate;
        input signed [31:0] coordinate;
        input [1:0] wrap_mode;
        input integer dimension;
        input linear;
        reg signed [63:0] value;
        begin
            value = coordinate;
            // Clamp normalized inputs as the interface already specifies.
            // Fractions outside the edge are immaterial to the color, since
            // both independently clamped neighboring taps select that edge.
            if (wrap_mode != 0) begin
                if (value < 0) value = 0;
                if (value > 32767) value = 32767;
            end
            scaled_coordinate = value * dimension;
            if (linear)
                scaled_coordinate = scaled_coordinate - 16384;
        end
    endfunction

    function [7:0] reference_fraction;
        input signed [31:0] coordinate;
        input [1:0] wrap_mode;
        input [3:0] base_log2;
        input [3:0] level;
        input linear;
        reg signed [63:0] scaled;
        reg signed [63:0] whole;
        begin
            scaled = scaled_coordinate(coordinate, wrap_mode,
                mip_dimension(base_log2, level), linear);
            whole = floor_divide(scaled, 32768);
            reference_fraction = (scaled - whole * 32768) / 128;
        end
    endfunction

    function integer reference_texel;
        input signed [31:0] coordinate;
        input [1:0] wrap_mode;
        input integer dimension;
        input linear;
        input neighbor;
        reg signed [63:0] texel;
        begin
            texel = floor_divide(scaled_coordinate(coordinate, wrap_mode,
                dimension, linear), 32768) + neighbor;
            if (wrap_mode == 0) begin
                texel = texel % dimension;
                if (texel < 0) texel = texel + dimension;
            end else begin
                if (texel < 0) texel = 0;
                if (texel >= dimension) texel = dimension - 1;
            end
            reference_texel = texel;
        end
    endfunction

    function [31:0] reference_address;
        input [31:0] base_addr;
        input [17:0] mip_tile_offset;
        input indexed;
        input [3:0] width_log2;
        input [3:0] height_log2;
        input [3:0] level;
        input [1:0] wrap_s;
        input [1:0] wrap_t;
        input linear;
        input signed [31:0] coordinate_u;
        input signed [31:0] coordinate_v;
        input [1:0] tap_value;
        integer width;
        integer height;
        integer selected_x;
        integer selected_y;
        integer tiles_per_row;
        integer bytes_per_texel;
        integer texel_index;
        begin
            width = mip_dimension(width_log2, level);
            height = mip_dimension(height_log2, level);
            selected_x = reference_texel(coordinate_u, wrap_s, width,
                linear, tap_value[0]);
            selected_y = reference_texel(coordinate_v, wrap_t, height,
                linear, tap_value[1]);
            tiles_per_row = (width + 3) / 4;
            bytes_per_texel = indexed ? 1 : 4;
            texel_index = ((selected_y / 4) * tiles_per_row +
                selected_x / 4) * 16 + (selected_y % 4) * 4 +
                selected_x % 4;
            reference_address = base_addr +
                (mip_tile_offset * 16 + texel_index) * bytes_per_texel;
        end
    endfunction

    task issue_token;
        input integer token_index;
        input [1:0] slot;
        input [1:0] pixel;
        input last;
        input [31:0] base_addr;
        input [17:0] mip_offset;
        input indexed;
        input [3:0] width_log2;
        input [3:0] height_log2;
        input [3:0] level;
        input [1:0] wrap_s;
        input [1:0] wrap_t;
        input linear;
        input signed [31:0] u;
        input signed [31:0] v;
        begin
            expected_slot[token_index] = slot;
            expected_pixel[token_index] = pixel;
            expected_last[token_index] = last;
            expected_linear[token_index] = linear;
            expected_frac_x[token_index] = reference_fraction(
                u, wrap_s, width_log2, level, linear);
            expected_frac_y[token_index] = reference_fraction(
                v, wrap_t, height_log2, level, linear);
            for (tap = 0; tap < 4; tap = tap + 1)
                expected_addr[token_index*4 + tap] = reference_address(
                    base_addr, mip_offset, indexed, width_log2,
                    height_log2, level, wrap_s, wrap_t, linear, u, v, tap[1:0]);

            if (token_index >= MAX_TOKENS) begin
                $display("FAIL Fury address test queue overflow");
                $finish;
            end
            issued = token_index + 1;
            @(negedge clk);
            in_valid = 1'b1;
            in_slot = slot;
            in_pixel = pixel;
            in_last = last;
            in_base_addr = base_addr;
            in_mip_tile_offset = mip_offset;
            in_indexed = indexed;
            in_width_log2 = width_log2;
            in_height_log2 = height_log2;
            in_level = level;
            in_wrap_s = wrap_s;
            in_wrap_t = wrap_t;
            in_linear = linear;
            in_u = u;
            in_v = v;
            @(posedge clk);
            while (!in_ready) @(posedge clk);
            @(negedge clk);
            in_valid = 1'b0;
        end
    endtask

    // Vary downstream readiness while requests continue entering the pipe.
    always @(negedge clk) begin
        cycle_count = cycle_count + 1;
        if (automated_stalls)
            out_ready = (cycle_count % 11 >= 4) &&
                        (cycle_count % 37 < 28);
    end

    always @(posedge clk) begin
        if (!resetn || flush) begin
            was_blocked = 1'b0;
        end else begin
            if (was_blocked && (!out_valid || out_slot !== held_slot ||
                out_pixel !== held_pixel || out_last !== held_last ||
                out_linear !== held_linear || out_frac_x !== held_frac_x ||
                out_frac_y !== held_frac_y || out_addr !== held_addr)) begin
                $display("FAIL Fury address token changed under backpressure");
                $finish;
            end
            was_blocked = out_valid && !out_ready;
            held_slot = out_slot;
            held_pixel = out_pixel;
            held_last = out_last;
            held_linear = out_linear;
            held_frac_x = out_frac_x;
            held_frac_y = out_frac_y;
            held_addr = out_addr;
        end
        if (resetn && !flush && out_valid && out_ready) begin
            if (received >= issued) begin
                $display("FAIL Fury address unexpected token after drain/flush");
                $finish;
            end
            if (out_slot !== expected_slot[received] ||
                out_pixel !== expected_pixel[received] ||
                out_last !== expected_last[received] ||
                out_linear !== expected_linear[received] ||
                out_frac_x !== expected_frac_x[received] ||
                out_frac_y !== expected_frac_y[received]) begin
                $display("FAIL Fury address metadata token=%0d slot=%0d/%0d pixel=%0d/%0d last=%0d/%0d linear=%0d/%0d frac=%h,%h/%h,%h",
                    received, out_slot, expected_slot[received],
                    out_pixel, expected_pixel[received],
                    out_last, expected_last[received],
                    out_linear, expected_linear[received],
                    out_frac_x, out_frac_y,
                    expected_frac_x[received], expected_frac_y[received]);
                $finish;
            end
            for (tap = 0; tap < 4; tap = tap + 1) begin
                if (out_addr[tap*32 +: 32] !==
                    expected_addr[received*4 + tap]) begin
                    $display("FAIL Fury address token=%0d tap=%0d got=%h expected=%h",
                        received, tap, out_addr[tap*32 +: 32],
                        expected_addr[received*4 + tap]);
                    $finish;
                end
            end
            received = received + 1;
        end
    end

    task drain;
        begin
            wait_cycles = 0;
            while (received != issued && wait_cycles < 200) begin
                @(negedge clk);
                wait_cycles = wait_cycles + 1;
            end
            if (received != issued) begin
                $display("FAIL Fury address drain received=%0d issued=%0d",
                    received, issued);
                $finish;
            end
        end
    endtask

    task discard_pending;
        begin
            @(negedge clk);
            flush = 1'b1;
            discarded = discarded + issued - received;
            received = issued;
            @(negedge clk);
            flush = 1'b0;
            out_ready = 1'b1;
            repeat (24) @(negedge clk);
        end
    endtask

    initial begin
        #1000000;
        $display("FAIL Fury address global timeout received=%0d issued=%0d",
            received, issued);
        $finish;
    end

    initial begin
        repeat (4) @(negedge clk);
        resetn = 1'b1;

        // A center must have zero weights, whereas the repeat seam needs
        // both the last and first texel. These literal oracle checks prevent
        // the old uncentered reference from making a broken DUT pass again.
        if (reference_fraction(4096, 0, 2, 0, 1) != 0 ||
            reference_texel(4096, 0, 4, 1, 0) != 0 ||
            reference_fraction(0, 0, 2, 0, 1) != 128 ||
            reference_texel(0, 0, 4, 1, 0) != 3 ||
            reference_texel(0, 0, 4, 1, 1) != 0 ||
            reference_texel(0, 1, 4, 1, 0) != 0 ||
            reference_texel(0, 1, 4, 1, 1) != 0) begin
            $display("FAIL Fury address independent oracle sanity checks");
            $finish;
        end

        // Fill a blocked pipeline with distinct tokens and both formats.
        issue_token(issued, 0, 0, 0, 32'h1000_fff0, 45,
            0, 2, 2, 0, 0, 0, 1, 4096, 4096);
        issue_token(issued, 0, 1, 0, 32'h2000_0000, 5,
            1, 2, 2, 0, 0, 0, 1, 0, 0);
        issue_token(issued, 0, 2, 0, 32'h3000_0000, 9,
            0, 5, 4, 1, 1, 1, 1, 0, -1);
        issue_token(issued, 0, 3, 1, 32'h4000_0000, 12,
            1, 4, 4, 2, 1, 0, 1, 32768, -32769);
        issue_token(issued, 1, 0, 0, 32'h5000_0000, 13,
            0, 0, 0, 0, 0, 0, 1, -1, 32768);
        issue_token(issued, 1, 1, 0, 32'h6000_0000, 14,
            1, 11, 11, 0, 1, 1, 0, 32767, -100);
        issue_token(issued, 1, 2, 1, 32'h7000_0000, 15,
            0, 11, 11, 0, 0, 1, 1, 8, 32760);
        repeat (24) @(negedge clk);
        if (!out_valid) begin
            $display("FAIL Fury address pipeline produced no blocked token");
            $finish;
        end
        out_ready = 1'b1;
        drain();

        // Every supported POT dimension, mip levels down to and beyond 1x1,
        // both formats, every S/T repeat/clamp pairing and both filters.
        // Nearest checks all output fields, even the three unused tap slots.
        automated_stalls = 1'b1;
        for (base_log2 = 0; base_log2 <= 11; base_log2 = base_log2 + 1)
            for (level_value = 0; level_value <= base_log2 + 2;
                 level_value = level_value + 1)
                for (format_value = 0; format_value < 2;
                     format_value = format_value + 1)
                    for (wrap_value = 0; wrap_value < 4;
                         wrap_value = wrap_value + 1)
                        for (filter_value = 0; filter_value < 2;
                             filter_value = filter_value + 1)
                            for (coordinate_case = 0; coordinate_case < 4;
                                 coordinate_case = coordinate_case + 1) begin
                                width = mip_dimension(base_log2, level_value);
                                height = mip_dimension(11 - base_log2,
                                    level_value);
                                case (coordinate_case)
                                    0: begin sample_u = 0; sample_v = 32768; end
                                    1: begin
                                        sample_u = 16384 / width;
                                        sample_v = 32768 - 16384 / height;
                                    end
                                    2: begin sample_u = 32767; sample_v = -1; end
                                    3: begin
                                        sample_u = -40404;
                                        sample_v = 74651;
                                    end
                                endcase
                                issue_token(issued, issued % 4,
                                    (issued / 4) % 4, issued % 3 == 0,
                                    32'h1234_fff0 + issued * 128,
                                    (issued * 7919) % 262144, format_value,
                                    base_log2, 11 - base_log2, level_value,
                                    wrap_value % 2, wrap_value / 2,
                                    filter_value, sample_u, sample_v);
                            end
        // A one-Q15-unit change across a texel center must borrow the base
        // tap only below that center; test positive and negative repeats.
        for (coordinate_case = 0; coordinate_case < 9;
             coordinate_case = coordinate_case + 1) begin
            sample_u = (coordinate_case / 3) * 8192 - 4096 +
                (coordinate_case % 3) - 1;
            issue_token(issued, 1, coordinate_case % 4, 1,
                32'h0000_fff0, 17, coordinate_case % 2,
                2, 2, 0, 0, 0, 1, sample_u, -sample_u);
        end
        // Signed extremes catch accidental 32-bit overflow in the reference
        // and exercise repeat's exact Q15 periodicity over the input range.
        issue_token(issued, 2, 0, 0, 32'hffff_fff0, 262143,
            0, 11, 11, 0, 0, 0, 1, 32'sh8000_0000, 32'sh7fff_ffff);
        issue_token(issued, 2, 1, 1, 32'h0000_fff0, 262143,
            1, 11, 11, 0, 1, 1, 0, 32'sh8000_0000, 32'sh7fff_ffff);
        drain();
        automated_stalls = 1'b0;
        @(negedge clk);
        out_ready = 1'b0;

        // Flush a blocked output and queued upstream tokens. The scoreboard
        // rejects any discarded token escaping after the flush.
        for (coordinate_case = 0; coordinate_case < 7;
             coordinate_case = coordinate_case + 1)
            issue_token(issued, 3, coordinate_case % 4, 1,
                32'hdead_0000, 0, 0, 2, 2, 0, 0, 0, 1, 0, 0);
        repeat (24) @(negedge clk);
        if (!out_valid) begin
            $display("FAIL Fury address flush scenario did not fill output");
            $finish;
        end
        discard_pending();
        // Flush immediately after accepting a token, before it reaches the
        // output, and then prove the pipe can produce a fresh request.
        issue_token(issued, 3, 3, 1, 32'hdead_1000, 0,
            0, 2, 2, 0, 0, 0, 1, 4096, 4096);
        discard_pending();
        issue_token(issued, 0, 0, 1, 32'hbeef_fff0, 128,
            1, 2, 2, 0, 0, 1, 1, -4096, 32768);
        drain();
        repeat (24) @(negedge clk);
        $display("PASS Fury pipelined per-pixel texture address generation: %0d tokens, %0d discarded by flush",
            issued - discarded, discarded);
        $finish;
    end
endmodule
