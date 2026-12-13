`timescale 1ns / 1ps

// Test the real renderer decoder -> registered tuple -> BRAM -> read-consumer
// path. Directed deposits modify scheduler context/state, never RAM ports or
// RAM contents. Full AXI rendering is covered by direct_geometry_stream.
module tb_mygpu_renderer_metadata;
    reg clk = 0, resetn = 0, start = 0;
    always #1.25 clk = ~clk;
    wire busy, done, error;
    reg [127:0] shadow [0:8191];
    reg [3:0] known [0:8191];
    reg [127:0] expected_read [0:2];
    reg [3:0] expected_known [0:2];
    reg [3:0] pending_mask = 0;
    reg [12:0] pending_addr = 0;
    reg [127:0] pending_data = 0;
    reg [3:0] command_mask;
    reg [12:0] command_addr, expected_read_addr;
    reg [12:0] pending_read_addr = 0;
    reg [127:0] command_data;
    reg [31:0] rng = 32'h1765a392;
    integer cycles = 0, tuple_checks = 0, read_checks = 0, collisions = 0;
    integer clear_commands = 0, clear_sweeps = 0, rmw_checks = 0;
    integer flush_checks = 0;
    integer field, p, i, address, opcode;
    reg [127:0] wanted;
    reg [3:0] observed_mask;

    mygpu_streaming_tile_renderer #(
        .FB_WIDTH(1600), .FB_HEIGHT(912), .FB_STRIDE_BYTES(6400),
        .FURY_TMU_PROFILE(1), .FURY_GEOMETRY_ONLY(1), .CORRUPTION_DIAGNOSTICS(0)
    ) dut (
        .clk(clk), .resetn(resetn), .tmu_clk(clk), .tmu_resetn(resetn),
        .start(start), .busy(busy), .done(done), .error(error),
        .clear_color(32'hff123456), .target_base_addr(64'h8f000000),
        .framebuffer_width(16'd1600), .framebuffer_height(16'd912),
        .framebuffer_stride_bytes(32'd6400),
        .primitive_base_addr(64'h92000000), .vertex_base_addr(64'h91000000),
        .vertex_extended_format(1'b1), .vertex_count(32'd0), .triangle_count(32'd0),
        .texture_enable(1'b0), .texture_descriptor_base_addr(64'h93000000),
        .texture_descriptor_count(32'd0), .texture_generation(32'd0),
        .geometry_stream_enable(1'b1), .geometry_stream_valid(1'b0), .geometry_stream_ready(),
        .geometry_stream_kind(2'd0), .geometry_stream_data(256'd0),
        .geometry_stream_done(1'b0), .geometry_stream_error(1'b0),
        .geometry_trace_enable(1'b0), .fragment_probe_enable(1'b0),
        .fragment_probe_clear(1'b0), .fragment_probe_x(11'd0), .fragment_probe_y(10'd0),
        .m_axi_arready(1'b0), .m_axi_rid(4'd0), .m_axi_rdata(128'd0),
        .m_axi_rresp(2'd0), .m_axi_rlast(1'b0), .m_axi_rvalid(1'b0),
        .m_axi_awready(1'b0), .frontend_m_axi_awready(1'b0),
        .m_axi_wready(1'b0), .m_axi_bvalid(1'b0), .m_axi_bresp(2'd0)
    );

    // Independent scheduler command semantics. No expected value is taken
    // from the combinational command wires or the newly inserted registers.
    always @(posedge clk) begin
        cycles = cycles + 1;
        if (cycles > 80000) $fatal(1, "FAIL renderer metadata watchdog");
        observed_mask = {dut.tile_bins.tile_metadata_store.count_we,
                         dut.tile_bins.tile_metadata_store.offset_we,
                         dut.tile_bins.tile_metadata_store.tail_we,
                         dut.tile_bins.tile_metadata_store.cursor_we};
        if (cycles > 2) begin
            if (observed_mask !== pending_mask)
                $fatal(1, "FAIL metadata write admission cycle=%0d got=%h expected=%h", cycles, observed_mask, pending_mask);
            if (pending_mask != 0) begin
                if (dut.tile_bins.tile_metadata_store.write_addr !== pending_addr)
                    $fatal(1, "FAIL metadata write address did not follow queued command");
                if ((pending_mask[3] && dut.tile_bins.tile_metadata_store.count_wdata !== pending_data[127:96]) ||
                    (pending_mask[2] && dut.tile_bins.tile_metadata_store.offset_wdata !== pending_data[95:64]) ||
                    (pending_mask[1] && dut.tile_bins.tile_metadata_store.tail_wdata !== pending_data[63:32]) ||
                    (pending_mask[0] && dut.tile_bins.tile_metadata_store.cursor_wdata !== pending_data[31:0]))
                    $fatal(1, "FAIL metadata masked write data mixed between commands");
                tuple_checks = tuple_checks + 1;
            end
        end

        case (dut.state)
            dut.ST_BIN_CURSOR_READ, dut.ST_BIN_CURSOR_WAIT, dut.ST_BIN_APPEND:
                expected_read_addr = dut.iter_tile_index;
            dut.ST_TILE_META_READ, dut.ST_TILE_META_WAIT,
            dut.ST_TILE_META_LOAD, dut.ST_TILE_META_DISPATCH:
                expected_read_addr = dut.tile_index;
            default: expected_read_addr = dut.meta_index;
        endcase
        if (cycles > 2 && dut.tile_bins.tile_metadata_store.read_addr !== pending_read_addr)
            $fatal(1, "FAIL metadata read address did not follow queued selector");
        for (p=2; p>0; p=p-1) begin
            expected_read[p] = expected_read[p-1];
            expected_known[p] = expected_known[p-1];
        end
        // The independently selected address enters BRAM one clock later.
        // Sample memory now, not when the address was first queued: a write
        // can retire between these two edges.
        expected_read[0] = shadow[pending_read_addr];
        expected_known[0] = known[pending_read_addr];
        // Read-first is defined against the physically retiring tuple, not
        // against a newer write command merely accepted on this clock.
        if (pending_mask != 0 && pending_addr == pending_read_addr) collisions = collisions + 1;
        pending_read_addr = expected_read_addr;
        for (field=0; field<4; field=field+1) begin
            if (pending_mask[field]) begin
                shadow[pending_addr][field*32 +: 32] = pending_data[field*32 +: 32];
                known[pending_addr][field] = 1'b1;
            end
        end

        command_mask = 0;
        command_addr = dut.meta_index;
        command_data = {32'd0, 32'hffffffff, 32'hffffffff, 32'd0};
        if (resetn) begin
            case (dut.state)
                dut.ST_CLEAR_META: begin
                    command_mask = 4'b1111;
                    if (dut.meta_index !== 13'(clear_commands % 5700))
                        $fatal(1, "FAIL clear skipped/repeated metadata address");
                    clear_commands = clear_commands + 1;
                end
                dut.ST_BIN_LIST_COMMIT_PAGE: begin
                    command_mask = 4'b0110; command_addr = dut.iter_tile_index;
                    command_data[95:32] = {dut.committed_page_head_q, dut.committed_page_tail_q};
                end
                dut.ST_BIN_DEFERRED_COMMIT: begin
                    command_mask = 4'b1001; command_addr = dut.iter_tile_index;
                    command_data[127:96] = dut.tile_count_read + 32'd1;
                    command_data[31:0] = dut.tile_cursor_read + 32'd1;
                end
                dut.ST_FLUSH_PARTIAL_COMMIT_PAGE: begin
                    command_mask = 4'b0111;
                    command_data[95:32] = {dut.committed_page_head_q, dut.committed_page_tail_q};
                end
            endcase
        end
        pending_mask = command_mask;
        pending_addr = command_addr;
        pending_data = command_data;
    end

    always @(negedge clk) begin
        if (cycles > 3 && expected_known[2] == 4'hf) begin
            if ({dut.tile_metadata_count_rdata, dut.tile_metadata_offset_rdata,
                 dut.tile_metadata_tail_rdata, dut.tile_metadata_cursor_rdata} !== expected_read[2])
                $fatal(1, "FAIL metadata queued-address/three-clock BRAM read-first payload cycle=%0d", cycles);
            read_checks = read_checks + 1;
        end
    end

    task full_clear;
        integer tile;
        begin
            @(negedge clk); dut.state = dut.ST_IDLE; start = 1;
            @(negedge clk); start = 0;
            wait(dut.state == dut.ST_CLEAR_META);
            wait(dut.state != dut.ST_CLEAR_META);
            @(negedge clk); dut.state = dut.ST_IDLE;
            // Explicitly drain the final queued clear, including tile 5699.
            repeat(2) @(negedge clk);
            clear_sweeps = clear_sweeps + 1;
            if (clear_commands != clear_sweeps * 5700)
                $fatal(1, "FAIL incomplete metadata frame initialization");
            for (tile=0; tile<5700; tile=tile+1) begin
                if (known[tile] !== 4'hf || shadow[tile] !== {32'd0,64'hffffffffffffffff,32'd0})
                    $fatal(1, "FAIL clear model did not cover full capacity tile=%0d", tile);
                dut.meta_index = 13'(tile);
                repeat(4) @(negedge clk);
                if ({dut.tile_metadata_count_rdata, dut.tile_metadata_offset_rdata,
                     dut.tile_metadata_tail_rdata, dut.tile_metadata_cursor_rdata} !==
                     {32'd0,64'hffffffffffffffff,32'd0})
                    $fatal(1, "FAIL actual clear/read tile=%0d", tile);
            end
            $display("PASS renderer metadata full clear sweep=%0d addresses=5700 including last queued write", clear_sweeps);
        end
    endtask

    // Validate exact consumer scheduling rather than waiting indefinitely for
    // a state that could arrive too early with the previous address's tuple.
    task wait_for_metadata(input integer wait_state, input integer consume_state);
        integer wait_clocks;
        begin
            if (wait_state == dut.ST_BIN_CURSOR_WAIT) begin
                // BRAM is ready first. The seven multiplier stages plus
                // XY and C additions plus the decision register require
                // exactly ten WAIT clocks.
                wait_clocks = 0;
                repeat(10) begin
                    @(negedge clk);
                    wait_clocks = wait_clocks + 1;
                    if (dut.state !== 7'(wait_state))
                        $fatal(1, "FAIL delayed binning consumer advanced early state=%0d wait=%0d", dut.state, wait_clocks);
                    if (wait_clocks >= 3 && dut.tile_metadata_wait_q !== 2'd2)
                        $fatal(1, "FAIL binning metadata counter did not saturate");
                end
                @(negedge clk);
                if (dut.state !== 7'(consume_state))
                    $fatal(1, "FAIL delayed coverage/metadata consumer state=%0d waits=%0d", dut.state, wait_clocks);
            end else begin
                repeat(3) begin
                    @(negedge clk);
                    if (dut.state !== 7'(wait_state))
                        $fatal(1, "FAIL metadata consumer did not retain three WAIT clocks state=%0d expected=%0d", dut.state, wait_state);
                end
                @(negedge clk);
                if (dut.state !== 7'(consume_state))
                    $fatal(1, "FAIL metadata consumer did not follow four-clock read state=%0d expected=%0d", dut.state, consume_state);
            end
        end
    endtask

    task command(input integer kind, input integer tile, input [31:0] count,
                 input [31:0] cursor, input [31:0] head, input [31:0] tail);
        begin
            @(negedge clk);
            dut.state = 7'(kind);
            // Deliberately different selection alternatives expose tuple mux
            // misalignment at transitions between iter/meta/tile addressing.
            dut.iter_tile_index = kind == dut.ST_FLUSH_PARTIAL_COMMIT_PAGE ? 13'd17 : 13'(tile);
            dut.meta_index = kind == dut.ST_FLUSH_PARTIAL_COMMIT_PAGE ? 13'(tile) : 13'd23;
            dut.tile_index = 13'd31;
            dut.tile_count_read = count; dut.tile_cursor_read = cursor;
            dut.committed_page_head_q = head; dut.committed_page_tail_q = tail;
            dut.committed_page_patch_valid_q = 0;
        end
    endtask

    task stop_commands;
        begin
            @(negedge clk); dut.state = dut.ST_IDLE;
            repeat(4) @(negedge clk);
        end
    endtask

    task check_captured(input integer tile, input integer backend);
        begin
            wanted = shadow[tile];
            if ({dut.tile_count_read, dut.tile_offset_read, dut.tile_tail_read,
                 dut.tile_cursor_read} !== wanted)
                $fatal(1, "FAIL metadata FSM consumer tile=%0d got=%h expected=%h", tile,
                    {dut.tile_count_read,dut.tile_offset_read,dut.tile_tail_read,dut.tile_cursor_read}, wanted);
            if (backend && (dut.backend_start_tile_index !== 13'(tile) ||
                            dut.backend_start_tile_count !== wanted[127:96] ||
                            dut.backend_start_tile_offset !== wanted[95:64]))
                $fatal(1, "FAIL backend metadata launch tuple");
        end
    endtask

    task check_flush(input [31:0] count, input [31:0] cursor, input bit expect_page);
        reg [13:0] previous_queue_count;
        reg [63:0] expected_address;
        integer clocks;
        begin
            // The real append writes count+1 and cursor+1, including wrap.
            command(dut.ST_BIN_DEFERRED_COMMIT, 4096, count - 32'd1, cursor - 32'd1, 0, 0);
            stop_commands();
            dut.meta_index = 13'd4096;
            dut.list_alloc_index = 32'd7 + flush_checks;
            previous_queue_count = dut.nonempty_queue_count;
            expected_address = dut.tile_list_base_addr_q + dut.list_alloc_index * 64'd64;
            dut.state = dut.ST_FLUSH_PARTIAL_READ;
            wait_for_metadata(dut.ST_FLUSH_PARTIAL_WAIT, dut.ST_FLUSH_PARTIAL_CHECK);
            @(negedge clk);
            clocks = 0;
            while (dut.state == dut.ST_FLUSH_PARTIAL_DECODE && clocks < 6) begin
                if (dut.tile_list_addr_request !== expect_page || dut.nonempty_queue_write !== 1'b0)
                    $fatal(1, "FAIL flush request/early queue write count=%h cursor=%h", count, cursor);
                clocks = clocks + 1;
                @(negedge clk);
            end
            // Empty and queue-only tiles advance immediately. A page waits
            // for the four-stage tagged adder and commits at the next edge.
            if (dut.state !== dut.ST_FLUSH_PARTIAL_COMMIT || clocks != (expect_page ? 5 : 1))
                $fatal(1, "FAIL flush decision latency count=%h cursor=%h clocks=%0d", count, cursor, clocks);
            @(negedge clk);
            if (dut.nonempty_queue_write !== (count != 0) ||
                dut.nonempty_queue_count !== previous_queue_count + 14'(count != 0) ||
                (count != 0 && dut.nonempty_queue_waddr !== previous_queue_count[12:0]) ||
                dut.state !== (expect_page ? dut.ST_FLUSH_PARTIAL_AW : dut.ST_FLUSH_PARTIAL_NEXT) ||
                (expect_page && dut.page_write_base_addr !== expected_address))
                $fatal(1, "FAIL flush commit count=%h cursor=%h state=%0d", count, cursor, dut.state);
            flush_checks = flush_checks + 1;
            dut.state = dut.ST_IDLE;
        end
    endtask

    initial begin
        for (i=0; i<8192; i=i+1) begin known[i] = 0; shadow[i] = 0; end
        for (i=0; i<3; i=i+1) begin expected_known[i] = 0; expected_read[i] = 0; end
        repeat(6) @(negedge clk); resetn = 1;
        full_clear();

        for (i=0; i<128; i=i+1) begin
            rng = rng ^ (rng << 13); rng = rng ^ (rng >> 17); rng = rng ^ (rng << 5);
            case (i%4) 0: address=0; 1: address=4095; 2: address=4096; default: address=5699; endcase
            case (i%3)
                0: opcode=dut.ST_BIN_LIST_COMMIT_PAGE;
                1: opcode=dut.ST_BIN_DEFERRED_COMMIT;
                default: opcode=dut.ST_FLUSH_PARTIAL_COMMIT_PAGE;
            endcase
            command(opcode, address, rng, rng & 7, 32'h10000000+i, 32'h20000000+i);
        end
        // Consecutive independently masked commands to the same tile must
        // combine; the second must not erase the first's head/tail.
        command(dut.ST_BIN_LIST_COMMIT_PAGE, 4096, 0, 0, 32'h12345678, 32'h34567890);
        command(dut.ST_BIN_DEFERRED_COMMIT, 4096, 7, 0, 32'hbad00001, 32'hbad00002);
        stop_commands();
        if (shadow[4096] !== {32'd8,32'h12345678,32'h34567890,32'd1})
            $fatal(1, "FAIL masked commit/deferred composition");

        // Flat E=0 planes keep every tile while the coverage pipeline delays
        // the real binning consumer. Other metadata consumers are unchanged.
        dut.setup_a0_reg = 0; dut.setup_b0_reg = 0; dut.setup_c0_reg = 0;
        dut.setup_a1_reg = 0; dut.setup_b1_reg = 0; dut.setup_c1_reg = 0;
        dut.setup_a2_reg = 0; dut.setup_b2_reg = 0; dut.setup_c2_reg = 0;

        // True FSM read/wait/append/update sequencing. Retain NEXT_TILE:
        // its edge retires the write before the earliest legal next READ.
        for (i=0; i<8; i=i+1) begin
            dut.iter_tile_index = 13'd4096; dut.meta_index = 13'd0;
            dut.state = dut.ST_BIN_CURSOR_READ;
            wait_for_metadata(dut.ST_BIN_CURSOR_WAIT, dut.ST_BIN_APPEND);
            @(posedge clk); @(negedge clk);
            check_captured(4096, 0); rmw_checks = rmw_checks + 1;
            if (dut.state != dut.ST_BIN_DEFERRED_COMMIT)
                $fatal(1, "FAIL RMW fixture unexpectedly requested full page");
            @(posedge clk); @(negedge clk);
            if (dut.state != dut.ST_BIN_LIST_NEXT_TILE)
                $fatal(1, "FAIL deferred commit skipped NEXT_TILE");
            @(posedge clk); @(negedge clk);
        end
        dut.state = dut.ST_IDLE; repeat(4) @(negedge clk);
        if (shadow[4096][127:96] !== 32'd16 || shadow[4096][31:0] !== 32'd9)
            $fatal(1, "FAIL same-tile RMW lost an increment");

        command(dut.ST_FLUSH_PARTIAL_COMMIT_PAGE, 4096, 99, 13, 32'h55667788, 32'h99aabbcc);
        @(negedge clk);
        if (dut.state != dut.ST_FLUSH_PARTIAL_NEXT)
            $fatal(1, "FAIL partial commit skipped NEXT");
        @(negedge clk); dut.meta_index = 13'd4096; dut.state = dut.ST_FLUSH_PARTIAL_READ;
        wait_for_metadata(dut.ST_FLUSH_PARTIAL_WAIT, dut.ST_FLUSH_PARTIAL_CHECK);
        @(posedge clk); @(negedge clk); check_captured(4096, 0);
        dut.state = dut.ST_IDLE;

        command(dut.ST_BIN_DEFERRED_COMMIT, 5699, 31, 3, 32'hbad00003, 32'hbad00004);
        @(negedge clk);
        if (dut.state != dut.ST_BIN_LIST_NEXT_TILE)
            $fatal(1, "FAIL deferred commit skipped NEXT_TILE before backend read");
        @(negedge clk); dut.tile_index = 13'd5699; dut.meta_index = 13'd0;
        dut.state = dut.ST_TILE_META_READ;
        wait_for_metadata(dut.ST_TILE_META_WAIT, dut.ST_TILE_META_LOAD);
        @(posedge clk); @(negedge clk); check_captured(5699, 1);
        dut.state = dut.ST_IDLE;
        $display("PASS metadata masks, earliest legal RAW, %0d same-tile RMW and partial/backend consumers", rmw_checks);

        check_flush(0, 0, 0);
        check_flush(32'h00008000, 1, 1);
        check_flush(1, 1, 0);
        check_flush(14, 14, 0);
        check_flush(15, 1, 1);
        check_flush(15, 0, 0);
        check_flush(32'h80000000, 32'h80000000, 1);
        check_flush(32'h80000000, 0, 0);
        check_flush(32'hffffffff, 1, 1);
        $display("PASS partial flush queue admission, tagged page address and exact latency for %0d metadata tuples", flush_checks);

        command(dut.ST_BIN_DEFERRED_COMMIT, 5699, 32'h1234abcd, 6, 0, 0);
        @(negedge clk); resetn = 0;
        // Leave another write decoded at the reset boundary. The preceding
        // tuple may retire, but this new tuple must never enter the queue.
        dut.state = dut.ST_BIN_DEFERRED_COMMIT;
        dut.iter_tile_index = 13'd4096;
        dut.tile_count_read = 32'hdeadc0de;
        // The already registered write may retire on this first reset edge.
        // No command decoded while reset is asserted may enter the queue.
        repeat(8) @(negedge clk);
        if (pending_mask != 0 || {dut.tile_bins.tile_metadata_count_we_q,dut.tile_bins.tile_metadata_offset_we_q,
             dut.tile_bins.tile_metadata_tail_we_q,dut.tile_bins.tile_metadata_cursor_we_q} !== 4'd0)
            $fatal(1, "FAIL reset retained queued metadata write");
        if ({dut.flush_partial_nonempty_q, dut.flush_partial_write_page_q} !== 2'b00)
            $fatal(1, "FAIL reset retained the preceding tile flush decision");
        resetn = 1;
        full_clear();
        if (tuple_checks < 11400 || read_checks < 34000 || collisions == 0 || rmw_checks != 8)
            $fatal(1, "FAIL metadata coverage tuples=%0d reads=%0d collisions=%0d", tuple_checks, read_checks, collisions);
        $display("PASS renderer metadata registered write tuples=%0d read-first tuples=%0d collisions=%0d reset/reinit=1",
                 tuple_checks, read_checks, collisions);
        $finish;
    end
endmodule
