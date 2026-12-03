`timescale 1ns / 1ps

// Captured post-clip stream through the full four-lane Fury tile backend.
// DDR is a bounded, byte-strobed AXI memory model, not a response generator
// that changes texture contents according to the currently bound descriptor.
module tb_mygpu_quake_backend #(
    parameter integer TRIANGLES=113,
    parameter integer FRAME_ROWS=368,
    parameter integer INTERLEAVE_READS=0,
    parameter integer WRITE_PROBE=0,
    parameter integer CHECK_PASSIVE=0
);
    reg clk=0, tmu_clk=0, resetn=0, start=0;
    always #1.25 clk=~clk;
    initial begin #0.417; forever #1.041667 tmu_clk=~tmu_clk; end
    reg stream_valid=0, stream_done=0;
    reg [1:0] stream_kind=0;
    reg [255:0] stream_data=0, geometry[0:1563];
    wire stream_ready, done, error;
    wire [3:0] arid;
    wire [63:0] araddr, awaddr;
    wire [7:0] arlen, awlen;
    wire arvalid, arready, rready, awvalid, awready, wvalid, wready, wlast, bready;
    reg [3:0] rid=0;
    reg [127:0] rdata=0;
    reg rvalid=0, rlast=0, bvalid=0;
    wire [127:0] wdata;
    wire [15:0] wstrb;
    wire [31:0] error_code, error_state;
    reg [127:0] framebuffer[0:131071], setup_mem[0:131071], list_mem[0:131071];
    reg [127:0] textures[0:65535], descriptors[0:11];
    reg read_active=0, write_active=0, pending_b=0;
    reg [63:0] read_addr, write_addr;
    reg [7:0] read_len, write_len;
    integer read_beat=0, write_beat=0, b_due=0;
    reg [31:0] rng=32'h31415926;
    integer cycles=0, reads=0, writes=0, token=0;
    reg [15:0] read_pending=0, read_ids_seen=0;
    reg [63:0] read_addresses[0:15];
    reg [7:0] read_lengths[0:15], read_beats[0:15];
    integer peak_reads=0, pending_count, selected_id, candidate_id;
    integer bus_file;
    initial if(CHECK_PASSIVE) bus_file=$fopen("backend_bus.log","w");
    always @(posedge clk) if(resetn && CHECK_PASSIVE) begin
        if(arvalid && arready) $fdisplay(bus_file,"%0d AR %h %h %h",cycles,arid,araddr,arlen);
        if(awvalid && awready) $fdisplay(bus_file,"%0d AW %h %h",cycles,awaddr,awlen);
        if(wvalid && wready) $fdisplay(bus_file,"%0d W %h %h %b",cycles,wdata,wstrb,wlast);
        if(dut.backend_lane0_start || dut.backend_lane1_start ||
           dut.backend_lane2_start || dut.backend_lane3_start)
            $fdisplay(bus_file,"%0d TILE %h %b%b%b%b",cycles,dut.backend_start_tile_index,
                dut.backend_lane3_start,dut.backend_lane2_start,
                dut.backend_lane1_start,dut.backend_lane0_start);
        if(dut.backend_lane0.raster_lane.probe_enable ||
           dut.backend_lane1.raster_lane.probe_enable ||
           dut.backend_lane2.raster_lane.probe_enable ||
           dut.backend_lane3.raster_lane.probe_enable)
            $fatal(1,"legacy active probe must remain disabled");
    end
    wire reads_busy=INTERLEAVE_READS ? |read_pending : read_active;
    assign arready=rng[0] && (INTERLEAVE_READS ? !read_pending[arid] : (!read_active && !rvalid));
    assign awready=!write_active && !pending_b && !bvalid && rng[1];
    assign wready=write_active && rng[2];

    function automatic [127:0] read_line(input reg [63:0] addr);
        begin
            if (addr[3:0]!=0) $fatal(1,"backend unaligned address %h",addr);
            if (addr>=64'h90000000 && addr<64'h90200000) read_line=framebuffer[(addr-64'h90000000)/16];
            else if (addr>=64'h91000000 && addr<64'h91200000) read_line=setup_mem[(addr-64'h91000000)/16];
            else if (addr>=64'h95000000 && addr<64'h95200000) read_line=list_mem[(addr-64'h95000000)/16];
            else if (addr>=64'h98000000 && addr<64'h98100000) read_line=textures[(addr-64'h98000000)/16];
            else if (addr>=64'h92000000 && addr<64'h920000c0) read_line=descriptors[(addr-64'h92000000)/16];
            else $fatal(1,"backend read outside fixture %h",addr);
            if ($isunknown(read_line)) $fatal(1,"backend uninitialized read %h",addr);
        end
    endfunction
    task write_line(input reg [63:0] addr, input reg [127:0] data, input reg [15:0] strobe);
        reg [127:0] old;
        begin
            old=read_line(addr);
            for(integer b=0;b<16;b++) if(strobe[b]) old[b*8 +: 8]=data[b*8 +: 8];
            if(addr>=64'h90000000 && addr<64'h90200000) framebuffer[(addr-64'h90000000)/16]=old;
            else if(addr>=64'h91000000 && addr<64'h91200000) setup_mem[(addr-64'h91000000)/16]=old;
            else if(addr>=64'h95000000 && addr<64'h95200000) list_mem[(addr-64'h95000000)/16]=old;
            else $fatal(1,"backend wrote immutable resource %h",addr);
            if(addr==64'h90000000+178*2560+(249/4)*16)
                $display("BACKEND_PIXEL triangle_inputs=%0d color=%h",TRIANGLES,old[63:32]);
        end
    endtask
    reg stalled_ar=0,stalled_aw=0,stalled_w=0;
    reg [75:0] held_ar;
    reg [71:0] held_aw;
    reg [144:0] held_w;
    always @(posedge clk) if(resetn) begin
        cycles++;
        rng<={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
        if(cycles%200000==0) $display("BACKEND_PROGRESS cycles=%0d tokens=%0d read=%0d write=%0d state=%0d",
            cycles,token,reads,writes,dut.state);
        if(cycles>10000000 || error) $fatal(1,"backend timeout/error state=%0d code=%0d",error_state,error_code);
        pending_count=INTERLEAVE_READS ? $countones(read_pending) : read_active;
        if(pending_count>peak_reads) peak_reads=pending_count;
        if(stalled_ar && (!arvalid || {arid,araddr,arlen}!==held_ar)) $fatal(1,"unstable AR");
        if(stalled_aw && (!awvalid || {awaddr,awlen}!==held_aw)) $fatal(1,"unstable AW");
        if(stalled_w && (!wvalid || {wdata,wstrb,wlast}!==held_w)) $fatal(1,"unstable W");
        stalled_ar=arvalid&&!arready; held_ar={arid,araddr,arlen};
        stalled_aw=awvalid&&!awready; held_aw={awaddr,awlen};
        stalled_w=wvalid&&!wready; held_w={wdata,wstrb,wlast};
        if(arvalid && arready) begin
            read_ids_seen[arid]<=1;
            reads++;
            if(INTERLEAVE_READS) begin
                read_pending[arid]<=1;
                read_addresses[arid]<=araddr;
                read_lengths[arid]<=arlen;
                read_beats[arid]<=0;
            end else begin
                read_active<=1; read_addr<=araddr; read_len<=arlen; read_beat<=0; rid<=arid;
            end
        end
        if(INTERLEAVE_READS) begin
            // One outstanding burst per ID preserves same-ID ordering while
            // allowing the DDR model to interleave beats of different bursts.
            if(!rvalid && rng[3]) begin
                selected_id=-1;
                for(integer slot=0;slot<16;slot++) begin
                    candidate_id=(int'(rng[15:12])+slot)%16;
                    if(selected_id<0 && read_pending[candidate_id]) selected_id=candidate_id;
                end
                if(selected_id>=0) begin
                    rid<=selected_id;
                    rdata<=read_line(read_addresses[selected_id]+read_beats[selected_id]*16);
                    rlast<=read_beats[selected_id]==read_lengths[selected_id];
                    rvalid<=1;
                end
            end else if(rvalid && rready) begin
                rvalid<=0;
                if(rlast) read_pending[rid]<=0;
                else read_beats[rid]<=read_beats[rid]+1;
            end
        end else begin
            if(read_active && !rvalid && rng[3]) begin
                rdata<=read_line(read_addr+read_beat*16);
                rvalid<=1; rlast<=read_beat==read_len;
            end else if(rvalid && rready) begin
                rvalid<=0;
                if(rlast) read_active<=0;
                else read_beat<=read_beat+1;
            end
        end
        if(awvalid && awready) begin
            write_active<=1; write_addr<=awaddr; write_len<=awlen; write_beat<=0; writes++;
        end
        if(wvalid && wready) begin
            if(wlast !== (write_beat==write_len)) $fatal(1,"backend WLAST length mismatch");
            write_line(write_addr+write_beat*16,wdata,wstrb);
            if(wlast) begin write_active<=0; pending_b<=1; b_due=cycles+5+rng[7:4]; end
            else write_beat<=write_beat+1;
        end
        if(pending_b && cycles>=b_due) begin bvalid<=1; pending_b<=0; end
        if(bvalid && bready) bvalid<=0;
    end

    mygpu_streaming_tile_renderer #(.FURY_TMU_PROFILE(1),.FURY_GEOMETRY_ONLY(1)) dut (
        .clk(clk),.resetn(resetn),.tmu_clk(tmu_clk),.tmu_resetn(resetn),.start(start),
        .clear_color(32'hff808080),.target_base_addr(64'h90000000),
        // KMD rounds the 360-row half-resolution target up to whole tiles.
        .framebuffer_width(16'd640),.framebuffer_height(16'(FRAME_ROWS)),.framebuffer_stride_bytes(32'd2560),
        .vertex_base_addr(64'd0),.vertex_extended_format(1'b1),.primitive_base_addr(64'd0),
        .vertex_count(32'd0),.triangle_count(32'd0),.texture_enable(1'b1),
        .texture_descriptor_base_addr(64'h92000000),.texture_descriptor_count(32'd12),.texture_generation(32'd1),
        .fragment_probe_enable(WRITE_PROBE != 0),.fragment_probe_clear(1'b0),
        .fragment_probe_x(11'd71),.fragment_probe_y(10'd15),
        .geometry_stream_enable(1'b1),.geometry_stream_valid(stream_valid),.geometry_stream_ready(stream_ready),
        .geometry_stream_kind(stream_kind),.geometry_stream_data(stream_data),.geometry_stream_done(stream_done),
        .geometry_stream_error(1'b0),.geometry_trace_enable(1'b0),.done(done),.error(error),
        .debug_error_code(error_code),.debug_error_state(error_state),
        .m_axi_arid(arid),.m_axi_araddr(araddr),.m_axi_arlen(arlen),.m_axi_arvalid(arvalid),.m_axi_arready(arready),
        .m_axi_rid(rid),.m_axi_rdata(rdata),.m_axi_rresp(2'b00),.m_axi_rlast(rlast),.m_axi_rvalid(rvalid),.m_axi_rready(rready),
        .m_axi_awaddr(awaddr),.m_axi_awlen(awlen),.m_axi_awvalid(awvalid),.m_axi_awready(awready),.frontend_m_axi_awready(awready),
        .m_axi_wdata(wdata),.m_axi_wstrb(wstrb),.m_axi_wlast(wlast),.m_axi_wvalid(wvalid),.m_axi_wready(wready),
        .m_axi_bresp(2'b00),.m_axi_bvalid(bvalid),.m_axi_bready(bready)
    );
`define OBSERVE_PIXEL(LANE, ID) \
    always @(posedge clk) if(resetn && dut.LANE.raster_lane.tile_x_upper_q==15 && \
                            dut.LANE.raster_lane.tile_y_upper_q==11) begin \
        if(dut.LANE.raster_lane.start) \
            $display("BACKEND_DISPATCH lane=%0d tri=%0d pipeline=%h texture=%0d",ID, \
                dut.LANE.raster_lane.setup_triangle_index,dut.LANE.raster_lane.setup_pipeline_state, \
                dut.LANE.raster_lane.setup_texture_index); \
        if(dut.LANE.raster_lane.capture_depth_relation1 && dut.LANE.raster_lane.pending_write_addr1==12) \
            $display("BACKEND_DEPTH lane=%0d tri=%0d incoming=%h stored=%h coverage=%b",ID, \
                dut.LANE.raster_lane.triangle_index_q,dut.LANE.raster_lane.pending_write_depth1, \
                dut.LANE.raster_lane.pending_destination_depth1,dut.LANE.raster_lane.pending_coverage_en1); \
        if(dut.LANE.raster_lane.texture_req_valid && dut.LANE.raster_lane.texture_req_ready && \
           dut.LANE.raster_lane.texture_issue_meta[10:5]==12) \
            $display("BACKEND_UV lane=%0d tri=%0d mask=%h u=%0d v=%0d",ID, \
                dut.LANE.raster_lane.triangle_index_q,dut.LANE.raster_lane.texture_req_mask, \
                $signed(dut.LANE.raster_lane.texture_req_u1),$signed(dut.LANE.raster_lane.texture_req_v1)); \
        if(dut.LANE.raster_lane.fragment_input_valid && dut.LANE.raster_lane.fragment_input_enable1 && \
           dut.LANE.raster_lane.fragment_input_addr1==12) \
            $display("BACKEND_FRAGMENT lane=%0d tri=%0d texel=%h destination=%h",ID, \
                dut.LANE.raster_lane.triangle_index_q,dut.LANE.raster_lane.texture_rsp_texel1, \
                dut.LANE.raster_lane.fragment_input_destination1); \
        if(dut.LANE.raster_lane.tile_write_en1 && dut.LANE.raster_lane.tile_write_addr1==12) \
            $display("BACKEND_WRITE lane=%0d tri=%0d color=%h",ID, \
                dut.LANE.raster_lane.triangle_index_q,dut.LANE.raster_lane.tile_write_color1); \
    end
    `OBSERVE_PIXEL(backend_lane0,0)
    `OBSERVE_PIXEL(backend_lane1,1)
    `OBSERVE_PIXEL(backend_lane2,2)
    `OBSERVE_PIXEL(backend_lane3,3)
`undef OBSERVE_PIXEL
    initial begin
        if(TRIANGLES<1 || TRIANGLES>391) $fatal(1,"invalid triangle prefix");
        if(FRAME_ROWS<16 || FRAME_ROWS>368 || FRAME_ROWS%16) $fatal(1,"invalid tile-aligned row count");
        for(integer i=0;i<131072;i++) begin framebuffer[i]=0; setup_mem[i]=0; list_mem[i]=0; end
        $readmemh("pair_textures.mem",textures);
        $readmemh("pair_descriptors.mem",descriptors);
        $readmemh("scene_geometry.mem",geometry);
        repeat(8) @(negedge clk); resetn=1;
        repeat(8) @(negedge clk); start=1;
        @(negedge clk); start=0;
        for(token=0;token<TRIANGLES*4;token++) begin
            @(negedge clk); stream_valid=1; stream_kind=token%4; stream_data=geometry[token];
            do @(posedge clk); while(!stream_ready);
            @(negedge clk); stream_valid=0;
        end
        stream_done=1;
        wait(done); @(negedge clk);
        if(CHECK_PASSIVE) begin
            $fclose(bus_file);
            repeat(8) @(negedge clk);
            if(WRITE_PROBE) begin
                $display("PXP1 status=%h rop_tri=%0d store_tri=%0d rop=%h store=%h flush=%h axi=%h",
                    dut.fragment_probe_status, dut.fragment_probe_triangle,
                    dut.fragment_probe_u_over_w, dut.fragment_probe_inv_w,
                    dut.fragment_probe_u, dut.fragment_probe_v, dut.fragment_probe_texel);
                if(dut.fragment_probe_texture_index!==32'h50585031 ||
                   (dut.fragment_probe_status & 32'h800203ff)!==32'h8002037f ||
                   dut.fragment_probe_triangle!==65 || dut.fragment_probe_u_over_w!==65 ||
                   dut.fragment_probe_inv_w!==32'hff120904 || dut.fragment_probe_u!==32'hff120904 ||
                   dut.fragment_probe_v!==32'hff120904 || dut.fragment_probe_texel!==32'hff120904 ||
                   dut.fragment_probe_v_over_w!==32'h000f0047 ||
                   dut.fragment_probe_u_dx!==4 || dut.fragment_probe_u_dy!==1)
                    $fatal(1,"PXP1 captured Quake pixel mismatch");
                $display("PIN1 record=%h", dut.fragment_probe_details);
                if(dut.fragment_probe_details[31:0]!==32'h50494e31 ||
                   dut.fragment_probe_details[32]!==1'b1 ||
                   dut.fragment_probe_details[34]!==1'b0 ||
                   dut.fragment_probe_details[95:64]!==65 ||
                   dut.fragment_probe_details[479:448]!==dut.fragment_probe_depth ||
                   dut.fragment_probe_details[511:480]!==32'h000f0047)
                    $fatal(1,"PIN1 captured Quake association mismatch");
            end
        end
        $display("BACKEND_RESULT triangles=%0d cycles=%0d pixel=%h",TRIANGLES,cycles,
            framebuffer[(178*2560+(249/4)*16)/16][63:32]);
        $writememh("backend_framebuffer.mem",framebuffer,0,640*((FRAME_ROWS>360)?360:FRAME_ROWS)/4-1);
        $display("BACKEND_READS interleave=%0d peak=%0d ids=%h rows=%0d",INTERLEAVE_READS,peak_reads,read_ids_seen,FRAME_ROWS);
        if(error || reads_busy || rvalid || write_active || pending_b || bvalid) $fatal(1,"backend not drained");
        if(INTERLEAVE_READS && peak_reads<2) $fatal(1,"test did not exercise concurrent read IDs");
        $display("PASS Quake captured backend replay completed; inspect image/pixel comparison separately");
        $finish;
    end
endmodule
