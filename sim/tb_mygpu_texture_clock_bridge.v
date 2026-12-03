`timescale 1ns / 1ps

module tb_mygpu_texture_clock_bridge #(
    parameter integer FURY_PROFILE = 0
);
    reg gpu_clk = 1'b0;
    reg tmu_clk = 1'b0;
    reg gpu_resetn = 1'b0;
    reg tmu_resetn = 1'b0;
    reg flush = 1'b0;
    reg descriptor_valid = 1'b0;
    wire descriptor_ready;
    reg req_valid = 1'b0;
    wire req_ready;
    reg [3:0] req_mask = 4'b1111;
    reg [127:0] texture_descriptor = 128'd0;
    reg signed [31:0] req_u0 = 32'sd0;
    reg signed [31:0] req_v0 = 32'sd0;
    reg signed [31:0] req_u1 = 32'sd16384;
    reg signed [31:0] req_v1 = 32'sd0;
    reg signed [31:0] req_u2 = 32'sd0;
    reg signed [31:0] req_v2 = 32'sd1024;
    reg signed [31:0] req_u3 = 32'sd16384;
    reg signed [31:0] req_v3 = 32'sd0;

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
    wire [31:0] debug_mshr_allocations;
    wire [31:0] debug_mshr_coalesces;
    wire [31:0] debug_hit_under_miss_cycles;
    wire [31:0] debug_mshr_max_occupancy;
    wire [31:0] debug_flushes;

    reg memory_active = 1'b0;
    reg [63:0] memory_addr = 64'd0;
    reg grayscale_memory = 1'b0;
    integer timeout_cycles = 0;
    integer burst_request;
    integer burst_response;
    integer mem_response_accept_count = 0;
    integer mem_response_accept_before;
    reg [2:0] mem_response_stage_model_count = 3'd0;

    always @(posedge tmu_clk) begin
        if (!tmu_resetn) begin
            mem_response_accept_count <= 0;
            mem_response_stage_model_count <= 3'd0;
        end else begin
            case ({dut.mem_response_fifo_valid &&
                   dut.mem_response_fifo_ready,
                   dut.mem_response_stage_valid &&
                   dut.cache_mem_read_rready})
                2'b10: begin
                    if (mem_response_stage_model_count == 3'd2) begin
                        $display("FAIL texture clock bridge response stage overflow");
                        $finish;
                    end
                    mem_response_accept_count <= mem_response_accept_count + 1;
                    mem_response_stage_model_count <=
                        mem_response_stage_model_count + 3'd1;
                end
                2'b01: begin
                    if (mem_response_stage_model_count == 3'd0) begin
                        $display("FAIL texture clock bridge response stage underflow");
                        $finish;
                    end
                    mem_response_stage_model_count <=
                        mem_response_stage_model_count - 3'd1;
                end
                2'b11:
                    mem_response_accept_count <= mem_response_accept_count + 1;
                default: begin end
            endcase
        end
        if (tmu_resetn && dut.response_stage_pop &&
            !dut.sample_stage_pop &&
            dut.response_reservation_count == 3'd0) begin
            $display("FAIL texture clock bridge response credit underflow stage_valid=%b cache_rsp=%0d pipe=%0d",
                     dut.response_stage_valid, dut.cache_rsp_valid,
                     dut.cache_response_pipe_valid);
            $finish;
        end
        if (tmu_resetn && !dut.tmu_flush &&
            (dut.cache_response_pipe_valid ||
             dut.response_stage_valid) &&
            dut.response_reservation_count == 3'd0) begin
            $display("FAIL texture clock bridge response barrier lost pipe=%0d stage_valid=%b",
                     dut.cache_response_pipe_valid,
                     dut.response_stage_valid);
            $finish;
        end
        if (tmu_resetn && !dut.tmu_flush &&
            dut.sample_dispatch_permit_q !==
                (!dut.descriptor_commit_pending &&
                 !dut.descriptor_update_tmu &&
                 dut.response_reservation_count < 3'd4)) begin
            $display("FAIL texture clock bridge sample permit state permit=%0d pending=%0d update=%0d reserve=%0d",
                     dut.sample_dispatch_permit_q,
                     dut.descriptor_commit_pending,
                     dut.descriptor_update_tmu,
                     dut.response_reservation_count);
            $finish;
        end
        if (tmu_resetn && !dut.tmu_flush &&
            dut.descriptor_dispatch_permit_q !==
                (!dut.descriptor_commit_pending &&
                 !dut.descriptor_update_tmu &&
                 dut.response_reservation_count == 3'd0)) begin
            $display("FAIL texture clock bridge descriptor permit state permit=%0d pending=%0d update=%0d reserve=%0d",
                     dut.descriptor_dispatch_permit_q,
                     dut.descriptor_commit_pending,
                     dut.descriptor_update_tmu,
                     dut.response_reservation_count);
            $finish;
        end
        if (tmu_resetn && !dut.tmu_flush && dut.sample_stage_pop &&
            (!dut.sample_dispatch_permit_q ||
             !dut.cache_request_ingress_ready_upstream ||
             dut.response_reservation_count >= 3'd4)) begin
            $display("FAIL texture clock bridge unsafe sample dispatch permit=%0d cache_ready=%0d reserve=%0d",
                     dut.sample_dispatch_permit_q,
                     dut.cache_request_ingress_ready_upstream,
                     dut.response_reservation_count);
            $finish;
        end
        if (tmu_resetn && !dut.tmu_flush && dut.request_dispatch_pop &&
            dut.request_dispatch_is_descriptor &&
            !dut.descriptor_dispatch_permit_q) begin
            $display("FAIL texture clock bridge unsafe descriptor dispatch");
            $finish;
        end
    end

    always #4 gpu_clk = ~gpu_clk;
    always #3.333 tmu_clk = ~tmu_clk;

    function [127:0] make_beat;
        input [63:0] byte_addr;
        reg [31:0] word_addr;
        reg [7:0] shade;
        integer byte_index;
        integer word_index;
        integer palette_entry;
        begin
            if (texture_descriptor[127] &&
                byte_addr >= texture_descriptor[63:0] &&
                byte_addr < texture_descriptor[63:0] + 64'd1024) begin
                palette_entry =
                    (byte_addr - texture_descriptor[63:0]) >> 2;
                make_beat = {
                    32'hff00_0000 | (palette_entry + 3),
                    32'hff00_0000 | (palette_entry + 2),
                    32'hff00_0000 | (palette_entry + 1),
                    32'hff00_0000 | palette_entry
                };
            end else if (texture_descriptor[127]) begin
                make_beat = 128'd0;
                for (byte_index = 0; byte_index < 16;
                     byte_index = byte_index + 1)
                    make_beat[byte_index*8 +: 8] =
                        byte_addr - texture_descriptor[63:0] - 64'd1024 +
                        byte_index;
            end else if (grayscale_memory) begin
                word_addr = byte_addr[33:2];
                make_beat = 128'd0;
                for (word_index = 0; word_index < 4;
                     word_index = word_index + 1) begin
                    shade = word_addr[7:0] + word_index;
                    make_beat[word_index*32 +: 32] =
                        {shade, shade, shade, shade};
                end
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

    always @(posedge gpu_clk) begin
        mem_read_grant <= 1'b0;
        mem_read_rvalid <= 1'b0;
        if (mem_read_req && !memory_active) begin
            mem_read_grant <= 1'b1;
            memory_active <= 1'b1;
            memory_addr <= mem_read_addr;
        end else if (memory_active && mem_read_rready) begin
            mem_read_rvalid <= 1'b1;
            mem_read_rdata <= make_beat(memory_addr);
            memory_active <= 1'b0;
        end


        if (gpu_resetn) begin
            timeout_cycles <= timeout_cycles + 1;
            if (timeout_cycles > 20000) begin
                $display("FAIL texture clock bridge timeout req=%0d/%0d rsp=%0d stage=%0d desc=%0d dispatch=%0d/%0d consumer=%0d pending=%0d update=%0d cache=%0d/%0d cache_rsp=%0d pipe=%0d local_rsp_valid=%b reserve=%0d fifo_ready=%0d base=%08x",
                         req_valid, req_ready, rsp_valid,
                         ({1'b0, dut.request_stage_valid0} +
                          {1'b0, dut.request_stage_valid1}),
                         dut.request_stage_is_descriptor,
                         dut.request_dispatch_stage.count_q,
                         dut.request_dispatch_is_descriptor,
                         dut.request_consumer_ready,
                         dut.descriptor_commit_pending,
                         dut.descriptor_update_tmu,
                         dut.cache_request_valid,
                         dut.cache_req_ready,
                         dut.cache_rsp_valid,
                         dut.cache_response_pipe_valid,
                         dut.response_stage_valid,
                         dut.response_reservation_count,
                         dut.response_fifo_write_ready,
                         dut.active_texture_data_base);
                $finish;
            end
        end
    end

    // The timing-local copies must remain protocol-identical. Any divergence
    // would make the ordered queue observe a transfer that the local payload
    // register did not accept, or vice versa.
    always @(posedge tmu_clk) begin
        if (dut.cache_request_resetn &&
            (dut.cache_request_ingress_valid !==
             dut.cache_request_ingress_valid_upstream ||
             dut.cache_request_ingress_ready_local !==
             dut.cache_request_ingress_ready_upstream)) begin
            $display("FAIL texture clock bridge ingress replica mismatch valid=%0d/%0d ready=%0d/%0d",
                     dut.cache_request_ingress_valid,
                     dut.cache_request_ingress_valid_upstream,
                     dut.cache_request_ingress_ready_local,
                     dut.cache_request_ingress_ready_upstream);
            $finish;
        end
        if (dut.cache_request_resetn &&
            dut.request_dispatch_input_ready_local !==
            dut.request_dispatch_input_ready_upstream) begin
            $display("FAIL texture clock bridge dispatch READY replica mismatch local=%0d upstream=%0d",
                     dut.request_dispatch_input_ready_local,
                     dut.request_dispatch_input_ready_upstream);
            $finish;
        end
    end

    mygpu_texture_clock_bridge #(
        .FURY_PROFILE(FURY_PROFILE)
    ) dut (
        .gpu_clk(gpu_clk),
        .gpu_resetn(gpu_resetn),
        .tmu_clk(tmu_clk),
        .tmu_resetn(tmu_resetn),
        .flush(flush),
        .texture_descriptor(texture_descriptor),
        .descriptor_valid(descriptor_valid),
        .descriptor_ready(descriptor_ready),
        .req_valid(req_valid),
        .req_ready(req_ready),
        .req_mask(req_mask),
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
        .debug_hits(),
        .debug_misses(),
        .debug_fills(),
        .debug_flushes(debug_flushes),
        .debug_mshr_allocations(debug_mshr_allocations),
        .debug_mshr_coalesces(debug_mshr_coalesces),
        .debug_hit_under_miss_cycles(debug_hit_under_miss_cycles),
        .debug_mshr_max_occupancy(debug_mshr_max_occupancy)
    );

    generate
        if (FURY_PROFILE != 0) begin : fury_timeout_diagnostics
            reg palette_result_valid_q;
            reg [1:0] palette_result_token_q;
            reg [31:0] palette_read_data_q;
            reg mem_request_pending_q;
            reg [31:0] mem_request_pending_addr_q;

            wire mem_request_accept = dut.cache_mem_read_req &&
                dut.cache_mem_read_grant;
            wire mem_request_enqueue = dut.mem_request_enqueue_valid &&
                dut.mem_request_fifo_write_ready;

            always @(posedge tmu_clk) begin
                if (!tmu_resetn || dut.tmu_flush) begin
                    palette_result_valid_q <= 1'b0;
                    palette_result_token_q <= 2'd0;
                    palette_read_data_q <= 32'd0;
                    mem_request_pending_q <= 1'b0;
                    mem_request_pending_addr_q <= 32'd0;
                end else begin
                    if (dut.mem_request_enqueue_ready !==
                        dut.mem_request_enqueue_ready_replica_unused) begin
                        $display("FAIL Fury memory-request enqueue READY replica mismatch local=%0d replica=%0d",
                                 dut.mem_request_enqueue_ready,
                                 dut.mem_request_enqueue_ready_replica_unused);
                        $finish;
                    end
                    case ({mem_request_accept, mem_request_enqueue})
                        2'b10: begin
                            if (mem_request_pending_q) begin
                                $display("FAIL Fury memory-request enqueue accepted a second blocking request");
                                $finish;
                            end
                            mem_request_pending_q <= 1'b1;
                            mem_request_pending_addr_q <=
                                dut.cache_mem_read_addr;
                        end
                        2'b01: begin
                            if (!mem_request_pending_q ||
                                dut.mem_request_enqueue_data !==
                                    mem_request_pending_addr_q) begin
                                $display("FAIL Fury memory-request enqueue reordered address got=%09x expected=%09x pending=%0d",
                                         dut.mem_request_enqueue_data,
                                         mem_request_pending_addr_q,
                                         mem_request_pending_q);
                                $finish;
                            end
                            mem_request_pending_q <= 1'b0;
                        end
                        2'b11: begin
                            if (!mem_request_pending_q ||
                                dut.mem_request_enqueue_data !==
                                    mem_request_pending_addr_q) begin
                                $display("FAIL Fury memory-request enqueue replacement mismatch got=%09x expected=%09x pending=%0d",
                                         dut.mem_request_enqueue_data,
                                         mem_request_pending_addr_q,
                                         mem_request_pending_q);
                                $finish;
                            end
                            mem_request_pending_q <= 1'b1;
                            mem_request_pending_addr_q <=
                                dut.cache_mem_read_addr;
                        end
                        default: begin end
                    endcase

                    if (dut.fury_profile.texture_cache.
                            palette_capture_valid !==
                        palette_result_valid_q) begin
                        $display("FAIL Fury palette capture valid misaligned result=%0d capture=%0d",
                                 palette_result_valid_q,
                                 dut.fury_profile.texture_cache.
                                     palette_capture_valid);
                        $finish;
                    end
                    if (palette_result_valid_q &&
                        (dut.fury_profile.texture_cache.
                             palette_capture_token !==
                             palette_result_token_q ||
                         dut.fury_profile.texture_cache.
                             palette_capture_data !==
                             palette_read_data_q)) begin
                        $display("FAIL Fury palette capture payload token=%0d/%0d data=%08x/%08x",
                                 dut.fury_profile.texture_cache.
                                     palette_capture_token,
                                 palette_result_token_q,
                                 dut.fury_profile.texture_cache.
                                     palette_capture_data,
                                 palette_read_data_q);
                        $finish;
                    end
                    palette_result_valid_q <=
                        dut.fury_profile.texture_cache.palette_result_valid;
                    palette_result_token_q <=
                        dut.fury_profile.texture_cache.palette_result_token;
                    palette_read_data_q <=
                        dut.fury_profile.texture_cache.palette_read_data;
                end

                if (tmu_resetn && !dut.tmu_flush &&
                    dut.fury_profile.texture_cache.
                        memory_response_command_ready_q !==
                    !dut.fury_profile.texture_cache.
                        memory_response_command_valid) begin
                    $display("FAIL Fury memory response command credit valid=%0d ready=%0d",
                             dut.fury_profile.texture_cache.
                                 memory_response_command_valid,
                             dut.fury_profile.texture_cache.
                                 memory_response_command_ready_q);
                    $finish;
                end
                if (tmu_resetn && !dut.tmu_flush &&
                    dut.fury_profile.texture_cache.
                        memory_response_command_accept &&
                    dut.fury_profile.texture_cache.
                        memory_response_command_valid) begin
                    $display("FAIL Fury memory response command overwrite");
                    $finish;
                end
            end

            always @(posedge gpu_clk) begin
                if (gpu_resetn && timeout_cycles == 20000) begin
                    $display("FURY timeout memory_state=%0d backend_state=%0d contexts=%0d palette_valid=%0d palette_matches=%0d palette_line=%0d palette_word=%0d loaded=%04x/%08x wanted=%04x/%08x descriptor_pipe=%x descriptor_valid=%0d l1_ready=%0d mem_req=%0d grant=%0d rvalid=%0d mem_req_stage=%0d mem_rsp_stage=%0d",
                             dut.fury_profile.texture_cache.memory_state,
                             dut.fury_profile.texture_cache.backend_state,
                             dut.fury_profile.texture_cache.context_count,
                             dut.fury_profile.texture_cache.palette_valid,
                             dut.fury_profile.texture_cache.palette_matches,
                             dut.fury_profile.texture_cache.palette_line,
                             dut.fury_profile.texture_cache.palette_word,
                             dut.fury_profile.texture_cache.palette_loaded_key,
                             dut.fury_profile.texture_cache.palette_loaded_base,
                             dut.fury_profile.texture_cache.texture_palette_key_q,
                             dut.fury_profile.texture_cache.texture_palette_base_addr_q,
                             dut.fury_profile.texture_cache.descriptor_pipeline_valid_q,
                             dut.fury_profile.texture_cache.descriptor_is_valid_q,
                             dut.fury_profile.texture_cache.l1_ready,
                             dut.cache_mem_read_req,
                             dut.cache_mem_read_grant,
                             dut.mem_response_stage_valid,
                             dut.mem_request_stage_valid_q,
                             mem_response_stage_model_count);
                end
            end
        end
    endgenerate

    initial begin
        texture_descriptor[63:0] = 64'h0000_0000_0000_1000;
        texture_descriptor[79:64] = 16'd64;
        texture_descriptor[95:80] = 16'd32;
        texture_descriptor[103:96] = 8'd1;
        texture_descriptor[106:104] = 3'd2;
        texture_descriptor[107] = 1'b0;
        texture_descriptor[109:108] = 2'd1;
        texture_descriptor[111:110] = 2'd1;

        repeat (6) @(posedge gpu_clk);
        gpu_resetn = 1'b1;
        tmu_resetn = 1'b1;

        @(negedge gpu_clk);
        descriptor_valid = 1'b1;
        while (!descriptor_ready) @(negedge gpu_clk);
        @(negedge gpu_clk);
        descriptor_valid = 1'b0;

        while (!req_ready) @(posedge gpu_clk);
        @(negedge gpu_clk);
        req_valid = 1'b1;
        @(negedge gpu_clk);
        req_valid = 1'b0;

        while (!rsp_valid) @(posedge gpu_clk);
        if (rsp_error ||
            rsp_texel0 != (FURY_PROFILE ? 32'h0000_06d0 : 32'h0000_0400) ||
            rsp_texel1 != (FURY_PROFILE ? 32'h0000_0750 : 32'h0000_0480) ||
            rsp_texel2 != (FURY_PROFILE ? 32'h0000_06d4 : 32'h0000_0404) ||
            rsp_texel3 != (FURY_PROFILE ? 32'h0000_0750 : 32'h0000_0480) ||
            !rsp_debug[31]) begin
            $display("FAIL texture clock bridge rsp err=%0d texels=%08x/%08x/%08x/%08x debug=%08x",
                     rsp_error, rsp_texel0, rsp_texel1,
                     rsp_texel2, rsp_texel3, rsp_debug);
            $finish;
        end

        repeat (4) @(posedge gpu_clk);
        if (debug_mshr_allocations == 32'd0 ||
            debug_mshr_max_occupancy == 32'd0) begin
            $display("FAIL texture clock bridge MSHR counters alloc=%0d max=%0d",
                     debug_mshr_allocations, debug_mshr_max_occupancy);
            $finish;
        end

        // Exercise all four response credits with cache-hot requests. This
        // covers concurrent cache contexts and push/pop operation in the
        // TMU-local response staging queue.
        for (burst_request = 0; burst_request < 4;
             burst_request = burst_request + 1) begin
            while (!req_ready) @(posedge gpu_clk);
            @(negedge gpu_clk);
            req_valid = 1'b1;
            @(negedge gpu_clk);
            req_valid = 1'b0;
        end
        burst_response = 0;
        while (burst_response < 4) begin
            @(posedge gpu_clk);
            if (rsp_valid) begin
                if (rsp_error ||
                    rsp_texel0 != (FURY_PROFILE ? 32'h0000_06d0 : 32'h0000_0400) ||
                    rsp_texel1 != (FURY_PROFILE ? 32'h0000_0750 : 32'h0000_0480) ||
                    rsp_texel2 != (FURY_PROFILE ? 32'h0000_06d4 : 32'h0000_0404) ||
                    rsp_texel3 != (FURY_PROFILE ? 32'h0000_0750 : 32'h0000_0480)) begin
                    $display("FAIL texture clock bridge burst rsp=%0d err=%0d texels=%08x/%08x/%08x/%08x",
                             burst_response, rsp_error, rsp_texel0,
                             rsp_texel1, rsp_texel2, rsp_texel3);
                    $finish;
                end
                burst_response = burst_response + 1;
            end
        end

        // Bilinear filtering must use all four taps for every pixel in the
        // quad. A grayscale memory pattern makes the exact 2-D interpolation
        // result unambiguous. The Fury path uses centered texels, so u=v=1/4
        // lies halfway between its first four texels. The legacy sampler's
        // existing coordinate convention remains covered separately.
        @(negedge gpu_clk);
        flush = 1'b1;
        grayscale_memory = 1'b1;
        texture_descriptor = 128'd0;
        texture_descriptor[63:0] = 64'h0000_0000_0000_1000;
        texture_descriptor[79:64] = 16'd4;
        texture_descriptor[95:80] = 16'd4;
        texture_descriptor[103:96] = 8'd1;
        texture_descriptor[106:104] = 3'd1;
        texture_descriptor[107] = 1'b1;
        texture_descriptor[109:108] = 2'd1;
        texture_descriptor[111:110] = 2'd1;
        req_u0 = FURY_PROFILE ? 32'sd8192 : 32'sd4096;
        req_v0 = FURY_PROFILE ? 32'sd8192 : 32'sd4096;
        req_u1 = FURY_PROFILE ? 32'sd8192 : 32'sd4096;
        req_v1 = FURY_PROFILE ? 32'sd8192 : 32'sd4096;
        req_u2 = FURY_PROFILE ? 32'sd8192 : 32'sd4096;
        req_v2 = FURY_PROFILE ? 32'sd8192 : 32'sd4096;
        req_u3 = FURY_PROFILE ? 32'sd8192 : 32'sd4096;
        req_v3 = FURY_PROFILE ? 32'sd8192 : 32'sd4096;
        @(negedge gpu_clk);
        flush = 1'b0;
        descriptor_valid = 1'b1;
        while (!descriptor_ready) @(negedge gpu_clk);
        @(negedge gpu_clk);
        descriptor_valid = 1'b0;
        while (!req_ready) @(posedge gpu_clk);
        @(negedge gpu_clk);
        req_valid = 1'b1;
        @(negedge gpu_clk);
        req_valid = 1'b0;
        while (!rsp_valid) @(posedge gpu_clk);
        if (rsp_error ||
            rsp_texel0 != (FURY_PROFILE ? 32'h2323_2323 : 32'h0303_0303) ||
            rsp_texel1 != (FURY_PROFILE ? 32'h2323_2323 : 32'h0303_0303) ||
            rsp_texel2 != (FURY_PROFILE ? 32'h2323_2323 : 32'h0303_0303) ||
            rsp_texel3 != (FURY_PROFILE ? 32'h2323_2323 : 32'h0303_0303) ||
            (FURY_PROFILE != 0 && !rsp_debug[29])) begin
            $display("FAIL bilinear texture bridge rsp err=%0d texels=%08x/%08x/%08x/%08x debug=%08x",
                     rsp_error, rsp_texel0, rsp_texel1,
                     rsp_texel2, rsp_texel3, rsp_debug);
            $finish;
        end

        if (FURY_PROFILE != 0) begin
            // Actual filtered colors, independently known from the memory
            // pattern: mip0 begins at grayscale32, the final texel is47.
            // Center/left-clamp/right-clamp/negative-clamp must each return
            // exactly one texel, even though all four lanes use LINEAR.
            @(negedge gpu_clk);
            req_u0 = 32'sd4096;
            req_v0 = 32'sd4096;
            req_u1 = 32'sd0;
            req_v1 = 32'sd0;
            req_u2 = 32'sd32768;
            req_v2 = 32'sd32768;
            req_u3 = -32'sd4096;
            req_v3 = -32'sd4096;
            while (!req_ready) @(negedge gpu_clk);
            req_valid = 1'b1;
            @(negedge gpu_clk);
            req_valid = 1'b0;
            while (!rsp_valid) @(posedge gpu_clk);
            if (rsp_error || rsp_texel0 !== 32'h2020_2020 ||
                rsp_texel1 !== 32'h2020_2020 ||
                rsp_texel2 !== 32'h2f2f_2f2f ||
                rsp_texel3 !== 32'h2020_2020 || !rsp_debug[29]) begin
                $display("FAIL centered bilinear texture bridge rsp err=%0d texels=%08x/%08x/%08x/%08x debug=%08x",
                    rsp_error, rsp_texel0, rsp_texel1,
                    rsp_texel2, rsp_texel3, rsp_debug);
                $finish;
            end
        end

        // A large derivative selects the final mip of a 64x32 six-level
        // chain. This checks the mip ROM offset all the way through the TMU.
        @(negedge gpu_clk);
        flush = 1'b1;
        grayscale_memory = 1'b0;
        texture_descriptor = 128'd0;
        texture_descriptor[63:0] = 64'h0000_0000_0000_1000;
        texture_descriptor[79:64] = 16'd64;
        texture_descriptor[95:80] = 16'd32;
        texture_descriptor[103:96] = 8'd6;
        texture_descriptor[106:104] = 3'd2;
        texture_descriptor[107] = 1'b0;
        texture_descriptor[109:108] = 2'd1;
        texture_descriptor[111:110] = 2'd1;
        req_u0 = 32'sd0;
        req_v0 = 32'sd0;
        req_u1 = 32'sd32767;
        req_v1 = 32'sd0;
        req_u2 = 32'sd0;
        req_v2 = 32'sd0;
        req_u3 = 32'sd32767;
        req_v3 = 32'sd0;
        @(negedge gpu_clk);
        flush = 1'b0;
        descriptor_valid = 1'b1;
        while (!descriptor_ready) @(negedge gpu_clk);
        @(negedge gpu_clk);
        descriptor_valid = 1'b0;
        while (!req_ready) @(posedge gpu_clk);
        @(negedge gpu_clk);
        req_valid = 1'b1;
        @(negedge gpu_clk);
        req_valid = 1'b0;
        while (!rsp_valid) @(posedge gpu_clk);
        if (rsp_error ||
            rsp_texel0 != (FURY_PROFILE ? 32'h0000_0410 : 32'h0000_0eb0) ||
            rsp_texel1 != (FURY_PROFILE ? 32'h0000_0411 : 32'h0000_0eb1) ||
            rsp_texel2 != (FURY_PROFILE ? 32'h0000_0410 : 32'h0000_0eb0) ||
            rsp_texel3 != (FURY_PROFILE ? 32'h0000_0411 : 32'h0000_0eb1) ||
            (FURY_PROFILE != 0 && rsp_debug[18:15] != 4'd5)) begin
            $display("FAIL mip texture bridge rsp err=%0d texels=%08x/%08x/%08x/%08x debug=%08x",
                     rsp_error, rsp_texel0, rsp_texel1,
                     rsp_texel2, rsp_texel3, rsp_debug);
            $finish;
        end

        if (FURY_PROFILE != 0) begin
            // Pixel zero is a helper outside coverage. Its deliberately wild
            // UV must neither affect LOD nor produce a sample result.
            @(negedge gpu_clk);
            flush = 1'b1;
            req_mask = 4'b1110;
            req_u0 = -32'sh7000_0000;
            req_v0 = 32'sh7000_0000;
            req_u1 = 32'sd512;
            req_v1 = 32'sd0;
            req_u2 = 32'sd0;
            req_v2 = 32'sd512;
            req_u3 = 32'sd512;
            req_v3 = 32'sd512;
            @(negedge gpu_clk);
            flush = 1'b0;
            descriptor_valid = 1'b1;
            while (!descriptor_ready) @(negedge gpu_clk);
            @(negedge gpu_clk);
            descriptor_valid = 1'b0;
            while (!req_ready) @(posedge gpu_clk);
            @(negedge gpu_clk);
            req_valid = 1'b1;
            @(negedge gpu_clk);
            req_valid = 1'b0;
            while (!rsp_valid) @(posedge gpu_clk);
            if (rsp_error || rsp_texel0 != 32'd0 ||
                rsp_texel1 == 32'd0 || rsp_texel2 == 32'd0 ||
                rsp_texel3 == 32'd0 || rsp_debug[18:15] != 4'd0) begin
                $display("FAIL Fury quad mask/LOD err=%0d texels=%08x/%08x/%08x/%08x debug=%08x",
                         rsp_error, rsp_texel0, rsp_texel1,
                         rsp_texel2, rsp_texel3, rsp_debug);
                $finish;
            end
        end

        @(negedge gpu_clk);
        flush = 1'b1;
        req_mask = 4'b1111;
        req_u0 = 32'sd0;
        req_v0 = 32'sd0;
        req_u1 = 32'sd16384;
        req_v1 = 32'sd0;
        req_u2 = 32'sd0;
        req_v2 = 32'sd1024;
        req_u3 = 32'sd16384;
        req_v3 = 32'sd0;
        texture_descriptor = 128'd0;
        texture_descriptor[63:0] = 64'h0000_0000_0000_8000;
        texture_descriptor[79:64] = 16'd64;
        texture_descriptor[95:80] = 16'd32;
        texture_descriptor[103:96] = 8'd1;
        texture_descriptor[106:104] = 3'd0;
        texture_descriptor[109:108] = 2'd0;
        texture_descriptor[111:110] = 2'd0;
        texture_descriptor[126:112] = 15'h1234;
        texture_descriptor[127] = 1'b1;
        @(negedge gpu_clk);
        flush = 1'b0;
        descriptor_valid = 1'b1;
        while (!descriptor_ready) @(negedge gpu_clk);
        @(negedge gpu_clk);
        descriptor_valid = 1'b0;
        while (!req_ready) @(posedge gpu_clk);
        @(negedge gpu_clk);
        req_valid = 1'b1;
        @(negedge gpu_clk);
        req_valid = 1'b0;
        while (!rsp_valid) @(posedge gpu_clk);
        if (rsp_error ||
            rsp_texel0 != (FURY_PROFILE ? 32'hff00_00d0 : 32'hff00_0000) ||
            rsp_texel1 != (FURY_PROFILE ? 32'hff00_0050 : 32'hff00_0080) ||
            rsp_texel2 != (FURY_PROFILE ? 32'hff00_00d4 : 32'hff00_0004) ||
            rsp_texel3 != (FURY_PROFILE ? 32'hff00_0050 : 32'hff00_0080)) begin
            $display("FAIL INDEX8 texture clock bridge rsp err=%0d texels=%08x/%08x/%08x/%08x",
                     rsp_error, rsp_texel0, rsp_texel1,
                     rsp_texel2, rsp_texel3);
            $finish;
        end

        // Fill the TMU-local response queue while its consumer is stalled. Count
        // accepted valid/ready transfers at the bridge boundary rather than
        // depending on the FIFO's private storage implementation.
        while (mem_response_stage_model_count != 3'd0 ||
               dut.mem_response_stage_valid) @(posedge tmu_clk);
        force dut.cache_mem_read_rready = 1'b0;
        force dut.mem_response_fifo_valid = 1'b1;
        force dut.mem_response_fifo_data =
            {2'b10, 128'h01234567_89abcdef_00112233_44556677};
        mem_response_accept_before = mem_response_accept_count;
        repeat (5) @(posedge tmu_clk);
        if (mem_response_stage_model_count != 3'd2 ||
            mem_response_accept_count - mem_response_accept_before != 2 ||
            dut.mem_response_fifo_ready != 1'b0) begin
            $display("FAIL registered response credit count=%0d accepted=%0d ready=%0d",
                     mem_response_stage_model_count,
                     mem_response_accept_count - mem_response_accept_before,
                     dut.mem_response_fifo_ready);
            $finish;
        end
        release dut.mem_response_fifo_data;
        release dut.mem_response_fifo_valid;
        release dut.cache_mem_read_rready;

        repeat (4) @(posedge gpu_clk);
        if (debug_flushes == 32'd0 || debug_mshr_allocations == 32'd0) begin
            $display("FAIL texture bridge counters lost across flush flushes=%0d alloc=%0d",
                     debug_flushes, debug_mshr_allocations);
            $finish;
        end

        $display("PASS asynchronous ARGB/INDEX8 125 MHz raster to 150 MHz TMU bridge");
        $finish;
    end
endmodule

module tb_mygpu_fury_texture_clock_bridge;
    tb_mygpu_texture_clock_bridge #(
        .FURY_PROFILE(1)
    ) testbench ();
endmodule
