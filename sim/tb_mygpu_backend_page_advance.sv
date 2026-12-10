`timescale 1ns / 1ps

// Exercise the real backend consumer as well as its page prefetcher. Invisible
// setup records deliberately isolate list ordering from raster/TMU arithmetic.
// A final visible, coverage-empty batch also checks independent UV/color
// precision metadata and signed color planes through the real backend reader
// and raster-lane capture, without texel reads.
module tb_mygpu_backend_page_advance;
    reg clk=0, resetn=0, start=0;
    always #1.25 clk=~clk;
    reg [31:0] count=15;
    reg [31:0] triangle_limit=1000, id_base=100;
    integer invalid_position=-1;
    reg [511:0] pages[0:2];
    // Paged jobs must fetch IDs from DDR even when the inline bus has data.
    wire [511:0] inline_list_data = count <= 32'd14 ? pages[0] : {16{32'hcafe_dead}};
    wire list_req, list_ready, setup_req, done, error;
    wire skipped_write;
    wire [63:0] list_addr;
    wire [7:0] list_len;
    wire [31:0] setup_id, error_code;
    reg [127:0] list_data=0;
    reg [127:0] setup_data=0;
    reg precision_phase=0, check_raster_capture=0;
    wire texture_mem_req;
    integer active_setup_position=0, raster_captures=0, color_hold_checks=0;
    reg list_valid=0, list_active=0, setup_valid=0, setup_active=0;
    reg setup_last=0;
    reg [31:0] rng=32'h27182818;
    integer cycle=0, list_beat=0, setup_beat=0, page=0, seen=0, delay_mode=0;
    integer list_due=0, grants=0, promotions=0;
    wire list_grant=list_req && !list_active && !list_valid && rng[0];
    wire setup_grant=setup_req && !setup_active && !setup_valid && rng[1];
    wire awvalid,wvalid,wlast,bready;
    reg write_active=0,bvalid=0;
    wire awready=!write_active && !bvalid && rng[2];
    wire wready=write_active && rng[3];
    wire promoted;
    function automatic [31:0] expected_id(input integer position);
        expected_id=id_base+position*7;
    endfunction
    task automatic load_pages;
        for(integer p=0;p<3;p++) begin
            pages[p]=0;
            for(integer e=0;e<14;e++) if(p*14+e<count)
                pages[p][e*32 +: 32]=expected_id(p*14+e);
            pages[p][448 +: 32]=((p+1)*14<count) ? p+1 : 32'hffffffff;
            pages[p][480 +: 32]=(count>p*14+14) ? 14 : count-p*14;
        end
    endtask
    function automatic [11:0] expected_slot(input integer position);
        expected_slot=position%2 ? 12'd16 : 12'd0;
    endfunction
    function automatic [31:0] expected_u_c(input integer position);
        expected_u_c=(position+1)*(position%2 ? 65536 : 256);
    endfunction
    function automatic bit expected_color_fractional(input integer position);
        // All four combinations of color/UV flags, including Q8->legacy reuse.
        expected_color_fractional=position==0 || position==3;
    endfunction
    function automatic [63:0] expected_color_plane(input integer position, channel);
        reg signed [15:0] dx,dy;
        reg signed [31:0] c;
        // Distinct signed payloads test both packed beats and all channels.
        // Coverage is empty, so these are transport fixtures rather than a
        // claim that each tuple describes an ordinary visible triangle.
        case(channel)
            0: begin dx=-17*(position+1); dy=32767-position; c=65408+123*position; end
            1: begin dx=-32768+position; dy=257+position; c=-1024+17*position; end
            2: begin dx=83+position; dy=-257-position; c=50001+position; end
            default: begin dx=-1-position; dy=129+position; c=-87031-position; end
        endcase
        expected_color_plane={c,dy,dx};
    endfunction
    function automatic [255:0] expected_color_planes(input integer position);
        expected_color_planes={expected_color_plane(position,3),
            expected_color_plane(position,2),expected_color_plane(position,1),
            expected_color_plane(position,0)};
    endfunction
    wire [255:0] backend_color_planes={
        dut.setup_color_b_c_reg,dut.setup_color_b_dy_reg,dut.setup_color_b_dx_reg,
        dut.setup_color_g_c_reg,dut.setup_color_g_dy_reg,dut.setup_color_g_dx_reg,
        dut.setup_color_r_c_reg,dut.setup_color_r_dy_reg,dut.setup_color_r_dx_reg,
        dut.setup_color_a_c_reg,dut.setup_color_a_dy_reg,dut.setup_color_a_dx_reg};
    wire [255:0] raster_color_planes={
        dut.raster_lane.color_b_c_q,dut.raster_lane.color_b_dy_q,dut.raster_lane.color_b_dx_q,
        dut.raster_lane.color_g_c_q,dut.raster_lane.color_g_dy_q,dut.raster_lane.color_g_dx_q,
        dut.raster_lane.color_r_c_q,dut.raster_lane.color_r_dy_q,dut.raster_lane.color_r_dx_q,
        dut.raster_lane.color_a_c_q,dut.raster_lane.color_a_dy_q,dut.raster_lane.color_a_dx_q};
    function automatic [127:0] precision_record(input integer position, beat);
        reg [127:0] d;
        d=0;
        case(beat)
            0: begin
                d[31:0]=32'hffffffff;
                d[79:64]=16'd1;
                d[95:80]=16'd1;
                d[96]=1; // visible bbox intersects the current tile
                d[97]=1; // real boosted producers are always textured
            end
            // Negative edge constants produce zero coverage, so this valid
            // descriptor is committed but never used for a memory request.
            1: d[95:64]=32'hffffffff;
            2: d[63:32]=32'hffffffff;
            3: begin d[31:0]=32'hffffffff; d[127:96]=32'd1; end
            4: begin
                d[95:64]=expected_u_c(position);
                d[107:96]=expected_slot(position);
                d[108]=position%2;
                d[109]=expected_color_fractional(position);
            end
            6: d[95:64]=position%2 ? 32'd67108864 : 32'd16777216;
            7: d={expected_color_plane(position,1),expected_color_plane(position,0)};
            8: d={expected_color_plane(position,3),expected_color_plane(position,2)};
            9: begin
                d[63:0]=64'h98000000+expected_slot(position)*4096;
                d[79:64]=16'd4;
                d[95:80]=16'd4;
                d[103:96]=8'd1;
            end
        endcase
        precision_record=d;
    endfunction
    always @(negedge clk) if(resetn && check_raster_capture) begin
        if(dut.raster_lane.precision_boost_q !== 1'(raster_captures%2) ||
           dut.raster_lane.color_fractional_q !== expected_color_fractional(raster_captures) ||
           raster_color_planes !== expected_color_planes(raster_captures) ||
           dut.raster_lane.texture_index_q !== expected_slot(raster_captures) ||
           dut.raster_lane.u_c_q !== expected_u_c(raster_captures) ||
           dut.raster_lane.triangle_index_q !== expected_id(raster_captures))
            $fatal(1,"raster setup precision capture mismatch position=%0d flag=%b slot=%0d u_c=%0d triangle=%0d",
                raster_captures,dut.raster_lane.precision_boost_q,
                dut.raster_lane.texture_index_q,dut.raster_lane.u_c_q,
                dut.raster_lane.triangle_index_q);
        raster_captures++;
        check_raster_capture=0;
    end
    always @(negedge clk) if(resetn && precision_phase && dut.raster_lane_busy &&
                            !check_raster_capture && raster_captures>0) begin
        if(dut.raster_lane.color_fractional_q !== expected_color_fractional(raster_captures-1) ||
           raster_color_planes !== expected_color_planes(raster_captures-1))
            $fatal(1,"color setup changed during raster job position=%0d",raster_captures-1);
        color_hold_checks++;
    end
    always @(posedge clk) if(resetn) begin
        cycle++;
        rng<={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
        if(cycle>100000 || (error && invalid_position<0)) $fatal(1,"page consumer error=%0d state=%0d",error_code,dut.state);
        if (count == 0 && (list_req || setup_req || awvalid || wvalid))
            $fatal(1, "empty tile issued a list, setup or framebuffer request");
        if(setup_req && setup_id >= triangle_limit)
            $fatal(1,"out-of-range setup request id=%h limit=%h",setup_id,triangle_limit);
        if(promoted) promotions++;
        if(precision_phase && texture_mem_req)
            $fatal(1,"coverage-empty precision fixture unexpectedly fetched texels");
        if(precision_phase && dut.raster_lane_start) begin
            if(dut.setup_precision_boost_reg !== 1'(raster_captures%2) ||
               dut.setup_color_fractional_reg !== expected_color_fractional(raster_captures) ||
               backend_color_planes !== expected_color_planes(raster_captures) ||
               dut.setup_texture_index_reg !== expected_slot(raster_captures))
                $fatal(1,"backend setup precision decode mismatch position=%0d",
                    raster_captures);
            check_raster_capture=1;
        end
        if(list_grant) begin
            if(list_addr<64'h95000000 || list_addr>=64'h950000c0 || list_addr[5:0]!=0 || list_len!=3)
                $fatal(1,"unexpected list request %h",list_addr);
            page=(list_addr-64'h95000000)/64;
            list_active<=1; list_beat<=0; grants++;
            list_due=cycle+((delay_mode && page!=0) ? 1800 : 4);
        end
        if(list_active && !list_valid && cycle>=list_due && rng[4]) begin
            list_data<=pages[page][128*list_beat +: 128]; list_valid<=1;
        end else if(list_valid && list_ready) begin
            list_valid<=0;
            if(list_beat==3) list_active<=0;
            else list_beat<=list_beat+1;
        end
        setup_valid<=0;
        if(setup_grant) begin
            if(seen>=count || setup_id!==expected_id(seen))
                $fatal(1,"page consumer order count=%0d slow=%0d position=%0d expected=%0d got=%0d",
                    count,delay_mode,seen,expected_id(seen),setup_id);
            active_setup_position=seen;
            seen++; setup_active<=1; setup_beat<=0;
        end
        if(setup_active && rng[5]) begin
            setup_valid<=1; setup_last<=setup_beat==9;
            setup_data<=precision_phase ?
                precision_record(active_setup_position,setup_beat) : 128'd0;
            if(setup_beat==9) setup_active<=0;
            else setup_beat<=setup_beat+1;
        end
        if(awvalid && awready) write_active<=1;
        if(wvalid && wready && wlast) begin write_active<=0; bvalid<=1; end
        if(bvalid && bready) bvalid<=0;
    end
    mygpu_streaming_tile_backend_lane #(.FURY_TMU_PROFILE(1)) dut (
        .clk(clk),.resetn(resetn),.tmu_clk(clk),.tmu_resetn(resetn),.start(start),
        .clear_color(32'hff808080),.target_base_addr(64'h90000000),.framebuffer_stride_bytes(32'd2560),
        .tile_list_base_addr(64'h95000000),.start_tile_index(12'd0),.start_tile_col(7'd0),.start_tile_row(6'd0),
        .start_tile_count(count),.start_tile_offset(32'd0),.start_small_list_data(inline_list_data),.triangle_count(triangle_limit),
        .fragment_probe_enable(1'b0),.fragment_probe_x(11'd0),.fragment_probe_y(10'd0),
        .texture_cache_flush(1'b0),.texture_mem_read_req(texture_mem_req),
        .texture_mem_read_grant(1'b0),.texture_mem_read_rdata(128'd0),
        .texture_mem_read_rresp(2'd0),.texture_mem_read_rvalid(1'b0),
        .list_read_req(list_req),.list_read_addr(list_addr),.list_read_len(list_len),.list_read_grant(list_grant),
        .list_read_rdata(list_data),.list_read_rresp(2'd0),.list_read_rvalid(list_valid),.list_read_rready(list_ready),
        .setup_req(setup_req),.setup_req_triangle(setup_id),.setup_grant(setup_grant),
        .setup_rdata(setup_data),.setup_rresp(2'd0),.setup_rlast(setup_last),.setup_rvalid(setup_valid),
        .m_axi_awvalid(awvalid),.m_axi_awready(awready),.m_axi_wvalid(wvalid),.m_axi_wready(wready),
        .m_axi_wlast(wlast),.m_axi_bvalid(bvalid),.m_axi_bresp(2'd0),.m_axi_bready(bready),
        .done(done),.error(error),.skipped_write(skipped_write),.debug_error_code(error_code),.tile_prefetch_next_hit(promoted)
    );
    initial begin
        repeat(8) @(negedge clk); resetn=1;
        for(integer test=0;test<8;test++) begin
            repeat(12) @(negedge clk);
            case(test%4) 0:count=14; 1:count=15; 2:count=28; default:count=29; endcase
            delay_mode=test/4; seen=0; grants=0; promotions=0;
            load_pages();
            start=1; @(negedge clk); start=0;
            wait(done); @(negedge clk);
            if(seen!=count || list_active || list_valid || setup_active || bvalid)
                $fatal(1,"page consumer missing/draining seen=%0d count=%0d",seen,count);
            if(count>14 && !delay_mode && !promotions) $fatal(1,"prefetch hit not exercised");
            if(grants != (count<=14 ? 0 : (count+13)/14))
                $fatal(1,"duplicate or missing list read count=%0d grants=%0d",count,grants);
            $display("PASS page consumer count=%0d slow=%0d setups=%0d pages=%0d promotions=%0d",
                count,delay_mode,seen,grants,promotions);
        end
        repeat(12) @(negedge clk);
        precision_phase=1; count=4; seen=0; raster_captures=0; delay_mode=0;
        pages[0]=0;
        for(integer e=0;e<4;e++) pages[0][e*32 +: 32]=expected_id(e);
        pages[0][448 +: 32]=32'hffffffff;
        pages[0][480 +: 32]=4;
        start=1; @(negedge clk); start=0;
        wait(done); @(negedge clk);
        if(seen!=4 || raster_captures!=4 || check_raster_capture ||
           setup_active || setup_valid || bvalid || color_hold_checks<=4)
            $fatal(1,"incomplete backend precision transfer setups=%0d captures=%0d",
                seen,raster_captures);
        $display("PASS backend setup precision transport: Q8/Q16/Q8/Q16, slots0/16/0/16, real raster capture");
        $display("PASS backend RGBA precision transport: colorQ8/legacy/legacy/Q8, all signed planes, random response gaps, %0d stable-job checks",color_hold_checks);
        precision_phase=0;
        for(integer test=0;test<6;test++) begin
            reg [31:0] bad_id;
            resetn=0;
            repeat(8) @(negedge clk);
            resetn=1;
            repeat(12) @(negedge clk);
            count=test<2 ? 14 : 29;
            // A signed or narrowed count would treat this paged list as inline.
            if (test == 5) count = 32'h8000_0001;
            case(test)
                0,5: invalid_position=0;
                1,2: invalid_position=13;
                3: invalid_position=14;
                4: invalid_position=28;
            endcase
            id_base=32'h8000_ffc0;
            triangle_limit=expected_id(invalid_position);
            bad_id=test%2 ? 32'hffff_ffff : triangle_limit;
            seen=0; grants=0; promotions=0; delay_mode=test%2;
            load_pages();
            if (test == 5) pages[0][448 +: 32] = 32'hffff_ffff;
            pages[invalid_position/14][(invalid_position%14)*32 +: 32]=bad_id;
            start=1; @(negedge clk); start=0;
            wait(error); @(negedge clk);
            if(error_code!==13 || dut.debug_error_tri_index!==bad_id ||
               dut.debug_error_list_pos!==invalid_position || seen!=invalid_position)
                $fatal(1,"bad range fault pos=%0d reported=%0d tri=%h code=%0d setups=%0d",
                    invalid_position,dut.debug_error_list_pos,dut.debug_error_tri_index,error_code,seen);
            // Finish any list prefetch on the still-powered AXI response model.
            wait(!list_req && !list_active && !list_valid);
            if (test == 5 && grants != 1)
                $fatal(1, "full-width count expected one DDR read before first-entry fault, got %0d", grants);
            $display("PASS list range fault at slot %0d of %0d, tri=%h limit=%h",
                invalid_position,count,bad_id,triangle_limit);
        end
        resetn=0; repeat(8) @(negedge clk);
        count=0; invalid_position=-1; seen=0; grants=0; resetn=1;
        repeat(12) @(negedge clk);
        start=1; @(negedge clk); start=0;
        wait(skipped_write); wait(done); @(negedge clk);
        if (seen != 0 || grants != 0 || error) $fatal(1,"empty tile did not retire cleanly");
        $display("PASS empty tile: no setup, DDR read or framebuffer write");
        $display("PASS backend page handoff: 14/15/28/29 entries, prefetched and delayed successor");
        $finish;
    end
endmodule
