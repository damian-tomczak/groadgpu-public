`timescale 1ps / 1ps

module tb_mygpu_palette_burst_cdc #(
    parameter integer GPU_HALF_PS = 1250,
    parameter integer TMU_HALF_PS = 1042
);
    reg gpu_clk = 1'b0;
    reg tmu_clk = 1'b0;
    always #(GPU_HALF_PS) gpu_clk = ~gpu_clk;
    always #(TMU_HALF_PS) tmu_clk = ~tmu_clk;

    reg gpu_resetn = 1'b0;
    reg tmu_resetn = 1'b0;
    reg flush = 1'b0;
    reg [127:0] texture_descriptor = 128'd0;
    reg descriptor_valid = 1'b0;
    wire descriptor_ready;
    reg req_valid = 1'b0;
    wire req_ready;
    wire rsp_valid;
    wire rsp_error;
    wire [31:0] rsp_texel0;
    wire [31:0] rsp_texel1;
    wire [31:0] rsp_texel2;
    wire [31:0] rsp_texel3;

    wire mem_read_req;
    wire [63:0] mem_read_addr;
    wire [7:0] mem_read_len;
    wire mem_read_grant;
    reg [127:0] mem_read_rdata = 128'd0;
    reg [1:0] mem_read_rresp = 2'b00;
    reg mem_read_rlast = 1'b0;
    reg mem_read_rvalid = 1'b0;
    wire mem_read_rready;

    reg block_grant = 1'b0;
    reg bus_active = 1'b0;
    reg [63:0] bus_addr = 64'd0;
    reg [7:0] bus_len = 8'd0;
    reg [7:0] bus_beat = 8'd0;
    reg inject_error = 1'b0;
    reg error_emitted = 1'b0;
    integer gpu_cycles = 0;
    integer palette_requests = 0;
    integer accepted_beats = 0;
    integer stalled_beats = 0;
    integer cancelled_beats = 0;
    integer responses = 0;
    reg response_stalled = 1'b0;
    reg [130:0] stalled_response;
    reg request_stalled = 1'b0;
    reg [71:0] stalled_request;

    assign mem_read_grant = gpu_resetn && !block_grant &&
        !bus_active && gpu_cycles % 4 != 0;

    function automatic [31:0] palette_color;
        input [63:0] base;
        input integer entry;
        begin
            palette_color = 32'hff00_0000 |
                ({28'd0, base[15:12]} << 16) |
                ((entry & 255) << 8) | ((entry ^ 90) & 255);
        end
    endfunction

    function automatic [127:0] memory_beat;
        input [63:0] addr;
        integer word_index;
        integer entry;
        reg [63:0] resource_base;
        begin
            resource_base = {addr[63:12], 12'd0};
            memory_beat = {16{8'h55}};
            if (addr[11:0] < 12'd1024) begin
                for (word_index = 0; word_index < 4;
                     word_index = word_index + 1) begin
                    entry = (addr[11:0] >> 2) + word_index;
                    memory_beat[word_index*32 +: 32] =
                        palette_color(resource_base, entry);
                end
            end
        end
    endfunction

    // Address and response payloads are held through every blocked transfer.
    // The four-entry response FIFO must backpressure a 64-beat palette read.
    always @(posedge gpu_clk) begin
        if (!gpu_resetn) begin
            bus_active <= 1'b0;
            mem_read_rvalid <= 1'b0;
            mem_read_rlast <= 1'b0;
            error_emitted <= 1'b0;
            gpu_cycles <= 0;
            palette_requests <= 0;
            accepted_beats <= 0;
            stalled_beats <= 0;
            responses <= 0;
            response_stalled <= 1'b0;
            request_stalled <= 1'b0;
        end else begin
            gpu_cycles <= gpu_cycles + 1;
            if (request_stalled &&
                (!mem_read_req ||
                 {mem_read_len, mem_read_addr} !== stalled_request))
                $fatal(1, "CDC memory request changed while waiting for grant");
            request_stalled <= mem_read_req && !mem_read_grant;
            stalled_request <= {mem_read_len, mem_read_addr};
            if (response_stalled &&
                (!mem_read_rvalid ||
                 {mem_read_rlast, mem_read_rresp, mem_read_rdata} !==
                    stalled_response))
                $fatal(1, "CDC memory response changed under backpressure");
            response_stalled <= mem_read_rvalid && !mem_read_rready;
            stalled_response <=
                {mem_read_rlast, mem_read_rresp, mem_read_rdata};
            if (mem_read_rvalid && !mem_read_rready)
                stalled_beats <= stalled_beats + 1;
            if (rsp_valid)
                responses <= responses + 1;

            if (mem_read_req && mem_read_grant) begin
                if (mem_read_addr[3:0] != 4'd0 ||
                    {1'b0, mem_read_addr[11:0]} +
                    ({5'd0, mem_read_len} + 13'd1) * 13'd16 > 13'd4096)
                    $fatal(1, "CDC memory request alignment/page violation");
                if (mem_read_addr[11:0] < 12'd1024) begin
                    if (mem_read_addr[11:0] != 12'd0 || mem_read_len != 8'd63)
                        $fatal(1, "CDC palette was not a complete 64-beat burst");
                    palette_requests <= palette_requests + 1;
                end else if (mem_read_len != 8'd0)
                    $fatal(1, "CDC texel miss requested multiple beats");
                bus_active <= 1'b1;
                bus_addr <= mem_read_addr;
                bus_len <= mem_read_len;
                bus_beat <= 8'd0;
            end
            if (mem_read_rvalid && mem_read_rready) begin
                accepted_beats <= accepted_beats + 1;
                mem_read_rvalid <= 1'b0;
                if (mem_read_rlast)
                    bus_active <= 1'b0;
                else
                    bus_beat <= bus_beat + 8'd1;
            end else if (bus_active && !mem_read_rvalid &&
                         gpu_cycles % 3 != 0) begin
                mem_read_rvalid <= 1'b1;
                mem_read_rdata <= memory_beat(bus_addr + bus_beat * 64'd16);
                mem_read_rlast <= bus_beat == bus_len;
                mem_read_rresp <= 2'b00;
                if (inject_error && !error_emitted &&
                    bus_len == 8'd63 && bus_beat == 8'd20) begin
                    mem_read_rresp <= 2'b10;
                    error_emitted <= 1'b1;
                end
            end
        end
    end

    always @(posedge tmu_clk) begin
        if (!tmu_resetn)
            cancelled_beats <= 0;
        else if (dut.fury_profile.texture_cache.memory_state == 4'd14 &&
                 dut.fury_profile.texture_cache.memory_response_command_consume)
            cancelled_beats <= cancelled_beats + 1;
    end

    mygpu_texture_clock_bridge #(
        .FURY_PROFILE(1),
        .MEM_REQUEST_FIFO_ADDR_WIDTH(2),
        .MEM_RESPONSE_FIFO_ADDR_WIDTH(2)
    ) dut (
        .gpu_clk(gpu_clk), .gpu_resetn(gpu_resetn),
        .tmu_clk(tmu_clk), .tmu_resetn(tmu_resetn), .flush(flush),
        .texture_descriptor(texture_descriptor),
        .descriptor_valid(descriptor_valid), .descriptor_ready(descriptor_ready),
        .req_valid(req_valid), .req_ready(req_ready), .req_mask(4'b1111),
        .req_u0(32'sd0), .req_v0(32'sd0),
        .req_u1(32'sd0), .req_v1(32'sd0),
        .req_u2(32'sd0), .req_v2(32'sd0),
        .req_u3(32'sd0), .req_v3(32'sd0),
        .rsp_valid(rsp_valid), .rsp_error(rsp_error),
        .rsp_texel0(rsp_texel0), .rsp_texel1(rsp_texel1),
        .rsp_texel2(rsp_texel2), .rsp_texel3(rsp_texel3),
        .rsp_debug(),
        .mem_read_req(mem_read_req), .mem_read_addr(mem_read_addr),
        .mem_read_len(mem_read_len), .mem_read_grant(mem_read_grant),
        .mem_read_rdata(mem_read_rdata), .mem_read_rresp(mem_read_rresp),
        .mem_read_rlast(mem_read_rlast), .mem_read_rvalid(mem_read_rvalid),
        .mem_read_rready(mem_read_rready),
        .debug_hits(), .debug_misses(), .debug_fills(), .debug_flushes(),
        .debug_mshr_allocations(), .debug_mshr_coalesces(),
        .debug_hit_under_miss_cycles(), .debug_mshr_max_occupancy()
    );

    task automatic reset_domains;
        begin
            @(negedge gpu_clk);
            gpu_resetn = 1'b0;
            tmu_resetn = 1'b0;
            flush = 1'b0;
            descriptor_valid = 1'b0;
            req_valid = 1'b0;
            block_grant = 1'b0;
            inject_error = 1'b0;
            repeat (12) @(negedge gpu_clk);
            gpu_resetn = 1'b1;
            tmu_resetn = 1'b1;
            repeat (12) @(negedge gpu_clk);
        end
    endtask

    task automatic send_descriptor;
        input [63:0] base;
        begin
            @(negedge gpu_clk);
            texture_descriptor = 128'd0;
            texture_descriptor[63:0] = base;
            texture_descriptor[79:64] = 16'd4;
            texture_descriptor[95:80] = 16'd4;
            texture_descriptor[103:96] = 8'd1;
            texture_descriptor[126:112] = base[26:12];
            texture_descriptor[127] = 1'b1;
            descriptor_valid = 1'b1;
            while (!descriptor_ready) @(negedge gpu_clk);
            @(negedge gpu_clk);
            descriptor_valid = 1'b0;
        end
    endtask

    task automatic flush_cache;
        begin
            @(negedge gpu_clk);
            flush = 1'b1;
            @(negedge gpu_clk);
            flush = 1'b0;
            wait (dut.tmu_flush);
            @(negedge tmu_clk);
            wait (!dut.tmu_flush);
            @(negedge tmu_clk);
        end
    endtask

    task automatic check_palette;
        input [63:0] base;
        integer entry;
        integer cycles;
        begin
            cycles = 0;
            while (!(dut.fury_profile.texture_cache.palette_valid &&
                     dut.fury_profile.texture_cache.palette_loaded_base ==
                        base[31:0])) begin
                @(negedge tmu_clk);
                cycles = cycles + 1;
                if (cycles > 20000)
                    $fatal(1, "CDC palette timeout state=%0d active=%0d req=%0d grants=%0d beats=%0d",
                        dut.fury_profile.texture_cache.memory_state,
                        dut.fury_profile.texture_cache.memory_transaction_active,
                        mem_read_req, palette_requests, accepted_beats);
            end
            for (entry = 0; entry < 256; entry = entry + 1)
                if (dut.fury_profile.texture_cache.palette_ram.memory[entry] !==
                    palette_color(base, entry))
                    $fatal(1, "CDC palette mismatch entry=%0d got=%08x expected=%08x",
                        entry,
                        dut.fury_profile.texture_cache.palette_ram.memory[entry],
                        palette_color(base, entry));
        end
    endtask

    task automatic check_sample;
        input [63:0] base;
        reg [31:0] expected;
        integer cycles;
        begin
            expected = palette_color(base, 85);
            @(negedge gpu_clk);
            req_valid = 1'b1;
            while (!req_ready) @(negedge gpu_clk);
            @(negedge gpu_clk);
            req_valid = 1'b0;
            cycles = 0;
            while (!rsp_valid) begin
                @(negedge gpu_clk);
                cycles = cycles + 1;
                if (cycles > 20000)
                    $fatal(1, "CDC INDEX8 response timeout");
            end
            if (rsp_error || rsp_texel0 !== expected ||
                rsp_texel1 !== expected || rsp_texel2 !== expected ||
                rsp_texel3 !== expected)
                $fatal(1, "CDC INDEX8 output mismatch err=%0d got=%08x/%08x/%08x/%08x expected=%08x",
                    rsp_error, rsp_texel0, rsp_texel1,
                    rsp_texel2, rsp_texel3, expected);
            repeat (30) @(negedge gpu_clk);
            if (responses != 1)
                $fatal(1, "CDC duplicate or stale response count=%0d", responses);
        end
    endtask

    integer stall_total;
    initial begin
        stall_total = 0;
        reset_domains();
        send_descriptor(64'h4000);
        check_palette(64'h4000);
        check_sample(64'h4000);
        if (palette_requests != 1 || accepted_beats != 65)
            $fatal(1, "CDC ordinary palette transaction count mismatch");
        stall_total = stall_total + stalled_beats;

        // The TMU has granted locally while its command is still queued.
        // Flush then release CDC admission and verify all old beats drain.
        reset_domains();
        block_grant = 1'b1;
        force dut.mem_request_fifo_write_ready = 1'b0;
        send_descriptor(64'h4000);
        wait (dut.fury_profile.texture_cache.memory_transaction_active);
        flush_cache();
        if (!dut.mem_request_enqueue_valid ||
            dut.fury_profile.texture_cache.memory_state != 4'd14)
            $fatal(1, "CDC flush discarded the locally granted memory request");
        release dut.mem_request_fifo_write_ready;
        wait (mem_read_req);
        if (mem_read_addr != 64'h4000 || mem_read_len != 8'd63)
            $fatal(1, "CDC queued request changed after flush");
        @(negedge gpu_clk);
        block_grant = 1'b0;
        wait (cancelled_beats == 64 &&
              !dut.fury_profile.texture_cache.memory_transaction_active);
        repeat (100) @(negedge tmu_clk);
        if (palette_requests != 1 || accepted_beats != 64 ||
            dut.fury_profile.texture_cache.palette_valid ||
            dut.cache_req_ready)
            $fatal(1, "CDC flush gap relaunched the old descriptor palette");
        send_descriptor(64'h8000);
        check_palette(64'h8000);
        check_sample(64'h8000);
        if (cancelled_beats != 64 || palette_requests != 2 ||
            accepted_beats != 129)
            $fatal(1, "CDC queued-flush drain mismatch cancel=%0d bursts=%0d beats=%0d",
                cancelled_beats, palette_requests, accepted_beats);
        stall_total = stall_total + stalled_beats;

        // Flush with a real burst and queued response beats already active.
        reset_domains();
        send_descriptor(64'h4000);
        wait (accepted_beats >= 10);
        flush_cache();
        send_descriptor(64'hc000);
        check_palette(64'hc000);
        check_sample(64'hc000);
        if (cancelled_beats == 0 || palette_requests != 2 ||
            accepted_beats != 129)
            $fatal(1, "CDC in-flight flush did not drain and refill cleanly");
        stall_total = stall_total + stalled_beats;

        reset_domains();
        inject_error = 1'b1;
        send_descriptor(64'h4000);
        check_palette(64'h4000);
        check_sample(64'h4000);
        if (!error_emitted || palette_requests != 2 || accepted_beats != 129)
            $fatal(1, "CDC middle-beat error did not drain before retry");
        stall_total = stall_total + stalled_beats;
        if (stall_total == 0)
            $fatal(1, "CDC test did not exercise response backpressure");
        $display("PASS palette burst CDC words=1024 cases=4 backpressure_cycles=%0d gpu_half_ps=%0d tmu_half_ps=%0d",
            stall_total, GPU_HALF_PS, TMU_HALF_PS);
        $finish;
    end

    initial begin
        #1000000000;
        $fatal(1, "CDC palette regression exceeded global timeout");
    end
endmodule
