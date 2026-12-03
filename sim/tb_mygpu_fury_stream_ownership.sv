`timescale 1ns / 1ps

// Synthetic handoff verification complements the end-to-end overlap bench.
// Injecting at the lookup/filter boundary exercises II=1 completion ownership,
// including cases hidden by the production L1's current slower pixel cadence.
module tb_mygpu_fury_stream_ownership;
    reg clk = 0;
    always #4 clk = ~clk;
    reg resetn = 0;
    reg flush = 0;
    reg inject_valid = 0;
    reg inject_linear = 0;
    reg [1:0] inject_slot = 0;
    reg [1:0] inject_pixel = 0;
    reg [7:0] inject_frac_x = 0;
    reg [7:0] inject_frac_y = 0;
    reg [31:0] inject_tap0 = 0;
    reg [31:0] inject_tap1 = 0;
    reg [31:0] inject_tap2 = 0;
    reg [31:0] inject_tap3 = 0;
    wire inject_fire = inject_valid && dut.filter_input_ready;
    wire rsp_valid, rsp_error;
    wire [31:0] rsp_texel0, rsp_texel1, rsp_texel2, rsp_texel3;
    reg [31:0] expected [0:7][0:3];
    reg expected_error [0:7];
    integer response_index = 0;
    integer cycle = 0;
    integer accepted = 0;
    integer committed = 0;
    integer adjacent_same_slot = 0;
    integer error_pending_stalls = 0;
    integer retired_while_other_active = 0;
    integer wave, slot, pixel;
    reg previous_commit = 0;
    reg [1:0] previous_slot = 0;

    mygpu_fury_texture_unit #(.CACHE_INDEX_WIDTH(3)) dut (
        .clk(clk), .resetn(resetn), .flush(flush), .descriptor_update(1'b0),
        .texture_base_addr(32'h1000), .texture_indexed(1'b0),
        .texture_palette_base_addr(32'h8000), .texture_palette_key(15'd0),
        .texture_width(32'd4), .texture_height(32'd4),
        .texture_stride_bytes(32'd16), .texture_mip_level_count(8'd1),
        .texture_min_filter(3'd0), .texture_mag_filter_linear(1'b1),
        .texture_wrap_s(2'd1), .texture_wrap_t(2'd1),
        .req_valid(1'b0), .req_ready(), .req_mask(4'd0),
        .req_fast_nearest(1'b0),
        .req_u0(32'd0), .req_v0(32'd0), .req_u1(32'd0), .req_v1(32'd0),
        .req_u2(32'd0), .req_v2(32'd0), .req_u3(32'd0), .req_v3(32'd0),
        .rsp_valid(rsp_valid), .rsp_error(rsp_error),
        .rsp_texel0(rsp_texel0), .rsp_texel1(rsp_texel1),
        .rsp_texel2(rsp_texel2), .rsp_texel3(rsp_texel3), .rsp_debug(),
        .mem_read_req(), .mem_read_addr(), .mem_read_len(),
        .mem_read_grant(1'b0),
        .mem_read_rdata(128'd0), .mem_read_rresp(2'd0),
        .mem_read_rvalid(1'b0), .mem_read_rlast(1'b1),
        .mem_read_rready(),
        .debug_hits(), .debug_misses(), .debug_fills(), .debug_flushes(),
        .debug_mshr_allocations(), .debug_mshr_coalesces(),
        .debug_hit_under_miss_cycles(), .debug_mshr_max_occupancy()
    );

    function automatic [31:0] lerp(input [31:0] a, input [31:0] b,
                                   input integer fraction);
        integer channel, value;
        begin
            for (channel = 0; channel < 4; channel = channel + 1) begin
                value = a[channel*8 +: 8]*(256-fraction) +
                        b[channel*8 +: 8]*fraction + 128;
                lerp[channel*8 +: 8] = value >> 8;
            end
        end
    endfunction

    task automatic fail(input string reason);
        begin
            $display("FAIL Fury stream ownership cycle=%0d %s", cycle, reason);
            $fatal(1);
        end
    endtask

    always @(posedge clk) begin
        cycle = cycle + 1;
        if (resetn && !flush) begin
            if (inject_fire) accepted = accepted + 1;
            if (dut.backend_commit_valid) begin
                committed = committed + 1;
                if (previous_commit && previous_slot == dut.backend_commit_slot)
                    adjacent_same_slot = adjacent_same_slot + 1;
            end
            previous_commit = dut.backend_commit_valid;
            previous_slot = dut.backend_commit_slot;
            if (dut.context_error[dut.head_slot] &&
                dut.context_ready[dut.head_slot] &&
                dut.filter_pending[dut.head_slot] != 0) begin
                error_pending_stalls = error_pending_stalls + 1;
                if (dut.response_retire) fail("fault retired pending head");
            end
            if (dut.response_retire && dut.filter_any_active)
                retired_while_other_active = retired_while_other_active + 1;
        end
        #1;
        if (rsp_valid) begin
            if (response_index >= 8 || rsp_error !== expected_error[response_index])
                fail("response order or fault flag");
            if (rsp_texel0 !== expected[response_index][0] ||
                rsp_texel1 !== expected[response_index][1] ||
                rsp_texel2 !== expected[response_index][2] ||
                rsp_texel3 !== expected[response_index][3]) begin
                $display("response=%0d got=%08x %08x %08x %08x",
                         response_index, rsp_texel0, rsp_texel1,
                         rsp_texel2, rsp_texel3);
                fail("result ownership or rounding");
            end
            response_index = response_index + 1;
        end
        if (cycle > 2000) fail("timeout");
    end

    task automatic inject(input integer identity, input integer linear_filter);
        begin
            @(negedge clk);
            inject_valid = 1;
            inject_linear = linear_filter;
            inject_slot = slot;
            inject_pixel = pixel;
            inject_frac_x = identity * 53;
            inject_frac_y = identity * 79;
            inject_tap0 = 32'hff00_7f80 ^ (identity * 32'h3311_171b);
            inject_tap1 = 32'h00ff_807f ^ (identity * 32'h1731_293b);
            inject_tap2 = 32'h7f80_00ff ^ (identity * 32'h4731_1553);
            inject_tap3 = 32'h807f_ff00 ^ (identity * 32'h1925_4137);
            dut.active_tap[0] = inject_tap0;
            dut.active_tap[1] = inject_tap1;
            dut.active_tap[2] = inject_tap2;
            dut.active_tap[3] = inject_tap3;
            expected[wave*4+slot][pixel] = linear_filter ?
                lerp(lerp(inject_tap0, inject_tap1, inject_frac_x),
                     lerp(inject_tap2, inject_tap3, inject_frac_x),
                     inject_frac_y) : inject_tap0;
            @(posedge clk);
            while (!dut.filter_input_ready) @(posedge clk);
        end
    endtask

    initial begin
        force dut.backend_state = 4'd0;
        force dut.address_stage_consume = 1'b0;
        force dut.filter_stage_take = inject_fire;
        force dut.active_slot = inject_slot;
        force dut.active_pixel = inject_pixel;
        force dut.active_linear = inject_linear;
        force dut.active_frac_x = inject_frac_x;
        force dut.active_frac_y = inject_frac_y;
        repeat (4) @(negedge clk);
        resetn = 1;
        for (wave = 0; wave < 2; wave = wave + 1) begin
            // Deposit legitimate allocated context state, then leave updates
            // to the DUT's normal ownership, completion and retirement logic.
            @(negedge clk);
            dut.context_count = 4;
            dut.context_ready = 0;
            dut.context_error = wave == 0 ? 4'h1 : 4'h0;
            for (slot = 0; slot < 4; slot = slot + 1) begin
                dut.context_mask[slot] = 4'hf;
                dut.context_done_mask[slot] = 0;
                dut.context_linear[slot] = ((slot + wave) % 2) == 0;
                expected_error[wave*4+slot] = wave == 0 && slot == 0;
            end
            for (slot = 0; slot < 4; slot = slot + 1) begin
                for (pixel = 0; pixel < 4; pixel = pixel + 1)
                    inject(wave*16 + slot*4 + pixel,
                           ((slot + wave) % 2) == 0);
                if (wave == 0 && slot == 0) begin
                    @(negedge clk);
                    inject_valid = 0;
                    // A later failing pixel may mark the context ready early.
                    // This synthetic event isolates the retirement invariant.
                    dut.context_ready = dut.context_ready | 4'h1;
                end
            end
            @(negedge clk);
            inject_valid = 0;
            while (response_index != (wave+1)*4) @(negedge clk);
            repeat (8) @(negedge clk);
        end
        if (accepted != 32 || committed != accepted)
            fail("accept/commit accounting");
        if (adjacent_same_slot < 8) fail("consecutive mask forwarding absent");
        if (error_pending_stalls == 0) fail("early fault ownership untested");
        if (retired_while_other_active == 0)
            fail("per-context retirement not exercised");
        $display("PASS Fury stream ownership accepted=%0d committed=%0d responses=%0d adjacent_same_slot=%0d early_fault_stalls=%0d retire_other_active=%0d",
                 accepted, committed, response_index, adjacent_same_slot,
                 error_pending_stalls, retired_while_other_active);
        $finish;
    end
endmodule
