`timescale 1ns / 1ps

module tb_mygpu_fury_palette_burst;
    reg clk = 1'b0;
    always #4 clk = ~clk;
    reg resetn = 1'b0;
    reg flush = 1'b0;
    reg descriptor_update = 1'b0;
    reg indexed = 1'b1;
    reg [31:0] resource_base = 32'h8000;
    reg [14:0] palette_key = 15'd1;
    integer palette_epoch = 1;
    wire [31:0] texture_base = resource_base + (indexed ? 32'd1024 : 32'd0);
    reg req_valid = 1'b0;
    wire req_ready;
    wire rsp_valid;
    wire rsp_error;
    wire [31:0] texel [0:3];
    wire mem_read_req;
    wire [31:0] mem_read_addr;
    wire [7:0] mem_read_len;
    wire mem_read_grant;
    reg [127:0] mem_read_rdata = 128'd0;
    reg [1:0] mem_read_rresp = 2'd0;
    reg mem_read_rlast = 1'b0;
    reg mem_read_rvalid = 1'b0;
    wire mem_read_rready;
    reg allow_grant = 1'b1;
    reg memory_active = 1'b0;
    reg active_palette = 1'b0;
    reg [31:0] active_address;
    reg [31:0] active_resource_base;
    reg [31:0] active_texture_base;
    reg active_indexed;
    integer active_epoch;
    integer active_beats;
    integer active_beat;
    integer active_error_beat;
    integer next_error_beat = -1;
    integer next_last_mode = 0;
    integer cycles = 0;
    integer requests = 0;
    integer palette_requests = 0;
    integer texel_requests = 0;
    integer palette_beats = 0;
    integer stalled_responses = 0;
    integer checked_words = 0;
    integer checked_quads = 0;
    integer completed_cases = 0;
    integer palette_before;
    integer cycle_before;
    integer aligned_load_cycles;
    reg request_stalled = 1'b0;
    reg [39:0] request_held;
    reg response_stalled = 1'b0;
    reg [130:0] response_held;

    assign mem_read_grant = resetn && allow_grant &&
        !memory_active && !mem_read_rvalid && cycles % 5 != 0;

    mygpu_fury_texture_unit #(.CACHE_INDEX_WIDTH(3)) dut (
        .clk(clk), .resetn(resetn), .flush(flush),
        .descriptor_update(descriptor_update),
        .texture_base_addr(texture_base), .texture_indexed(indexed),
        .texture_palette_base_addr(resource_base),
        .texture_palette_key(palette_key),
        .texture_width(32'd4), .texture_height(32'd4),
        .texture_stride_bytes(indexed ? 32'd16 : 32'd64),
        .texture_mip_level_count(8'd1),
        .texture_min_filter(3'd0), .texture_mag_filter_linear(1'b0),
        .texture_wrap_s(2'd1), .texture_wrap_t(2'd1),
        .req_valid(req_valid), .req_ready(req_ready), .req_mask(4'hf),
        .req_fast_nearest(1'b0),
        .req_u0(32'sd4096), .req_v0(32'sd4096),
        .req_u1(32'sd12288), .req_v1(32'sd4096),
        .req_u2(32'sd4096), .req_v2(32'sd12288),
        .req_u3(32'sd12288), .req_v3(32'sd12288),
        .rsp_valid(rsp_valid), .rsp_error(rsp_error),
        .rsp_texel0(texel[0]), .rsp_texel1(texel[1]),
        .rsp_texel2(texel[2]), .rsp_texel3(texel[3]), .rsp_debug(),
        .mem_read_req(mem_read_req), .mem_read_addr(mem_read_addr),
        .mem_read_len(mem_read_len), .mem_read_grant(mem_read_grant),
        .mem_read_rdata(mem_read_rdata), .mem_read_rresp(mem_read_rresp),
        .mem_read_rlast(mem_read_rlast), .mem_read_rvalid(mem_read_rvalid),
        .mem_read_rready(mem_read_rready),
        .debug_hits(), .debug_misses(), .debug_fills(), .debug_flushes(),
        .debug_mshr_allocations(), .debug_mshr_coalesces(),
        .debug_hit_under_miss_cycles(), .debug_mshr_max_occupancy()
    );

    function automatic [31:0] palette_color(input integer entry,
                                           input integer epoch);
        reg [7:0] entry_byte;
        reg [7:0] epoch_byte;
        begin
            entry_byte = entry;
            epoch_byte = epoch;
            palette_color = {8'hff, epoch_byte, entry_byte,
                             entry_byte ^ epoch_byte};
        end
    endfunction

    function automatic [7:0] index_value(input integer offset);
        index_value = offset * 17 + 3;
    endfunction

    function automatic [127:0] memory_beat(
        input [31:0] address,
        input [31:0] palette_base,
        input [31:0] data_base,
        input use_indices,
        input integer epoch
    );
        integer lane;
        integer offset;
        begin
            memory_beat = 128'd0;
            if (use_indices && address >= palette_base &&
                address < palette_base + 32'd1024) begin
                for (lane = 0; lane < 4; lane = lane + 1) begin
                    offset = ((address - palette_base) >> 2) + lane;
                    memory_beat[lane*32 +: 32] = palette_color(offset, epoch);
                end
            end else if (use_indices) begin
                for (lane = 0; lane < 16; lane = lane + 1)
                    memory_beat[lane*8 +: 8] =
                        index_value(address - data_base + lane);
            end else begin
                for (lane = 0; lane < 4; lane = lane + 1)
                    memory_beat[lane*32 +: 32] =
                        32'ha5000000 | (((address - data_base) >> 2) + lane);
            end
        end
    endfunction

    // Address admission and response acceptance are independent. Once
    // presented, each response stays stable until the TMU accepts it.
    always @(posedge clk) begin
        cycles <= cycles + 1;
        if (cycles > 200000)
            $fatal(1, "Palette burst timeout state=%0d line=%0d active=%0d beat=%0d/%0d req=%0d/%0d",
                   dut.memory_state, dut.palette_line, memory_active,
                   active_beat, active_beats, mem_read_req, mem_read_grant);
        if (!resetn) begin
            memory_active <= 1'b0;
            mem_read_rvalid <= 1'b0;
            mem_read_rlast <= 1'b0;
            request_stalled <= 1'b0;
            response_stalled <= 1'b0;
        end else begin
            if (request_stalled && !flush &&
                (!mem_read_req || {mem_read_len, mem_read_addr} !== request_held))
                $fatal(1, "Palette request address/length changed while stalled");
            request_stalled <= mem_read_req && !mem_read_grant && !flush;
            request_held <= {mem_read_len, mem_read_addr};
            if (response_stalled &&
                (!mem_read_rvalid ||
                 {mem_read_rlast, mem_read_rresp, mem_read_rdata} !== response_held))
                $fatal(1, "Memory response changed while stalled");
            response_stalled <= mem_read_rvalid && !mem_read_rready;
            response_held <= {mem_read_rlast, mem_read_rresp, mem_read_rdata};
            if (mem_read_rvalid && !mem_read_rready)
                stalled_responses <= stalled_responses + 1;

            if (mem_read_req && mem_read_grant) begin
                if (mem_read_addr[3:0] != 4'd0 ||
                    {1'b0, mem_read_addr[11:0]} +
                    ({5'd0, mem_read_len} + 13'd1) * 13'd16 > 13'd4096)
                    $fatal(1, "Palette AR is unaligned or crosses a 4 KiB boundary");
                requests <= requests + 1;
                memory_active <= 1'b1;
                active_address <= mem_read_addr;
                active_resource_base <= resource_base;
                active_texture_base <= texture_base;
                active_indexed <= indexed;
                active_epoch <= palette_epoch;
                active_beat <= 0;
                active_error_beat <= -1;
                active_beats <= {1'b0, mem_read_len} + 1;
                active_palette <= indexed && mem_read_addr >= resource_base &&
                    mem_read_addr < resource_base + 32'd1024;
                if (indexed && mem_read_addr >= resource_base &&
                    mem_read_addr < resource_base + 32'd1024) begin
                    palette_requests <= palette_requests + 1;
                    if (mem_read_len > 8'd63)
                        $fatal(1, "Palette burst exceeded its 1 KiB allocation");
                    if (mem_read_addr + (mem_read_len + 32'd1) * 32'd16 >
                        resource_base + 32'd1024)
                        $fatal(1, "Palette burst read beyond its resource");
                    active_error_beat <= next_error_beat;
                    next_error_beat <= -1;
                    if (next_last_mode == 1)
                        active_beats <= 16;
                    else if (next_last_mode == 2)
                        active_beats <= {1'b0, mem_read_len} + 2;
                    next_last_mode <= 0;
                end else begin
                    texel_requests <= texel_requests + 1;
                    if (mem_read_len != 8'd0)
                        $fatal(1, "Texel miss requested a palette-sized burst");
                end
            end
            if (mem_read_rvalid && mem_read_rready) begin
                mem_read_rvalid <= 1'b0;
                if (active_palette)
                    palette_beats <= palette_beats + 1;
                if (mem_read_rlast)
                    memory_active <= 1'b0;
                else begin
                    active_address <= active_address + 32'd16;
                    active_beat <= active_beat + 1;
                end
            end
            if (memory_active && !mem_read_rvalid &&
                cycles % 7 != 0) begin
                mem_read_rvalid <= 1'b1;
                mem_read_rdata <= memory_beat(active_address,
                    active_resource_base, active_texture_base,
                    active_indexed, active_epoch);
                mem_read_rresp <= active_beat == active_error_beat ?
                    2'b10 : 2'b00;
                mem_read_rlast <= active_beat == active_beats - 1;
            end
        end
    end

    task automatic commit_descriptor;
        begin
            @(negedge clk);
            descriptor_update = 1'b1;
            @(negedge clk);
            descriptor_update = 1'b0;
        end
    endtask

    task automatic wait_palette;
        integer word;
        begin
            while (!dut.palette_valid ||
                   dut.palette_loaded_base != resource_base ||
                   dut.palette_loaded_key != palette_key || !req_ready)
                @(negedge clk);
            for (word = 0; word < 256; word = word + 1) begin
                if (dut.palette_ram.memory[word] !==
                    palette_color(word, palette_epoch))
                    $fatal(1, "Palette word %0d got=%08x expected=%08x",
                           word, dut.palette_ram.memory[word],
                           palette_color(word, palette_epoch));
                checked_words = checked_words + 1;
            end
            completed_cases = completed_cases + 1;
        end
    endtask

    task automatic check_quad;
        integer pixel;
        integer offset;
        reg [31:0] expected;
        begin
            @(negedge clk);
            req_valid = 1'b1;
            @(posedge clk);
            while (!req_ready) @(posedge clk);
            @(negedge clk);
            req_valid = 1'b0;
            while (!rsp_valid) @(negedge clk);
            if (rsp_error)
                $fatal(1, "Palette sample returned an error");
            for (pixel = 0; pixel < 4; pixel = pixel + 1) begin
                // Fury stores the complete mip chain smallest-first. The
                // 1x1 and 2x2 levels each occupy one 4x4 tile before 4x4.
                offset = 32 + (pixel / 2) * 4 + pixel % 2;
                expected = indexed ? palette_color(index_value(offset), palette_epoch) :
                    (32'ha5000000 | offset);
                if (texel[pixel] !== expected)
                    $fatal(1, "Sample pixel=%0d got=%08x expected=%08x",
                           pixel, texel[pixel], expected);
            end
            checked_quads = checked_quads + 1;
            repeat (4) @(negedge clk);
        end
    endtask

    task automatic reset_core;
        begin
            @(negedge clk);
            resetn = 1'b0;
            req_valid = 1'b0;
            descriptor_update = 1'b0;
            flush = 1'b0;
            repeat (5) @(negedge clk);
            resetn = 1'b1;
            commit_descriptor();
        end
    endtask

    task automatic error_case(input integer error_at,
                              input integer last_mode);
        begin
            @(negedge clk);
            palette_key = palette_key + 1'b1;
            palette_epoch = palette_epoch + 1;
            next_error_beat = error_at;
            next_last_mode = last_mode;
            palette_before = palette_requests;
            commit_descriptor();
            wait_palette();
            if (palette_requests - palette_before != 2)
                $fatal(1, "Failed palette was not drained and retried exactly once");
            check_quad();
        end
    endtask

    initial begin
        reset_core();
        allow_grant = 1'b0;
        while (!mem_read_req) @(negedge clk);
        cycle_before = cycles;
        repeat (12) @(negedge clk);
        allow_grant = 1'b1;
        wait_palette();
        aligned_load_cycles = cycles - cycle_before - 12;
        if (palette_requests != 1 || palette_beats != 64)
            $fatal(1, "Aligned palette did not use one 64-beat burst");
        check_quad();

        // The existing base-and-key identity rule controls palette reuse.
        palette_before = palette_requests;
        commit_descriptor();
        wait_palette();
        check_quad();
        if (palette_requests != palette_before)
            $fatal(1, "Unchanged descriptor reloaded its palette");

        @(negedge clk);
        resource_base = 32'h3f00;
        palette_epoch = 2;
        palette_before = palette_requests;
        commit_descriptor();
        wait_palette();
        if (palette_requests - palette_before != 2)
            $fatal(1, "4 KiB crossing palette was not split into two bursts");
        check_quad();

        @(negedge clk);
        resource_base = 32'h3ff0;
        palette_epoch = palette_epoch + 1;
        palette_before = palette_requests;
        commit_descriptor();
        wait_palette();
        if (palette_requests - palette_before != 2)
            $fatal(1, "Palette starting one beat before 4 KiB did not split");
        check_quad();

        @(negedge clk);
        resource_base = 32'h3c00;
        palette_epoch = palette_epoch + 1;
        palette_before = palette_requests;
        commit_descriptor();
        wait_palette();
        if (palette_requests - palette_before != 1)
            $fatal(1, "Palette ending exactly at 4 KiB was split needlessly");
        check_quad();

        @(negedge clk);
        resource_base = 32'h3c10;
        palette_epoch = palette_epoch + 1;
        palette_before = palette_requests;
        commit_descriptor();
        wait_palette();
        if (palette_requests - palette_before != 2)
            $fatal(1, "Palette with a one-beat tail after 4 KiB did not split");
        check_quad();

        @(negedge clk);
        resource_base = 32'hc000;
        palette_epoch = 3;
        palette_before = palette_requests;
        commit_descriptor();
        wait_palette();
        if (palette_requests - palette_before != 1)
            $fatal(1, "Same key at a different resource base reused stale data");
        check_quad();

        error_case(0, 0);
        error_case(31, 0);
        error_case(63, 0);
        error_case(-1, 1);
        error_case(-1, 2);

        // A stalled, unaccepted address can be cancelled by flush. The new
        // descriptor must provide both the next address and its palette data.
        @(negedge clk);
        allow_grant = 1'b0;
        palette_key = palette_key + 1'b1;
        commit_descriptor();
        while (!mem_read_req) @(negedge clk);
        repeat (5) @(negedge clk);
        palette_before = palette_requests;
        flush = 1'b1;
        repeat (3) @(negedge clk);
        flush = 1'b0;
        resource_base = 32'h10000;
        palette_epoch = palette_epoch + 1;
        palette_key = palette_key + 1'b1;
        commit_descriptor();
        repeat (5) @(negedge clk);
        allow_grant = 1'b1;
        wait_palette();
        if (palette_requests - palette_before != 1)
            $fatal(1, "Cancelled palette address was issued after flush");
        check_quad();

        // Flush during an accepted burst must drain its old responses before
        // loading a new descriptor. The memory transaction survives flush.
        @(negedge clk);
        palette_key = palette_key + 1'b1;
        commit_descriptor();
        while (!memory_active || active_beat < 6) @(negedge clk);
        flush = 1'b1;
        repeat (3) @(negedge clk);
        flush = 1'b0;
        resource_base = 32'h14000;
        palette_epoch = palette_epoch + 1;
        palette_key = palette_key + 1'b1;
        commit_descriptor();
        wait_palette();
        check_quad();

        // A global reset resets both endpoints during a partially returned
        // palette. No pre-reset response or partial palette may be published.
        @(negedge clk);
        palette_key = palette_key + 1'b1;
        commit_descriptor();
        while (!memory_active || active_beat < 8) @(negedge clk);
        palette_epoch = palette_epoch + 1;
        reset_core();
        wait_palette();
        check_quad();

        @(negedge clk);
        indexed = 1'b0;
        resource_base = 32'h20000;
        palette_before = palette_requests;
        commit_descriptor();
        check_quad();
        if (palette_requests != palette_before || stalled_responses == 0)
            $fatal(1, "ARGB mode reloaded a palette or response stalls were not exercised");
        $display("PASS Fury palette bursts cases=%0d palette_words=%0d quads=%0d aligned_load_cycles=%0d requests=%0d texel_requests=%0d stalled_response_cycles=%0d",
                 completed_cases, checked_words, checked_quads,
                 aligned_load_cycles, requests, texel_requests, stalled_responses);
        $finish;
    end
endmodule
