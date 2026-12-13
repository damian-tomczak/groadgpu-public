`timescale 1ns / 1ps

module tb_mygpu_direct_geometry_stream #(parameter integer TEST_FRACTIONS = 0);
    localparam [63:0] TARGET_BASE = 64'h0000_0000_9000_0000;
    localparam [63:0] TILE_LIST_BASE = 64'h0000_0000_9500_0000;
    localparam integer MEM_WORDS = 8192;
    localparam integer TRACE_VERTEX_MEMORY_BASE = 4096;
    localparam integer TRACE_PRIMITIVE_MEMORY_BASE = 6144;
    localparam integer TRIANGLE_REPETITIONS = 15;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    reg stream_valid = 1'b0;
    reg stream_enable = 1'b1;
    wire stream_ready;
    reg [1:0] stream_kind = 2'd0;
    reg [255:0] stream_data = 256'd0;
    reg stream_done = 1'b0;
    reg stream_error = 1'b0;
    reg geometry_trace_enable = 1'b1;
    reg inject_setup_read_error = 1'b0;

    wire busy;
    wire done;
    wire error;
    wire [3:0] m_axi_arid;
    wire [63:0] m_axi_araddr;
    wire [7:0] m_axi_arlen;
    wire m_axi_arvalid;
    wire m_axi_arready;
    reg [3:0] m_axi_rid = 4'd0;
    reg [127:0] m_axi_rdata = 128'd0;
    reg m_axi_rlast = 1'b0;
    reg m_axi_rvalid = 1'b0;
    wire m_axi_rready;
    wire [63:0] m_axi_awaddr;
    wire [7:0] m_axi_awlen;
    wire m_axi_awvalid;
    wire m_axi_awready;
    wire [127:0] m_axi_wdata;
    wire [15:0] m_axi_wstrb;
    wire m_axi_wlast;
    wire m_axi_wvalid;
    wire m_axi_wready;
    reg m_axi_bvalid = 1'b0;
    reg b_pending = 1'b0;
    reg [3:0] b_delay = 4'd0;
    reg backend_transaction = 1'b0;
    reg [1:0] backend_owner = 2'd0;
    integer backend_b_stall_cycles = 0;
    reg held_w = 1'b0;
    reg [144:0] saved_w;
    wire m_axi_bready;
    wire [31:0] debug_error_code;
    wire [31:0] debug_error_state;
    wire [31:0] debug_error_axi_resp;
    wire [31:0] debug_tile_list_write_count;
    wire [31:0] debug_nonempty_tile_count;
    wire [31:0] debug_page_partial_count;
    wire [31:0] fragment_probe_status_unused;

    reg [127:0] memory [0:MEM_WORDS-1];
    reg read_active = 1'b0;
    reg [63:0] read_addr = 64'd0;
    reg [7:0] read_len = 8'd0;
    reg [7:0] read_beat = 8'd0;
    reg [3:0] read_id = 4'd0;
    reg write_active = 1'b0;
    reg [63:0] write_addr = 64'd0;
    reg [7:0] write_beat = 8'd0;
    reg aw_delay_active = 1'b0;
    reg [1:0] aw_delay_count = 2'd0;
    reg stalled_aw_valid = 1'b0;
    reg [63:0] stalled_aw_addr = 64'd0;
    integer cycle_count = 0;
    integer read_request_count = 0;
    integer frontend_b_capture_count = 0;
    integer frontend_b_consume_count = 0;
    integer descriptor_capture_count = 0;
    integer descriptor_validate_count = 0;
    integer descriptor_commit_count = 0;
    integer descriptor_cache_write_count = 0;
    integer read_count_before = 0;
    integer changed_pixels = 0;
    integer stream_accept_count = 0;
    integer stream_commit_count = 0;
    integer pending_write_count = 0;
    reg expected_pending_we = 1'b0;
    reg [2:0] expected_pending_addr;
    reg [511:0] expected_pending_data;
    reg [511:0] pending_shadow [0:7];
    reg [7:0] pending_shadow_valid = 8'd0;
    reg expected_read_valid = 1'b0;
    reg [511:0] expected_read_data;
    integer expected_list_count [0:7];
    integer tile;
    integer entry_index;
    integer stage;
    integer i;
    integer word_index;
    integer byte_index;
    reg [255:0] expected_trace_vertex0;
    reg [255:0] expected_trace_vertex1;
    reg [255:0] expected_trace_vertex2;

    always #4 clk = ~clk;

    initial begin
        repeat (600000) @(posedge clk);
        $fatal(1, "FAIL direct geometry regression watchdog state=%0d", dut.state);
    end

    // Independent read-first RAM model and per-tile ordered triangle list.
    always @(posedge clk) begin
        if (!resetn) begin
            expected_pending_we = 1'b0;
            expected_read_valid = 1'b0;
            pending_shadow_valid = 8'd0;
        end else begin
            if (dut.tile_bins.pending_ram_we_q !== expected_pending_we)
                $fatal(1, "FAIL pending RAM write-enable latency");
            if (expected_pending_we &&
                (dut.tile_bins.pending_ram_waddr_q !== expected_pending_addr ||
                 dut.tile_bins.pending_ram_wdata_q !== expected_pending_data))
                $fatal(1, "FAIL pending RAM write tuple changed after capture");
            if (expected_read_valid && dut.pending_ram_rdata !== expected_read_data)
                $fatal(1, "FAIL pending RAM read data/order mismatch");
            expected_read_valid = pending_shadow_valid[dut.pending_ram_raddr_q];
            expected_read_data = pending_shadow[dut.pending_ram_raddr_q];
            if (dut.tile_bins.pending_ram_we_q) begin
                tile = dut.tile_bins.pending_ram_waddr_q;
                pending_shadow[tile] = dut.tile_bins.pending_ram_wdata_q;
                pending_shadow_valid[tile] = 1'b1;
                pending_write_count = pending_write_count + 1;
                // Only the cursor-delimited prefix is defined; unused RAM
                // words may still contain the previous frame or power-up Xs.
                for (entry_index = 0; entry_index <= expected_list_count[tile] % 14;
                     entry_index = entry_index + 1)
                    if (dut.tile_bins.pending_ram_wdata_q[32*entry_index +: 32] !==
                        (expected_list_count[tile] / 14) * 14 + entry_index)
                        $fatal(1, "FAIL tile %0d append %0d has wrong triangle IDs/page offset",
                               tile, expected_list_count[tile]);
                expected_list_count[tile] = expected_list_count[tile] + 1;
            end
            expected_pending_we = dut.state == dut.ST_BIN_DEFERRED_COMMIT;
            expected_pending_addr = dut.iter_tile_index;
            expected_pending_data = dut.tile_bins.pending_ram_wdata;
            if (dut.stream_event_valid_q && stream_ready)
                $fatal(1, "FAIL geometry ready while an event is pending");
            if (dut.state == dut.ST_STREAM_COMMIT) begin
                if (!dut.stream_event_valid_q)
                    $fatal(1, "FAIL geometry event consumed without valid");
                if (!dut.stream_event_error_q && !dut.stream_event_done_q)
                    stream_commit_count = stream_commit_count + 1;
            end
            if (stream_valid && stream_ready)
                stream_accept_count = stream_accept_count + 1;
            if (done && dut.tile_bins.pending_ram_we_q)
                $fatal(1, "FAIL DONE before pending RAM writes drained");
        end
        if (!resetn || start) begin
            stream_accept_count = 0;
            stream_commit_count = 0;
            pending_write_count = 0;
            for (tile = 0; tile < 8; tile = tile + 1) begin
                expected_list_count[tile] = 0;
            end
        end
    end

    function integer memory_index;
        input [63:0] addr;
        begin
            if (addr[31:20] == 12'h90a)
                memory_index = TRACE_VERTEX_MEMORY_BASE + addr[15:4];
            else if (addr[31:20] == 12'h90c)
                memory_index = TRACE_PRIMITIVE_MEMORY_BASE + addr[15:4];
            else begin
                case (addr[31:24])
                    8'h90: memory_index = addr[15:4];
                    8'h91: memory_index = 1024 + addr[15:4];
                    8'h95: memory_index = 2048 + addr[15:4];
                    8'h92: memory_index = 3072 + addr[11:4];
                    8'h93: memory_index = 3328 + addr[11:4];
                    default: memory_index = 3584 + addr[12:4];
                endcase
            end
        end
    endfunction

    // Both tiles receive triangles 0..14. Their first 14 entries fill pages
    // 0 and 1; each link must lead to its own one-entry tail in DDR.
    task check_ddr_tile_lists;
        integer head, slot, base_word;
        reg [31:0] tail;
        reg [1:0] tails_seen;
        begin
            tails_seen = 2'b00;
            for (head = 0; head < 2; head = head + 1) begin
                base_word = memory_index(TILE_LIST_BASE + 64 * head);
                if (memory[base_word + 3][99:96] !== 4'd14)
                    $fatal(1, "full DDR page %0d: expected 14 entries", head);
                for (slot = 0; slot < 14; slot = slot + 1)
                    if (memory[base_word + slot/4][32*(slot%4) +: 32] !== slot)
                        $fatal(1, "full DDR page %0d: wrong triangle in slot %0d", head, slot);

                tail = memory[base_word + 3][95:64];
                if (tail !== 32'd2 && tail !== 32'd3)
                    $fatal(1, "full DDR page %0d: unexpected next page %h", head, tail);
                tails_seen[tail - 2] = 1'b1;
                base_word = memory_index(TILE_LIST_BASE + 64 * tail);
                if (memory[base_word][31:0] !== 32'd14 ||
                    memory[base_word + 3][99:96] !== 4'd1 ||
                    memory[base_word + 3][95:64] !== 32'hffff_ffff)
                    $fatal(1, "DDR tail %0d: expected triangle 14, count 1 and null link", tail);
            end
            if (tails_seen !== 2'b11)
                $fatal(1, "DDR tile lists share a tail");
            $display("PASS DDR tile lists: 30 ordered entries, two full pages and two distinct tails");
        end
    endtask

    function [255:0] screen_vertex;
        input signed [15:0] x_q12_4;
        input signed [15:0] y_q12_4;
        input [31:0] color;
        reg [255:0] value;
        begin
            value = 256'd0;
            value[15:0] = x_q12_4;
            value[31:16] = y_q12_4;
            value[63:32] = 32'd0;
            value[95:64] = 32'sd0;
            value[127:96] = 32'sd0;
            value[159:128] = 32'sd65536;
            value[191:160] = color;
            if (TEST_FRACTIONS != 0) begin
                value[255:244] = 12'hf81;
                value[243:192] = {1'b1, 17'sd65535, -17'sd65536, 17'sd127};
            end
            screen_vertex = value;
        end
    endfunction

    assign m_axi_arready = !read_active && !m_axi_rvalid;
    assign m_axi_awready =
        !write_active && !b_pending && !m_axi_bvalid &&
        aw_delay_active && aw_delay_count == 2'd0;
    assign m_axi_wready = write_active && cycle_count[1:0] != 2'd0;

    always @(posedge clk) begin
        cycle_count <= cycle_count + 1;

        if (!resetn) begin
            read_request_count <= 0;
            read_active <= 1'b0;
            m_axi_rvalid <= 1'b0;
            write_active <= 1'b0;
            m_axi_bvalid <= 1'b0;
            b_pending <= 1'b0;
            b_delay <= 4'd0;
            backend_transaction <= 1'b0;
            backend_b_stall_cycles <= 0;
            held_w <= 1'b0;
            aw_delay_active <= 1'b0;
            aw_delay_count <= 2'd0;
            stalled_aw_valid <= 1'b0;
            frontend_b_capture_count <= 0;
            frontend_b_consume_count <= 0;
            descriptor_capture_count <= 0;
            descriptor_validate_count <= 0;
            descriptor_commit_count <= 0;
            descriptor_cache_write_count <= 0;
        end else begin
            if (held_w && (!m_axi_wvalid ||
                {m_axi_wdata, m_axi_wstrb, m_axi_wlast} !== saved_w))
                $fatal(1, "FAIL W payload changed under backpressure");
            held_w <= m_axi_wvalid && !m_axi_wready;
            saved_w <= {m_axi_wdata, m_axi_wstrb, m_axi_wlast};
            if (backend_transaction && (write_active || b_pending || m_axi_bvalid)) begin
                if (!dut.backend_write_grant_valid ||
                    dut.backend_write_grant_lane !== backend_owner)
                    $fatal(1, "FAIL writer ownership changed before B completion");
                if (b_pending)
                    backend_b_stall_cycles <= backend_b_stall_cycles + 1;
            end
            if (b_pending) begin
                if (b_delay == 4'd0) begin
                    m_axi_bvalid <= 1'b1;
                    b_pending <= 1'b0;
                end else b_delay <= b_delay - 4'd1;
            end
            if (TEST_FRACTIONS != 0 && dut.setup_start && dut.use_geometry_stream) begin
                if (!dut.varying_setup.in_varying_fraction_valid ||
                    dut.varying_setup.in_u_over_w0_fraction !== 17'sd127 ||
                    dut.varying_setup.in_u_over_w1_fraction !== 17'sd127 ||
                    dut.varying_setup.in_u_over_w2_fraction !== 17'sd127 ||
                    dut.varying_setup.in_v_over_w0_fraction !== -17'sd65536 ||
                    dut.varying_setup.in_v_over_w1_fraction !== -17'sd65536 ||
                    dut.varying_setup.in_v_over_w2_fraction !== -17'sd65536 ||
                    dut.varying_setup.in_inv_w0_fraction !== 17'sd65535 ||
                    dut.varying_setup.in_inv_w1_fraction !== 17'sd65535 ||
                    dut.varying_setup.in_inv_w2_fraction !== 17'sd65535)
                    $fatal(1, "FAIL UVF1 stream-to-setup fraction packing");
            end
            if (dut.frontend_b_capture)
                frontend_b_capture_count <= frontend_b_capture_count + 1;
            if (dut.frontend_b_event_consume)
                frontend_b_consume_count <= frontend_b_consume_count + 1;
            if (dut.descriptor_response_capture)
                descriptor_capture_count <= descriptor_capture_count + 1;
            if (dut.descriptor_response_validate)
                descriptor_validate_count <= descriptor_validate_count + 1;
            if (dut.descriptor_response_commit)
                descriptor_commit_count <= descriptor_commit_count + 1;
            if (dut.texture_descriptor_cache_write)
                descriptor_cache_write_count <=
                    descriptor_cache_write_count + 1;

            if (m_axi_arvalid && m_axi_arready) begin
                read_request_count <= read_request_count + 1;
                read_active <= 1'b1;
                read_addr <= m_axi_araddr;
                read_len <= m_axi_arlen;
                read_beat <= 8'd0;
                read_id <= m_axi_arid;
            end

            if (read_active && !m_axi_rvalid) begin
                word_index = memory_index(
                    read_addr + ({56'd0, read_beat} << 4));
                if (word_index < 0 || word_index >= MEM_WORDS) begin
                    $display("FAIL read outside test memory: %h", read_addr);
                    $finish;
                end
                m_axi_rid <= read_id;
                m_axi_rdata <= memory[word_index];
                m_axi_rlast <= read_beat == read_len;
                m_axi_rvalid <= 1'b1;
            end else if (m_axi_rvalid && m_axi_rready) begin
                m_axi_rvalid <= 1'b0;
                if (m_axi_rlast) begin
                    read_active <= 1'b0;
                end else begin
                    read_beat <= read_beat + 8'd1;
                end
            end

            if (!aw_delay_active && !write_active && !m_axi_bvalid &&
                m_axi_awvalid) begin
                aw_delay_active <= 1'b1;
                aw_delay_count <= 2'd3;
            end else if (aw_delay_active && aw_delay_count != 2'd0) begin
                aw_delay_count <= aw_delay_count - 2'd1;
            end

            if (m_axi_awvalid && dut.state == dut.ST_SETUP_WRITE_AW &&
                (m_axi_awaddr[31:24] != 8'h91 ||
                 m_axi_awlen != (geometry_trace_enable ? 8'd15 : 8'd9))) begin
                $display("FAIL setup AW address is not in setup DDR window: %h",
                         m_axi_awaddr);
                $fatal(1);
            end

            if (m_axi_awvalid && !m_axi_awready) begin
                if (!stalled_aw_valid) begin
                    stalled_aw_valid <= 1'b1;
                    stalled_aw_addr <= m_axi_awaddr;
                end else if (m_axi_awaddr !== stalled_aw_addr) begin
                    $display("FAIL AW address changed under backpressure: old=%h new=%h",
                             stalled_aw_addr, m_axi_awaddr);
                    $fatal(1);
                end
            end

            if (m_axi_awvalid && m_axi_awready) begin
                if (stalled_aw_valid && m_axi_awaddr !== stalled_aw_addr) begin
                    $display("FAIL AW handshake address differs from stalled address: old=%h new=%h",
                             stalled_aw_addr, m_axi_awaddr);
                    $fatal(1);
                end
                stalled_aw_valid <= 1'b0;
                aw_delay_active <= 1'b0;
                write_active <= 1'b1;
                write_addr <= m_axi_awaddr;
                write_beat <= 8'd0;
                backend_transaction <= dut.backend_write_grant_valid;
                backend_owner <= dut.backend_write_grant_lane;
            end

            if (m_axi_wvalid && m_axi_wready) begin
                word_index = memory_index(
                    write_addr + ({56'd0, write_beat} << 4));
                if (word_index < 0 || word_index >= MEM_WORDS) begin
                    $display("FAIL write outside test memory: %h", write_addr);
                    $finish;
                end
                for (byte_index = 0; byte_index < 16;
                     byte_index = byte_index + 1) begin
                    if (m_axi_wstrb[byte_index]) begin
                        memory[word_index][byte_index*8 +: 8] <=
                            m_axi_wdata[byte_index*8 +: 8];
                    end
                end
                if (m_axi_wlast) begin
                    write_active <= 1'b0;
                    b_pending <= 1'b1;
                    b_delay <= 4'd7;
                end else begin
                    write_beat <= write_beat + 8'd1;
                end
            end

            if (m_axi_bvalid && m_axi_bready)
                m_axi_bvalid <= 1'b0;
        end
    end

    task send_token;
        input [1:0] kind;
        input [255:0] data;
        begin
            @(negedge clk);
            stream_kind = kind;
            stream_data = data;
            stream_valid = 1'b1;
            @(posedge clk);
            while (!stream_ready)
                @(posedge clk);
            @(negedge clk);
            stream_valid = 1'b0;
        end
    endtask

    task start_frame;
        begin
            @(negedge clk);
            while (busy || done) @(negedge clk);
            stream_valid = 1'b0;
            stream_done = 1'b0;
            stream_error = 1'b0;
            stream_enable = 1'b1;
            geometry_trace_enable = 1'b0;
            inject_setup_read_error = 1'b0;
            start = 1'b1;
            @(negedge clk);
            start = 1'b0;
        end
    endtask

    task wait_frame;
        input expect_error;
        begin
            while (!done) @(negedge clk);
            if (error !== expect_error)
                $fatal(1, "FAIL frame error=%b expected=%b code=%0d",
                       error, expect_error, debug_error_code);
        end
    endtask

    task pulse_done;
        begin
            @(negedge clk);
            while (dut.state != dut.ST_STREAM_HEADER || !stream_ready)
                @(negedge clk);
            stream_done = 1'b1;
            @(negedge clk);
            stream_done = 1'b0;
        end
    endtask

    mygpu_streaming_tile_renderer #(
        .FB_WIDTH(64),
        .FB_HEIGHT(32),
        .FB_STRIDE_BYTES(256),
        .RASTER_LANES(4),
        .FURY_GEOMETRY_ONLY(1)
    ) dut (
        .clk(clk),
        .resetn(resetn),
        .tmu_clk(clk),
        .tmu_resetn(resetn),
        .start(start),
        .clear_color(32'hff00_0000),
        .target_base_addr(TARGET_BASE),
        .framebuffer_width(16'd64),
        .framebuffer_height(16'd32),
        .framebuffer_stride_bytes(32'd256),
        .vertex_base_addr(64'd0),
        .vertex_extended_format(1'b1),
        .primitive_base_addr(64'd0),
        .vertex_count(32'd0),
        .triangle_count(32'd0),
        .texture_enable(1'b1),
        .texture_descriptor_base_addr(64'h0000_0000_9200_0000),
        .texture_descriptor_count(32'd1),
        .texture_generation(32'd1),
        .fragment_probe_enable(1'b0),
        .fragment_probe_clear(1'b0),
        .fragment_probe_x(11'd0),
        .fragment_probe_y(10'd0),
        .geometry_stream_enable(stream_enable),
        .geometry_stream_valid(stream_valid),
        .geometry_stream_ready(stream_ready),
        .geometry_stream_kind(stream_kind),
        .geometry_stream_data(stream_data),
        .geometry_stream_done(stream_done),
        .geometry_stream_error(stream_error),
        .geometry_trace_enable(geometry_trace_enable),
        .busy(busy),
        .done(done),
        .error(error),
        .fragment_probe_status(fragment_probe_status_unused),
        .m_axi_arid(m_axi_arid),
        .m_axi_araddr(m_axi_araddr),
        .m_axi_arlen(m_axi_arlen),
        .m_axi_arvalid(m_axi_arvalid),
        .m_axi_arready(m_axi_arready),
        .m_axi_rid(m_axi_rid),
        .m_axi_rdata(m_axi_rdata),
        .m_axi_rresp(inject_setup_read_error &&
                     m_axi_rid[3:2] == 2'b00 ? 2'b10 : 2'b00),
        .m_axi_rlast(m_axi_rlast),
        .m_axi_rvalid(m_axi_rvalid),
        .m_axi_rready(m_axi_rready),
        .m_axi_awaddr(m_axi_awaddr),
        .m_axi_awlen(m_axi_awlen),
        .m_axi_awvalid(m_axi_awvalid),
        .m_axi_awready(m_axi_awready),
        .frontend_m_axi_awready(m_axi_awready),
        .m_axi_wdata(m_axi_wdata),
        .m_axi_wstrb(m_axi_wstrb),
        .m_axi_wlast(m_axi_wlast),
        .m_axi_wvalid(m_axi_wvalid),
        .m_axi_wready(m_axi_wready),
        .m_axi_bresp(2'b00),
        .m_axi_bvalid(m_axi_bvalid),
        .m_axi_bready(m_axi_bready),
        .debug_error_code(debug_error_code),
        .debug_error_state(debug_error_state),
        .debug_error_axi_resp(debug_error_axi_resp),
        .debug_tile_list_write_count(debug_tile_list_write_count),
        .debug_nonempty_tile_count(debug_nonempty_tile_count),
        .debug_page_partial_count(debug_page_partial_count)
    );

    initial begin
        for (i = 0; i < MEM_WORDS; i = i + 1)
            memory[i] = 128'd0;
        memory[3072][63:0] = 64'h0000_0000_9300_0000;
        memory[3072][79:64] = 16'd1;
        memory[3072][95:80] = 16'd1;
        memory[3072][103:96] = 8'd1;
        memory[3072][106:104] = 3'd1;
        memory[3328] = {4{32'hffff_ffff}};
        memory[3329] = {4{32'hffff_ffff}};
        memory[3330] = {4{32'hffff_ffff}};
        memory[3331] = {4{32'hffff_ffff}};
        expected_trace_vertex0 = screen_vertex(
            16'sd32, 16'sd32, 32'hffff_0000);
        expected_trace_vertex1 = screen_vertex(
            16'sd448, 16'sd32, 32'hff00_ff00);
        expected_trace_vertex2 = screen_vertex(
            16'sd32, 16'sd224, 32'hff00_00ff);

        repeat (8) @(posedge clk);
        resetn = 1'b1;
        @(negedge clk);
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;

        for (i = 0; i < TRIANGLE_REPETITIONS; i = i + 1) begin
            send_token(2'd0, {188'd0, 12'd0, 1'b1, 23'd0,
                              32'hffff_0000});
            send_token(2'd1, screen_vertex(16'sd32, 16'sd32,
                                          32'hffff_0000));
            send_token(2'd2, screen_vertex(16'sd448, 16'sd32,
                                          32'hff00_ff00));
            send_token(2'd3, screen_vertex(16'sd32, 16'sd224,
                                          32'hff00_00ff));
        end

        @(negedge clk);
        stream_done = 1'b1;

        while (!done && cycle_count < 200000)
            @(posedge clk);

        if (!done) begin
            $display("FAIL direct geometry renderer timeout state=%0d code=%0d",
                     debug_error_state, debug_error_code);
            $finish;
        end
        if (error) begin
            $display("FAIL direct geometry renderer error state=%0d code=%0d",
                     debug_error_state, debug_error_code);
            $finish;
        end
        if (debug_tile_list_write_count !=
            2 * TRIANGLE_REPETITIONS) begin
            $display("FAIL expected %0d direct tile-list appends, got %0d",
                     2 * TRIANGLE_REPETITIONS,
                     debug_tile_list_write_count);
            $finish;
        end
        if (debug_nonempty_tile_count != 32'd2) begin
            $display("FAIL expected two nonempty tiles, got %0d",
                     debug_nonempty_tile_count);
            $finish;
        end
        if (debug_page_partial_count != 32'd2) begin
            $display("FAIL expected two partial tile-page commits, got %0d",
                     debug_page_partial_count);
            $finish;
        end
        check_ddr_tile_lists;
        if (pending_write_count != 2 * TRIANGLE_REPETITIONS ||
            stream_accept_count != 4 * TRIANGLE_REPETITIONS ||
            stream_commit_count != stream_accept_count)
            $fatal(1, "FAIL stream/RAM accounting accepted=%0d committed=%0d writes=%0d",
                   stream_accept_count, stream_commit_count, pending_write_count);
        $display("PASS registered pending RAM preserves all 30 ordered appends across full/partial pages");
        $display("PASS registered geometry events commit all 60 accepted tokens exactly once");
        if (frontend_b_capture_count == 0 ||
            frontend_b_capture_count != frontend_b_consume_count) begin
            $display("FAIL frontend B event boundary capture=%0d consume=%0d",
                     frontend_b_capture_count,
                     frontend_b_consume_count);
            $finish;
        end
        if (descriptor_capture_count != 1 ||
            descriptor_validate_count != descriptor_capture_count ||
            descriptor_commit_count != descriptor_capture_count ||
            descriptor_cache_write_count != descriptor_capture_count) begin
            $display("FAIL descriptor response pipeline capture=%0d validate=%0d commit=%0d cache_write=%0d",
                     descriptor_capture_count,
                     descriptor_validate_count,
                     descriptor_commit_count,
                     descriptor_cache_write_count);
            $finish;
        end

        if (memory[TRACE_VERTEX_MEMORY_BASE] !==
                expected_trace_vertex0[127:0] ||
            memory[TRACE_VERTEX_MEMORY_BASE + 1] !==
                expected_trace_vertex0[255:128] ||
            memory[TRACE_VERTEX_MEMORY_BASE + 2] !==
                expected_trace_vertex1[127:0] ||
            memory[TRACE_VERTEX_MEMORY_BASE + 3] !==
                expected_trace_vertex1[255:128] ||
            memory[TRACE_VERTEX_MEMORY_BASE + 4] !==
                expected_trace_vertex2[127:0] ||
            memory[TRACE_VERTEX_MEMORY_BASE + 5] !==
                expected_trace_vertex2[255:128]) begin
            $display("FAIL geometry trace DDR vertex payload mismatch");
            $finish;
        end
        if (memory[TRACE_PRIMITIVE_MEMORY_BASE] !==
            128'h00000001_ffff0000_0000_0002_0001_0000) begin
            $display("FAIL geometry trace DDR primitive payload mismatch: %h",
                     memory[TRACE_PRIMITIVE_MEMORY_BASE]);
            $finish;
        end
        if (memory[TRACE_PRIMITIVE_MEMORY_BASE +
                   TRIANGLE_REPETITIONS - 1] !==
            128'h00000001_ffff0000_0000_002c_002b_002a) begin
            $display("FAIL geometry trace DDR primitive indexing mismatch: %h",
                     memory[TRACE_PRIMITIVE_MEMORY_BASE +
                            TRIANGLE_REPETITIONS - 1]);
            $finish;
        end

        changed_pixels = 0;
        for (i = 0; i < 512; i = i + 1) begin
            if (memory[i][31:0] != 32'hff00_0000)
                changed_pixels = changed_pixels + 1;
            if (memory[i][63:32] != 32'hff00_0000)
                changed_pixels = changed_pixels + 1;
            if (memory[i][95:64] != 32'hff00_0000)
                changed_pixels = changed_pixels + 1;
            if (memory[i][127:96] != 32'hff00_0000)
                changed_pixels = changed_pixels + 1;
        end
        if (changed_pixels == 0) begin
            $display("FAIL backend did not modify the cleared framebuffer");
            $finish;
        end

        @(posedge clk);
        while (done)
            @(posedge clk);
        @(negedge clk);
        geometry_trace_enable = 1'b0;
        stream_done = 1'b0;
        stream_enable = 1'b0;
        read_count_before = read_request_count;
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;
        i = 0;
        while (!done && i < 32) begin
            @(posedge clk);
            i = i + 1;
        end
        if (!done || !error) begin
            $display("FAIL Fury profile accepted pretransformed input: done=%0d error=%0d state=%0d code=%0d",
                     done, error, debug_error_state, debug_error_code);
            $finish;
        end
        if (read_request_count != read_count_before) begin
            $display("FAIL rejected pretransformed input issued %0d AXI reads",
                     read_request_count - read_count_before);
            $finish;
        end

        // Exercise the backend's registered error-payload boundary. Setup
        // cache returns use AXI IDs 0..3, so inject SLVERR only on that class
        // and verify that the following B_ERROR_CAPTURE cycle retains both
        // the lane error code and AXI response.
        @(posedge clk);
        while (done)
            @(posedge clk);
        @(negedge clk);
        stream_enable = 1'b1;
        stream_done = 1'b0;
        inject_setup_read_error = 1'b1;
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;
        send_token(2'd0, {188'd0, 12'd0, 1'b1, 23'd0,
                          32'hffff_0000});
        send_token(2'd1, screen_vertex(16'sd32, 16'sd32,
                                      32'hffff_0000));
        send_token(2'd2, screen_vertex(16'sd448, 16'sd32,
                                      32'hff00_ff00));
        send_token(2'd3, screen_vertex(16'sd32, 16'sd224,
                                      32'hff00_00ff));
        @(negedge clk);
        stream_done = 1'b1;

        i = 0;
        while (!done && i < 200000) begin
            @(posedge clk);
            i = i + 1;
        end
        if (!done || !error) begin
            $display("FAIL setup AXI error was not propagated: done=%0d error=%0d state=%0d code=%0d",
                     done, error, debug_error_state, debug_error_code);
            $finish;
        end
        if (debug_error_code != 32'd10 ||
            debug_error_axi_resp[1:0] != 2'b10) begin
            $display("FAIL registered backend error payload: code=%0d resp=%h",
                     debug_error_code, debug_error_axi_resp);
            $finish;
        end

        $display("PASS direct geometry stream performs one-pass setup, tile append and raster writeback: pixels=%0d cycles=%0d",
                 changed_pixels, cycle_count);
        $display("PASS direct geometry trace stores accepted stream vertices and indexed primitives in DDR");
        $display("PASS Fury geometry-only profile rejects pretransformed input before AXI access");
        $display("PASS backend lane retains registered setup-error code and AXI response");
        if (backend_b_stall_cycles == 0)
            $fatal(1, "FAIL missing backend B stall coverage");
        $display("PASS backend writer ownership survives delayed B responses: cycles=%0d",
                 backend_b_stall_cycles);
        $display("PASS frontend AXI B responses cross the registered event boundary: responses=%0d",
                 frontend_b_capture_count);
        $display("PASS descriptor response crosses capture/validate/commit boundaries: responses=%0d",
                 descriptor_capture_count);

        // The injected AXI fault leaves a sticky backend lane error. Reset
        // that fault before testing normal frame reuse and stream errors.
        @(negedge clk);
        resetn = 1'b0;
        repeat (4) @(negedge clk);
        resetn = 1'b1;

        // Empty-frame DONE is a pulse, not a level held until the FSM reacts.
        start_frame;
        pulse_done;
        wait_frame(1'b0);
        if (stream_accept_count != 0 || pending_write_count != 0)
            $fatal(1, "FAIL empty frame retained prior stream/RAM work");

        // Reject each out-of-order token and retain a one-cycle error pulse.
        for (stage = 0; stage < 4; stage = stage + 1) begin
            start_frame;
            if (stage > 0) send_token(0, 256'd0);
            if (stage > 1) send_token(1, expected_trace_vertex0);
            if (stage > 2) send_token(2, expected_trace_vertex1);
            send_token((stage + 1) % 4, 256'd0);
            wait_frame(1'b1);
            if (debug_error_code != 8)
                $fatal(1, "FAIL invalid geometry token error code");

            start_frame;
            if (stage > 0) send_token(0, 256'd0);
            if (stage > 1) send_token(1, expected_trace_vertex0);
            if (stage > 2) send_token(2, expected_trace_vertex1);
            @(negedge clk);
            while (!stream_ready) @(negedge clk);
            stream_error = 1'b1;
            @(negedge clk);
            stream_error = 1'b0;
            wait_frame(1'b1);
            if (debug_error_code != 8)
                $fatal(1, "FAIL geometry error pulse lost");
        end

        // A simultaneous token takes precedence over DONE. Present the next
        // token without dropping VALID, so pending-event backpressure matters.
        start_frame;
        @(negedge clk);
        while (!stream_ready) @(negedge clk);
        stream_kind = 0;
        stream_data = 256'd0;
        stream_valid = 1'b1;
        stream_done = 1'b1;
        @(negedge clk);
        stream_done = 1'b0;
        stream_kind = 1;
        stream_data = expected_trace_vertex0;
        @(posedge clk);
        while (!stream_ready) @(posedge clk);
        @(negedge clk);
        stream_kind = 2;
        stream_data = expected_trace_vertex1;
        @(posedge clk);
        while (!stream_ready) @(posedge clk);
        @(negedge clk);
        stream_kind = 3;
        stream_data = expected_trace_vertex2;
        @(posedge clk);
        while (!stream_ready) @(posedge clk);
        @(negedge clk);
        stream_valid = 1'b0;
        pulse_done;
        wait_frame(1'b0);
        if (stream_accept_count != 4 || stream_commit_count != 4 ||
            pending_write_count != 2)
            $fatal(1, "FAIL continuous VALID duplicated/lost a token");

        start_frame;
        send_token(0, 256'd0);
        if (!dut.stream_event_valid_q)
            $fatal(1, "FAIL reset test did not catch a pending event");
        resetn = 1'b0;
        repeat (4) @(negedge clk);
        resetn = 1'b1;
        start_frame;
        pulse_done;
        wait_frame(1'b0);
        if (stream_commit_count != 0 || pending_write_count != 0)
            $fatal(1, "FAIL reset replayed a stale event or RAM write");

        start_frame;
        send_token(0, 256'd0);
        send_token(1, expected_trace_vertex0);
        send_token(2, expected_trace_vertex1);
        send_token(3, expected_trace_vertex2);
        while (!dut.tile_bins.pending_ram_we_q) @(negedge clk);
        resetn = 1'b0;
        repeat (4) @(negedge clk);
        resetn = 1'b1;
        start_frame;
        pulse_done;
        wait_frame(1'b0);
        if (pending_write_count != 0)
            $fatal(1, "FAIL pending RAM write replayed after reset");
        $display("PASS geometry event boundary handles continuous VALID, DONE priority, errors, reset and frame reuse");
        $display("PASS pending RAM reset discards queued write validity");
        $finish;
    end
endmodule
