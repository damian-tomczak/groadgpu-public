`timescale 1ns / 1ps

module tb_mygpu_texture_cache;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg flush = 1'b0;
    reg req_valid = 1'b0;
    wire req_ready;
    reg signed [31:0] req_u0 = 32'sd0;
    reg signed [31:0] req_v0 = 32'sd0;
    reg signed [31:0] req_u1 = 32'sd16384;
    reg signed [31:0] req_v1 = 32'sd0;
    reg signed [31:0] req_u2 = 32'sd0;
    reg signed [31:0] req_v2 = 32'sd1024;
    reg signed [31:0] req_u3 = 32'sd16384;
    reg signed [31:0] req_v3 = 32'sd0;
    reg [7:0] texture_mip_level_count = 8'd1;
    reg [2:0] texture_min_filter = 3'd2;
    reg texture_mag_filter_linear = 1'b0;
    reg [1:0] texture_wrap_s = 2'd1;
    reg [1:0] texture_wrap_t = 2'd1;
    reg [63:0] texture_base_addr = 64'h0000_0000_0000_1000;
    reg texture_indexed = 1'b0;
    reg [63:0] texture_palette_base_addr = 64'h0000_0000_0000_8000;
    reg [14:0] texture_palette_key = 15'd1;
    reg [31:0] texture_stride_bytes = 32'd1024;
    wire rsp_valid;
    wire rsp_error;
    wire [31:0] rsp_texel0;
    wire [31:0] rsp_texel1;
    wire [31:0] rsp_texel2;
    wire [31:0] rsp_texel3;
    wire [31:0] rsp_debug;
    wire mem_read_req;
    wire [63:0] mem_read_addr;
    reg mem_read_grant = 1'b0;
    reg [127:0] mem_read_rdata = 128'd0;
    reg [1:0] mem_read_rresp = 2'b00;
    reg mem_read_rvalid = 1'b0;
    wire mem_read_rready;
    wire [31:0] debug_hits;
    wire [31:0] debug_misses;
    wire [31:0] debug_fills;
    wire [31:0] debug_flushes;
    wire [31:0] debug_mshr_allocations;
    wire [31:0] debug_mshr_coalesces;
    wire [31:0] debug_hit_under_miss_cycles;
    wire [31:0] debug_mshr_max_occupancy;

    reg memory_active = 1'b0;
    reg memory_hold = 1'b0;
    reg [63:0] memory_addr = 64'd0;
    integer burst_count = 0;
    integer overlap_responses;
    integer nearest_stream_cycles;
    reg palette_load_tracking = 1'b0;
    reg [63:0] tracked_palette_base = 64'd0;
    reg [14:0] tracked_palette_key = 15'd0;

    always #4 clk = ~clk;

    always @(posedge clk) begin
        if (!resetn || flush) begin
            palette_load_tracking <= 1'b0;
        end else if (!palette_load_tracking &&
                     dut.miss_state == 3'd5) begin
            palette_load_tracking <= 1'b1;
            tracked_palette_base <= dut.palette_target_base;
            tracked_palette_key <= dut.palette_target_key;
        end else if (palette_load_tracking) begin
            if (dut.miss_state != 3'd0 &&
                (dut.palette_target_base != tracked_palette_base ||
                 dut.palette_target_key != tracked_palette_key)) begin
                $display("FAIL palette target changed during load base=%016x/%016x key=%04x/%04x",
                         dut.palette_target_base, tracked_palette_base,
                         dut.palette_target_key, tracked_palette_key);
                $finish;
            end
            if (dut.miss_state == 3'd0)
                palette_load_tracking <= 1'b0;
        end
    end

    function [127:0] make_beat;
        input [63:0] byte_addr;
        reg [31:0] word_addr;
        integer byte_index;
        integer palette_entry;
        begin
            if (texture_indexed &&
                byte_addr >= texture_palette_base_addr &&
                byte_addr < texture_palette_base_addr + 64'd1024) begin
                palette_entry =
                    (byte_addr - texture_palette_base_addr) >> 2;
                make_beat = {
                    32'hff00_0000 | (palette_entry + 3),
                    32'hff00_0000 | (palette_entry + 2),
                    32'hff00_0000 | (palette_entry + 1),
                    32'hff00_0000 | palette_entry
                };
            end else if (texture_indexed) begin
                make_beat = 128'd0;
                for (byte_index = 0; byte_index < 16;
                     byte_index = byte_index + 1)
                    make_beat[byte_index*8 +: 8] =
                        byte_addr - texture_base_addr + byte_index;
            end else begin
                word_addr = byte_addr[33:2];
                make_beat = {
                    word_addr + 32'd3,
                    word_addr + 32'd2,
                    word_addr + 32'd1,
                    word_addr
                };
            end
        end
    endfunction

    always @(posedge clk) begin
        mem_read_grant <= 1'b0;
        mem_read_rvalid <= 1'b0;
        if (mem_read_req && !memory_active && !memory_hold) begin
            mem_read_grant <= 1'b1;
            memory_active <= 1'b1;
            memory_addr <= mem_read_addr;
            burst_count <= burst_count + 1;
        end else if (memory_active && mem_read_rready) begin
            mem_read_rvalid <= 1'b1;
            mem_read_rdata <= make_beat(memory_addr);
            memory_active <= 1'b0;
        end
    end

    mygpu_texture_cache dut (
        .clk(clk),
        .resetn(resetn),
        .flush(flush),
        .texture_base_addr(texture_base_addr),
        .texture_indexed(texture_indexed),
        .texture_palette_base_addr(texture_palette_base_addr),
        .texture_palette_key(texture_palette_key),
        .texture_width(32'd64),
        .texture_height(32'd32),
        .texture_stride_bytes(texture_stride_bytes),
        .texture_mip_level_count(texture_mip_level_count),
        .texture_min_filter(texture_min_filter),
        .texture_mag_filter_linear(texture_mag_filter_linear),
        .texture_wrap_s(texture_wrap_s),
        .texture_wrap_t(texture_wrap_t),
        .req_valid(req_valid),
        .req_ready(req_ready),
        .req_fast_nearest(
            texture_min_filter == 3'd0 &&
            !texture_mag_filter_linear &&
            texture_wrap_s == 2'd0 && texture_wrap_t == 2'd0),
        .req_u0(req_u0),
        .req_v0(req_v0),
        .req_u1(req_u1),
        .req_v1(req_v1),
        .req_u2(req_u2),
        .req_v2(req_v2),
        .req_u3(req_u3),
        .req_v3(req_v3),
        .rsp_valid(rsp_valid),
        .rsp_error(rsp_error),
        .rsp_texel0(rsp_texel0),
        .rsp_texel1(rsp_texel1),
        .rsp_texel2(rsp_texel2),
        .rsp_texel3(rsp_texel3),
        .rsp_debug(rsp_debug),
        .mem_read_req(mem_read_req),
        .mem_read_addr(mem_read_addr),
        .mem_read_grant(mem_read_grant),
        .mem_read_rdata(mem_read_rdata),
        .mem_read_rresp(mem_read_rresp),
        .mem_read_rvalid(mem_read_rvalid),
        .mem_read_rready(mem_read_rready),
        .debug_hits(debug_hits),
        .debug_misses(debug_misses),
        .debug_fills(debug_fills),
        .debug_flushes(debug_flushes),
        .debug_mshr_allocations(debug_mshr_allocations),
        .debug_mshr_coalesces(debug_mshr_coalesces),
        .debug_hit_under_miss_cycles(debug_hit_under_miss_cycles),
        .debug_mshr_max_occupancy(debug_mshr_max_occupancy)
    );

    task submit_quad;
        begin
            while (!req_ready) @(posedge clk);
            @(negedge clk);
            req_valid = 1'b1;
            @(negedge clk);
            req_valid = 1'b0;
            while (!rsp_valid) @(posedge clk);
            if (rsp_error || rsp_texel0 != 32'h0000_0400 ||
                rsp_texel1 != 32'h0000_0480 ||
                rsp_texel2 != 32'h0000_0404 ||
                rsp_texel3 != 32'h0000_0480 ||
                !rsp_debug[31] || rsp_debug[29:27] != 3'd2 ||
                rsp_debug[15:8] != 8'd0 || rsp_debug[7:0] != 8'd0) begin
                $display("FAIL texels error=%0d %08x %08x %08x %08x",
                         rsp_error, rsp_texel0, rsp_texel1,
                         rsp_texel2, rsp_texel3);
                $finish;
            end
        end
    endtask

    task submit_overlapped_four;
        integer accepted;
        integer responses;
        integer cycles;
        begin
            @(negedge clk);
            flush = 1'b1;
            memory_hold = 1'b1;
            @(negedge clk);
            flush = 1'b0;
            texture_mip_level_count = 8'd1;
            texture_min_filter = 3'd0;
            texture_mag_filter_linear = 1'b0;
            texture_wrap_s = 2'd0;
            texture_wrap_t = 2'd0;
            req_u0 = 32'sd0;
            req_v0 = 32'sd0;
            req_u1 = 32'sd0;
            req_v1 = 32'sd0;
            req_u2 = 32'sd0;
            req_v2 = 32'sd0;
            req_u3 = 32'sd0;
            req_v3 = 32'sd0;
            accepted = 0;
            cycles = 0;
            while (!req_ready)
                @(posedge clk);
            @(negedge clk);
            req_valid = 1'b1;

            while (accepted < 4) begin
                @(posedge clk);
                cycles = cycles + 1;
                if (req_valid && req_ready)
                    accepted = accepted + 1;
                if (rsp_valid) begin
                    $display("FAIL response arrived before four TMU contexts were accepted");
                    $finish;
                end
                if (cycles > 80) begin
                    $display("FAIL four-context TMU fill timeout accepted=%0d",
                             accepted);
                    $finish;
                end
            end

            @(negedge clk);
            req_valid = 1'b0;
            memory_hold = 1'b0;
            responses = 0;
            cycles = 0;
            while (responses < 4) begin
                @(posedge clk);
                cycles = cycles + 1;
                if (rsp_valid) begin
                    if (rsp_error || rsp_texel0 != 32'h0000_0400 ||
                        rsp_texel1 != 32'h0000_0400 ||
                        rsp_texel2 != 32'h0000_0400 ||
                        rsp_texel3 != 32'h0000_0400) begin
                        $display("FAIL four-context response %0d: %08x/%08x/%08x/%08x",
                                 responses, rsp_texel0, rsp_texel1,
                                 rsp_texel2, rsp_texel3);
                        $finish;
                    end
                    responses = responses + 1;
                end
                // The registered L1 tag-result boundary adds one cycle per
                // lookup while retaining one lookup per clock. Allow the
                // four-context drain to cover that architectural latency.
                if (cycles > 384) begin
                    $display("FAIL four-context TMU drain timeout responses=%0d busy=%b ready=%b waiting=%b fast=%b inflight=%b done=%b error=%b collected=%0d/%0d/%0d/%0d l1=%0d decode=%0d palette=%0d result=%0d event=%0d issue=%0d be=%0d slot=%0d sample=%0d tap=%0d miss=%0d mshr=%b h/m/f=%0d/%0d/%0d",
                             responses, dut.context_busy,
                             dut.context_ready, dut.context_waiting,
                             dut.context_fast_probe,
                             dut.fast_probe_inflight, dut.context_done,
                             dut.context_error,
                             dut.fast_probe_collected[0],
                             dut.fast_probe_collected[1],
                             dut.fast_probe_collected[2],
                             dut.fast_probe_collected[3],
                             dut.l1_rsp_valid, dut.l1_decode_valid,
                             dut.palette_lookup_valid,
                             dut.palette_result_valid,
                             dut.sample_event_valid,
                             dut.fast_issue_active, dut.be_state,
                             dut.be_slot, dut.be_sample, dut.be_tap,
                             dut.miss_state, dut.mshr_valid,
                             dut.debug_hits, dut.debug_misses,
                             dut.debug_fills);
                    $finish;
                end
            end
        end
    endtask

    task submit_four_independent_misses;
        integer request_index;
        integer response_index;
        integer cycles;
        reg [31:0] expected;
        begin
            @(negedge clk);
            flush = 1'b1;
            memory_hold = 1'b1;
            @(negedge clk);
            flush = 1'b0;
            texture_mip_level_count = 8'd1;
            texture_min_filter = 3'd0;
            texture_mag_filter_linear = 1'b0;
            texture_wrap_s = 2'd0;
            texture_wrap_t = 2'd0;

            for (request_index = 0; request_index < 4;
                 request_index = request_index + 1) begin
                req_u0 = 32'sd0;
                req_u1 = 32'sd0;
                req_u2 = 32'sd0;
                req_u3 = 32'sd0;
                req_v0 = request_index * 32'sd8192;
                req_v1 = request_index * 32'sd8192;
                req_v2 = request_index * 32'sd8192;
                req_v3 = request_index * 32'sd8192;
                while (!req_ready)
                    @(negedge clk);
                req_valid = 1'b1;
                @(negedge clk);
                req_valid = 1'b0;
            end

            cycles = 0;
            while (dut.mshr_valid != 4'b1111) begin
                @(negedge clk);
                cycles = cycles + 1;
                if (rsp_valid) begin
                    $display("FAIL independent miss response before memory release");
                    $finish;
                end
                if (cycles > 120) begin
                    $display("FAIL nonblocking MSHR occupancy=%b",
                             dut.mshr_valid);
                    $finish;
                end
            end

            memory_hold = 1'b0;
            response_index = 0;
            cycles = 0;
            while (response_index < 4) begin
                @(negedge clk);
                cycles = cycles + 1;
                if (rsp_valid) begin
                    expected = 32'h0000_0400 +
                        response_index * 32'h0000_0200;
                    if (rsp_error || rsp_texel0 != expected ||
                        rsp_texel1 != expected || rsp_texel2 != expected ||
                        rsp_texel3 != expected) begin
                        $display("FAIL independent ordered response=%0d expected=%08x got=%08x/%08x/%08x/%08x",
                                 response_index, expected, rsp_texel0,
                                 rsp_texel1, rsp_texel2, rsp_texel3);
                        $finish;
                    end
                    response_index = response_index + 1;
                end
                if (cycles > 240) begin
                    $display("FAIL independent miss drain responses=%0d mshr=%b",
                             response_index, dut.mshr_valid);
                    $finish;
                end
            end
        end
    endtask

    task verify_blocking_miss;
        integer cycles;
        begin
            @(negedge clk);
            flush = 1'b1;
            memory_hold = 1'b1;
            @(negedge clk);
            flush = 1'b0;
            texture_mip_level_count = 8'd1;
            texture_min_filter = 3'd0;
            texture_mag_filter_linear = 1'b0;
            texture_wrap_s = 2'd0;
            texture_wrap_t = 2'd0;
            req_u0 = 32'sd0;
            req_v0 = 32'sd0;
            req_u1 = 32'sd0;
            req_v1 = 32'sd0;
            req_u2 = 32'sd0;
            req_v2 = 32'sd0;
            req_u3 = 32'sd0;
            req_v3 = 32'sd0;
            while (!req_ready)
                @(negedge clk);
            req_valid = 1'b1;
            @(negedge clk);
            req_valid = 1'b0;

            cycles = 0;
            while (dut.mshr_valid[0] != 1'b1) begin
                @(negedge clk);
                cycles = cycles + 1;
                if (cycles > 80) begin
                    $display("FAIL blocking miss was not allocated");
                    $finish;
                end
            end
            repeat (4) begin
                @(negedge clk);
                if (req_ready || dut.mshr_valid != 4'b0001) begin
                    $display("FAIL TMU admitted work during blocking miss ready=%0d mshr=%b",
                             req_ready, dut.mshr_valid);
                    $finish;
                end
            end

            memory_hold = 1'b0;
            cycles = 0;
            while (!rsp_valid) begin
                @(posedge clk);
                cycles = cycles + 1;
                if (cycles > 160) begin
                    $display("FAIL blocking miss did not drain");
                    $finish;
                end
            end
            if (rsp_error || rsp_texel0 != 32'h0000_0400 ||
                rsp_texel1 != 32'h0000_0400 ||
                rsp_texel2 != 32'h0000_0400 ||
                rsp_texel3 != 32'h0000_0400) begin
                $display("FAIL blocking miss response %08x/%08x/%08x/%08x",
                         rsp_texel0, rsp_texel1,
                         rsp_texel2, rsp_texel3);
                $finish;
            end
        end
    endtask

    task submit_lod2_quad;
        begin
            @(negedge clk);
            texture_mip_level_count = 8'd3;
            req_u0 = 32'sd0;
            req_v0 = 32'sd0;
            req_u1 = 32'sd2048;
            req_v1 = 32'sd0;
            req_u2 = 32'sd0;
            req_v2 = 32'sd0;
            req_u3 = 32'sd2048;
            req_v3 = 32'sd0;
            while (!req_ready) @(posedge clk);
            @(negedge clk);
            req_valid = 1'b1;
            @(negedge clk);
            req_valid = 1'b0;
            while (!rsp_valid) @(posedge clk);
            if (rsp_error || rsp_texel0 != 32'h0000_0e00 ||
                rsp_texel1 != 32'h0000_0e01 ||
                rsp_texel2 != 32'h0000_0e00 ||
                rsp_texel3 != 32'h0000_0e01 ||
                !rsp_debug[31] || rsp_debug[29:27] != 3'd2 ||
                rsp_debug[26:24] != 3'b000 ||
                rsp_debug[15:8] != 8'd2 || rsp_debug[7:0] != 8'd2) begin
                $display("FAIL automatic LOD2 texels error=%0d %08x %08x %08x %08x",
                         rsp_error, rsp_texel0, rsp_texel1,
                         rsp_texel2, rsp_texel3);
                $finish;
            end
        end
    endtask

    task submit_uniform;
        input signed [31:0] v;
        input [31:0] expected;
        begin
            @(negedge clk);
            req_u0 = 32'sd0;
            req_v0 = v;
            req_u1 = 32'sd0;
            req_v1 = v;
            req_u2 = 32'sd0;
            req_v2 = v;
            req_u3 = 32'sd0;
            req_v3 = v;
            while (!req_ready) @(posedge clk);
            @(negedge clk);
            req_valid = 1'b1;
            @(negedge clk);
            req_valid = 1'b0;
            while (!rsp_valid) @(posedge clk);
            if (rsp_error || rsp_texel0 != expected ||
                rsp_texel1 != expected || rsp_texel2 != expected ||
                rsp_texel3 != expected) begin
                $display("FAIL uniform v=%0d expected=%08x got=%08x/%08x/%08x/%08x",
                         v, expected, rsp_texel0, rsp_texel1,
                         rsp_texel2, rsp_texel3);
                $finish;
            end
        end
    endtask

    task submit_uniform_uv;
        input signed [31:0] u;
        input signed [31:0] v;
        input [31:0] expected;
        begin
            @(negedge clk);
            texture_mip_level_count = 8'd1;
            texture_min_filter = 3'd0;
            texture_mag_filter_linear = 1'b0;
            req_u0 = u;
            req_v0 = v;
            req_u1 = u;
            req_v1 = v;
            req_u2 = u;
            req_v2 = v;
            req_u3 = u;
            req_v3 = v;
            while (!req_ready) @(posedge clk);
            @(negedge clk);
            req_valid = 1'b1;
            @(negedge clk);
            req_valid = 1'b0;
            while (!rsp_valid) @(posedge clk);
            if (rsp_error || rsp_texel0 != expected ||
                rsp_texel1 != expected || rsp_texel2 != expected ||
                rsp_texel3 != expected) begin
                $display("FAIL uniform uv=%0d,%0d wrap=%0d,%0d expected=%08x got=%08x/%08x/%08x/%08x",
                         u, v, texture_wrap_s, texture_wrap_t, expected,
                         rsp_texel0, rsp_texel1, rsp_texel2, rsp_texel3);
                $finish;
            end
        end
    endtask

    task submit_linear_uniform;
        begin
            @(negedge clk);
            texture_mip_level_count = 8'd1;
            texture_min_filter = 3'd0;
            texture_mag_filter_linear = 1'b1;
            req_u0 = 32'sd256;
            req_v0 = 32'sd512;
            req_u1 = 32'sd256;
            req_v1 = 32'sd512;
            req_u2 = 32'sd256;
            req_v2 = 32'sd512;
            req_u3 = 32'sd256;
            req_v3 = 32'sd512;
            while (!req_ready) @(posedge clk);
            @(negedge clk);
            req_valid = 1'b1;
            @(negedge clk);
            req_valid = 1'b0;
            while (!rsp_valid) @(posedge clk);
            if (rsp_error || rsp_texel0 != 32'h0000_0403 ||
                rsp_texel1 != 32'h0000_0403 ||
                rsp_texel2 != 32'h0000_0403 ||
                rsp_texel3 != 32'h0000_0403) begin
                $display("FAIL bilinear texels error=%0d %08x %08x %08x %08x",
                         rsp_error, rsp_texel0, rsp_texel1,
                         rsp_texel2, rsp_texel3);
                $finish;
            end
        end
    endtask

    task submit_overlapped_pair;
        begin
            @(negedge clk);
            texture_mip_level_count = 8'd1;
            texture_min_filter = 3'd0;
            texture_mag_filter_linear = 1'b0;
            req_u0 = 32'sd0;
            req_v0 = 32'sd0;
            req_u1 = 32'sd0;
            req_v1 = 32'sd0;
            req_u2 = 32'sd0;
            req_v2 = 32'sd0;
            req_u3 = 32'sd0;
            req_v3 = 32'sd0;

            while (!req_ready) @(negedge clk);
            req_valid = 1'b1;
            @(negedge clk);
            req_valid = 1'b0;

            while (!req_ready) begin
                @(negedge clk);
                if (rsp_valid) begin
                    $display("FAIL first quad completed before the second context was accepted");
                    $finish;
                end
            end
            req_valid = 1'b1;
            @(negedge clk);
            req_valid = 1'b0;

            overlap_responses = rsp_valid ? 1 : 0;
            if (rsp_valid && (rsp_error || rsp_texel0 != 32'h0000_0400 ||
                              rsp_texel1 != 32'h0000_0400 ||
                              rsp_texel2 != 32'h0000_0400 ||
                              rsp_texel3 != 32'h0000_0400)) begin
                $display("FAIL first overlapped response");
                $finish;
            end
            while (overlap_responses < 2) begin
                @(negedge clk);
                if (rsp_valid) begin
                    if (rsp_error || rsp_texel0 != 32'h0000_0400 ||
                        rsp_texel1 != 32'h0000_0400 ||
                        rsp_texel2 != 32'h0000_0400 ||
                        rsp_texel3 != 32'h0000_0400) begin
                        $display("FAIL overlapped texels error=%0d %08x/%08x/%08x/%08x",
                                 rsp_error, rsp_texel0, rsp_texel1,
                                 rsp_texel2, rsp_texel3);
                        $finish;
                    end
                    overlap_responses = overlap_responses + 1;
                end
            end
        end
    endtask

    task submit_all_cache_beats;
        begin
            @(negedge clk);
            flush = 1'b1;
            @(negedge clk);
            flush = 1'b0;
            texture_mip_level_count = 8'd1;
            texture_min_filter = 3'd0;
            texture_mag_filter_linear = 1'b0;
            submit_uniform(32'sd0, 32'h0000_0400);
            submit_uniform(32'sd1024, 32'h0000_0404);
            submit_uniform(32'sd2048, 32'h0000_0408);
            submit_uniform(32'sd3072, 32'h0000_040c);
        end
    endtask

    task submit_nearest_stream;
        integer accepted;
        integer responses;
        integer cycles;
        integer first_four_cycle;
        integer first_eight_cycle;
        reg [31:0] expected;
        begin
            @(negedge clk);
            texture_mip_level_count = 8'd1;
            texture_min_filter = 3'd0;
            texture_mag_filter_linear = 1'b0;
            texture_wrap_s = 2'd0;
            texture_wrap_t = 2'd0;
            req_u0 = 32'sd0;
            req_v0 = 32'sd0;
            req_u1 = 32'sd0;
            req_v1 = 32'sd0;
            req_u2 = 32'sd0;
            req_v2 = 32'sd0;
            req_u3 = 32'sd0;
            req_v3 = 32'sd0;
            accepted = 0;
            responses = 0;
            cycles = 0;
            first_four_cycle = 0;
            first_eight_cycle = 0;
            req_valid = 1'b1;

            while (responses < 16) begin
                @(posedge clk);
                cycles = cycles + 1;
                if (req_valid && req_ready) begin
                    accepted = accepted + 1;
                    if (accepted == 4)
                        first_four_cycle = cycles;
                    if (accepted == 8)
                        first_eight_cycle = cycles;
                end
                if (rsp_valid) begin
                    expected = 32'h0000_0400 +
                        ((responses & 3) * 32'd4);
                    if (rsp_error ||
                        rsp_texel0 != expected ||
                        rsp_texel1 != expected ||
                        rsp_texel2 != expected ||
                        rsp_texel3 != expected) begin
                        $display("FAIL nearest stream response %0d expected=%08x: %08x/%08x/%08x/%08x",
                                 responses, expected, rsp_texel0,
                                 rsp_texel1, rsp_texel2, rsp_texel3);
                        $finish;
                    end
                    responses = responses + 1;
                end
                @(negedge clk);
                if (accepted >= 16) begin
                    req_valid = 1'b0;
                end else begin
                    req_v0 = (accepted & 3) * 32'sd1024;
                    req_v1 = (accepted & 3) * 32'sd1024;
                    req_v2 = (accepted & 3) * 32'sd1024;
                    req_v3 = (accepted & 3) * 32'sd1024;
                end
                if (cycles > 450) begin
                    $display("FAIL nearest stream timeout accepted=%0d responses=%0d cycles=%0d",
                             accepted, responses, cycles);
                    $finish;
                end
            end
            req_valid = 1'b0;
            nearest_stream_cycles = cycles;
            // The registered L1 command and URAM response boundaries add
            // latency while preserving one-request-per-cycle issue. Keep a
            // tight end-to-end bound that includes cold miss replay through
            // both physical timing cuts.
            if (accepted != 16 || first_four_cycle > 64 ||
                first_eight_cycle > 300 || nearest_stream_cycles > 450) begin
                $display("FAIL nearest stream queue accepted=%0d first4=%0d first8=%0d cycles=%0d",
                         accepted, first_four_cycle, first_eight_cycle,
                         cycles);
                $display("DEBUG nearest stream hits=%0d misses=%0d fills=%0d",
                         debug_hits, debug_misses, debug_fills);
                $finish;
            end
        end
    endtask

    task submit_indexed_quad;
        integer cycles;
        integer palette_bursts;
        begin
            @(negedge clk);
            flush = 1'b1;
            texture_indexed = 1'b1;
            texture_base_addr = 64'h0000_0000_0000_9000;
            texture_palette_base_addr = 64'h0000_0000_0000_8000;
            texture_palette_key = 15'h1234;
            texture_stride_bytes = 32'd256;
            texture_mip_level_count = 8'd1;
            texture_min_filter = 3'd0;
            texture_mag_filter_linear = 1'b0;
            texture_wrap_s = 2'd0;
            texture_wrap_t = 2'd0;
            req_u0 = 32'sd0;
            req_v0 = 32'sd0;
            req_u1 = 32'sd16384;
            req_v1 = 32'sd0;
            req_u2 = 32'sd0;
            req_v2 = 32'sd1024;
            req_u3 = 32'sd16384;
            req_v3 = 32'sd0;
            @(negedge clk);
            flush = 1'b0;

            cycles = 0;
            while (!req_ready) begin
                @(posedge clk);
                cycles = cycles + 1;
                if (cycles > 1600) begin
                    $display("FAIL INDEX8 palette load timeout state=%0d line=%0d valid=%0d",
                             dut.miss_state, dut.palette_fill_line,
                             dut.palette_valid);
                    $finish;
                end
            end
            @(negedge clk);
            req_valid = 1'b1;
            @(negedge clk);
            req_valid = 1'b0;
            while (!rsp_valid) begin
                @(posedge clk);
                cycles = cycles + 1;
                if (cycles > 2000) begin
                    $display("FAIL INDEX8 texture lookup timeout");
                    $finish;
                end
            end
            if (rsp_error || rsp_texel0 != 32'hff00_0000 ||
                rsp_texel1 != 32'hff00_0080 ||
                rsp_texel2 != 32'hff00_0004 ||
                rsp_texel3 != 32'hff00_0080 ||
                !dut.palette_valid ||
                dut.palette_loaded_key != texture_palette_key) begin
                $display("FAIL INDEX8 texels error=%0d %08x/%08x/%08x/%08x palette=%0d key=%04x",
                         rsp_error, rsp_texel0, rsp_texel1,
                         rsp_texel2, rsp_texel3, dut.palette_valid,
                         dut.palette_loaded_key);
                $finish;
            end

            palette_bursts = burst_count;
            @(negedge clk);
            texture_palette_base_addr = 64'h0000_0000_0000_a000;
            @(negedge clk);
            cycles = 0;
            while (!req_ready) begin
                @(posedge clk);
                cycles = cycles + 1;
                if (cycles > 32) begin
                    $display("FAIL INDEX8 same-identity resource switch stalled");
                    $finish;
                end
            end
            if (burst_count != palette_bursts ||
                dut.palette_loaded_base == texture_palette_base_addr ||
                dut.palette_loaded_key != texture_palette_key) begin
                $display("FAIL INDEX8 shared palette identity bursts=%0d expected=%0d loaded_base=%016x key=%04x",
                         burst_count, palette_bursts,
                         dut.palette_loaded_base, dut.palette_loaded_key);
                $finish;
            end
            @(negedge clk);
            req_valid = 1'b1;
            @(negedge clk);
            req_valid = 1'b0;
            while (!rsp_valid) @(posedge clk);
            if (rsp_error || rsp_texel0 != 32'hff00_0000 ||
                rsp_texel1 != 32'hff00_0080 ||
                rsp_texel2 != 32'hff00_0004 ||
                rsp_texel3 != 32'hff00_0080) begin
                $display("FAIL INDEX8 same-key second resource texels %08x/%08x/%08x/%08x",
                         rsp_texel0, rsp_texel1,
                         rsp_texel2, rsp_texel3);
                $finish;
            end
        end
    endtask

    initial begin
        repeat (4) @(posedge clk);
        resetn = 1'b1;
        submit_quad();
        if (burst_count != 3) begin
            $display("FAIL first request bursts=%0d expected=3", burst_count);
            $finish;
        end
        if (debug_hits != 4 || debug_misses != 3 || debug_fills != 3 ||
            debug_flushes != 0) begin
            $display("FAIL first counters h=%0d m=%0d f=%0d flush=%0d",
                     debug_hits, debug_misses, debug_fills, debug_flushes);
            $finish;
        end
        submit_quad();
        if (burst_count != 3) begin
            $display("FAIL cached request issued a DDR burst: %0d", burst_count);
            $finish;
        end
        if (debug_hits != 8 || debug_misses != 3 || debug_fills != 3) begin
            $display("FAIL hit counters h=%0d m=%0d f=%0d",
                     debug_hits, debug_misses, debug_fills);
            $finish;
        end
        @(negedge clk);
        flush = 1'b1;
        @(negedge clk);
        flush = 1'b0;
        submit_quad();
        if (burst_count != 6) begin
            $display("FAIL flush did not invalidate cache: %0d", burst_count);
            $finish;
        end
        if (debug_hits != 12 || debug_misses != 6 || debug_fills != 6 ||
            debug_flushes != 1) begin
            $display("FAIL final counters h=%0d m=%0d f=%0d flush=%0d",
                     debug_hits, debug_misses, debug_fills, debug_flushes);
            $finish;
        end
        @(negedge clk);
        flush = 1'b1;
        @(negedge clk);
        flush = 1'b0;
        submit_uniform(32'sd0, 32'h0000_0400);
        submit_uniform(32'sd8192, 32'h0000_0600);
        submit_uniform(32'sd0, 32'h0000_0400);
        if (burst_count != 8) begin
            $display("FAIL 4-way cache lost one of two resident lines: %0d",
                     burst_count);
            $finish;
        end
        submit_uniform(32'sd16384, 32'h0000_0800);
        submit_uniform(32'sd0, 32'h0000_0400);
        if (burst_count != 9) begin
            $display("FAIL third resident line did not fill once: %0d",
                     burst_count);
            $finish;
        end
        submit_uniform(32'sd8192, 32'h0000_0600);
        if (burst_count != 9 || debug_hits != 36 || debug_misses != 9 ||
            debug_fills != 9 || debug_flushes != 2) begin
            $display("FAIL final 4-way counters bursts=%0d h=%0d m=%0d f=%0d flush=%0d",
                     burst_count, debug_hits, debug_misses,
                     debug_fills, debug_flushes);
            $finish;
        end
        @(negedge clk);
        flush = 1'b1;
        @(negedge clk);
        flush = 1'b0;
        submit_lod2_quad();
        if (burst_count != 10) begin
            $display("FAIL automatic LOD2 address issued bursts=%0d expected=10",
                     burst_count);
            $finish;
        end
        submit_linear_uniform();
        submit_overlapped_pair();
        submit_overlapped_four();
        verify_blocking_miss();
        submit_all_cache_beats();
        texture_wrap_s = 2'd0;
        texture_wrap_t = 2'd0;
        submit_uniform_uv(32'sd40960, 32'sd0, 32'h0000_0440);
        submit_uniform_uv(-32'sd8192, 32'sd0, 32'h0000_04c0);
        texture_wrap_s = 2'd1;
        texture_wrap_t = 2'd1;
        submit_uniform_uv(32'sd40960, 32'sd0, 32'h0000_04f3);
        submit_uniform_uv(-32'sd8192, 32'sd0, 32'h0000_0400);
        @(negedge clk);
        flush = 1'b1;
        @(negedge clk);
        flush = 1'b0;
        submit_uniform_uv(32'sd0, 32'sd0, 32'h0000_0400);
        submit_nearest_stream();
        if (debug_mshr_allocations == 32'd0 ||
            debug_mshr_max_occupancy != 32'd1) begin
            $display("FAIL MSHR counters alloc=%0d coalesce=%0d hit_under_miss=%0d max=%0d",
                     debug_mshr_allocations, debug_mshr_coalesces,
                     debug_hit_under_miss_cycles,
                     debug_mshr_max_occupancy);
            $finish;
        end
        submit_indexed_quad();
        $display("PASS tiled 4x4 ARGB/INDEX8 four-context blocking DDR texture L1 with local palette and integer mip LOD nearest_stream_cycles=%0d",
                 nearest_stream_cycles);
        $finish;
    end
endmodule
