`timescale 1ns / 1ps

module tb_mygpu_fury_texture_overlap #(
    parameter integer REQUIRE_OVERLAP = 1
);
    reg clk = 1'b0;
    always #4 clk = ~clk;
    reg resetn = 1'b0;
    reg flush = 1'b0;
    reg descriptor_update = 1'b0;
    reg [2:0] min_filter = 3'd0;
    reg req_valid = 1'b0;
    wire req_ready;
    reg [3:0] req_mask = 4'hf;
    reg signed [31:0] req_u [0:3];
    reg signed [31:0] req_v [0:3];
    wire rsp_valid;
    wire rsp_error;
    wire [31:0] rsp_texel [0:3];
    wire mem_read_req;
    wire [31:0] mem_read_addr;
    reg mem_read_grant = 1'b0;
    reg [127:0] mem_read_rdata = 128'd0;
    reg [1:0] mem_read_rresp = 2'b00;
    reg mem_read_rvalid = 1'b0;
    wire mem_read_rready;
    reg memory_pending = 1'b0;
    reg [31:0] memory_address;
    reg memory_error = 1'b0;
    reg memory_hold = 1'b0;
    integer memory_delay = 0;
    integer cycle = 0;
    integer memory_reads = 0;
    integer response_count = 0;
    integer expected_write = 0;
    integer expected_read = 0;
    integer checked_responses = 0;
    integer overlap_cycles = 0;
    integer miss_filter_overlap_cycles = 0;
    integer error_filter_overlap_cycles = 0;
    reg previous_commit_valid = 1'b0;
    reg [1:0] previous_commit_slot = 2'd0;
    wire filter_h_active;
    integer measured_start;
    integer warm_cycles;
    integer nearest_cycles;
    integer warm_reads;
    integer id;
    integer pixel;
    reg [31:0] expected_texel [0:1023][0:3];
    reg expected_error [0:1023];
    reg scoreboard_enabled = 1'b1;

    mygpu_fury_texture_unit #(.CACHE_INDEX_WIDTH(3)) dut (
        .clk(clk), .resetn(resetn), .flush(flush),
        .descriptor_update(descriptor_update),
        .texture_base_addr(32'h1000), .texture_indexed(1'b0),
        .texture_palette_base_addr(32'h8000), .texture_palette_key(15'd0),
        .texture_width(32'd4), .texture_height(32'd4),
        .texture_stride_bytes(32'd16), .texture_mip_level_count(8'd1),
        .texture_min_filter(min_filter), .texture_mag_filter_linear(1'b1),
        .texture_wrap_s(2'd1), .texture_wrap_t(2'd1),
        .req_valid(req_valid), .req_ready(req_ready), .req_mask(req_mask),
        .req_fast_nearest(1'b0),
        .req_u0(req_u[0]), .req_v0(req_v[0]),
        .req_u1(req_u[1]), .req_v1(req_v[1]),
        .req_u2(req_u[2]), .req_v2(req_v[2]),
        .req_u3(req_u[3]), .req_v3(req_v[3]),
        .rsp_valid(rsp_valid), .rsp_error(rsp_error),
        .rsp_texel0(rsp_texel[0]), .rsp_texel1(rsp_texel[1]),
        .rsp_texel2(rsp_texel[2]), .rsp_texel3(rsp_texel[3]),
        .rsp_debug(), .mem_read_req(mem_read_req),
        .mem_read_addr(mem_read_addr), .mem_read_grant(mem_read_grant),
        .mem_read_rdata(mem_read_rdata), .mem_read_rresp(mem_read_rresp),
        .mem_read_rvalid(mem_read_rvalid), .mem_read_rready(mem_read_rready),
        .debug_hits(), .debug_misses(), .debug_fills(), .debug_flushes(),
        .debug_mshr_allocations(), .debug_mshr_coalesces(),
        .debug_hit_under_miss_cycles(), .debug_mshr_max_occupancy()
    );

    // Different signs of channel deltas expose swapped taps and fractions.
    function automatic [31:0] texel(input integer x, input integer y);
        reg [7:0] red, green, blue, alpha;
        begin
            red = 9 + 51*x + 13*y;
            green = 245 - 37*x - 19*y;
            blue = 17 + 21*x + 47*y;
            alpha = 251 - 17*x - 29*y;
            texel = {alpha, red, green, blue};
        end
    endfunction

    function automatic [127:0] memory_beat(input [31:0] address);
        integer word_index;
        integer lane;
        begin
            for (lane = 0; lane < 4; lane = lane + 1) begin
                word_index = ((address - 32'h1000) >> 2) + lane;
                memory_beat[lane*32 +: 32] =
                    texel(word_index % 4, (word_index / 4) % 4);
            end
        end
    endfunction

    function automatic [31:0] lerp(input [31:0] a, input [31:0] b,
                                  input integer fraction);
        integer channel;
        integer value;
        begin
            for (channel = 0; channel < 4; channel = channel + 1) begin
                value = a[channel*8 +: 8] * (256-fraction) +
                        b[channel*8 +: 8] * fraction + 128;
                lerp[channel*8 +: 8] = value >> 8;
            end
        end
    endfunction

    function automatic [31:0] reference_texel(input integer u,
                                             input integer v,
                                             input integer linear_filter);
        integer x, y, x1, y1, fx, fy;
        begin
            if (linear_filter != 0) begin
                x = (u - 4096) / 8192;
                y = (v - 4096) / 8192;
                fx = ((u - 4096) % 8192) / 32;
                fy = ((v - 4096) % 8192) / 32;
                x1 = x == 3 ? 3 : x + 1;
                y1 = y == 3 ? 3 : y + 1;
                reference_texel = lerp(
                    lerp(texel(x,y), texel(x1,y), fx),
                    lerp(texel(x,y1), texel(x1,y1), fx), fy);
            end else begin
                x = u / 8192;
                y = v / 8192;
                reference_texel = texel(x,y);
            end
        end
    endfunction

    always @(posedge clk) begin
        cycle <= cycle + 1;
        mem_read_grant <= 1'b0;
        if (!resetn || flush) begin
            memory_pending <= 1'b0;
            mem_read_rvalid <= 1'b0;
        end else begin
            if (mem_read_rvalid && mem_read_rready)
                mem_read_rvalid <= 1'b0;
            if (!memory_pending && !mem_read_rvalid && mem_read_req &&
                cycle % 3 != 0 && !memory_hold) begin
                memory_pending <= 1'b1;
                memory_address <= mem_read_addr;
                memory_delay <= memory_error ? 0 : 3 + (cycle % 5);
                mem_read_grant <= 1'b1;
                memory_reads <= memory_reads + 1;
            end
            if (memory_pending && !memory_hold) begin
                if (memory_delay != 0)
                    memory_delay <= memory_delay - 1;
                else begin
                    memory_pending <= 1'b0;
                    mem_read_rvalid <= 1'b1;
                    mem_read_rdata <= memory_beat(memory_address);
                    mem_read_rresp <= memory_error ? 2'b10 : 2'b00;
                end
            end
        end
        if (cycle > 150000) begin
            $display("FAIL Fury overlap timeout expected=%0d/%0d backend=%0d",
                     expected_read, expected_write, dut.backend_state);
            $finish;
        end
    end

    always @(posedge clk) begin
        if (!resetn || flush) begin
            previous_commit_valid <= 1'b0;
        end else begin
            if (previous_commit_valid && dut.backend_pixel_complete &&
                previous_commit_slot == dut.backend_commit_slot) begin
                $display("FAIL Fury overlap consecutive commits reuse pending done mask");
                $finish;
            end
            previous_commit_valid <= dut.backend_pixel_complete;
            previous_commit_slot <= dut.backend_commit_slot;
        end
        #1;
        if (resetn && !flush && rsp_valid) begin
            response_count = response_count + 1;
            if (scoreboard_enabled) begin
                if (expected_read == expected_write ||
                    rsp_error !== expected_error[expected_read]) begin
                    $display("FAIL Fury overlap response order/error index=%0d/%0d error=%b expected=%b",
                             expected_read, expected_write, rsp_error,
                             expected_error[expected_read]);
                    $finish;
                end
                if (!expected_error[expected_read]) begin
                    for (integer lane = 0; lane < 4; lane = lane + 1)
                        if (rsp_texel[lane] !== expected_texel[expected_read][lane]) begin
                            $display("FAIL Fury overlap data index=%0d lane=%0d got=%08x expected=%08x",
                                     expected_read, lane, rsp_texel[lane],
                                     expected_texel[expected_read][lane]);
                            $finish;
                        end
                end
                expected_read = expected_read + 1;
                checked_responses = checked_responses + 1;
            end
        end
    end

    generate if (REQUIRE_OVERLAP != 0) begin : check_overlap
        reg [127:0] pixel_addresses;
        integer tap_count;
        integer next_tap;
        always @(posedge clk) begin
            if (!resetn || flush) begin
                tap_count <= 0;
                next_tap <= 0;
            end else if (dut.address_execute_valid && !dut.address_execute_error) begin
                pixel_addresses <= dut.address_execute_values;
                tap_count <= dut.address_execute_linear ? 4 : 1;
                next_tap <= 0;
            end else if (dut.backend_state == dut.BACKEND_WAIT_MISS &&
                         dut.memory_miss_done_q) begin
                next_tap <= 0;
            end else if (dut.l1_store.lookup_valid && dut.l1_store.ready) begin
                if (next_tap >= tap_count ||
                    dut.l1_store.lookup_token !== next_tap[1:0] ||
                    dut.l1_store.lookup_addr !== pixel_addresses[32*next_tap +: 32])
                    $fatal(1, "L1 issue mismatch at tap %0d of %0d, token=%0d addr=%h want=%h",
                           next_tap, tap_count, dut.l1_store.lookup_token,
                           dut.l1_store.lookup_addr, pixel_addresses[32*next_tap +: 32]);
                next_tap <= next_tap + 1;
            end
        end

        assign filter_h_active = dut.filter_state == dut.FILTER_H_ISSUE ||
                                 dut.filter_state == dut.FILTER_H_WAIT;
        always @(posedge clk) begin
            if (resetn && !flush && dut.filter_state != dut.FILTER_IDLE) begin
                if (dut.backend_state == dut.BACKEND_LOOKUP)
                    overlap_cycles <= overlap_cycles + 1;
                if (dut.miss_seen)
                    miss_filter_overlap_cycles <= miss_filter_overlap_cycles + 1;
                if (mem_read_rvalid && mem_read_rready && mem_read_rresp != 0)
                    error_filter_overlap_cycles <= error_filter_overlap_cycles + 1;
            end
        end
    end else begin : baseline_filter_state
        assign filter_h_active = dut.backend_state == dut.BACKEND_FILTER_H_ISSUE ||
                                 dut.backend_state == dut.BACKEND_FILTER_H_WAIT;
    end endgenerate

    task automatic send_quad(input integer identity, input [3:0] mask,
                             input integer linear_filter,
                             input integer expect_error);
        integer lane;
        integer u, v;
        begin
            @(negedge clk);
            for (lane = 0; lane < 4; lane = lane + 1) begin
                if (linear_filter != 0) begin
                    u = 4096 + (identity % 3)*8192 +
                        ((identity*53) % 232 + lane*8)*32;
                    v = 4096 + ((identity/3) % 3)*8192 +
                        ((identity*79) % 244 + lane*4)*32;
                end else begin
                    u = 4096 + (lane % 2)*24576;
                    v = 4096 + (lane / 2)*24576;
                end
                req_u[lane] = u;
                req_v[lane] = v;
                expected_texel[expected_write][lane] = mask[lane] ?
                    reference_texel(u, v, linear_filter) : 32'd0;
            end
            expected_error[expected_write] = expect_error != 0;
            req_mask = mask;
            req_valid = 1'b1;
            @(posedge clk);
            while (!req_ready) @(posedge clk);
            expected_write = expected_write + 1;
            @(negedge clk);
            req_valid = 1'b0;
        end
    endtask

    task automatic drain;
        begin
            while (expected_read != expected_write) @(negedge clk);
            repeat (20) @(negedge clk);
        end
    endtask

    task automatic invalidate(input integer use_reset);
        begin
            @(negedge clk);
            scoreboard_enabled = 1'b0;
            req_valid = 1'b0;
            if (use_reset != 0) resetn = 1'b0;
            else flush = 1'b1;
            repeat (use_reset != 0 ? 4 : 1) @(negedge clk);
            resetn = 1'b1;
            flush = 1'b0;
            expected_read = expected_write;
            scoreboard_enabled = 1'b1;
            descriptor_update = 1'b1;
            @(negedge clk);
            descriptor_update = 1'b0;
            while (!req_ready) @(negedge clk);
        end
    endtask

    task automatic cancel_during_filter(input integer use_reset,
                                        input integer filter_offset);
        integer responses_before;
        begin
            send_quad(17, 4'hf, 1, 0);
            // The cache-hot first pixel reaches filtering after its lookup.
            while (!filter_h_active) @(negedge clk);
            repeat (filter_offset) @(negedge clk);
            invalidate(use_reset);
            responses_before = response_count;
            repeat (80) @(negedge clk);
            if (response_count != responses_before) begin
                $display("FAIL Fury overlap stale response after flush/reset");
                $finish;
            end
            send_quad(filter_offset + 3, 4'hb, 1, 0);
            drain();
        end
    endtask

    task automatic cancel_after_lookup(input integer tap, input integer use_reset);
        begin
            send_quad(7, 4'hf, 1, 0);
            do @(posedge clk); while (!(dut.l1_store.lookup_valid &&
                dut.l1_store.ready && dut.l1_store.lookup_token == tap));
            invalidate(use_reset);
            send_quad(16 + tap, 4'hb, 1, 0);
            drain();
        end
    endtask

    task automatic cancel_held_miss(input integer use_reset);
        begin
            invalidate(0);
            memory_hold = 1'b1;
            send_quad(4, 4'hf, 1, 0);
            do @(posedge clk); while (!mem_read_req);
            repeat (8) @(posedge clk);
            invalidate(use_reset);
            memory_hold = 1'b0;
            send_quad(18, 4'hd, 1, 0);
            drain();
        end
    endtask

    task automatic error_after_older_filter;
        integer lane;
        begin
            min_filter = 3'd1;
            invalidate(0);
            send_quad(0, 4'hf, 1, 0);
            drain();
            @(negedge clk);
            memory_error = 1'b1;
            for (lane = 0; lane < 4; lane = lane + 1) begin
                req_u[lane] = 8192;
                // Pixel 0 hits resident rows 0/1. Pixel 1 subsequently
                // misses rows 2/3 while the older sample may be filtering.
                req_v[lane] = lane == 0 ? 8192 : 24576;
            end
            expected_error[expected_write] = 1'b1;
            req_mask = 4'hf;
            req_valid = 1'b1;
            @(posedge clk);
            while (!req_ready) @(posedge clk);
            expected_write = expected_write + 1;
            @(negedge clk);
            req_valid = 1'b0;
            drain();
            memory_error = 1'b0;
            min_filter = 3'd0;
            invalidate(0);
            send_quad(8, 4'hf, 1, 0);
            drain();
        end
    endtask

    initial begin
        for (pixel = 0; pixel < 4; pixel = pixel + 1) begin
            req_u[pixel] = 0;
            req_v[pixel] = 0;
        end
        invalidate(1);
        memory_hold = 1'b1;
        send_quad(0, 4'hf, 1, 0);
        repeat (40) @(negedge clk);
        if (response_count != 0) begin
            $display("FAIL Fury overlap completed a miss while memory was held");
            $finish;
        end
        memory_hold = 1'b0;
        drain();
        // Prime every 128-bit beat of the same 4x4 texture tile.
        for (id = 0; id < 9; id = id + 1) begin
            send_quad(id, 4'hf, 1, 0);
            drain();
        end
        warm_reads = memory_reads;
        measured_start = cycle;
        for (id = 0; id < 64; id = id + 1)
            send_quad(id, 4'hf, 1, 0);
        drain();
        warm_cycles = cycle - measured_start;
        if (memory_reads != warm_reads) begin
            $display("FAIL Fury overlap warm stream unexpectedly missed");
            $finish;
        end
        measured_start = cycle;
        for (id = 0; id < 64; id = id + 1)
            send_quad(id, 4'hf, 0, 0);
        drain();
        nearest_cycles = cycle - measured_start;
        if (memory_reads != warm_reads) begin
            $display("FAIL Fury overlap warm nearest stream unexpectedly missed");
            $finish;
        end
        // The descriptor selects bilinear magnification and nearest
        // minification. Both kinds must retain their slot/pixel metadata.
        for (id = 0; id < 48; id = id + 1)
            send_quad(id, (id % 15) + 1, (id % 3) != 0, 0);
        drain();
        send_quad(0, 4'h0, 1, 0);
        drain();
        for (id = 0; id < 16; id = id + 1) begin
            cancel_during_filter(0, id);
            cancel_during_filter(1, id);
        end
        for (id = 0; id < 4; id = id + 1) begin
            cancel_after_lookup(id, 0);
            cancel_after_lookup(id, 1);
        end
        cancel_held_miss(0);
        cancel_held_miss(1);
        error_after_older_filter();
        if (REQUIRE_OVERLAP != 0 && overlap_cycles == 0) begin
            $display("FAIL Fury overlap lookup never overlapped filtering");
            $finish;
        end
        if (REQUIRE_OVERLAP != 0 && miss_filter_overlap_cycles == 0) begin
            $display("FAIL Fury overlap did not exercise a later miss during filtering miss=%0d error=%0d",
                     miss_filter_overlap_cycles, error_filter_overlap_cycles);
            $finish;
        end
        $display("PASS Fury texture lookup/filter overlap checked=%0d warm_quads=64 warm_cycles=%0d nearest_cycles=%0d overlap_cycles=%0d miss_overlap=%0d error_overlap=%0d",
                 checked_responses, warm_cycles, nearest_cycles, overlap_cycles,
                 miss_filter_overlap_cycles, error_filter_overlap_cycles);
        $finish;
    end
endmodule
