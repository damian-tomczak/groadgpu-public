`timescale 1ns / 1ps

// Exercise the real binning FSM and registered metadata store. Geometry is
// deposited at the already-completed setup boundary. No RAM ports, coverage
// decisions or metadata contents are forced by this fixture.
module tb_mygpu_tile_binning;
    reg clk=0, resetn=0;
    always #1.25 clk=~clk;
    integer checks=0, candidate_reads=0, appends=0;
    localparam integer COVERAGE_STAGES = 10;
    integer i, reset_delay;
    integer decisions=0, long_waits=0, reference_before=0;
    reg decision_pending=0, expected_reject=0, must_hold_wait=0;

    // Independent sample enumeration for these small directed edge planes.
    // The other two edges are constant positive, so this one edge determines
    // whether every sample in the complete tile is outside the triangle.
    function automatic rejected_tile;
        input integer tile_x, tile_y;
        input signed [31:0] a, b, c;
        integer x, y;
        longint signed edge_value;
        begin
            rejected_tile=1;
            for(y=tile_y*16;y<tile_y*16+16;y++) begin
                for(x=tile_x*16;x<tile_x*16+16;x++) begin
                    edge_value=64'(a)*x+64'(b)*y+64'(c);
                    if(edge_value>=0) rejected_tile=0;
                end
            end
        end
    endfunction

    mygpu_streaming_tile_renderer #(
        .FB_WIDTH(64), .FB_HEIGHT(32), .FB_STRIDE_BYTES(256),
        .FURY_TMU_PROFILE(1), .FURY_GEOMETRY_ONLY(1),
        .CORRUPTION_DIAGNOSTICS(0)
    ) dut (
        .clk(clk), .resetn(resetn), .tmu_clk(clk), .tmu_resetn(resetn),
        .start(1'b0), .clear_color(32'd0), .target_base_addr(64'h90000000),
        .framebuffer_width(16'd64), .framebuffer_height(16'd32),
        .framebuffer_stride_bytes(32'd256), .primitive_base_addr(64'h92000000),
        .vertex_base_addr(64'h91000000), .vertex_extended_format(1'b1),
        .vertex_count(32'd0), .triangle_count(32'd0),
        .texture_enable(1'b0), .texture_descriptor_base_addr(64'h93000000),
        .texture_descriptor_count(32'd0), .texture_generation(32'd0),
        .geometry_stream_enable(1'b1), .geometry_stream_valid(1'b0),
        .geometry_stream_kind(2'd0), .geometry_stream_data(256'd0),
        .geometry_stream_done(1'b0), .geometry_stream_error(1'b0),
        .geometry_trace_enable(1'b0), .fragment_probe_enable(1'b0),
        .fragment_probe_clear(1'b0), .fragment_probe_x(11'd0), .fragment_probe_y(10'd0),
        .m_axi_arready(1'b0), .m_axi_rid(4'd0), .m_axi_rdata(128'd0),
        .m_axi_rresp(2'd0), .m_axi_rlast(1'b0), .m_axi_rvalid(1'b0),
        .m_axi_awready(1'b0), .frontend_m_axi_awready(1'b0),
        .m_axi_wready(1'b0), .m_axi_bvalid(1'b0), .m_axi_bresp(2'd0)
    );

    always @(posedge clk) begin
        must_hold_wait=0;
        if(!resetn) begin
            decision_pending=0;
        end else begin
            if(dut.state == dut.ST_BIN_CURSOR_READ) begin
                if(decision_pending) $fatal(1,"second coverage job before first decision");
                candidate_reads++;
                decision_pending=1;
                expected_reject=rejected_tile(dut.iter_tile_x,dut.iter_tile_y,
                    dut.setup_a0_reg,dut.setup_b0_reg,dut.setup_c0_reg);
            end
            if(dut.state == dut.ST_BIN_CURSOR_WAIT) begin
                if(dut.phase_bin_active !== 1'b1)
                    $fatal(1,"delayed coverage wait missing from binning phase counters");
                if(dut.tile_metadata_wait_q>2)
                    $fatal(1,"metadata wait counter wrapped instead of saturating");
                if(dut.tile_metadata_wait_q==2) begin
                    if(dut.bin_tile_coverage_valid) begin
                        if(!decision_pending || dut.bin_tile_reject!==expected_reject)
                            $fatal(1,"coverage job mismatch pending=%b got=%b expected=%b",
                                decision_pending,dut.bin_tile_reject,expected_reject);
                        decision_pending=0;
                        decisions++;
                    end else begin
                        long_waits++;
                        must_hold_wait=1;
                    end
                end
            end
            if(dut.state == dut.ST_BIN_DEFERRED_COMMIT) appends++;
            if(dut.m_axi_arvalid || dut.m_axi_awvalid || dut.m_axi_wvalid)
                $fatal(1,"unexpected AXI transaction in partial-page fixture");
        end
        #0.001;
        if(must_hold_wait && (dut.state!=dut.ST_BIN_CURSOR_WAIT ||
                              dut.tile_metadata_wait_q!=2))
            $fatal(1,"renderer advanced before the delayed coverage decision");
    end

    initial begin
        repeat(5000) @(posedge clk);
        $fatal(1,"binning control watchdog");
    end

    task clear_metadata;
        begin
            @(negedge clk);
            dut.geometry_stream_mode_q=1;
            dut.fb_clear_done_seen=1;
            dut.fb_clear_error_seen=0;
            dut.meta_index=0;
            dut.active_tile_last=7;
            dut.state=dut.ST_CLEAR_META;
            while(dut.state==dut.ST_CLEAR_META) @(negedge clk);
            dut.state=dut.ST_IDLE;
            repeat(5) @(negedge clk);
            candidate_reads=0; appends=0; decisions=0;
            reference_before=dut.debug_tile_list_write_count;
        end
    endtask

    task check_metadata(input integer tile, input integer count);
        begin
            dut.state=dut.ST_IDLE;
            dut.meta_index=3'(tile);
            repeat(5) @(negedge clk);
            if(dut.tile_metadata_count_rdata !== 32'(count) ||
               dut.tile_metadata_cursor_rdata !== 32'(count) ||
               dut.tile_metadata_offset_rdata !== 32'hffffffff ||
               dut.tile_metadata_tail_rdata !== 32'hffffffff)
                $fatal(1,"metadata tile=%0d count=%0d actual=%h/%h/%h/%h",tile,count,
                    dut.tile_metadata_count_rdata,dut.tile_metadata_cursor_rdata,
                    dut.tile_metadata_offset_rdata,dut.tile_metadata_tail_rdata);
            checks++;
        end
    endtask

    task begin_box(input integer max_x, input integer max_y,
                   input integer a, input integer b, input integer c);
        begin
            @(negedge clk);
            dut.setup_a0_reg=a; dut.setup_b0_reg=b; dut.setup_c0_reg=c;
            dut.setup_a1_reg=0; dut.setup_b1_reg=0; dut.setup_c1_reg=1;
            dut.setup_a2_reg=0; dut.setup_b2_reg=0; dut.setup_c2_reg=1;
            dut.bbox_min_tile_x=0; dut.bbox_max_tile_x=max_x;
            dut.bbox_max_tile_y=max_y;
            dut.iter_tile_x=0; dut.iter_tile_y=0; dut.iter_tile_index=0;
            dut.tri_index=7;
            dut.bin_commit_new_beat=0;
            dut.state=dut.ST_BIN_CURSOR_READ;
        end
    endtask

    task begin_box_at(input integer min_x, input integer max_x, input integer y,
                      input integer a, input integer b, input integer c);
        begin
            begin_box(max_x,y,a,b,c);
            dut.bbox_min_tile_x=min_x;
            dut.iter_tile_x=min_x;
            dut.iter_tile_y=y;
            dut.iter_tile_index=y*4+min_x;
        end
    endtask

    task finish_box;
        begin
            while(dut.state!=dut.ST_NEXT_TRI) @(negedge clk);
            dut.state=dut.ST_IDLE;
            repeat(5) @(negedge clk);
            if(decision_pending || decisions!=candidate_reads)
                $fatal(1,"missing or duplicated coverage decisions reads=%0d decisions=%0d",candidate_reads,decisions);
        end
    endtask

    initial begin
        repeat(6) @(negedge clk); resetn=1;
        clear_metadata();
        begin_box(3,1,0,0,-1);
        finish_box();
        if(candidate_reads!=8 || appends!=0 || dut.debug_tile_list_write_count!==32'(reference_before))
            $fatal(1,"all-empty box candidates=%0d appends=%0d refs=%0d",
                candidate_reads,appends,dut.debug_tile_list_write_count);
        for(i=0;i<8;i++) check_metadata(i,0);
        $display("PASS binning all-empty box: eight candidates, zero appends, unchanged metadata");

        clear_metadata();
        // For tile0, max(x+y-31)=-1. Tile1 has covered integer samples.
        begin_box(1,0,1,1,-31);
        finish_box();
        if(candidate_reads!=2 || appends!=1 || dut.debug_tile_list_write_count!==32'(reference_before+1))
            $fatal(1,"partial box candidates=%0d appends=%0d refs=%0d",
                candidate_reads,appends,dut.debug_tile_list_write_count);
        check_metadata(0,0); check_metadata(1,1);
        $display("PASS binning partial box: only intersecting tile receives one ordered append");

        clear_metadata();
        begin_box_at(3,3,1,1,0,-63); // E=0 at the far edge must be kept.
        finish_box();
        begin_box_at(2,2,0,1,0,-48); // A new C and tile have max(E)=-1.
        finish_box();
        if(candidate_reads!=2 || appends!=1 || decisions!=2 ||
           dut.debug_tile_list_write_count!==32'(reference_before+1))
            $fatal(1,"coordinates/C changed between jobs mixed decisions");
        check_metadata(7,1); check_metadata(2,0);
        $display("PASS binning coordinate/C alignment: sequential keep and reject jobs");

        for(reset_delay=1;reset_delay<=COVERAGE_STAGES;reset_delay++) begin
            clear_metadata();
            begin_box(0,0,0,0,-1);
            repeat(reset_delay) @(negedge clk);
            if(dut.state!=dut.ST_BIN_CURSOR_WAIT)
                $fatal(1,"missing deep WAIT before reset delay=%0d",reset_delay);
            if(dut.bin_tile_coverage_valid !== (reset_delay == COVERAGE_STAGES))
                $fatal(1,"misaligned registered decision at reset delay=%0d",reset_delay);
            resetn=0;
            repeat(4) @(negedge clk);
            if(dut.bin_tile_coverage_valid || dut.tile_bins.pending_ram_we_q ||
               dut.tile_bins.tile_metadata_count_we_q || dut.tile_bins.tile_metadata_cursor_we_q)
                $fatal(1,"reset retained pending coverage or append");
            resetn=1;
            repeat(12) begin
                @(negedge clk);
                if(dut.bin_tile_coverage_valid || dut.tile_bins.pending_ram_we_q ||
                   dut.tile_bins.tile_metadata_count_we_q || dut.tile_bins.tile_metadata_cursor_we_q)
                    $fatal(1,"stale post-reset coverage or append delay=%0d",reset_delay);
            end
            clear_metadata();
            begin_box(0,0,0,0,0); // A stale reject must not consume this job.
            finish_box();
            if(candidate_reads!=1 || appends!=1 ||
               dut.debug_tile_list_write_count!==32'(reference_before+1))
                $fatal(1,"post-reset boundary tile was rejected or duplicated");
            check_metadata(0,1);
        end
        if(long_waits==0) $fatal(1,"extended DSP latency did not exercise saturated WAIT");
        $display("PASS binning reset at all %0d stages, including a pending registered rejection",COVERAGE_STAGES);
        $display("PASS binning delayed coverage: saturated WAIT cycles=%0d",long_waits);
        $display("PASS renderer conservative tile binning control checks=%0d",checks);
        $finish;
    end
endmodule
