`timescale 1ns / 1ps

module tb_mygpu_quad_pipeline #(
    parameter integer READ_LATENCY = 1,
    parameter integer EXTERNAL_MATH = 0,
    parameter integer REQUIRE_OVERLAP = 1
);
    reg clk = 0;
    always #5 clk = ~clk;
    reg resetn = 0;
    reg start = 0;
    reg textured = 0;
    reg [22:0] pipeline_state = 23'h000472;
    reg [10:0] clip_min_x = 0, clip_max_x = 15;
    reg [9:0] clip_min_y = 0, clip_max_y = 15;
    reg signed [31:0] a[0:2], b[0:2], c[0:2];
    reg signed [31:0] z_c = 100;
    reg signed [31:0] inv_w_c = 65536;
    reg signed [31:0] color_a_c = 255;
    reg signed [31:0] color_r_c = 20, color_g_c = 50, color_b_c = 100;
    integer base_x = 0, base_y = 0;
    wire [5:0] read_addr[0:3], write_addr[0:3];
    wire read_valid[0:3];
    wire signed [31:0] read_depth[0:3], write_depth[0:3];
    wire [31:0] read_color[0:3], write_color[0:3];
    wire write_en[0:3], write_depth_en[0:3];
    reg color_valid[0:3][0:63];
    reg depth_valid[0:3][0:63];
    reg signed [31:0] memory_depth[0:3][0:63];
    reg [31:0] memory_color[0:3][0:63];
    reg expected_color_valid[0:3][0:63];
    reg expected_depth_valid[0:3][0:63];
    reg signed [31:0] expected_depth[0:3][0:63];
    reg [31:0] expected_color[0:3][0:63];
    wire texture_req_valid;
    reg texture_req_ready = 0;
    wire signed [31:0] texture_u[0:3], texture_v[0:3];
    wire [3:0] texture_mask;
    reg texture_rsp_valid = 0;
    reg response_error = 0;
    integer due[0:1023];
    integer texture_head = 0, texture_tail = 0;
    integer texture_responses_consumed = 0;
    integer expected_texture_x[0:127], expected_texture_y[0:127];
    reg [3:0] expected_texture_mask[0:127];
    integer expected_texture_count = 0, texture_accepted = 0;
    wire perspective_req_valid, perspective_ready;
    wire perspective_rsp_valid, perspective_rsp_error;
    wire signed [31:0] perspective_uow[0:3], perspective_vow[0:3];
    wire signed [31:0] perspective_invw[0:3];
    wire signed [31:0] perspective_u[0:3], perspective_v[0:3];
    wire math_ready;
    wire busy, done, error;
    integer cycle = 0, checked_pixels = 0, draws = 0;
    integer writes = 0, expected_writes = 0;
    integer full_cycles = 0, empty_cycles = 0, textured_cycles = 0;
    integer active_identity = -1, scan_count = 0, first_scan = 0, last_scan = 0;
    integer full_scan_span = 0, overlap_count = 0;
    wire scan_capture;
    integer maximum_quad_count=0, pending_last_slot_cycles=0;
    integer dispatch_stall_length=0, maximum_dispatch_stall=0;
    reg previous_dispatch_stall=0;
    reg [237:0] held_scan_payload;
    wire [237:0] scan_payload={dut.scan_x_rel,dut.scan_y_rel,
        dut.cur_depth,dut.cur_u,dut.cur_v,dut.pending_write_addr0,
        dut.pending_primary_color0,dut.pending_primary_color1,
        dut.pending_primary_color2,dut.pending_primary_color3};
    wire dispatch_stalled = resetn && textured && !dut.quad_pipeline_fault &&
        dut.state==dut.ST_QUAD_DISPATCH && !dut.recurrence_dispatch_q &&
        !dut.dispatch_can_advance_q;
    reg slow_texture = 0;
    integer texture_accept_limit = 0;
    reg hold_texture_responses = 0;
    reg cancel_guard = 0;
    reg request_stalled = 0;
    reg [259:0] held_request;
    wire [259:0] request_payload = {texture_mask,texture_u[0],texture_v[0],
        texture_u[1],texture_v[1],texture_u[2],texture_v[2],texture_u[3],texture_v[3]};

    mygpu_tile_raster_lane #(
        .TILE_READ_LATENCY(READ_LATENCY),
        .EXTERNAL_PERSPECTIVE(EXTERNAL_MATH),
        .PIPELINED_TEXTURE_QUEUE_READ(1)
    ) dut (
        .clk(clk), .resetn(resetn), .start(start),
        .setup_color(32'hffffffff), .setup_texture_enable(textured),
        .setup_pipeline_state(pipeline_state), .setup_clear_color(32'hff112233),
        .clip_min_x_abs(clip_min_x), .clip_max_x_abs(clip_max_x),
        .clip_min_y_abs(clip_min_y), .clip_max_y_abs(clip_max_y),
        .setup_a0(a[0]), .setup_b0(b[0]), .setup_c0(c[0]),
        .setup_a1(a[1]), .setup_b1(b[1]), .setup_c1(c[1]),
        .setup_a2(a[2]), .setup_b2(b[2]), .setup_c2(c[2]),
        .setup_z_dx(32'sd3), .setup_z_dy(32'sd5), .setup_z_c(z_c),
        .setup_u_dx(32'sd65536), .setup_u_dy(32'sd0), .setup_u_c(32'sd0),
        .setup_v_dx(32'sd0), .setup_v_dy(32'sd65536), .setup_v_c(32'sd0),
        .setup_inv_w_dx(32'sd0), .setup_inv_w_dy(32'sd0),
        .setup_inv_w_c(inv_w_c), .setup_precision_boost(1'b0),
        .setup_color_fractional(1'b0),
        .setup_color_a_dx(16'sd0), .setup_color_a_dy(16'sd0),
        .setup_color_a_c(color_a_c),
        .setup_color_r_dx(16'sd3), .setup_color_r_dy(16'sd2),
        .setup_color_r_c(color_r_c),
        .setup_color_g_dx(16'sd1), .setup_color_g_dy(16'sd3),
        .setup_color_g_c(color_g_c),
        .setup_color_b_dx(16'sd2), .setup_color_b_dy(16'sd1),
        .setup_color_b_c(color_b_c),
        .probe_enable(1'b0), .probe_x(11'd0), .probe_y(10'd0),
        .setup_triangle_index(32'd17), .setup_texture_index(12'd0),
        .write_watch_enable(1'b0), .write_watch_bank(2'd0), .write_watch_addr(6'd0),
        .texture_req_valid(texture_req_valid), .texture_req_ready(texture_req_ready),
        .texture_req_mask(texture_mask), .texture_rsp_valid(texture_rsp_valid),
        .texture_rsp_error(response_error), .texture_rsp_debug(32'd0),
        .texture_req_u0(texture_u[0]), .texture_req_v0(texture_v[0]),
        .texture_req_u1(texture_u[1]), .texture_req_v1(texture_v[1]),
        .texture_req_u2(texture_u[2]), .texture_req_v2(texture_v[2]),
        .texture_req_u3(texture_u[3]), .texture_req_v3(texture_v[3]),
        .texture_rsp_texel0(32'hffffffff),
        .texture_rsp_texel1(32'hffffffff),
        .texture_rsp_texel2(32'hffffffff),
        .texture_rsp_texel3(32'hffffffff),
        .perspective_req_valid(perspective_req_valid), .perspective_req_ready(perspective_ready),
        .perspective_rsp_valid(perspective_rsp_valid), .perspective_rsp_error(perspective_rsp_error),
        .perspective_req_u_over_w0(perspective_uow[0]), .perspective_req_v_over_w0(perspective_vow[0]),
        .perspective_req_inv_w0(perspective_invw[0]),
        .perspective_rsp_u0(perspective_u[0]), .perspective_rsp_v0(perspective_v[0]),
        .perspective_req_u_over_w1(perspective_uow[1]), .perspective_req_v_over_w1(perspective_vow[1]),
        .perspective_req_inv_w1(perspective_invw[1]),
        .perspective_rsp_u1(perspective_u[1]), .perspective_rsp_v1(perspective_v[1]),
        .perspective_req_u_over_w2(perspective_uow[2]), .perspective_req_v_over_w2(perspective_vow[2]),
        .perspective_req_inv_w2(perspective_invw[2]),
        .perspective_rsp_u2(perspective_u[2]), .perspective_rsp_v2(perspective_v[2]),
        .perspective_req_u_over_w3(perspective_uow[3]), .perspective_req_v_over_w3(perspective_vow[3]),
        .perspective_req_inv_w3(perspective_invw[3]),
        .perspective_rsp_u3(perspective_u[3]), .perspective_rsp_v3(perspective_v[3]),
        .tile_read_addr0(read_addr[0]), .tile_read_valid0(read_valid[0]),
        .tile_read_depth0(read_depth[0]), .tile_read_color0(read_color[0]),
        .tile_write_en0(write_en[0]), .tile_write_depth_en0(write_depth_en[0]),
        .tile_write_addr0(write_addr[0]), .tile_write_depth0(write_depth[0]), .tile_write_color0(write_color[0]),
        .tile_read_addr1(read_addr[1]), .tile_read_valid1(read_valid[1]),
        .tile_read_depth1(read_depth[1]), .tile_read_color1(read_color[1]),
        .tile_write_en1(write_en[1]), .tile_write_depth_en1(write_depth_en[1]),
        .tile_write_addr1(write_addr[1]), .tile_write_depth1(write_depth[1]), .tile_write_color1(write_color[1]),
        .tile_read_addr2(read_addr[2]), .tile_read_valid2(read_valid[2]),
        .tile_read_depth2(read_depth[2]), .tile_read_color2(read_color[2]),
        .tile_write_en2(write_en[2]), .tile_write_depth_en2(write_depth_en[2]),
        .tile_write_addr2(write_addr[2]), .tile_write_depth2(write_depth[2]), .tile_write_color2(write_color[2]),
        .tile_read_addr3(read_addr[3]), .tile_read_valid3(read_valid[3]),
        .tile_read_depth3(read_depth[3]), .tile_read_color3(read_color[3]),
        .tile_write_en3(write_en[3]), .tile_write_depth_en3(write_depth_en[3]),
        .tile_write_addr3(write_addr[3]), .tile_write_depth3(write_depth[3]), .tile_write_color3(write_color[3]),
        .busy(busy), .done(done), .error(error)
    );

    assign perspective_ready = math_ready && (!slow_texture || cycle % 5 != 0);
    mygpu_perspective_quad_stream #(.TAG_WIDTH(1), .FIFO_DEPTH(8)) external_math (
        .clk(clk), .resetn(resetn), .in_valid(perspective_req_valid && perspective_ready),
        .in_ready(math_ready), .in_tag(1'b0), .out_valid(perspective_rsp_valid),
        .out_error(perspective_rsp_error), .out_tag(),
        .in_u_over_w0(perspective_uow[0]), .in_v_over_w0(perspective_vow[0]), .in_inv_w0(perspective_invw[0]),
        .out_u0(perspective_u[0]), .out_v0(perspective_v[0]),
        .in_u_over_w1(perspective_uow[1]), .in_v_over_w1(perspective_vow[1]), .in_inv_w1(perspective_invw[1]),
        .out_u1(perspective_u[1]), .out_v1(perspective_v[1]),
        .in_u_over_w2(perspective_uow[2]), .in_v_over_w2(perspective_vow[2]), .in_inv_w2(perspective_invw[2]),
        .out_u2(perspective_u[2]), .out_v2(perspective_v[2]),
        .in_u_over_w3(perspective_uow[3]), .in_v_over_w3(perspective_vow[3]), .in_inv_w3(perspective_invw[3]),
        .out_u3(perspective_u[3]), .out_v3(perspective_v[3])
    );


    generate if (REQUIRE_OVERLAP != 0) begin : pipelined_scan
        assign scan_capture = dut.capture_quad;
        always @(posedge clk) if (resetn) begin
            if (dut.overlap_quad_capture) overlap_count=overlap_count+1;
            if(dut.quad_total_count==7 && dut.quad_commit_valid &&
               !dut.quad_capacity_available)
                pending_last_slot_cycles=pending_last_slot_cycles+1;
        end
    end else begin : baseline_scan
        assign scan_capture = dut.state == dut.ST_RUN;
    end endgenerate

    generate for (genvar bank=0; bank<4; bank=bank+1) begin : tile_memory
        if (READ_LATENCY == 0) begin : asynchronous
            assign read_valid[bank] = color_valid[bank][read_addr[bank]];
            assign read_color[bank] = memory_color[bank][read_addr[bank]];
            assign read_depth[bank] = depth_valid[bank][read_addr[bank]] ?
                memory_depth[bank][read_addr[bank]] : 32'sh7fffffff;
        end else begin : synchronous
            reg valid_q;
            reg [31:0] color_q;
            reg signed [31:0] depth_q;
            always @(posedge clk) begin
                valid_q <= color_valid[bank][read_addr[bank]];
                color_q <= memory_color[bank][read_addr[bank]];
                depth_q <= depth_valid[bank][read_addr[bank]] ?
                    memory_depth[bank][read_addr[bank]] : 32'sh7fffffff;
            end
            assign read_valid[bank] = valid_q;
            assign read_color[bank] = color_q;
            assign read_depth[bank] = depth_q;
        end
        always @(posedge clk) if (resetn && write_en[bank]) begin
            if (cancel_guard) $fatal(1,"stale write after reset bank=%0d",bank);
            memory_color[bank][write_addr[bank]] <= write_color[bank];
            color_valid[bank][write_addr[bank]] <= 1;
            if (write_depth_en[bank]) begin
                memory_depth[bank][write_addr[bank]] <= write_depth[bank];
                depth_valid[bank][write_addr[bank]] <= 1;
            end
        end
    end endgenerate

    function automatic signed [31:0] plane(input signed [31:0] pa,pb,pc,
                                          input integer x,y);
        plane = pa*x + pb*y + pc;
    endfunction
    function automatic bit relation(input integer code,
                                    input integer incoming,stored);
        case (code)
            0: relation=0;
            1: relation=incoming<stored;
            2: relation=incoming==stored;
            3: relation=incoming<=stored;
            4: relation=incoming>stored;
            5: relation=incoming!=stored;
            6: relation=incoming>=stored;
            default: relation=1;
        endcase
    endfunction
    function automatic [7:0] clamp(input integer value);
        clamp=value<0 ? 0 : value>255 ? 255 : value;
    endfunction
    function automatic [31:0] primary(input integer x,y);
        primary={clamp(color_a_c),clamp(color_r_c+3*x+2*y),
                 clamp(color_g_c+x+3*y),clamp(color_b_c+2*x+y)};
    endfunction
    function automatic integer div255(input integer product);
        integer rounded;
        begin
            rounded=product+128;
            div255=(rounded+(rounded>>8))>>8;
        end
    endfunction
    function automatic [31:0] blended(input [31:0] source,destination);
        integer i,value;
        begin
            blended=32'hff000000;
            for (i=0;i<3;i=i+1) begin
                if (pipeline_state[14:12]==1)
                    value=source[i*8+:8]+destination[i*8+:8];
                else value=div255(source[i*8+:8]*source[31:24])+
                           div255(destination[i*8+:8]*(255-source[31:24]));
                blended[i*8+:8]=clamp(value);
            end
        end
    endfunction

    always @(posedge clk) begin
        cycle=cycle+1;
        if (resetn && active_identity == 0 && scan_capture) begin
            if (scan_count == 0) first_scan=cycle;
            last_scan=cycle;
            scan_count=scan_count+1;
        end
        if(resetn) begin
            if(dut.quad_total_count>8) $fatal(1,"raster quad queue overflow count=%0d",dut.quad_total_count);
            if(dut.quad_total_count>maximum_quad_count) maximum_quad_count=dut.quad_total_count;
        end
        if(dispatch_stalled) begin
            if(previous_dispatch_stall && scan_payload!==held_scan_payload)
                $fatal(1,"lookahead geometry or pending payload changed during dispatch stall");
            dispatch_stall_length=dispatch_stall_length+1;
            if(dispatch_stall_length>maximum_dispatch_stall) maximum_dispatch_stall=dispatch_stall_length;
        end else dispatch_stall_length=0;
        previous_dispatch_stall=dispatch_stalled;
        held_scan_payload=scan_payload;
        texture_rsp_valid <= 0;
        if (!resetn) begin
            texture_head=0;texture_tail=0;request_stalled=0;
            texture_responses_consumed=0;
        end else begin
            if (texture_rsp_valid) texture_responses_consumed=texture_responses_consumed+1;
            if (request_stalled && texture_req_valid && request_payload !== held_request)
                $fatal(1,"texture request changed under backpressure");
            request_stalled=texture_req_valid && !texture_req_ready;
            held_request=request_payload;
            if (texture_req_valid && texture_req_ready) begin
                if (texture_accepted>=expected_texture_count ||
                    texture_mask!==expected_texture_mask[texture_accepted])
                    $fatal(1,"texture request mask/order index=%0d mask=%h expected=%h",texture_accepted,texture_mask,expected_texture_mask[texture_accepted]);
                for (integer p=0;p<4;p=p+1) if (texture_mask[p]) begin
                    if (texture_u[p]!==((expected_texture_x[texture_accepted]+p%2)*65536) ||
                        texture_v[p]!==((expected_texture_y[texture_accepted]+p/2)*65536))
                        $fatal(1,"quad UV index=%0d pixel=%0d got=%0d/%0d expectedXY=%0d/%0d",texture_accepted,p,texture_u[p],texture_v[p],expected_texture_x[texture_accepted]+p%2,expected_texture_y[texture_accepted]+p/2);
                end
                texture_accepted=texture_accepted+1;
                due[texture_tail]=cycle+(slow_texture ? 5+(texture_tail%19) : 1);
                texture_tail=texture_tail+1;
            end
            if (!hold_texture_responses && texture_head<texture_tail &&
                cycle>=due[texture_head]) begin
                texture_rsp_valid <= 1;
                texture_head=texture_head+1;
            end
            for (integer bnk=0;bnk<4;bnk=bnk+1) if (write_en[bnk]) writes=writes+1;
        end
        if (cycle>150000) $fatal(1,"quad pipeline global timeout");
    end
    always @(negedge clk)
        texture_req_ready = (!slow_texture || cycle%7<3) &&
            (texture_accept_limit==0 || texture_accepted<texture_accept_limit);

    task automatic defaults;
        begin
            textured=0;slow_texture=0;response_error=0;
            texture_accept_limit=0;hold_texture_responses=0;
            pipeline_state=23'h000472;
            base_x=0;base_y=0;
            clip_min_x=0;clip_max_x=15;clip_min_y=0;clip_max_y=15;
            z_c=100;inv_w_c=65536;color_a_c=255;color_r_c=20;color_g_c=50;color_b_c=100;
            for(integer e=0;e<3;e=e+1) begin a[e]=0;b[e]=0;c[e]=1;end
        end
    endtask
    task automatic initialize_memory;
        integer x,y,address,bank;
        begin
            for(y=0;y<16;y=y+1) for(x=0;x<16;x=x+1) begin
                bank=(y%2)*2+x%2;address=(y/2)*8+x/2;
                color_valid[bank][address]=(x+y)%7!=0;
                depth_valid[bank][address]=(x+y)%5!=0;
                memory_depth[bank][address]=50+50*((x+2*y)%4);
                memory_color[bank][address]={8'hff,clamp(7*x),clamp(11*y),clamp(3*x+5*y)};
                expected_color_valid[bank][address]=color_valid[bank][address];
                expected_depth_valid[bank][address]=depth_valid[bank][address];
                expected_depth[bank][address]=memory_depth[bank][address];
                expected_color[bank][address]=memory_color[bank][address];
            end
        end
    endtask
    task automatic prepare_expected;
        integer x,y,bank,address,incoming,stored;
        integer qx,qy,p;
        bit enabled[0:255];
        reg [3:0] mask;
        reg [31:0] source,destination;
        begin
            expected_writes=0;expected_texture_count=0;texture_accepted=0;
            for(y=0;y<16;y=y+1) for(x=0;x<16;x=x+1) begin
                bank=(y%2)*2+x%2;address=(y/2)*8+x/2;
                incoming=3*(base_x+x)+5*(base_y+y)+z_c;
                stored=expected_color_valid[bank][address] && expected_depth_valid[bank][address] ? expected_depth[bank][address] : 32'sh7fffffff;
                enabled[y*16+x]=base_x+x>=clip_min_x && base_x+x<=clip_max_x &&
                    base_y+y>=clip_min_y && base_y+y<=clip_max_y &&
                    plane(a[0],b[0],c[0],base_x+x,base_y+y)>=0 &&
                    plane(a[1],b[1],c[1],base_x+x,base_y+y)>=0 &&
                    plane(a[2],b[2],c[2],base_x+x,base_y+y)>=0 &&
                    (!pipeline_state[0] || relation(pipeline_state[6:4],incoming,stored)) &&
                    (!textured || inv_w_c>0);
                source=primary(base_x+x,base_y+y);
                if (enabled[y*16+x] && (!pipeline_state[2] ||
                    relation(pipeline_state[9:7],source[31:24],pipeline_state[22:15]))) begin
                    destination=expected_color_valid[bank][address] ? expected_color[bank][address] : 32'hff112233;
                    expected_color[bank][address]=pipeline_state[3] ? blended(source,destination) : source;
                    expected_color_valid[bank][address]=1;
                    if(pipeline_state[0] && pipeline_state[1]) begin expected_depth[bank][address]=incoming;expected_depth_valid[bank][address]=1;end
                    expected_writes=expected_writes+1;
                end
            end
            if(textured) begin
                for(qy=0;qy<16;qy=qy+2) for(qx=0;qx<16;qx=qx+2) begin
                    mask=0;
                    for(p=0;p<4;p=p+1) mask[p]=enabled[(qy+p/2)*16+qx+p%2];
                    if(mask) begin
                        expected_texture_mask[expected_texture_count]=mask;
                        expected_texture_x[expected_texture_count]=base_x+qx;
                        expected_texture_y[expected_texture_count]=base_y+qy;
                        expected_texture_count=expected_texture_count+1;
                    end
                end
            end
        end
    endtask
    task automatic check_complete_tile(input integer identity);
        begin
            for(integer bank=0;bank<4;bank=bank+1) for(integer address=0;address<64;address=address+1) begin
                if(memory_color[bank][address]!==expected_color[bank][address] ||
                    memory_depth[bank][address]!==expected_depth[bank][address] ||
                    color_valid[bank][address]!==expected_color_valid[bank][address] ||
                    depth_valid[bank][address]!==expected_depth_valid[bank][address])
                    $fatal(1,"full tile mismatch draw=%0d bank=%0d addr=%0d color=%h/%h depth=%0d/%0d valid=%b%b/%b%b",identity,bank,address,memory_color[bank][address],expected_color[bank][address],memory_depth[bank][address],expected_depth[bank][address],color_valid[bank][address],depth_valid[bank][address],expected_color_valid[bank][address],expected_depth_valid[bank][address]);
                checked_pixels=checked_pixels+1;
            end
        end
    endtask
    task automatic draw(input integer identity);
        integer beginning;
        begin
            prepare_expected();writes=0;active_identity=identity;
            beginning=cycle;
            @(negedge clk);start=1;
            @(negedge clk);start=0;
            while(!done) @(negedge clk);
            repeat(8) @(negedge clk);
            if(error || writes!=expected_writes || texture_accepted!=expected_texture_count)
                $fatal(1,"draw completion id=%0d writes=%0d/%0d texture=%0d/%0d error=%b",identity,writes,expected_writes,texture_accepted,expected_texture_count,error);
            check_complete_tile(identity);draws=draws+1;
            if(identity==0) begin
                full_cycles=cycle-beginning;
                full_scan_span=last_scan-first_scan;
                if(scan_count!=64) $fatal(1,"full tile captured %0d quads",scan_count);
                if(REQUIRE_OVERLAP!=0 && full_scan_span!=126)
                    $fatal(1,"pipelined 64-quad scan span=%0d expected=126",full_scan_span);
            end
            if(identity==2) empty_cycles=cycle-beginning;
            if(identity==20) textured_cycles=cycle-beginning;
            $display("PASS complete quad tile id=%0d cycles=%0d writes=%0d requests=%0d",identity,cycle-beginning,writes,texture_accepted);
        end
    endtask

    initial begin
        defaults();initialize_memory();
        repeat(4) @(negedge clk);resetn=1;
        draw(0);
        defaults();initialize_memory();
        a[0]=1;c[0]=-3;b[1]=1;c[1]=-4;a[2]=-1;b[2]=-1;c[2]=20;
        clip_min_x=1;clip_max_x=14;clip_min_y=2;clip_max_y=13;
        draw(1);
        defaults();initialize_memory();c[0]=-1;draw(2);
        for(integer code=0;code<8;code=code+1) begin
            defaults();initialize_memory();pipeline_state[0]=1;pipeline_state[6:4]=code;draw(3+code);
        end
        defaults();initialize_memory();pipeline_state[1]=0;draw(11);
        for(integer code=0;code<8;code=code+1) begin
            defaults();initialize_memory();color_a_c=128;
            pipeline_state[2]=1;pipeline_state[9:7]=code;pipeline_state[22:15]=128;
            draw(12+code);
        end
        defaults();initialize_memory();textured=1;draw(20);
        defaults();initialize_memory();textured=1;slow_texture=1;pipeline_state[0]=1;pipeline_state[6:4]=1;draw(21);
        defaults();initialize_memory();color_a_c=128;pipeline_state[3]=1;draw(22);
        // Consecutive triangles preserve and reuse the entire tile state.
        color_r_c=70;z_c=80;draw(23);
        defaults();initialize_memory();pipeline_state[3]=1;pipeline_state[14:12]=1;draw(24);
        defaults();initialize_memory();a[0]=32'sh7fffffff;b[0]=32'sh80000000;c[0]=17;draw(25);
        defaults();initialize_memory();base_x=240;base_y=128;
        clip_min_x=243;clip_max_x=254;clip_min_y=129;clip_max_y=141;
        color_r_c=20-3*base_x-2*base_y;color_g_c=50-base_x-3*base_y;
        color_b_c=100-2*base_x-base_y;z_c=100-3*base_x-5*base_y;
        textured=1;slow_texture=1;draw(26);
        defaults();initialize_memory();pipeline_state[0]=1;pipeline_state[6:4]=1;
        z_c=32'sh7ffffff8;draw(27);
        defaults();initialize_memory();pipeline_state[0]=1;pipeline_state[6:4]=6;
        z_c=32'sh80000010;draw(28);
        defaults();initialize_memory();textured=1;inv_w_c=0;draw(29);
        defaults();initialize_memory();textured=1;inv_w_c=-65536;draw(30);
        for(integer offset=0;offset<16;offset=offset+1) begin
            defaults();initialize_memory();slow_texture=1;textured=1;prepare_expected();
            @(negedge clk);start=1;@(negedge clk);start=0;
            if(offset<8) repeat(22+offset*3) @(negedge clk);
            else begin
                while(texture_accepted==0) @(negedge clk);
                repeat((offset-8)*2) @(negedge clk);
            end
            resetn=0;repeat(3) @(negedge clk);resetn=1;cancel_guard=1;
            repeat(80) @(negedge clk);cancel_guard=0;
            defaults();initialize_memory();draw(100+offset);
        end
        // A fault cancels all of its pending textured work. A reset then
        // starts a new full tile with independently initialized storage.
        defaults();initialize_memory();textured=1;slow_texture=1;response_error=1;texture_accept_limit=1;
        prepare_expected();writes=0;
        @(negedge clk);start=1;@(negedge clk);start=0;
        while(!done) @(negedge clk);
        repeat(8) @(negedge clk);
        if(!error || writes!=0) $fatal(1,"texture error did not cancel writes error=%b writes=%0d",error,writes);
        resetn=0;repeat(3) @(negedge clk);resetn=1;cancel_guard=1;
        repeat(80) @(negedge clk);cancel_guard=0;
        defaults();initialize_memory();draw(200);
        // Hold four accepted requests before the first error. The remaining
        // responses must drain after the fault has cancelled their metadata.
        defaults();initialize_memory();textured=1;slow_texture=1;response_error=1;
        texture_accept_limit=4;hold_texture_responses=1;
        prepare_expected();writes=0;
        @(negedge clk);start=1;@(negedge clk);start=0;
        while(texture_accepted<4) @(negedge clk);
        if(dut.texture_inflight_count!=4 || texture_responses_consumed!=0 || error)
            $fatal(1,"multi-error setup inflight=%0d responses=%0d error=%b",dut.texture_inflight_count,texture_responses_consumed,error);
        hold_texture_responses=0;
        while(!done) @(negedge clk);
        repeat(8) @(negedge clk);
        if(!error || writes!=0 || texture_accepted!=4 ||
            texture_responses_consumed!=4 || texture_head!=texture_tail ||
            dut.texture_inflight_count!=0 || busy)
            $fatal(1,"multi-error drain error=%b writes=%0d accepted=%0d responses=%0d queued=%0d inflight=%0d busy=%b",error,writes,texture_accepted,texture_responses_consumed,texture_tail-texture_head,dut.texture_inflight_count,busy);
        $display("PASS four-request TMU error drain accepted=%0d responses=%0d writes=%0d",texture_accepted,texture_responses_consumed,writes);
        resetn=0;repeat(3) @(negedge clk);resetn=1;cancel_guard=1;
        repeat(80) @(negedge clk);cancel_guard=0;
        defaults();initialize_memory();draw(201);
        if(REQUIRE_OVERLAP!=0 && (overlap_count==0 || pending_last_slot_cycles==0))
            $fatal(1,"missing scan overlap or final-slot reservation coverage overlap=%0d guard=%0d",overlap_count,pending_last_slot_cycles);
        if(maximum_quad_count!=8 || maximum_dispatch_stall<4)
            $fatal(1,"missing full FIFO or held-lookahead coverage max=%0d stall=%0d",maximum_quad_count,maximum_dispatch_stall);
        $display("PASS quad raster full-tile pipeline latency=%0d external=%0d draws=%0d checked_pixels=%0d full_cycles=%0d empty_cycles=%0d textured_cycles=%0d scan_span=%0d overlap=%0d max_fifo=%0d pending_last_slot=%0d max_stall=%0d",READ_LATENCY,EXTERNAL_MATH,draws,checked_pixels,full_cycles,empty_cycles,textured_cycles,full_scan_span,overlap_count,maximum_quad_count,pending_last_slot_cycles,maximum_dispatch_stall);
        $finish;
    end
endmodule
