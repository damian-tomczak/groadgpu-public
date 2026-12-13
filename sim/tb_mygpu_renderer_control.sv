`timescale 1ns / 1ps

// Isolate the real renderer's control boundaries. Full AXI/rendering behavior
// is covered separately by descriptor_sequence and direct_geometry_stream.
module tb_mygpu_renderer_control;
    reg clk=0, resetn=0;
    always #1.25 clk=~clk;
    reg [6:0] selected_state=0;
    reg [3:0] requests=0;
    reg backend=0, hold_ar=0;
    reg arready=0;
    reg [31:0] triangle=0;
    reg [11:0] descriptor_index=0;
    reg [15:0] vertex_index=0;
    reg [63:0] primitive_base=64'h000000019200fff0;
    reg [63:0] descriptor_base=64'h000000029300fff0;
    reg [63:0] vertex_base=64'h000000039400ffe0;
    reg [6:0] ar_states[0:8];
    reg [8:0] expected_tags[0:4];
    reg [63:0] expected_addr[0:4];
    reg [8:0] expected_ready=0;
    reg [63:0] expected_held_addr=0;
    reg [8:0] request_tag;
    reg [63:0] request_addr;
    reg [31:0] rng=32'h27182818;
    integer n, k, lane, mask, last_lane=-1, grants=0;
    reg [3:0] remaining;
    reg [1:0] saved_owner;
    reg [3:0] list_requests = 0;
    reg [1:0] list_start_lane = 0;
    reg [3:0] dispatch_busy = 0;
    localparam [63:0] LIST_BASE = 64'h0000_0002_8000_0000;

    mygpu_streaming_tile_renderer #(
        .FB_WIDTH(64), .FB_HEIGHT(32), .FB_STRIDE_BYTES(256),
        .FURY_TMU_PROFILE(1), .FURY_GEOMETRY_ONLY(0),
        .CORRUPTION_DIAGNOSTICS(0)
    ) dut (
        .clk(clk), .resetn(resetn), .tmu_clk(clk), .tmu_resetn(resetn),
        .start(1'b0), .clear_color(32'd0), .target_base_addr(64'h90000000),
        .framebuffer_width(16'd64), .framebuffer_height(16'd32),
        .framebuffer_stride_bytes(32'd256), .primitive_base_addr(primitive_base),
        .vertex_base_addr(vertex_base), .vertex_extended_format(1'b1),
        .vertex_count(32'd65536), .triangle_count(32'd100000),
        .texture_enable(1'b0), .texture_descriptor_base_addr(descriptor_base),
        .texture_descriptor_count(32'd4096), .texture_generation(32'd0),
        .geometry_stream_enable(1'b0), .geometry_stream_valid(1'b0),
        .geometry_stream_kind(2'd0), .geometry_stream_data(256'd0),
        .geometry_stream_done(1'b0), .geometry_stream_error(1'b0),
        .geometry_trace_enable(1'b0), .fragment_probe_enable(1'b0),
        .fragment_probe_clear(1'b0), .fragment_probe_x(11'd0), .fragment_probe_y(10'd0),
        .m_axi_arready(arready), .m_axi_rid(4'd0), .m_axi_rdata(128'd0),
        .m_axi_rresp(2'd0), .m_axi_rlast(1'b0), .m_axi_rvalid(1'b0),
        .m_axi_awready(1'b0), .frontend_m_axi_awready(1'b0),
        .m_axi_wready(1'b0), .m_axi_bvalid(1'b0), .m_axi_bresp(2'd0)
    );

    task tick_address;
        begin
            request_tag=0; request_addr=0;
            for(k=0;k<9;k++) if(selected_state==ar_states[k]) begin
                request_tag=9'b1<<k;
                case(k)
                    0: request_addr=primitive_base+64'(triangle)*16;
                    1,2: request_addr=descriptor_base+64'(descriptor_index)*16;
                    default: request_addr=vertex_base+64'(vertex_index)*32+
                                         ((k%2==0) ? 16:0);
                endcase
            end
            if(!hold_ar) begin
                expected_ready=expected_tags[3];
                if(expected_tags[3]!=0) expected_held_addr=expected_addr[3];
            end
            for(k=4;k>0;k--) begin
                expected_tags[k]=expected_tags[k-1];
                expected_addr[k]=expected_addr[k-1];
            end
            expected_tags[0]=request_tag; expected_addr[0]=request_addr;
            @(posedge clk); @(negedge clk);
            if(dut.frontend_araddr_ready_q!==expected_ready)
                $fatal(1,"admission tag latency n=%0d got=%h expected=%h",n,
                       dut.frontend_araddr_ready_q,expected_ready);
            if(expected_ready!=0 && dut.frontend_araddr!==expected_held_addr)
                $fatal(1,"address/tag mismatch n=%0d got=%h expected=%h",n,
                       dut.frontend_araddr,expected_held_addr);
        end
    endtask

    task automatic check_tile_list_arbitration;
        integer start_lane, request_mask, expected_lane;
        begin
            // Hold AXI ARVALID low to isolate the registered list request.
            // Each empty cycle lets the AXI mux consume the previous slot.
            force dut.backend_read_rr = list_start_lane;
            force dut.lane0_list_read_req = list_requests[0];
            force dut.lane1_list_read_req = list_requests[1];
            force dut.lane2_list_read_req = list_requests[2];
            force dut.lane3_list_read_req = list_requests[3];
            force dut.lane0_list_read_addr = LIST_BASE;
            force dut.lane1_list_read_addr = LIST_BASE + 64'h1000;
            force dut.lane2_list_read_addr = LIST_BASE + 64'h2000;
            force dut.lane3_list_read_addr = LIST_BASE + 64'h3000;
            force dut.lane0_list_read_len = 8'd0;
            force dut.lane1_list_read_len = 8'd1;
            force dut.lane2_list_read_len = 8'd2;
            force dut.lane3_list_read_len = 8'd3;
            for (start_lane = 0; start_lane < 4; start_lane++) begin
                list_start_lane = start_lane[1:0];
                for (request_mask = 0; request_mask < 16; request_mask++) begin
                    list_requests = request_mask[3:0];
                    @(negedge clk);
                    if (dut.backend_list_request_valid !== (request_mask != 0))
                        $fatal(1, "list capture valid: start=%0d mask=%h", start_lane, list_requests);
                    if (request_mask != 0) begin
                        expected_lane = start_lane;
                        while (!list_requests[expected_lane])
                            expected_lane = (expected_lane + 1) % 4;
                        if (dut.backend_list_request_lane !== expected_lane[1:0] ||
                            dut.backend_list_request_addr !== LIST_BASE + 64'h1000 * expected_lane ||
                            dut.backend_list_request_len !== expected_lane[7:0])
                            $fatal(1, "list capture payload: start=%0d mask=%h expected lane=%0d",
                                   start_lane, list_requests, expected_lane);
                    end
                    list_requests = 0;
                    @(negedge clk);
                    if (dut.backend_list_request_valid !== 1'b0)
                        $fatal(1, "list request slot did not drain");
                end
            end
            release dut.backend_read_rr;
            release dut.lane0_list_read_req;
            release dut.lane1_list_read_req;
            release dut.lane2_list_read_req;
            release dut.lane3_list_read_req;
            release dut.lane0_list_read_addr;
            release dut.lane1_list_read_addr;
            release dut.lane2_list_read_addr;
            release dut.lane3_list_read_addr;
            release dut.lane0_list_read_len;
            release dut.lane1_list_read_len;
            release dut.lane2_list_read_len;
            release dut.lane3_list_read_len;
            $display("PASS tile-list admission: 4 starting lanes x 16 request masks, address and length");
        end
    endtask

    task automatic check_tile_dispatch;
        reg [3:0] available, expected_reserved;
        reg [1:0] expected_lane;
        begin
            release dut.state;
            resetn = 0;
            repeat (3) @(negedge clk);
            resetn = 1;
            force dut.lane0_busy = dispatch_busy[0];
            force dut.lane1_busy = dispatch_busy[1];
            force dut.lane2_busy = dispatch_busy[2];
            force dut.lane3_busy = dispatch_busy[3];

            for (int first = 0; first < 4; first++) begin
                for (int busy_mask = 0; busy_mask < 16; busy_mask++) begin
                    for (int reserved_mask = 0; reserved_mask < 16; reserved_mask++) begin
                        // Present the last queued tile for one scheduler clock.
                        dispatch_busy = busy_mask[3:0];
                        {dut.backend_lane3_reserved, dut.backend_lane2_reserved,
                         dut.backend_lane1_reserved, dut.backend_lane0_reserved} = reserved_mask[3:0];
                        dut.backend_sched_lane = first[1:0];
                        dut.backend_dispatch_remaining = 1;
                        dut.backend_dispatch_done_q = 0;
                        dut.state = dut.ST_TILE_CLEAR;

                        available = ~(busy_mask[3:0] | reserved_mask[3:0]);
                        // A lane reporting busy releases its earlier reservation.
                        expected_reserved = reserved_mask[3:0] & ~busy_mask[3:0];
                        expected_lane = first[1:0];
                        if (available != 0) begin
                            while (!available[expected_lane])
                                expected_lane = expected_lane + 2'd1;
                            expected_reserved[expected_lane] = 1'b1;
                        end

                        @(posedge clk);
                        if (dut.backend_active_lane_count !== $countones(~available))
                            $fatal(1, "active lane count mismatch: busy=%h reserved=%h",
                                   busy_mask[3:0], reserved_mask[3:0]);
                        @(negedge clk);
                        if (dut.backend_sched_lane !== expected_lane ||
                            {dut.backend_lane3_reserved, dut.backend_lane2_reserved,
                             dut.backend_lane1_reserved, dut.backend_lane0_reserved} !== expected_reserved ||
                            dut.backend_dispatch_remaining !== (available == 0 ? 1 : 0) ||
                            dut.backend_dispatch_done_q !== (available != 0) ||
                            dut.state !== (available == 0 ? dut.ST_TILE_CLEAR : dut.ST_TILE_QUEUE_READ))
                            $fatal(1, "tile dispatch mismatch: first=%0d busy=%h reserved=%h expected lane=%0d",
                                   first, busy_mask[3:0], reserved_mask[3:0], expected_lane);
                    end
                end
            end
            release dut.lane0_busy;
            release dut.lane1_busy;
            release dut.lane2_busy;
            release dut.lane3_busy;
            $display("PASS tile dispatch: 4 starting lanes x 16 busy masks x 16 reservation masks");
        end
    endtask

    task automatic check_tile_dispatch_fault(input [6:0] fault_state);
        begin
            resetn = 0;
            repeat (3) @(negedge clk);
            resetn = 1;
            // Lane 0 still has work when lanes 1 and 2 fail one clock apart.
            force dut.lane0_busy = 1'b1;
            force dut.lane1_debug_error_code = 32'd10;
            force dut.lane1_debug_error_axi_resp = 32'd2;
            force dut.lane2_debug_error_code = 32'd13;
            force dut.lane2_debug_error_axi_resp = 32'd3;
            dut.state = dut.ST_TILE_META_WAIT;
            force dut.lane1_error = 1'b1;
            @(negedge clk);

            dut.state = fault_state;
            {dut.backend_lane3_reserved, dut.backend_lane2_reserved,
             dut.backend_lane1_reserved, dut.backend_lane0_reserved} = 4'b1111;
            dut.tile_count_read = 1;
            dut.backend_dispatch_done_q = 0;
            dut.backend_dispatch_remaining = 1;
            release dut.lane1_error;
            force dut.lane2_error = 1'b1;
            @(negedge clk);
            if (dut.state !== dut.ST_TILE_CLEAR || dut.backend_error_pending !== 1'b1 ||
                {dut.backend_lane3_reserved, dut.backend_lane2_reserved,
                 dut.backend_lane1_reserved, dut.backend_lane0_reserved} !== 4'd0 ||
                {dut.backend_lane3_start, dut.backend_lane2_start,
                 dut.backend_lane1_start, dut.backend_lane0_start} !== 4'd0)
                $fatal(1, "tile dispatch did not cancel outstanding reservations in state %0d", fault_state);
            if ({dut.backend_any_lane_error_q, dut.backend_error_lane_q} !== {1'b1, 2'd2})
                $fatal(1, "second lane fault did not reach the renderer in state %0d", fault_state);
            release dut.lane2_error;
            repeat (3) begin
                @(negedge clk);
                if (dut.state !== dut.ST_TILE_CLEAR || dut.done !== 1'b0 ||
                    dut.error !== 1'b1 || dut.debug_error_code !== 32'd10 ||
                    dut.debug_error_axi_resp !== 32'd2 || dut.debug_error_state !== {25'd0, fault_state})
                    $fatal(1, "lost first fault or finished with a lane busy in state %0d", fault_state);
            end
            release dut.lane0_busy;
            for (int cycle = 0; cycle < 12 && dut.done !== 1'b1; cycle++)
                @(negedge clk);
            if (dut.done !== 1'b1 || dut.error !== 1'b1)
                $fatal(1, "renderer did not finish with an error after lane 0 drained in state %0d", fault_state);
            release dut.lane1_debug_error_code;
            release dut.lane1_debug_error_axi_resp;
            release dut.lane2_debug_error_code;
            release dut.lane2_debug_error_axi_resp;
        end
    endtask

    initial begin
        repeat(20000) @(posedge clk);
        $fatal(1,"control regression watchdog");
    end

    initial begin
        ar_states[0]=dut.ST_PASS1_PRIM_AR;
        ar_states[1]=dut.ST_PASS1_DESC_AR;
        ar_states[2]=dut.ST_STREAM_DESC_AR;
        ar_states[3]=dut.ST_PASS1_V0_AR;
        ar_states[4]=dut.ST_PASS1_V0_ATTR_AR;
        ar_states[5]=dut.ST_PASS1_V1_AR;
        ar_states[6]=dut.ST_PASS1_V1_ATTR_AR;
        ar_states[7]=dut.ST_PASS1_V2_AR;
        ar_states[8]=dut.ST_PASS1_V2_ATTR_AR;
        force dut.state=selected_state;
        force dut.backend_status_valid_q=backend;
        force dut.m_axi_arvalid=hold_ar;
        force dut.tri_index=triangle;
        force dut.prim_texture_descriptor_index=descriptor_index;
        force dut.prim_i0=vertex_index;
        force dut.prim_i1=vertex_index;
        force dut.prim_i2=vertex_index;
        force dut.lane0_write_active=requests[0];
        force dut.lane1_write_active=requests[1];
        force dut.lane2_write_active=requests[2];
        force dut.lane3_write_active=requests[3];
        for(k=0;k<5;k++) begin expected_tags[k]=0; expected_addr[k]=0; end
        repeat(8) @(negedge clk); resetn=1;
        // Rapid AR-state changes represent cache skips; distinct offsets also
        // stress tag/data alignment across each 16-bit address carry boundary.
        for(n=0;n<600;n++) begin
            rng=rng^(rng<<13); rng=rng^(rng>>17); rng=rng^(rng<<5);
            selected_state=(n%11<9) ? ar_states[n%11]:dut.ST_IDLE;
            triangle=rng; descriptor_index=rng[11:0]; vertex_index=rng[15:0];
            hold_ar=n>20 && (n%31<9);
            tick_address;
        end
        hold_ar=0; selected_state=dut.ST_IDLE;
        repeat(8) tick_address;
        selected_state=dut.ST_STREAM_DESC_AR;
        repeat(6) tick_address;
        if(dut.frontend_araddr_ready_q==0) $fatal(1,"reset test has no pending address");
        hold_ar=1;
        resetn=0; repeat(3) @(negedge clk);
        if(dut.frontend_araddr_ready_q!==0) $fatal(1,"reset retained address admission");
        $display("PASS frontend admission: nine tags, 600 pipeline changes, held AR payload and reset");

        // Only writer request levels are modeled here. A request remains high
        // throughout its grant, including a deliberately long B-like stall.
        selected_state=dut.ST_TILE_META_WAIT; backend=1; hold_ar=0; resetn=1;
        for(mask=1;mask<16;mask++) begin
            requests=mask; remaining=mask;
            while(remaining!=0) begin
                wait(dut.backend_write_grant_valid); @(negedge clk);
                saved_owner=dut.backend_write_grant_lane;
                lane=(last_lane+1)%4;
                while(!remaining[lane]) lane=(lane+1)%4;
                if(saved_owner!==2'(lane)) $fatal(1,"round robin mismatch mask=%h",mask);
                repeat(13+lane) begin
                    @(negedge clk);
                    if(!dut.backend_write_grant_valid || dut.backend_write_grant_lane!==saved_owner)
                        $fatal(1,"grant lost/changed before writer completion");
                end
                requests[lane]=0; remaining[lane]=0;
                wait(!dut.backend_write_grant_valid); @(negedge clk);
                last_lane=lane; grants++;
            end
            repeat(5) @(negedge clk);
            if(dut.backend_write_grant_valid) $fatal(1,"stale writer granted twice");
        end
        requests=4'hf;
        wait(dut.backend_write_grant_valid); @(negedge clk);
        resetn=0; requests=0; repeat(3) @(negedge clk);
        if(dut.backend_write_grant_valid || dut.backend_writer_active_q!==0)
            $fatal(1,"reset retained writer ownership");
        $display("PASS writer admission: all 15 request masks, %0d grants, hold/retire/fairness/reset",grants);

        resetn=1;
        check_tile_list_arbitration;
        resetn=0; repeat(2) @(negedge clk);

        // Stall a setup AR while two different lanes request texture reads.
        // Only the first texture AR handshake may admit the second texture.
        release dut.m_axi_arvalid;
        resetn=1;
        force dut.setup_cache_mem_read_req=1'b1;
        force dut.setup_cache_mem_read_id=2'd1;
        force dut.setup_cache_mem_read_addr=64'h1000;
        @(negedge clk);
        release dut.setup_cache_mem_read_req;
        @(negedge clk);
        if ({dut.m_axi_arvalid,dut.m_axi_arid} !== {1'b1,4'd1})
            $fatal(1,"expected stalled setup AR");
        force dut.lane2_texture_l2_req=1'b1;
        force dut.lane2_texture_l2_addr=64'h2000;
        force dut.lane3_texture_l2_req=1'b1;
        force dut.lane3_texture_l2_addr=64'h3000;
        @(negedge clk);
        if (dut.lane2_texture_l2_grant !== 1'b1)
            $fatal(1,"first texture did not enter the local slot");
        @(negedge clk);
        release dut.lane2_texture_l2_req;
        arready=1;
        @(negedge clk);
        arready=0;
        if (dut.lane3_texture_l2_grant !== 1'b0)
            $fatal(1,"setup AR handshake released a waiting texture");
        @(negedge clk);
        if ({dut.m_axi_arvalid,dut.m_axi_arid,dut.m_axi_araddr,dut.lane3_texture_l2_grant}
                !== {1'b1,4'ha,64'h2000,1'b0})
            $fatal(1,"first texture AR lost its reservation");
        arready=1;
        @(negedge clk);
        if (dut.lane3_texture_l2_grant !== 1'b1)
            $fatal(1,"second texture was not admitted after first texture AR");
        @(negedge clk);
        release dut.lane3_texture_l2_req;
        @(negedge clk);
        if ({dut.m_axi_arvalid,dut.m_axi_arid,dut.m_axi_araddr} !== {1'b1,4'hb,64'h3000})
            $fatal(1,"wrong second texture AR");
        $display("PASS texture admission across setup and texture AR handshakes");
        check_tile_dispatch;
        release dut.backend_status_valid_q;
        check_tile_dispatch_fault(dut.ST_TILE_CLEAR);
        check_tile_dispatch_fault(dut.ST_TILE_QUEUE_READ);
        check_tile_dispatch_fault(dut.ST_TILE_QUEUE_LOAD);
        check_tile_dispatch_fault(dut.ST_TILE_QUEUE_DECODE);
        check_tile_dispatch_fault(dut.ST_TILE_META_READ);
        check_tile_dispatch_fault(dut.ST_TILE_META_WAIT);
        check_tile_dispatch_fault(dut.ST_TILE_META_LOAD);
        check_tile_dispatch_fault(dut.ST_TILE_META_DISPATCH);
        $display("PASS tile dispatch faults: 8 states, first fault retained, completion after lane drain");
        $display("PASS renderer registered control boundaries");
        $finish;
    end
endmodule
