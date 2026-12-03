`timescale 1ns / 1ps
`include "profile_fixture.svh"

// Functional full-core replay. The bounded AXI memory model is intentionally
// explicit and configurable. It is not a calibrated model of the board MIG.
module tb_mygpu_trace_profile #(
    parameter integer READ_LATENCY = 32,
    parameter integer RANDOM_STALLS = 0,
    parameter integer RANDOM_SEED = 32'h31415926,
    parameter integer MAX_CYCLES = 60000000
);
    localparam integer FRAME_WORDS = 640 * 368 / 4;
    localparam integer PRESENT_WORDS = 640 * 360 / 4;
    localparam integer SETUP_WORDS = 16 * 1024 * 1024 / 16;
    localparam integer LIST_WORDS = 32 * 1024 * 1024 / 16;
    localparam [63:0] COMMAND_BASE = 64'h08000000;
    localparam [63:0] VERTEX_BASE = 64'h10000000;
    localparam [63:0] DRAW_BASE = 64'h11000000;
    localparam [63:0] FRAME_BASE = 64'h90000000;
    localparam [63:0] SETUP_BASE = 64'h91000000;
    localparam [63:0] DESCRIPTOR_BASE = 64'h92000000;
    localparam [63:0] PRESENT_BASE = 64'h93000000;
    localparam [63:0] LIST_BASE = 64'h95000000;
    localparam [63:0] TEXTURE_BASE = 64'h98000000;
    localparam [63:0] CONTROL_BASE = 64'h00ff0000;

    reg control_clk = 0, gpu_clk = 0, tmu_clk = 0;
    reg control_resetn = 0, gpu_resetn = 0, tmu_resetn = 0;
    always #2.000 control_clk = ~control_clk;
    always #1.250 gpu_clk = ~gpu_clk;
    initial begin #0.417; forever #1.041667 tmu_clk = ~tmu_clk; end

    reg [63:0] control_awaddr = 0;
    reg [127:0] control_wdata = 0;
    reg [15:0] control_wstrb = 0;
    reg control_awvalid = 0, control_wvalid = 0, control_bready = 0;
    wire control_awready, control_wready, control_bvalid;
    wire [5:0] control_bid;
    wire [1:0] control_bresp;
    wire [3:0] arid, awid;
    wire [63:0] araddr, awaddr;
    wire [7:0] arlen, awlen;
    wire [2:0] arsize, awsize;
    wire [1:0] arburst, awburst;
    wire arvalid, arready, rready, awvalid, awready, wvalid, wready;
    wire bready, wlast;
    wire [127:0] wdata;
    wire [15:0] wstrb;
    reg [3:0] rid = 0, bid = 0;
    reg [127:0] rdata = 0;
    reg rvalid = 0, rlast = 0, bvalid = 0;

    reg [127:0] commands[0:`PROFILE_COMMAND_WORDS-1];
    reg [127:0] vertices[0:`PROFILE_VERTEX_WORDS-1];
    reg [127:0] draws[0:`PROFILE_DRAW_WORDS-1];
    reg [127:0] descriptors[0:`PROFILE_DESCRIPTOR_WORDS-1];
    reg [127:0] textures[0:`PROFILE_TEXTURE_WORDS-1];
    reg [127:0] framebuffer[0:FRAME_WORDS-1];
    reg [127:0] presentbuffer[0:PRESENT_WORDS-1];
    reg [127:0] setup_memory[0:SETUP_WORDS-1];
    reg [127:0] list_memory[0:LIST_WORDS-1];

    mygpu_raster_core #(
        .GPU_CLOCK_HZ(400000000), .TMU_CLOCK_HZ(480000000),
        .FURY_PROFILE(1), .CORRUPTION_DIAGNOSTICS(0)
    ) dut (
        .s_axi_aclk(control_clk), .s_axi_aresetn(control_resetn),
        .gpu_clk(gpu_clk), .gpu_resetn(gpu_resetn),
        .tmu_clk(tmu_clk), .tmu_resetn(tmu_resetn),
        .s_axi_awid(6'd1), .s_axi_awaddr(control_awaddr), .s_axi_awlen(8'd0),
        .s_axi_awsize(3'd2), .s_axi_awburst(2'd1), .s_axi_awlock(1'b0),
        .s_axi_awcache(4'd0), .s_axi_awprot(3'd0), .s_axi_awqos(4'd0),
        .s_axi_awvalid(control_awvalid), .s_axi_awready(control_awready),
        .s_axi_wdata(control_wdata), .s_axi_wstrb(control_wstrb),
        .s_axi_wlast(1'b1), .s_axi_wvalid(control_wvalid),
        .s_axi_wready(control_wready), .s_axi_bid(control_bid),
        .s_axi_bresp(control_bresp), .s_axi_bvalid(control_bvalid),
        .s_axi_bready(control_bready),
        .s_axi_arid(6'd2), .s_axi_araddr(64'd0), .s_axi_arlen(8'd0),
        .s_axi_arsize(3'd2), .s_axi_arburst(2'd1), .s_axi_arlock(1'b0),
        .s_axi_arcache(4'd0), .s_axi_arprot(3'd0), .s_axi_arqos(4'd0),
        .s_axi_arvalid(1'b0), .s_axi_rready(1'b0),
        .m_axi_arid(arid), .m_axi_araddr(araddr), .m_axi_arlen(arlen),
        .m_axi_arsize(arsize), .m_axi_arburst(arburst),
        .m_axi_arvalid(arvalid), .m_axi_arready(arready),
        .m_axi_rid(rid), .m_axi_rdata(rdata), .m_axi_rresp(2'd0),
        .m_axi_rlast(rlast), .m_axi_rvalid(rvalid), .m_axi_rready(rready),
        .m_axi_awid(awid), .m_axi_awaddr(awaddr), .m_axi_awlen(awlen),
        .m_axi_awsize(awsize), .m_axi_awburst(awburst),
        .m_axi_awvalid(awvalid), .m_axi_awready(awready),
        .m_axi_wdata(wdata), .m_axi_wstrb(wstrb), .m_axi_wlast(wlast),
        .m_axi_wvalid(wvalid), .m_axi_wready(wready),
        .m_axi_bid(bid), .m_axi_bresp(2'd0),
        .m_axi_bvalid(bvalid), .m_axi_bready(bready)
    );

    function automatic [127:0] read_memory(input reg [63:0] address);
        reg [127:0] value;
        begin
            if (address[3:0] != 0)
                $fatal(1, "unaligned AXI address %h", address);
            if (address >= COMMAND_BASE && address < COMMAND_BASE + `PROFILE_COMMAND_WORDS * 16)
                value = commands[(address-COMMAND_BASE)/16];
            else if (address >= VERTEX_BASE && address < VERTEX_BASE + `PROFILE_VERTEX_WORDS * 16)
                value = vertices[(address-VERTEX_BASE)/16];
            else if (address >= DRAW_BASE && address < DRAW_BASE + `PROFILE_DRAW_WORDS * 16)
                value = draws[(address-DRAW_BASE)/16];
            else if (address >= FRAME_BASE && address < FRAME_BASE + FRAME_WORDS * 16)
                value = framebuffer[(address-FRAME_BASE)/16];
            else if (address >= SETUP_BASE && address < SETUP_BASE + SETUP_WORDS * 16)
                value = setup_memory[(address-SETUP_BASE)/16];
            else if (address >= DESCRIPTOR_BASE && address < DESCRIPTOR_BASE + `PROFILE_DESCRIPTOR_WORDS * 16)
                value = descriptors[(address-DESCRIPTOR_BASE)/16];
            else if (address >= PRESENT_BASE && address < PRESENT_BASE + PRESENT_WORDS * 16)
                value = presentbuffer[(address-PRESENT_BASE)/16];
            else if (address >= LIST_BASE && address < LIST_BASE + LIST_WORDS * 16)
                value = list_memory[(address-LIST_BASE)/16];
            else if (address >= TEXTURE_BASE && address < TEXTURE_BASE + `PROFILE_TEXTURE_WORDS * 16)
                value = textures[(address-TEXTURE_BASE)/16];
            else begin
                $fatal(1, "AXI read outside bounded fixture %h", address);
                value = 0;
            end
            if ($isunknown(value))
                $fatal(1, "uninitialized AXI read %h", address);
            read_memory = value;
        end
    endfunction

    task automatic write_memory(input reg [63:0] address,
                                input reg [127:0] value,
                                input reg [15:0] strobe);
        reg [127:0] updated;
        begin
            updated = read_memory(address);
            for (integer byte_index=0; byte_index<16; byte_index++)
                if (strobe[byte_index])
                    updated[byte_index*8 +: 8] = value[byte_index*8 +: 8];
            if (address >= FRAME_BASE && address < FRAME_BASE + FRAME_WORDS * 16)
                framebuffer[(address-FRAME_BASE)/16] = updated;
            else if (address >= SETUP_BASE && address < SETUP_BASE + SETUP_WORDS * 16)
                setup_memory[(address-SETUP_BASE)/16] = updated;
            else if (address >= PRESENT_BASE && address < PRESENT_BASE + PRESENT_WORDS * 16)
                presentbuffer[(address-PRESENT_BASE)/16] = updated;
            else if (address >= LIST_BASE && address < LIST_BASE + LIST_WORDS * 16)
                list_memory[(address-LIST_BASE)/16] = updated;
            else
                $fatal(1, "AXI write to immutable or unknown region %h", address);
        end
    endtask

    // One ordered outstanding burst per ID, independently interleaved IDs,
    // one shared R beat per clock, a single AW/W/B transaction at a time.
    reg [15:0] read_pending = 0;
    reg [15:0] read_pending_visible = 0;
    reg [63:0] read_addresses[0:15];
    integer read_lengths[0:15], read_beats[0:15], read_due[0:15];
    reg write_active = 0, write_response_pending = 0;
    reg write_active_visible = 0, write_response_pending_visible = 0;
    reg [63:0] write_address = 0;
    reg [7:0] write_length = 0;
    reg [3:0] write_id = 0;
    integer write_beat = 0, write_response_due = 0;
    reg [31:0] rng = RANDOM_SEED;
    integer cycle = 0, response_cursor = 0, selected_id;
    integer reads = 0, read_beats_total = 0, writes = 0, write_beats_total = 0;
    integer maximum_reads = 0, pending_reads = 0;
    integer crossing_ar = 0, crossing_aw = 0;
    // These NBA-visible state copies keep READY stable through the DUT's
    // sampling edge while the procedural memory model updates working state.
    assign arready = !read_pending_visible[arid] && (!RANDOM_STALLS || rng[0]);
    assign awready = !write_active_visible && !write_response_pending_visible && !bvalid &&
                     (!RANDOM_STALLS || rng[1]);
    assign wready = write_active_visible && (!RANDOM_STALLS || rng[2]);

    reg stalled_ar = 0, stalled_aw = 0, stalled_w = 0;
    reg [80:0] held_ar;
    reg [80:0] held_aw;
    reg [144:0] held_w;
    always @(posedge gpu_clk) begin
        if (!gpu_resetn) begin
            cycle = 0;
            read_pending = 0;
            read_pending_visible <= 0;
            rvalid <= 0;
            bvalid <= 0;
            write_active = 0;
            write_response_pending = 0;
            write_active_visible <= 0;
            write_response_pending_visible <= 0;
            stalled_ar = 0;
            stalled_aw = 0;
            stalled_w = 0;
        end else begin
            cycle = cycle + 1;
            rng <= {rng[30:0], rng[31]^rng[21]^rng[1]^rng[0]};
            if (cycle > MAX_CYCLES || dut.render_error)
                $fatal(1, "trace replay timeout/fault cycle=%0d core=%0d renderer=%0d syndrome=%h",
                       cycle, dut.render_state, dut.streaming_renderer.state,
                       dut.render_fault_syndrome);
            if (cycle % 500000 == 0)
                $display("PROFILE_PROGRESS cycles=%0d core=%0d renderer=%0d triangles=%0d draws=%0d",
                         cycle, dut.render_state, dut.streaming_renderer.state,
                         dut.geometry_triangle_count, dut.geometry_frontend.draw_index);
            if (stalled_ar && (!arvalid || {arid,araddr,arlen,arsize,arburst} !== held_ar))
                $fatal(1,"unstable stalled AR");
            if (stalled_aw && (!awvalid || {awid,awaddr,awlen,awsize,awburst} !== held_aw))
                $fatal(1,"unstable stalled AW");
            if (stalled_w && (!wvalid || {wdata,wstrb,wlast} !== held_w))
                $fatal(1,"unstable stalled W");
            stalled_ar = arvalid && !arready;
            stalled_aw = awvalid && !awready;
            stalled_w = wvalid && !wready;
            held_ar = {arid,araddr,arlen,arsize,arburst};
            held_aw = {awid,awaddr,awlen,awsize,awburst};
            held_w = {wdata,wstrb,wlast};

            if (rvalid && rready) begin
                read_beats_total++;
                if (rlast) read_pending[rid] = 0;
                else read_beats[rid]++;
            end
            if (arvalid && arready) begin
                if (arsize != 4 || arburst != 1 || araddr[3:0] != 0)
                    $fatal(1,"invalid AXI read burst addr=%h len=%0d",araddr,arlen);
                if ({1'b0,araddr[11:0]} + (int'(arlen)+1)*16 > 4096) begin
                    crossing_ar++;
                    if (crossing_ar <= 16)
                        $display("PROFILE_EXISTING_4K_CROSSING AR id=%0d addr=%h len=%0d geometry=%0d",
                                 arid,araddr,arlen,arid==15);
                end
                read_pending[arid] = 1;
                read_addresses[arid] = araddr;
                read_lengths[arid] = arlen;
                read_beats[arid] = 0;
                read_due[arid] = cycle + READ_LATENCY;
                reads++;
            end
            if (!rvalid || rready) begin
                selected_id = -1;
                for (integer candidate=0; candidate<16; candidate++)
                    if (selected_id < 0 &&
                        read_pending[(response_cursor+candidate)%16] &&
                        read_due[(response_cursor+candidate)%16] <= cycle)
                        selected_id = (response_cursor+candidate)%16;
                if (selected_id >= 0 && (!RANDOM_STALLS || rng[3])) begin
                    rid <= selected_id;
                    rdata <= read_memory(read_addresses[selected_id] + read_beats[selected_id]*16);
                    rlast <= read_beats[selected_id] == read_lengths[selected_id];
                    rvalid <= 1;
                    response_cursor = (selected_id+1)%16;
                end else rvalid <= 0;
            end

            if (bvalid && bready) bvalid <= 0;
            if (write_response_pending && cycle >= write_response_due && !bvalid) begin
                write_response_pending = 0;
                bid <= write_id;
                bvalid <= 1;
            end
            if (awvalid && awready) begin
                if (awsize != 4 || awburst != 1 || awaddr[3:0] != 0)
                    $fatal(1,"invalid AXI write burst addr=%h len=%0d",awaddr,awlen);
                if ({1'b0,awaddr[11:0]} + (int'(awlen)+1)*16 > 4096) begin
                    crossing_aw++;
                    if (crossing_aw <= 16)
                        $display("PROFILE_EXISTING_4K_CROSSING AW id=%0d addr=%h len=%0d",awid,awaddr,awlen);
                end
                write_active = 1;
                write_address = awaddr;
                write_length = awlen;
                write_id = awid;
                write_beat = 0;
                writes++;
            end
            if (wvalid && wready) begin
                if (wlast != (write_beat == write_length))
                    $fatal(1,"WLAST disagrees with AWLEN");
                write_memory(write_address+write_beat*16, wdata, wstrb);
                write_beats_total++;
                if (wlast) begin
                    write_active = 0;
                    write_response_pending = 1;
                    write_response_due = cycle + 2;
                end else write_beat++;
            end
            pending_reads = $countones(read_pending);
            if (pending_reads > maximum_reads) maximum_reads = pending_reads;
            read_pending_visible <= read_pending;
            write_active_visible <= write_active;
            write_response_pending_visible <= write_response_pending;
        end
    end

    longint unsigned busy_cycles = 0, bucket_input = 0, bucket_setup = 0;
    longint unsigned bucket_setup_write = 0, bucket_bin = 0, bucket_clear = 0;
    longint unsigned bucket_backend = 0, bucket_renderer_other = 0;
    longint unsigned bucket_present = 0, bucket_command = 0;
    longint unsigned geometry_backpressure = 0, stream_backpressure = 0;
    longint unsigned stream_triangles = 0, stream_vertices = 0;
    longint unsigned lane_setup[0:3], lane_raster[0:3], lane_write[0:3];
    longint unsigned lane_idle[0:3], perspective_wait[0:3], texture_wait[0:3];
    longint unsigned perspective_inflight[0:3], texture_inflight[0:3];
    longint unsigned tmu_active[0:3], tmu_filter[0:3], tmu_lookup[0:3];
    longint unsigned tmu_miss[0:3], tmu_palette[0:3], tmu_full[0:3];
    longint unsigned tmu_requests[0:3], tmu_l1_requests[0:3], tmu_l1_misses[0:3];
    longint unsigned tmu_l1_hits[0:3], tmu_last_line_hits[0:3];
    longint unsigned tmu_miss_wait[0:3], tmu_miss_launches[0:3];
    longint unsigned tmu_palette_loads[0:3], tmu_palette_reads[0:3];
    longint unsigned tmu_palette_completions[0:3], tmu_fast_l1_responses[0:3];

`define PROFILE_LANE(INDEX, NAME) \
    lane_setup[INDEX] += dut.streaming_renderer.NAME.state == 4 || \
                         dut.streaming_renderer.NAME.state == 5 || \
                         dut.streaming_renderer.NAME.state == 6; \
    lane_raster[INDEX] += dut.streaming_renderer.NAME.state == 7 || \
                          dut.streaming_renderer.NAME.state == 8; \
    lane_write[INDEX] += dut.streaming_renderer.NAME.state == 10 || \
                         dut.streaming_renderer.NAME.state == 11; \
    lane_idle[INDEX] += dut.streaming_renderer.NAME.state == 0; \
    perspective_wait[INDEX] += dut.streaming_renderer.NAME.perspective_req_valid && \
                              !dut.streaming_renderer.NAME.perspective_req_ready; \
    texture_wait[INDEX] += dut.streaming_renderer.NAME.texture_req_valid && \
                          !dut.streaming_renderer.NAME.texture_req_ready; \
    perspective_inflight[INDEX] += dut.streaming_renderer.NAME.raster_lane.perspective_inflight_count; \
    texture_inflight[INDEX] += dut.streaming_renderer.NAME.raster_lane.texture_inflight_count;

    always @(posedge gpu_clk) if (gpu_resetn && dut.render_busy) begin
        busy_cycles++;
        if (dut.render_state == dut.RST_PRESENT_START || dut.render_state == dut.RST_PRESENT_WAIT)
            bucket_present++;
        else if (dut.streaming_renderer.busy) begin
            if (dut.streaming_renderer.backend_phase_active) bucket_backend++;
            else if (dut.streaming_renderer.phase_setup_active) begin
                if (dut.streaming_renderer.state_setup_write) bucket_setup_write++;
                else bucket_setup++;
            end else if (dut.streaming_renderer.phase_bin_active) bucket_bin++;
            else if (dut.streaming_renderer.phase_input_fetch_active) bucket_input++;
            else if (dut.streaming_renderer.phase_clear_active) bucket_clear++;
            else bucket_renderer_other++;
        end else bucket_command++;
        geometry_backpressure += dut.geometry_stream_valid_raw && !dut.geometry_stream_input_ready;
        stream_backpressure += dut.geometry_stream_valid && !dut.geometry_stream_ready;
        if (dut.geometry_stream_valid_raw && dut.geometry_stream_input_ready) begin
            if (dut.geometry_stream_kind_raw == 0) stream_triangles++;
            else stream_vertices++;
        end
        `PROFILE_LANE(0, backend_lane0)
        `PROFILE_LANE(1, backend_lane1)
        `PROFILE_LANE(2, backend_lane2)
        `PROFILE_LANE(3, backend_lane3)
    end
`undef PROFILE_LANE

`define PROFILE_TMU(INDEX, NAME) \
    tmu_active[INDEX] += dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.context_count != 0; \
    tmu_filter[INDEX] += dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.filter_state != 0; \
    tmu_lookup[INDEX] += dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.backend_state == 1; \
    tmu_miss[INDEX] += dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.memory_state >= 1 && \
                       dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.memory_state <= 8; \
    tmu_palette[INDEX] += dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.memory_state >= 9; \
    tmu_full[INDEX] += dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.context_count == 4; \
    tmu_requests[INDEX] += dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.request_fire; \
    tmu_l1_requests[INDEX] += dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.l1_lookup_valid; \
    tmu_l1_misses[INDEX] += dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.l1_rsp_valid && \
                          !dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.l1_rsp_hit; \
    tmu_l1_hits[INDEX] += dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.l1_rsp_valid && \
                        dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.l1_rsp_hit; \
    tmu_last_line_hits[INDEX] += dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.l1_store.response_valid && \
                               dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.l1_store.response_replay; \
    tmu_miss_wait[INDEX] += dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.memory_state == 2; \
    tmu_miss_launches[INDEX] += dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.memory_state == 1 && \
                              dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.mem_read_grant; \
    tmu_palette_loads[INDEX] += dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.memory_state == 0 && \
                               !dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.miss_launch_pending && \
                               dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.palette_load_command_valid; \
    tmu_palette_reads[INDEX] += dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.memory_state == 9 && \
                               dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.mem_read_req && \
                               dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.mem_read_grant; \
    tmu_palette_completions[INDEX] += dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.memory_state == 11 && \
                                     dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.palette_word == 3 && \
                                     dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.palette_line == 63;

`ifdef CANDIDATE_FAST_L1
`define PROFILE_FAST_TMU(INDEX, NAME) \
    tmu_fast_l1_responses[INDEX] += dut.streaming_renderer.NAME.texture_tmu.fury_profile.texture_cache.l1_store.fast_response_valid;
`endif

    always @(posedge tmu_clk) if (tmu_resetn && dut.render_busy) begin
        `PROFILE_TMU(0, backend_lane0)
        `PROFILE_TMU(1, backend_lane1)
        `PROFILE_TMU(2, backend_lane2)
        `PROFILE_TMU(3, backend_lane3)
`ifdef CANDIDATE_FAST_L1
        `PROFILE_FAST_TMU(0, backend_lane0)
        `PROFILE_FAST_TMU(1, backend_lane1)
        `PROFILE_FAST_TMU(2, backend_lane2)
        `PROFILE_FAST_TMU(3, backend_lane3)
`endif
    end
`undef PROFILE_TMU
`ifdef CANDIDATE_FAST_L1
`undef PROFILE_FAST_TMU
`endif

    task write_control(input [63:0] address, input [31:0] value);
        @(negedge control_clk);
        control_awaddr = address;
        control_awvalid = 1;
        do @(posedge control_clk); while (!control_awready);
        @(negedge control_clk);
        control_awvalid = 0;
        control_wdata = {96'd0,value} << (8*address[3:0]);
        control_wstrb = 16'h000f << address[3:0];
        control_wvalid = 1;
        do @(posedge control_clk); while (!control_wready);
        @(negedge control_clk);
        control_wvalid = 0;
        control_bready = 1;
        do @(posedge control_clk); while (!control_bvalid);
        if (control_bresp != 0 || control_bid != 1)
            $fatal(1,"control AXI write failed");
        @(negedge control_clk);
        control_bready = 0;
    endtask

    integer output_file;
    task save_profile;
        begin
            if (busy_cycles != bucket_input+bucket_setup+bucket_setup_write+bucket_bin+
                bucket_clear+bucket_backend+bucket_renderer_other+bucket_present+bucket_command)
                $fatal(1,"exclusive phase accounting does not sum to busy cycles");
            output_file = $fopen("profile.json","w");
            $fdisplay(output_file,"{");
            $fdisplay(output_file,"\"scope\":\"functional full core with uncalibrated AXI memory\",");
            $fdisplay(output_file,"\"profiling_observer_version\":2,");
`ifdef CANDIDATE_FAST_L1
            $fdisplay(output_file,"\"fast_l1_observer_enabled\":true,");
`else
            $fdisplay(output_file,"\"fast_l1_observer_enabled\":false,");
`endif
            $fdisplay(output_file,"\"gpu_hz\":400000000,\"tmu_nominal_hz\":480000000,");
            $fdisplay(output_file,"\"read_latency_gpu_cycles\":%0d,\"random_stalls\":%0d,\"random_seed\":%0d,",READ_LATENCY,RANDOM_STALLS,RANDOM_SEED);
            $fdisplay(output_file,"\"gpu_busy_cycles\":%0d,\"stream_triangles\":%0d,\"stream_vertex_tokens\":%0d,",busy_cycles,stream_triangles,stream_vertices);
            $fdisplay(output_file,"\"geometry_output_triangles\":%0d,\"source_draws\":%0d,",dut.geometry_triangle_count,`PROFILE_DRAW_COUNT);
            $fdisplay(output_file,"\"exclusive_gpu_cycles\":{\"input\":%0d,\"setup_compute\":%0d,\"setup_write\":%0d,\"bin\":%0d,\"clear\":%0d,\"backend\":%0d,\"renderer_other\":%0d,\"present\":%0d,\"command_or_geometry_gap\":%0d},",bucket_input,bucket_setup,bucket_setup_write,bucket_bin,bucket_clear,bucket_backend,bucket_renderer_other,bucket_present,bucket_command);
            $fdisplay(output_file,"\"overlapping_gpu_cycles\":{\"geometry_stream_backpressure\":%0d,\"renderer_stream_backpressure\":%0d},",geometry_backpressure,stream_backpressure);
            $fdisplay(output_file,"\"axi\":{\"read_bursts\":%0d,\"read_beats\":%0d,\"write_bursts\":%0d,\"write_beats\":%0d,\"max_outstanding_reads\":%0d,\"existing_4k_crossing_read_bursts\":%0d,\"existing_4k_crossing_write_bursts\":%0d},",reads,read_beats_total,writes,write_beats_total,maximum_reads,crossing_ar,crossing_aw);
            $fdisplay(output_file,"\"lanes\":[");
            for (integer lane=0;lane<4;lane++)
                $fdisplay(output_file,"{\"lane\":%0d,\"setup_gpu_cycles\":%0d,\"raster_gpu_cycles\":%0d,\"write_gpu_cycles\":%0d,\"idle_gpu_cycles\":%0d,\"perspective_req_stall_gpu_cycles\":%0d,\"texture_req_stall_gpu_cycles\":%0d,\"perspective_inflight_gpu_cycle_sum\":%0d,\"texture_inflight_gpu_cycle_sum\":%0d}%s",lane,lane_setup[lane],lane_raster[lane],lane_write[lane],lane_idle[lane],perspective_wait[lane],texture_wait[lane],perspective_inflight[lane],texture_inflight[lane],lane==3?"":",");
            $fdisplay(output_file,"],\"tmu\":[");
            for (integer lane=0;lane<4;lane++)
                $fdisplay(output_file,"{\"lane\":%0d,\"active_tmu_cycles\":%0d,\"filter_tmu_cycles\":%0d,\"lookup_tmu_cycles\":%0d,\"miss_tmu_cycles\":%0d,\"palette_tmu_cycles\":%0d,\"full_context_tmu_cycles\":%0d,\"requests\":%0d,\"l1_requests\":%0d,\"l1_miss_responses\":%0d,\"l1_hit_responses\":%0d,\"last_line_replay_responses\":%0d,\"fast_l1_responses\":%0d,\"miss_wait_tmu_cycles\":%0d,\"miss_launches\":%0d,\"palette_loads\":%0d,\"palette_read_requests\":%0d,\"palette_completions\":%0d}%s",lane,tmu_active[lane],tmu_filter[lane],tmu_lookup[lane],tmu_miss[lane],tmu_palette[lane],tmu_full[lane],tmu_requests[lane],tmu_l1_requests[lane],tmu_l1_misses[lane],tmu_l1_hits[lane],tmu_last_line_hits[lane],tmu_fast_l1_responses[lane],tmu_miss_wait[lane],tmu_miss_launches[lane],tmu_palette_loads[lane],tmu_palette_reads[lane],tmu_palette_completions[lane],lane==3?"":",");
            $fdisplay(output_file,"]}");
            $fclose(output_file);
        end
    endtask

    initial begin
        for (integer i=0;i<FRAME_WORDS;i++) framebuffer[i]=0;
        for (integer i=0;i<PRESENT_WORDS;i++) presentbuffer[i]=0;
        for (integer i=0;i<SETUP_WORDS;i++) setup_memory[i]=0;
        for (integer i=0;i<LIST_WORDS;i++) list_memory[i]=0;
        for (integer i=0;i<4;i++) begin
            lane_setup[i]=0;lane_raster[i]=0;lane_write[i]=0;lane_idle[i]=0;
            perspective_wait[i]=0;texture_wait[i]=0;
            perspective_inflight[i]=0;texture_inflight[i]=0;
            tmu_active[i]=0;tmu_filter[i]=0;tmu_lookup[i]=0;
            tmu_miss[i]=0;tmu_palette[i]=0;tmu_full[i]=0;
            tmu_requests[i]=0;tmu_l1_requests[i]=0;tmu_l1_misses[i]=0;
            tmu_l1_hits[i]=0;tmu_last_line_hits[i]=0;
            tmu_miss_wait[i]=0;tmu_miss_launches[i]=0;
            tmu_palette_loads[i]=0;tmu_palette_reads[i]=0;
            tmu_palette_completions[i]=0;tmu_fast_l1_responses[i]=0;
        end
        $readmemh("profile_commands.mem",commands);
        $readmemh("profile_vertices.mem",vertices);
        $readmemh("profile_draws.mem",draws);
        $readmemh("profile_descriptors.mem",descriptors);
        $readmemh("profile_textures.mem",textures);
        repeat(20) @(negedge control_clk);
        control_resetn=1;
        repeat(4) @(negedge gpu_clk);
        gpu_resetn=1;
        repeat(4) @(negedge tmu_clk);
        tmu_resetn=1;
        repeat(30) @(negedge control_clk);
        write_control(CONTROL_BASE+64'ha0,32'd2);
        write_control(CONTROL_BASE+64'hc0,COMMAND_BASE[31:0]);
        write_control(CONTROL_BASE+64'hd0,COMMAND_BASE[63:32]);
        write_control(CONTROL_BASE+64'he0,`PROFILE_COMMAND_BYTES);
        write_control(CONTROL_BASE+64'h40,32'd1);
        wait(dut.render_busy);
        wait(dut.done_seq==1);
        repeat(20) @(negedge gpu_clk);
        if (dut.render_error || dut.geometry_error || dut.streaming_renderer.error ||
            read_pending!=0 || rvalid || write_active || write_response_pending || bvalid)
            $fatal(1,"replay completed with fault or outstanding AXI operation");
        if (dut.geometry_frontend.draw_index+1 != `PROFILE_DRAW_COUNT ||
            stream_triangles!=dut.geometry_triangle_count || stream_vertices!=3*stream_triangles)
            $fatal(1,"incomplete draw or geometry stream replay");
        save_profile;
        $writememh("framebuffer-final.mem",framebuffer);
        $writememh("present-final.mem",presentbuffer);
        $writememh("setup-final.mem",setup_memory);
        $writememh("list-final.mem",list_memory);
        $display("PASS complete preserved trace reaches full Fury core: draws=%0d triangles=%0d cycles=%0d",
                 `PROFILE_DRAW_COUNT,stream_triangles,busy_cycles);
        $finish;
    end
endmodule
