`timescale 1ns / 1ps

// Real core control path, including CDC and the bank mux. No rendering job
// is submitted: validate probe selection and register access in each profile.
module tb_mygpu_core_fragment_probe #(
    parameter integer DEBUG_CLOCKS = 0,
    parameter integer STANDARD_PROFILE = 0,
    parameter integer DIAGNOSTICS_REQUESTED = DEBUG_CLOCKS
);
    localparam integer GPU_HZ = STANDARD_PROFILE ? 125000000 :
        DEBUG_CLOCKS ? 100000000 : 400000000;
    localparam integer TMU_HZ = STANDARD_PROFILE ? 150000000 :
        DEBUG_CLOCKS ? 120000000 : 480000000;
    localparam integer PROBES = DEBUG_CLOCKS && !STANDARD_PROFILE &&
        DIAGNOSTICS_REQUESTED != 0;
    reg control_clk = 0;
    reg gpu_clk = 0;
    reg tmu_clk = 0;
    reg resetn = 0;
    always #2.000 control_clk = ~control_clk;
    always #(500000000.0 / GPU_HZ) gpu_clk = ~gpu_clk;
    always #(500000000.0 / TMU_HZ) tmu_clk = ~tmu_clk;

    reg [63:0] awaddr = 0, araddr = 0;
    reg [127:0] wdata = 0;
    reg [15:0] wstrb = 0;
    reg awvalid = 0, wvalid = 0, bready = 0, arvalid = 0, rready = 0;
    wire awready, wready, bvalid, arready, rvalid, rlast;
    wire [1:0] bresp, rresp;
    wire [5:0] bid, rid;
    wire [127:0] rdata;
    wire master_arvalid, master_awvalid;

    mygpu_raster_core #(
        .GPU_CLOCK_HZ(GPU_HZ), .TMU_CLOCK_HZ(TMU_HZ),
        .FURY_PROFILE(!STANDARD_PROFILE),
        .CORRUPTION_DIAGNOSTICS(DIAGNOSTICS_REQUESTED)
    ) dut (
        .s_axi_aclk(control_clk), .s_axi_aresetn(resetn),
        .gpu_clk(gpu_clk), .gpu_resetn(resetn),
        .tmu_clk(tmu_clk), .tmu_resetn(resetn),
        .s_axi_awid(6'd1), .s_axi_awaddr(awaddr), .s_axi_awlen(8'd0),
        .s_axi_awsize(3'd2), .s_axi_awburst(2'd1),
        .s_axi_awlock(1'b0), .s_axi_awcache(4'd0),
        .s_axi_awprot(3'd0), .s_axi_awqos(4'd0),
        .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wlast(1'b1),
        .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bid(bid), .s_axi_bresp(bresp),
        .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_arid(6'd2), .s_axi_araddr(araddr), .s_axi_arlen(8'd0),
        .s_axi_arsize(3'd2), .s_axi_arburst(2'd1),
        .s_axi_arlock(1'b0), .s_axi_arcache(4'd0),
        .s_axi_arprot(3'd0), .s_axi_arqos(4'd0),
        .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rid(rid), .s_axi_rdata(rdata), .s_axi_rresp(rresp),
        .s_axi_rlast(rlast), .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .m_axi_arvalid(master_arvalid), .m_axi_awvalid(master_awvalid),
        .m_axi_arready(1'b0), .m_axi_rid(4'd0), .m_axi_rdata(128'd0),
        .m_axi_rresp(2'd0), .m_axi_rlast(1'b0), .m_axi_rvalid(1'b0),
        .m_axi_awready(1'b0), .m_axi_wready(1'b0),
        .m_axi_bid(4'd0), .m_axi_bresp(2'd0), .m_axi_bvalid(1'b0)
    );

    task write32(input [63:0] address, input [31:0] data,
                 input [3:0] byte_enable);
        @(negedge control_clk);
        awaddr = address;
        awvalid = 1;
        do @(posedge control_clk); while (!awready);
        @(negedge control_clk);
        awvalid = 0;
        wdata = {96'd0, data} << (8 * address[3:0]);
        wstrb = {12'd0, byte_enable} << address[3:0];
        wvalid = 1;
        do @(posedge control_clk); while (!wready);
        @(negedge control_clk);
        wvalid = 0;
        wait (bvalid);
        @(negedge control_clk);
        if (bresp !== 0 || bid !== 1)
            $fatal(1, "control write error");
        repeat (3) @(negedge control_clk);
        bready = 1;
        @(negedge control_clk);
        bready = 0;
    endtask

    task read32(input [63:0] address, input [31:0] expected);
        reg [127:0] held;
        reg [31:0] actual;
        @(negedge control_clk);
        araddr = address;
        arvalid = 1;
        do @(posedge control_clk); while (!arready);
        @(negedge control_clk);
        arvalid = 0;
        wait (rvalid);
        @(negedge control_clk);
        held = rdata;
        actual = rdata >> (8 * address[3:0]);
        if (rresp !== 0 || rid !== 2 || rlast !== 1 || actual !== expected)
            $fatal(1, "read %h got %h expected %h", address, actual, expected);
        repeat (4) begin
            @(negedge control_clk);
            if (rvalid !== 1 || rdata !== held)
                $fatal(1, "unstable stalled control read");
        end
        rready = 1;
        @(negedge control_clk);
        rready = 0;
    endtask

    reg [3:0] collector_valid_drive = 0;
    reg [1215:0] collector_data0, collector_data1, collector_data2, collector_data3;
    reg collector_clear_drive = 0;
    reg collector_pending_valid = 0;
    reg [1215:0] collector_pending_data;
    reg [1215:0] collector_expected;

    function automatic [1215:0] collector_record(input integer seed);
        for (integer word_index = 0; word_index < 38; word_index++)
            collector_record[32*word_index +: 32] =
                32'h5ca10000 ^ (seed * 32'h123457) ^ (word_index * 32'h10201);
        collector_record[31:0] = 32'h80000001;
    endfunction

    task check_collector_snapshot(input [1215:0] expected);
        reg [31:0] actual, wanted;
        for (integer word_index = 0; word_index < 38; word_index++) begin
            case (word_index)
                0: actual = dut.streaming_renderer.fragment_probe_status;
                1: actual = dut.streaming_renderer.fragment_probe_triangle;
                2: actual = dut.streaming_renderer.fragment_probe_u_over_w;
                3: actual = dut.streaming_renderer.fragment_probe_v_over_w;
                4: actual = dut.streaming_renderer.fragment_probe_inv_w;
                5: actual = dut.streaming_renderer.fragment_probe_u;
                6: actual = dut.streaming_renderer.fragment_probe_v;
                7: actual = dut.streaming_renderer.fragment_probe_texel;
                8: actual = dut.streaming_renderer.fragment_probe_primary;
                9: actual = dut.streaming_renderer.fragment_probe_destination;
                10: actual = dut.streaming_renderer.fragment_probe_final;
                11: actual = dut.streaming_renderer.fragment_probe_depth;
                12: actual = dut.streaming_renderer.fragment_probe_texture_debug;
                13: actual = dut.streaming_renderer.fragment_probe_pipeline_state;
                // Word 14 is not part of the exposed snapshot register bank.
                14: actual = expected[32*word_index +: 32];
                15: actual = dut.streaming_renderer.fragment_probe_texture_index;
                16: actual = dut.streaming_renderer.fragment_probe_u_dx;
                17: actual = dut.streaming_renderer.fragment_probe_u_dy;
                18: actual = dut.streaming_renderer.fragment_probe_u_c;
                19: actual = dut.streaming_renderer.fragment_probe_v_dx;
                20: actual = dut.streaming_renderer.fragment_probe_v_dy;
                21: actual = dut.streaming_renderer.fragment_probe_v_c;
                default: actual = dut.streaming_renderer.fragment_probe_details >>
                    (32 * (word_index - 22));
            endcase
            wanted = expected[32*word_index +: 32];
            if (actual !== wanted)
                $fatal(1, "collector word %0d got %h expected %h", word_index, actual, wanted);
        end
    endtask

    task collector_step(input [3:0] mask, input integer seed, input integer abort_mode);
        reg sampled_resetn;
        @(negedge gpu_clk);
        collector_valid_drive = mask;
        collector_data0 = collector_record(seed * 4);
        collector_data1 = collector_record(seed * 4 + 1);
        collector_data2 = collector_record(seed * 4 + 2);
        collector_data3 = collector_record(seed * 4 + 3);
        collector_clear_drive = abort_mode == 1;
        resetn = abort_mode != 2;
        @(posedge gpu_clk);
        // The core registers reset before the renderer. Use the reset seen by
        // the collector at this edge, before that register's NBA update.
        sampled_resetn = dut.streaming_renderer.resetn;
        #0.001;
        if (!sampled_resetn || collector_clear_drive) begin
            collector_expected = (1216'h50585031 << 480) | 1216'h80000000;
            collector_pending_valid = 0;
        end else begin
            if (collector_pending_valid)
                collector_expected = collector_pending_data;
            collector_pending_valid = |mask;
            if (mask[0]) collector_pending_data = collector_data0;
            else if (mask[1]) collector_pending_data = collector_data1 | 1216'h1000;
            else if (mask[2]) collector_pending_data = collector_data2 | 1216'h2000;
            else collector_pending_data = collector_data3 | 1216'h3000;
        end
        check_collector_snapshot(collector_expected);
    endtask

    task test_collector;
        force dut.streaming_renderer.lane0_fragment_probe_valid = collector_valid_drive[0];
        force dut.streaming_renderer.lane1_fragment_probe_valid = collector_valid_drive[1];
        force dut.streaming_renderer.lane2_fragment_probe_valid = collector_valid_drive[2];
        force dut.streaming_renderer.lane3_fragment_probe_valid = collector_valid_drive[3];
        force dut.streaming_renderer.lane0_fragment_probe_data = collector_data0;
        force dut.streaming_renderer.lane1_fragment_probe_data = collector_data1;
        force dut.streaming_renderer.lane2_fragment_probe_data = collector_data2;
        force dut.streaming_renderer.lane3_fragment_probe_data = collector_data3;
        force dut.streaming_renderer.fragment_probe_clear = collector_clear_drive;
        collector_step(0, 0, 1);
        collector_step(1, 1, 0);
        collector_step(8, 2, 0);
        collector_step(2, 3, 0);
        collector_step(4, 4, 0);
        collector_step(0, 5, 0);
        collector_step(0, 6, 0);
        // Different data every cycle catches mixed PXP1/PIN1 records. Multiple
        // valid lanes exercise the existing lowest-lane priority defensively.
        for (integer step_index = 0; step_index < 64; step_index++)
            collector_step((step_index * 5) & 15, step_index + 10,
                step_index % 17 == 16 ? 1 : step_index % 23 == 22 ? 2 : 0);
        collector_step(15, 100, 0);
        collector_step(8, 101, 1); // Clear discards both pending and new input.
        collector_step(0, 102, 0);
        collector_step(4, 103, 0);
        collector_step(2, 104, 2); // Reset must also discard in-flight input.
        collector_step(0, 105, 0);
        collector_step(0, 106, 0);
        release dut.streaming_renderer.fragment_probe_clear;
        release dut.streaming_renderer.lane0_fragment_probe_valid;
        release dut.streaming_renderer.lane1_fragment_probe_valid;
        release dut.streaming_renderer.lane2_fragment_probe_valid;
        release dut.streaming_renderer.lane3_fragment_probe_valid;
        release dut.streaming_renderer.lane0_fragment_probe_data;
        release dut.streaming_renderer.lane1_fragment_probe_data;
        release dut.streaming_renderer.lane2_fragment_probe_data;
        release dut.streaming_renderer.lane3_fragment_probe_data;
        $display("PASS two-stage probe collector: all snapshot words, lanes, bubbles, clear and reset");
    endtask

    initial begin
        #41 resetn = 1;
        repeat (20) @(negedge control_clk);
        if (dut.streaming_renderer.CORRUPTION_DIAGNOSTICS != PROBES ||
            dut.streaming_renderer.backend_lane0.ENABLE_FRAGMENT_PROBE != PROBES ||
            dut.streaming_renderer.backend_lane1.ENABLE_FRAGMENT_PROBE != PROBES ||
            dut.streaming_renderer.backend_lane2.ENABLE_FRAGMENT_PROBE != PROBES ||
            dut.streaming_renderer.backend_lane3.ENABLE_FRAGMENT_PROBE != PROBES)
            $fatal(1, "corruption diagnostics profile mismatch");
        if (dut.streaming_renderer.FURY_TMU_PROFILE != !STANDARD_PROFILE ||
            dut.streaming_renderer.FURY_GEOMETRY_ONLY != !STANDARD_PROFILE)
            $fatal(1, "diagnostics must not change rendering architecture");
        read32(64'h10050, 32'h47505535);
        read32(64'h10090, STANDARD_PROFILE ? 32'h000e0099 : 32'h000f00a2);
        read32(64'h10080, GPU_HZ);
        read32(64'h10084, TMU_HZ);
        read32(64'h10088, !STANDARD_PROFILE);
        read32(64'h1008c, 32'h434c4b31);
        read32(64'h40ff0080, GPU_HZ);
        read32(64'h10528, PROBES ? 32'd7 : 32'd0);
        read32(64'h10060, 32'd0);

        if (PROBES) begin
            read32(64'h10530, 32'd0);
            read32(64'h10524, 32'd0);
            read32(64'h10540, 32'h80000000);
            read32(64'h10598, 32'h50585031);
            write32(64'h10530, 32'h80ae0143, 4'hf);
            read32(64'h10530, 32'h80ae0143);
            write32(64'h40ff0530, 32'h00000201, 4'h3);
            read32(64'h40ff0530, 32'h80ae0201);
            write32(64'h10530, 32'hffffffff, 4'h0);
            write32(64'h10534, 32'hffffffff, 4'hf);
            read32(64'h10530, 32'h80ae0201);
            write32(64'h10524, 32'd1, 4'h1);
            read32(64'h40ff0524, 32'd1);
            write32(64'h40ff0524, 32'd0, 4'h2);
            write32(64'h10520, 32'd0, 4'hf);
            read32(64'h10524, 32'd1);

            // Inject a lane result through the real registered collector and CDC.
            @(negedge gpu_clk);
            force dut.streaming_renderer.lane0_fragment_probe_data =
                (1216'hfeedabcd << 1184) | (1216'h50494e31 << 704) |
                (1216'hff445566 << 224) | (1216'd42 << 32) | 1216'h80000001;
            force dut.streaming_renderer.lane0_fragment_probe_valid = 1'b1;
            repeat (5) @(negedge gpu_clk);
            release dut.streaming_renderer.lane0_fragment_probe_valid;
            release dut.streaming_renderer.lane0_fragment_probe_data;
            read32(64'h10540, 32'h80000001);
            read32(64'h40ff0544, 32'd42);
            read32(64'h1055c, 32'hff445566);
            read32(64'h105c0, 32'h50494e31);
            read32(64'h40ff05fc, 32'hfeedabcd);
            write32(64'h10530, 32'd0, 4'h0);
            read32(64'h10540, 32'h80000001);
            write32(64'h10530, 32'h80ae0201, 4'hf);
            read32(64'h10540, 32'h80000000);
            read32(64'h1055c, 32'd0);
            read32(64'h105c0, 32'd0);
            read32(64'h105fc, 32'd0);

            test_collector();

            @(negedge control_clk);
            resetn = 0;
            repeat (10) @(negedge control_clk);
            resetn = 1;
            repeat (20) @(negedge control_clk);
            read32(64'h10530, 32'd0);
            read32(64'h10524, 32'd0);
            read32(64'h10528, 32'd7);
        end else begin
        // Probe/trace writes retain AXI responses, but cannot arm observers.
        write32(64'h10530, 32'h80ae0143, 4'hf);
        read32(64'h10530, 32'd0);
        write32(64'h40ff0530, 32'hffffffff, 4'h3);
        read32(64'h40ff0530, 32'd0);
        write32(64'h10524, 32'd1, 4'hf);
        read32(64'h10524, 32'd0);
        write32(64'h40ff0524, 32'hffffffff, 4'hf);
        read32(64'h40ff0524, 32'd0);
        read32(64'h10528, 32'd0);

        // Even nonzero producer inputs cannot expose a removed probe bank.
        force dut.fragment_probe_status = 32'hffffffff;
        force dut.fragment_probe_texel = 32'haabbccdd;
        force dut.fragment_probe_details = {16{32'hffffffff}};
        read32(64'h105c0, 32'd0);
        read32(64'h105fc, 32'd0);
        for (integer offset = 'h530; offset <= 'h5b0; offset += 4) begin
            read32(64'h10000 + offset, 32'd0);
            read32(64'h40ff0000 + offset, 32'd0);
        end
        release dut.fragment_probe_status;
        release dut.fragment_probe_texel;
        release dut.fragment_probe_details;
        end

        // Operational geometry counts and error/status remain observable.
        force dut.geometry_vertex_count = 32'd57;
        force dut.geometry_triangle_count = 32'd19;
        read32(64'h1051c, 32'd57);
        read32(64'h10520, 32'd19);
        release dut.geometry_vertex_count;
        release dut.geometry_triangle_count;
        force dut.render_fault_syndrome = 28'h1234567;
        read32(64'h10060, STANDARD_PROFILE ? 32'd0 : 32'h12345670);
        release dut.render_fault_syndrome;
        read32(64'h10340, 32'd0);
        read32(64'h105c0, 32'd0);
        read32(64'h10610, 32'd0);
        if (master_arvalid || master_awvalid ||
            dut.streaming_renderer.geometry_trace_busy ||
            dut.streaming_renderer.geometry_trace_enable_q ||
            (!PROBES && dut.streaming_renderer.descriptor_observation !== 768'd0) ||
            dut.streaming_renderer.lane0_fragment_probe_valid ||
            dut.streaming_renderer.lane1_fragment_probe_valid ||
            dut.streaming_renderer.lane2_fragment_probe_valid ||
            dut.streaming_renderer.lane3_fragment_probe_valid)
            $fatal(1, "disabled diagnostics generated a capture/AXI request");
        $display("PASS core probe AXI/CDC readback: probes=%0d operational ABI preserved", PROBES);
        $finish;
    end

    initial begin
        #100000;
        $fatal(1, "core probe test timed out");
    end
endmodule
