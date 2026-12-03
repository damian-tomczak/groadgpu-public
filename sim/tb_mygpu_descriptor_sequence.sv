`timescale 1ns / 1ps

// Frontend-only diagnostic. Captured mode keeps two triangles per binding run;
// full-frame software/FPGA comparison is still required on real hardware.
module tb_mygpu_descriptor_sequence #(
    parameter CAPTURED_INPUT=0, N=72, STRESS=0, TRACE_ENABLE=0,
    parameter SEED=1, INJECT_STALE=0, CORRUPTION_DIAGNOSTICS=1
);
    localparam TRACE_ACTIVE = TRACE_ENABLE && CORRUPTION_DIAGNOSTICS;
    reg clk=0, resetn=0, start=0;
    always #1.25 clk=~clk;
    reg stream_valid=0;
    reg [1:0] stream_kind=0;
    reg [255:0] stream_data=0;
    wire stream_ready, error;
    wire [63:0] araddr, awaddr;
    wire [127:0] wdata;
    wire [15:0] wstrb;
    wire [7:0] awlen, arlen;
    wire awvalid;
    wire [3:0] arid;
    wire arvalid, rready, wvalid, wlast, bready;
    reg arready=0, awready=0, wready=0;
    reg [3:0] rid=0, pending_rid=0;
    reg [127:0] rdata='x, pending_rdata=0;
    reg rvalid=0, bvalid=0, read_pending=0, response_pending=0;
    integer read_delay=0, response_delay=0;
    reg [31:0] rng=SEED;
    integer cycles=0, emitted=0, reads=0, cache_hits=0;
    integer written=0, write_beat=0, write_length=0, write_triangle=0;
    integer vertex_traces=0, primitive_traces=0;
    integer boosted_setups=0, native_setups=0;
    reg expected_precision[0:N-1];
    integer ar_stalls=0, aw_stalls=0, w_stalls=0, r_stalls=0, b_stalls=0;
    integer delayed_reads=0, delayed_responses=0, responses=0, addresses=0;
    reg write_active=0, write_setup=0, write_vertex=0, write_primitive=0, seen16=0;
    reg [11:0] slots[0:N-1];
    reg [31:0] source_triangles[0:N-1];
    reg [255:0] captured_geometry[0:N*4-1];
    reg [127:0] captured_descriptors[0:34];
    integer tags[0:15];
    reg [767:0] expected_observation[0:N-1];
    reg held_aw=0, held_w=0, held_ar=0, held_r=0, held_b=0, held_stream=0;
    reg [71:0] saved_aw;
    reg [144:0] saved_w;
    reg [75:0] saved_ar;
    reg [131:0] saved_r;
    reg [257:0] saved_stream;

    function automatic [127:0] descriptor(input integer slot);
        reg [127:0] d;
        d=0;
        d[63:0]=64'h98000000+slot*4096;
        d[79:64]=slot%2 ? 32:64;
        d[95:80]=slot%2 ? 128:64;
        d[103:96]=1;
        d[126:112]=slot+1;
        descriptor=CAPTURED_INPUT ? captured_descriptors[slot]:d;
    endfunction

    function automatic [255:0] token(input integer triangle_index, kind);
        reg [255:0] d;
        d=0;
        if(kind==0) begin
            d[31:0]=32'hffffffff;
            d[54:32]=23'h550236;
            d[55]=1;
            d[67:56]=slots[triangle_index];
        end else begin
            d[15:0]=kind==2 ? 16'd256:16'd0;
            d[31:16]=kind==3 ? 16'd256:16'd0;
            d[63:32]=32'd8388608;
            // Constant reciprocal W alternates a legacy Q8 plane (W=1)
            // with a safe Q16 plane. The expected flag does not depend on
            // the DUT's own range-selection output.
            d[159:128]=triangle_index%2 ? 32'd1024 : 32'd65536;
            d[191:160]=32'hffffffff;
        end
        token=CAPTURED_INPUT ? captured_geometry[triangle_index*4+kind]:d;
    endfunction

    function automatic [127:0] expected_primitive(input integer triangle_index);
        reg [255:0] h;
        reg [127:0] p;
        h=token(triangle_index,0);
        p[15:0]=3*triangle_index;
        p[31:16]=3*triangle_index+1;
        p[47:32]=3*triangle_index+2;
        p[63:48]=h[47:32];
        p[95:64]=h[31:0];
        p[127:96]={9'd0,h[54:48],h[67:56],3'd0,h[55]};
        expected_primitive=p;
    endfunction

    // Independent bounded delays; never change a stalled VALID payload.
    always @(negedge clk) if(resetn) begin
        rng=rng^(rng<<13); rng=rng^(rng>>17); rng=rng^(rng<<5);
        arready=!read_pending && !rvalid && (!STRESS || rng[0]);
        awready=!write_active && !response_pending && !bvalid && (!STRESS || rng[1]);
        wready=write_active && (!STRESS || rng[2]);
    end

    always @(posedge clk) if(resetn) begin
        cycles++;
        if(cycles>10000000 || error) $fatal(1,"descriptor sequence stalled/error emitted=%0d state=%0d",emitted,dut.state);
        if(held_aw && (!awvalid || {awaddr,awlen}!==saved_aw)) $fatal(1,"AW unstable during stall");
        if(held_w && (!wvalid || {wdata,wstrb,wlast}!==saved_w)) $fatal(1,"W unstable during stall");
        if(held_ar && (!arvalid || {araddr,arid,arlen}!==saved_ar)) $fatal(1,"AR unstable during stall");
        if(held_r && (!rvalid || {rid,rdata}!==saved_r)) $fatal(1,"test memory R unstable during stall");
        if(held_b && !bvalid) $fatal(1,"test memory B lost during stall");
        if(held_stream && (!stream_valid || {stream_kind,stream_data}!==saved_stream)) $fatal(1,"stream unstable during stall");
        held_aw=awvalid&&!awready; saved_aw={awaddr,awlen};
        held_w=wvalid&&!wready; saved_w={wdata,wstrb,wlast};
        held_ar=arvalid&&!arready; saved_ar={araddr,arid,arlen};
        held_r=rvalid&&!rready; saved_r={rid,rdata};
        held_b=bvalid&&!bready;
        held_stream=stream_valid&&!stream_ready; saved_stream={stream_kind,stream_data};
        ar_stalls+=held_ar; aw_stalls+=held_aw; w_stalls+=held_w;
        r_stalls+=held_r; b_stalls+=held_b;

        if(arvalid && arready) begin
            if(araddr<64'h92000000 || araddr>=64'h92000230 || araddr[3:0]!=0 || arlen!=0)
                $fatal(1,"unexpected descriptor AR %h len=%0d",araddr,arlen);
            if(emitted>=N || araddr!==64'h92000000+slots[emitted]*16)
                $fatal(1,"descriptor AR selects wrong slot triangle=%0d addr=%h",emitted,araddr);
            pending_rdata=descriptor(slots[emitted]);
            if(INJECT_STALE && seen16 && slots[emitted]==0) pending_rdata=descriptor(16);
            if(slots[emitted]==16) seen16=1;
            pending_rid=arid; read_pending=1;
            read_delay=STRESS ? 1+(rng[15:8]%19):1;
            delayed_reads++; reads++;
            $display("Descriptor AR: source_triangle=%0d slot=%0d addr=%h delay=%0d",
                source_triangles[emitted],slots[emitted],araddr,read_delay);
        end else if(read_pending) begin
            if(read_delay==0) begin
                rdata<=pending_rdata; rid<=pending_rid; rvalid<=1; read_pending=0;
            end else read_delay--;
        end else if(rvalid && rready) begin
            rvalid<=0; rdata<='x;
        end

        if(bvalid && bready) begin bvalid<=0; responses++; end
        if(response_pending) begin
            if(response_delay==0) begin bvalid<=1; response_pending=0; end
            else response_delay--;
        end
        if(awvalid && awready) begin
            if(write_active || response_pending || bvalid) $fatal(1,"unexpected outstanding AW");
            addresses++;
            write_active=1; write_beat=0; write_length=awlen+1;
            write_setup=awaddr>=64'h91000000 && awaddr<64'h91000000+N*256;
            write_vertex=awaddr>=64'h90a00000 && awaddr<64'h90a00000+N*96;
            write_primitive=awaddr>=64'h90c00000 && awaddr<64'h90c00000+N*16;
            if(write_setup) begin
                write_triangle=(awaddr-64'h91000000)/256;
                if(awaddr[7:0]!=0 || awlen!=(TRACE_ACTIVE ? 15:9) || write_triangle!=written)
                    $fatal(1,"invalid setup AW addr=%h len=%0d written=%0d",awaddr,awlen,written);
            end else if(write_vertex) begin
                write_triangle=(awaddr-64'h90a00000)/96;
                if(!TRACE_ACTIVE || awaddr!=64'h90a00000+vertex_traces*96 || awlen!=5)
                    $fatal(1,"invalid geometry vertex AW");
            end else if(write_primitive) begin
                write_triangle=(awaddr-64'h90c00000)/16;
                if(!TRACE_ACTIVE || awaddr!=64'h90c00000+primitive_traces*16 || awlen!=0)
                    $fatal(1,"invalid geometry primitive AW");
            end else if(!(awaddr>=64'h90000000 && awaddr<64'h90200000) &&
                        !(awaddr>=64'h95000000 && awaddr<64'h96000000))
                $fatal(1,"unexpected AW addr=%h",awaddr);
        end
        if(wvalid && wready) begin
            if(!write_active || wlast!==(write_beat==write_length-1))
                $fatal(1,"invalid AXI W beat=%0d length=%0d",write_beat,write_length);
            if(write_setup || write_vertex || write_primitive)
                if(wstrb!==16'hffff) $fatal(1,"partial setup/trace write");
            if(write_setup) begin
                if(write_beat==4) begin
                    if(wdata[107:96]!==slots[write_triangle])
                        $fatal(1,"setup DDR index mismatch triangle=%0d",write_triangle);
                    if(wdata[108]!==expected_precision[write_triangle] ||
                       wdata[127:109]!==19'd0)
                        $fatal(1,"setup DDR precision mismatch triangle=%0d flag=%b expected=%b",
                            write_triangle,wdata[108],expected_precision[write_triangle]);
                end
                if(write_beat==6 && !CAPTURED_INPUT &&
                   (wdata[63:0]!==64'd0 ||
                    wdata[95:64] !== (write_triangle%2 ? 32'd67108864 : 32'd16777216)))
                    $fatal(1,"setup DDR reciprocal-W scale mismatch triangle=%0d data=%h",
                        write_triangle,wdata);
                if(write_beat==9) begin
                    if(wdata!==descriptor(slots[write_triangle]))
                        $fatal(1,"setup DDR descriptor mismatch source_triangle=%0d got=%h expected=%h",
                            source_triangles[write_triangle],wdata,descriptor(slots[write_triangle]));
                end
                if(write_beat>=10 && wdata!==expected_observation[write_triangle][(write_beat-10)*128 +:128])
                    $fatal(1,"descriptor observation mismatch source_triangle=%0d beat=%0d got=%h expected=%h",
                        source_triangles[write_triangle],write_beat,wdata,
                        expected_observation[write_triangle][(write_beat-10)*128 +:128]);
                if(wlast) written++;
            end
            if(write_vertex) begin
                if(wdata!==128'(token(write_triangle,1+write_beat/2)>>(128*(write_beat%2))))
                    $fatal(1,"geometry vertex mismatch triangle=%0d beat=%0d",write_triangle,write_beat);
                if(wlast) vertex_traces++;
            end
            if(write_primitive) begin
                if(wdata!==expected_primitive(write_triangle)) $fatal(1,"geometry primitive mismatch triangle=%0d",write_triangle);
                primitive_traces++;
            end
            write_beat++;
            if(wlast) begin
                write_active=0; response_pending=1;
                response_delay=STRESS ? 1+(rng[23:16]%17):1;
                delayed_responses++;
            end
        end
        if(dut.state==dut.ST_STREAM_HEADER_DECODE) begin
            expected_observation[emitted]=0;
            expected_observation[emitted][31:0]=32'h31525444;
            expected_observation[emitted][63:32]=emitted;
            expected_observation[emitted][79:64]=slots[emitted];
            expected_observation[emitted][127:96]=32'h503;
            if(tags[slots[emitted]%16]>=0) begin
                expected_observation[emitted][98]=1;
                expected_observation[emitted][95:80]=tags[slots[emitted]%16];
                expected_observation[emitted][383:256]=descriptor(tags[slots[emitted]%16]);
            end
        end
        if(arvalid && arready) begin
            expected_observation[emitted][100]=1;
            expected_observation[emitted][191:128]=araddr;
            expected_observation[emitted][223:192]=32'h40000 | arid;
        end
        if(rvalid && rready) begin
            expected_observation[emitted][105]=1;
            expected_observation[emitted][223:192]|=32'h40000000 | (rid<<20);
            expected_observation[emitted][511:384]=rdata;
            expected_observation[emitted][101]=1;
            expected_observation[emitted][255:224]|=32'h400 | rid;
            expected_observation[emitted][639:512]=rdata;
        end
        if(dut.state==dut.ST_STREAM_DESC_CACHE_CHECK) begin
            if(dut.prim_texture_descriptor_index!==slots[emitted] ||
               dut.prim_texture_descriptor_cache_hit_q!==(tags[slots[emitted]%16]==slots[emitted]))
                $fatal(1,"renderer cache tag mismatch source_triangle=%0d slot=%0d",source_triangles[emitted],slots[emitted]);
            if(dut.prim_texture_descriptor_cache_hit_q) begin
                expected_observation[emitted][99]=1;
                cache_hits++;
                if(dut.prim_texture_descriptor_cache_data_q!==descriptor(slots[emitted]))
                    $fatal(1,"renderer cache data mismatch source_triangle=%0d slot=%0d",source_triangles[emitted],slots[emitted]);
            end else tags[slots[emitted]%16]=slots[emitted];
            expected_observation[emitted][102]=1;
            expected_observation[emitted][103]=!dut.prim_texture_descriptor_cache_hit_q;
            expected_observation[emitted][255:224]|=(slots[emitted]<<16);
            expected_observation[emitted][767:640]=descriptor(slots[emitted]);
        end
        if(dut.setup_generated_payload_capture) begin
            if(emitted>=N || dut.prim_texture_descriptor_index!==slots[emitted] ||
               dut.prim_texture_enable!==1 || dut.prim_texture_descriptor!==descriptor(slots[emitted]))
                $fatal(1,"setup descriptor mismatch source_triangle=%0d slot=%0d got_slot=%0d got=%h expected=%h",
                    source_triangles[emitted],slots[emitted],dut.prim_texture_descriptor_index,
                    dut.prim_texture_descriptor,descriptor(slots[emitted]));
            expected_precision[emitted]=dut.setup_precision_boost;
            if(!CAPTURED_INPUT &&
               dut.setup_precision_boost !== 1'(emitted%2))
                $fatal(1,"generated setup precision mismatch triangle=%0d flag=%b expected=%0d",
                    emitted,dut.setup_precision_boost,emitted%2);
            if(dut.setup_precision_boost) boosted_setups++;
            else native_setups++;
            emitted++;
        end
        if(written==N && !write_active && !response_pending && !bvalid && responses==addresses) begin
            if(emitted!=N || cache_hits==0 || reads==0 ||
               vertex_traces!=TRACE_ACTIVE*N || primitive_traces!=TRACE_ACTIVE*N)
                $fatal(1,"incomplete sequence emitted=%0d trace=%0d/%0d",emitted,vertex_traces,primitive_traces);
            if(!CAPTURED_INPUT && (boosted_setups!=N/2 || native_setups!=(N+1)/2))
                $fatal(1,"missing alternating setup precision coverage boosted=%0d native=%0d",
                    boosted_setups,native_setups);
            if(CAPTURED_INPUT && (cache_hits!=37 || reads!=33)) $fatal(1,"captured cache count mismatch");
            if(STRESS && (ar_stalls==0 || aw_stalls==0 || w_stalls==0 || delayed_reads==0 || delayed_responses==0))
                $fatal(1,"missing AXI backpressure coverage");
            $display("PASS renderer descriptor sequence: setups=%0d DDR=%0d reads=%0d hits=%0d trace=%0d seed=%0d cycles=%0d",
                emitted,written,reads,cache_hits,primitive_traces,SEED,cycles);
            $display("PASS generated setup precision transport: Q8=%0d Q16=%0d, descriptor indices preserved",
                native_setups,boosted_setups);
            $display("AXI coverage: AR_stall=%0d AW_stall=%0d W_stall=%0d R_stall=%0d B_stall=%0d responses=%0d/%0d",
                ar_stalls,aw_stalls,w_stalls,r_stalls,b_stalls,responses,addresses);
            $finish;
        end
    end

    mygpu_streaming_tile_renderer #(.FURY_TMU_PROFILE(1),.FURY_GEOMETRY_ONLY(1),
        .CORRUPTION_DIAGNOSTICS(CORRUPTION_DIAGNOSTICS)) dut (
        .clk(clk),.resetn(resetn),.tmu_clk(clk),.tmu_resetn(resetn),.start(start),
        .clear_color(32'hff808080),.target_base_addr(64'h90000000),
        .framebuffer_width(CAPTURED_INPUT ? 16'd640:16'd16),
        // KMD pads the physical 360-row image to a 368-row tile allocation.
        .framebuffer_height(CAPTURED_INPUT ? 16'd368:16'd16),
        .framebuffer_stride_bytes(CAPTURED_INPUT ? 32'd2560:32'd64),
        .vertex_base_addr(64'd0),.vertex_extended_format(1'b1),.primitive_base_addr(64'd0),
        .vertex_count(32'd0),.triangle_count(32'd0),.texture_enable(1'b1),
        .texture_descriptor_base_addr(64'h92000000),.texture_descriptor_count(32'd35),.texture_generation(32'd1),
        .fragment_probe_enable(1'b0),.fragment_probe_clear(1'b0),.fragment_probe_x(11'd0),.fragment_probe_y(10'd0),
        .geometry_stream_enable(1'b1),.geometry_stream_valid(stream_valid),.geometry_stream_ready(stream_ready),
        .geometry_stream_kind(stream_kind),.geometry_stream_data(stream_data),.geometry_stream_done(1'b0),
        .geometry_stream_error(1'b0),.geometry_trace_enable(TRACE_ENABLE!=0),.error(error),
        .m_axi_arid(arid),.m_axi_araddr(araddr),.m_axi_arlen(arlen),.m_axi_arvalid(arvalid),.m_axi_arready(arready),
        .m_axi_rid(rid),.m_axi_rdata(rdata),.m_axi_rresp(2'b00),.m_axi_rlast(1'b1),.m_axi_rvalid(rvalid),.m_axi_rready(rready),
        .m_axi_awready(awready),.frontend_m_axi_awready(awready),
        .m_axi_awaddr(awaddr),.m_axi_awlen(awlen),.m_axi_awvalid(awvalid),
        .m_axi_wdata(wdata),.m_axi_wstrb(wstrb),
        .m_axi_wlast(wlast),.m_axi_wvalid(wvalid),.m_axi_wready(wready),
        .m_axi_bresp(2'b00),.m_axi_bvalid(bvalid),.m_axi_bready(bready)
    );

    task send(input integer kind, triangle_index);
        @(negedge clk);
        stream_data=token(triangle_index,kind); stream_kind=kind; stream_valid=1;
        do @(posedge clk); while(!stream_ready);
        @(negedge clk); stream_valid=0; stream_data='x;
        if(STRESS) repeat((triangle_index+kind)%4) @(negedge clk);
    endtask

    initial begin
        for(integer i=0;i<16;i++) tags[i]=-1;
        slots[0]=0; slots[1]=16; slots[2]=0; slots[3]=32; slots[4]=16; slots[5]=0;
        for(integer i=6;i<N;i++) slots[i]=((i-6)/2)%33;
        for(integer i=0;i<N;i++) source_triangles[i]=i;
        if(CAPTURED_INPUT) begin
            $readmemh("captured-geometry.mem",captured_geometry);
            $readmemh("captured-descriptors.mem",captured_descriptors);
            $readmemh("captured-slots.mem",slots);
            $readmemh("source-triangles.mem",source_triangles);
        end
        repeat(8) @(negedge clk); resetn=1;
        repeat(8) @(negedge clk); start=1;
        @(negedge clk); start=0;
        for(integer i=0;i<N;i++)
            for(integer k=0;k<4;k++) send(k,i);
    end
endmodule
