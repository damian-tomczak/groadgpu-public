`timescale 1ns / 1ps

module tb_mygpu_cube_pipeline;
    localparam [63:0] SOURCE_VERTEX_BASE = 64'h0000_0000_0000_1000;
    localparam [63:0] SOURCE_DRAW_BASE = 64'h0000_0000_0000_4000;
    localparam [63:0] TARGET0_BASE = 64'h0000_0000_8f00_0000;
    localparam [63:0] TARGET1_BASE = 64'h0000_0000_8f40_0000;
    localparam integer ACTIVE_WIDTH = 128;
    localparam integer ACTIVE_HEIGHT = 64;
    localparam integer ACTIVE_STRIDE = ACTIVE_WIDTH * 4;
    localparam integer FRAMEBUFFER_WORDS =
        ACTIVE_STRIDE * ACTIVE_HEIGHT / 16;
    localparam integer FRAME_COUNT = 64;
    localparam integer FRAME_TIMEOUT_CYCLES = 100000;
    localparam integer SEQUENCE_FRAME_SLOT_WORDS = 256;
    localparam integer SEQUENCE_DRAW_OFFSET_WORDS = 128;
    localparam integer SOURCE_VERTEX_WORDS = 72;
    localparam integer SOURCE_DRAW_WORDS = 7;
    localparam integer TARGET0_MEMORY_BASE = 4096;
    localparam integer TARGET1_MEMORY_BASE = 36864;
    localparam integer SETUP_MEMORY_BASE = 70000;
    localparam integer TILE_LIST_MEMORY_BASE = 75000;
    localparam integer MEMORY_WORDS = 84000;
    localparam integer EXPECTED_TRIANGLES = 12;
    localparam integer EXPECTED_TOKENS = EXPECTED_TRIANGLES * 4;
    localparam [31:0] CLEAR_COLOR = 32'hff20_2020;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg frontend_start = 1'b0;
    reg renderer_start = 1'b0;
    reg [63:0] renderer_target_base = TARGET0_BASE;

    wire frontend_done;
    wire frontend_error;
    wire [31:0] frontend_vertex_count;
    wire [31:0] frontend_triangle_count;
    wire raw_stream_valid;
    wire raw_stream_ready;
    wire [1:0] raw_stream_kind;
    wire [255:0] raw_stream_data;

    wire [3:0] frontend_arid;
    wire [63:0] frontend_araddr;
    wire [7:0] frontend_arlen;
    wire frontend_arvalid;
    wire frontend_arready;
    reg [3:0] frontend_rid = 4'd0;
    reg [127:0] frontend_rdata = 128'd0;
    reg frontend_rlast = 1'b0;
    reg frontend_rvalid = 1'b0;
    wire frontend_rready;

    wire renderer_busy;
    wire renderer_done;
    wire renderer_error;
    wire [3:0] renderer_arid;
    wire [63:0] renderer_araddr;
    wire [7:0] renderer_arlen;
    wire renderer_arvalid;
    wire renderer_arready;
    reg [3:0] renderer_rid = 4'd0;
    reg [127:0] renderer_rdata = 128'd0;
    reg renderer_rlast = 1'b0;
    reg renderer_rvalid = 1'b0;
    wire renderer_rready;
    wire [63:0] renderer_awaddr;
    wire [7:0] renderer_awlen;
    wire renderer_awvalid;
    wire renderer_awready;
    wire [127:0] renderer_wdata;
    wire [15:0] renderer_wstrb;
    wire renderer_wlast;
    wire renderer_wvalid;
    wire renderer_wready;
    reg renderer_bvalid = 1'b0;
    wire renderer_bready;

    wire [257:0] fifo_input = {raw_stream_kind, raw_stream_data};
    wire [257:0] fifo_output;
    wire fifo_valid;
    wire fifo_ready;
    wire [1:0] fifo_kind = fifo_output[257:256];
    wire [255:0] fifo_data = fifo_output[255:0];
    reg frontend_done_pending = 1'b0;
    wire integrated_done = frontend_done_pending && !fifo_valid;

    wire [31:0] debug_error_code;
    wire [31:0] debug_error_state;
    wire [31:0] debug_error_axi_resp;
    wire [31:0] debug_error_triangle_count;
    wire [31:0] debug_tile_list_write_count;
    wire [31:0] debug_nonempty_tile_count;
    wire [31:0] debug_tiles_processed;
    wire [31:0] debug_nonempty_tiles;

    reg [127:0] memory [0:MEMORY_WORDS-1];
    reg [127:0] sequence_memory
        [0:FRAME_COUNT*SEQUENCE_FRAME_SLOT_WORDS-1];
    reg frontend_read_active = 1'b0;
    reg [63:0] frontend_read_addr = 64'd0;
    reg [7:0] frontend_read_len = 8'd0;
    reg [7:0] frontend_read_beat = 8'd0;
    reg renderer_read_active = 1'b0;
    reg [63:0] renderer_read_addr = 64'd0;
    reg [7:0] renderer_read_len = 8'd0;
    reg [7:0] renderer_read_beat = 8'd0;
    reg renderer_write_active = 1'b0;
    reg [63:0] renderer_write_addr = 64'd0;
    reg [7:0] renderer_write_beat = 8'd0;
    reg [15:0] lfsr = 16'h45a7;
    integer cycle_count = 0;
    integer stream_tokens = 0;
    integer stream_triangles = 0;
    integer raster_edge_samples = 0;
    integer raster_edge_passes = 0;
    integer raster_inv_w_passes = 0;
    integer raster_depth_passes = 0;
    integer raster_fragment_outputs = 0;
    integer raster_tile_writes = 0;
    integer backend_setup_applies = 0;
    integer backend_setup_intersections = 0;
    integer backend_raster_starts = 0;
    integer edge_sample_increment;
    integer edge_pass_increment;
    integer inv_w_pass_increment;
    integer depth_pass_increment;
    integer fragment_output_increment;
    integer tile_write_increment;
    integer setup_apply_increment;
    integer setup_intersection_increment;
    integer raster_start_increment;
    integer changed_pixels;
    integer min_x;
    integer max_x;
    integer min_y;
    integer max_y;
    integer i;
    integer pixel;
    integer word_index;
    integer byte_index;
    integer framebuffer_word_base;
    integer frame;
    integer copy_word;
    integer lane1_setup_request_cycles = 0;
    integer lane1_setup_grants = 0;
    integer lane1_setup_bank_pushes = 0;
    integer lane1_setup_response_beats = 0;
    integer lane1_setup_response_last = 0;
    reg [31:0] lane1_last_grant_triangle = 32'd0;
    reg [31:0] lane1_last_push_triangle = 32'd0;
    reg [63:0] framebuffer_hash;
    reg [63:0] previous_framebuffer_hash = 64'd0;
    reg previous_framebuffer_hash_valid = 1'b0;

    always #1.25 clk = ~clk;

    function integer memory_index;
        input [63:0] address;
        begin
            if (address < 64'h0000_0000_0001_0000)
                memory_index = address[15:4];
            else if (address >= TARGET0_BASE &&
                     address < TARGET0_BASE + 64'h0008_0000)
                memory_index = TARGET0_MEMORY_BASE +
                    ((address - TARGET0_BASE) >> 4);
            else if (address >= TARGET1_BASE &&
                     address < TARGET1_BASE + 64'h0008_0000)
                memory_index = TARGET1_MEMORY_BASE +
                    ((address - TARGET1_BASE) >> 4);
            else if (address >= 64'h0000_0000_9100_0000 &&
                     address < 64'h0000_0000_9101_0000)
                memory_index = SETUP_MEMORY_BASE +
                    ((address - 64'h0000_0000_9100_0000) >> 4);
            else if (address >= 64'h0000_0000_9500_0000 &&
                     address < 64'h0000_0000_9502_0000)
                memory_index = TILE_LIST_MEMORY_BASE +
                    ((address - 64'h0000_0000_9500_0000) >> 4);
            else
                memory_index = -1;
        end
    endfunction

    assign frontend_arready = !frontend_read_active &&
        !frontend_rvalid && lfsr[0];
    assign renderer_arready = !renderer_read_active &&
        !renderer_rvalid && lfsr[1];
    assign renderer_awready = !renderer_write_active &&
        !renderer_bvalid && lfsr[2];
    assign renderer_wready = renderer_write_active && lfsr[3];

    mygpu_geometry_frontend geometry_frontend (
        .clk(clk),
        .resetn(resetn),
        .start(frontend_start),
        .source_vertex_base(SOURCE_VERTEX_BASE),
        .source_vertex_count(32'd36),
        .source_draw_base(SOURCE_DRAW_BASE),
        .source_draw_count(32'd1),
        .expected_triangle_count(EXPECTED_TRIANGLES),
        .busy(),
        .done(frontend_done),
        .error(frontend_error),
        .output_vertex_count(frontend_vertex_count),
        .output_triangle_count(frontend_triangle_count),
        .stream_valid(raw_stream_valid),
        .stream_ready(raw_stream_ready),
        .stream_kind(raw_stream_kind),
        .stream_data(raw_stream_data),
        .m_axi_arid(frontend_arid),
        .m_axi_araddr(frontend_araddr),
        .m_axi_arlen(frontend_arlen),
        .m_axi_arvalid(frontend_arvalid),
        .m_axi_arready(frontend_arready),
        .m_axi_rid(frontend_rid),
        .m_axi_rdata(frontend_rdata),
        .m_axi_rresp(2'b00),
        .m_axi_rlast(frontend_rlast),
        .m_axi_rvalid(frontend_rvalid),
        .m_axi_rready(frontend_rready)
    );

    mygpu_elastic_fifo2 #(
        .WIDTH(258),
        .PAYLOAD_CONTROL_REPLICAS(4)
    ) geometry_fifo (
        .clk(clk),
        .resetn(resetn && !frontend_start),
        .s_data(fifo_input),
        .s_valid(raw_stream_valid),
        .s_ready(raw_stream_ready),
        .s_ready_replica(),
        .m_data(fifo_output),
        .m_valid(fifo_valid),
        .m_ready(fifo_ready)
    );

    mygpu_streaming_tile_renderer #(
        .FB_WIDTH(640),
        .FB_HEIGHT(368),
        .FB_STRIDE_BYTES(2560),
        .RASTER_LANES(4),
        .FURY_TMU_PROFILE(1),
        .FURY_GEOMETRY_ONLY(1)
    ) renderer (
        .clk(clk),
        .resetn(resetn),
        .tmu_clk(clk),
        .tmu_resetn(resetn),
        .start(renderer_start),
        .clear_color(CLEAR_COLOR),
        .target_base_addr(renderer_target_base),
        .framebuffer_width(ACTIVE_WIDTH),
        .framebuffer_height(ACTIVE_HEIGHT),
        .framebuffer_stride_bytes(ACTIVE_STRIDE),
        .vertex_base_addr(64'd0),
        .vertex_extended_format(1'b1),
        .primitive_base_addr(64'd0),
        .vertex_count(32'd0),
        .triangle_count(32'd0),
        .texture_enable(1'b0),
        .texture_descriptor_base_addr(64'd0),
        .texture_descriptor_count(32'd0),
        .texture_generation(32'd0),
        .fragment_probe_enable(1'b0),
        .fragment_probe_clear(1'b0),
        .fragment_probe_x(11'd0),
        .fragment_probe_y(10'd0),
        .geometry_stream_enable(1'b1),
        .geometry_stream_valid(fifo_valid),
        .geometry_stream_ready(fifo_ready),
        .geometry_stream_kind(fifo_kind),
        .geometry_stream_data(fifo_data),
        .geometry_stream_done(integrated_done),
        .geometry_stream_error(frontend_error),
        .geometry_trace_enable(1'b0),
        .busy(renderer_busy),
        .done(renderer_done),
        .error(renderer_error),
        .m_axi_arid(renderer_arid),
        .m_axi_araddr(renderer_araddr),
        .m_axi_arlen(renderer_arlen),
        .m_axi_arvalid(renderer_arvalid),
        .m_axi_arready(renderer_arready),
        .m_axi_rid(renderer_rid),
        .m_axi_rdata(renderer_rdata),
        .m_axi_rresp(2'b00),
        .m_axi_rlast(renderer_rlast),
        .m_axi_rvalid(renderer_rvalid),
        .m_axi_rready(renderer_rready),
        .m_axi_awaddr(renderer_awaddr),
        .m_axi_awlen(renderer_awlen),
        .m_axi_awvalid(renderer_awvalid),
        .m_axi_awready(renderer_awready),
        .frontend_m_axi_awready(renderer_awready),
        .m_axi_wdata(renderer_wdata),
        .m_axi_wstrb(renderer_wstrb),
        .m_axi_wlast(renderer_wlast),
        .m_axi_wvalid(renderer_wvalid),
        .m_axi_wready(renderer_wready),
        .m_axi_bresp(2'b00),
        .m_axi_bvalid(renderer_bvalid),
        .m_axi_bready(renderer_bready),
        .debug_error_code(debug_error_code),
        .debug_error_state(debug_error_state),
        .debug_error_axi_resp(debug_error_axi_resp),
        .debug_error_triangle_count(debug_error_triangle_count),
        .debug_tile_list_write_count(debug_tile_list_write_count),
        .debug_nonempty_tile_count(debug_nonempty_tile_count),
        .debug_tiles_processed(debug_tiles_processed),
        .debug_nonempty_tiles(debug_nonempty_tiles)
    );

    always @(posedge clk) begin
        if (!resetn) begin
            lfsr <= 16'h45a7;
            cycle_count <= 0;
            frontend_read_active <= 1'b0;
            frontend_rvalid <= 1'b0;
            renderer_read_active <= 1'b0;
            renderer_rvalid <= 1'b0;
            renderer_write_active <= 1'b0;
            renderer_bvalid <= 1'b0;
            frontend_done_pending <= 1'b0;
            stream_tokens <= 0;
            stream_triangles <= 0;
            raster_edge_samples <= 0;
            raster_edge_passes <= 0;
            raster_inv_w_passes <= 0;
            raster_depth_passes <= 0;
            raster_fragment_outputs <= 0;
            raster_tile_writes <= 0;
            backend_setup_applies <= 0;
            backend_setup_intersections <= 0;
            backend_raster_starts <= 0;
            lane1_setup_request_cycles <= 0;
            lane1_setup_grants <= 0;
            lane1_setup_bank_pushes <= 0;
            lane1_setup_response_beats <= 0;
            lane1_setup_response_last <= 0;
            lane1_last_grant_triangle <= 32'd0;
            lane1_last_push_triangle <= 32'd0;
        end else begin
            lfsr <= {lfsr[14:0],
                     lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
            cycle_count <= cycle_count + 1;
            if (cycle_count > (FRAME_COUNT + 1) * 1000000) begin
                $display("FAIL cube pipeline global timeout");
                $finish;
            end

            if (frontend_arvalid && frontend_arready) begin
                frontend_read_active <= 1'b1;
                frontend_read_addr <= frontend_araddr;
                frontend_read_len <= frontend_arlen;
                frontend_read_beat <= 8'd0;
                frontend_rid <= frontend_arid;
            end
            if (frontend_read_active && !frontend_rvalid && lfsr[5]) begin
                word_index = memory_index(frontend_read_addr +
                    ({56'd0, frontend_read_beat} << 4));
                if (word_index < 0 || word_index >= MEMORY_WORDS) begin
                    $display("FAIL frontend read outside memory: %h",
                             frontend_read_addr);
                    $finish;
                end
                frontend_rdata <= memory[word_index];
                frontend_rlast <= frontend_read_beat == frontend_read_len;
                frontend_rvalid <= 1'b1;
            end else if (frontend_rvalid && frontend_rready) begin
                frontend_rvalid <= 1'b0;
                if (frontend_rlast)
                    frontend_read_active <= 1'b0;
                else
                    frontend_read_beat <= frontend_read_beat + 8'd1;
            end

            if (renderer_arvalid && renderer_arready) begin
                renderer_read_active <= 1'b1;
                renderer_read_addr <= renderer_araddr;
                renderer_read_len <= renderer_arlen;
                renderer_read_beat <= 8'd0;
                renderer_rid <= renderer_arid;
            end
            if (renderer_read_active && !renderer_rvalid && lfsr[6]) begin
                word_index = memory_index(renderer_read_addr +
                    ({56'd0, renderer_read_beat} << 4));
                if (word_index < 0 || word_index >= MEMORY_WORDS) begin
                    $display("FAIL renderer read outside memory: %h",
                             renderer_read_addr);
                    $finish;
                end
                renderer_rdata <= memory[word_index];
                renderer_rlast <= renderer_read_beat == renderer_read_len;
                renderer_rvalid <= 1'b1;
            end else if (renderer_rvalid && renderer_rready) begin
                renderer_rvalid <= 1'b0;
                if (renderer_rlast)
                    renderer_read_active <= 1'b0;
                else
                    renderer_read_beat <= renderer_read_beat + 8'd1;
            end

            if (renderer_awvalid && renderer_awready) begin
                renderer_write_active <= 1'b1;
                renderer_write_addr <= renderer_awaddr;
                renderer_write_beat <= 8'd0;
            end
            if (renderer_wvalid && renderer_wready) begin
                word_index = memory_index(renderer_write_addr +
                    ({56'd0, renderer_write_beat} << 4));
                if (word_index < 0 || word_index >= MEMORY_WORDS) begin
                    $display("FAIL renderer write outside memory: %h",
                             renderer_write_addr);
                    $finish;
                end
                for (byte_index = 0; byte_index < 16;
                     byte_index = byte_index + 1) begin
                    if (renderer_wstrb[byte_index])
                        memory[word_index][byte_index*8 +: 8] <=
                            renderer_wdata[byte_index*8 +: 8];
                end
                if (renderer_wlast) begin
                    renderer_write_active <= 1'b0;
                    renderer_bvalid <= 1'b1;
                end else begin
                    renderer_write_beat <= renderer_write_beat + 8'd1;
                end
            end
            if (renderer_bvalid && renderer_bready)
                renderer_bvalid <= 1'b0;

            if (frontend_start) begin
                frontend_done_pending <= 1'b0;
                stream_tokens <= 0;
                stream_triangles <= 0;
                raster_edge_samples <= 0;
                raster_edge_passes <= 0;
                raster_inv_w_passes <= 0;
                raster_depth_passes <= 0;
                raster_fragment_outputs <= 0;
                raster_tile_writes <= 0;
                backend_setup_applies <= 0;
                backend_setup_intersections <= 0;
                backend_raster_starts <= 0;
                lane1_setup_request_cycles <= 0;
                lane1_setup_grants <= 0;
                lane1_setup_bank_pushes <= 0;
                lane1_setup_response_beats <= 0;
                lane1_setup_response_last <= 0;
                lane1_last_grant_triangle <= 32'd0;
                lane1_last_push_triangle <= 32'd0;
            end else if (frontend_done) begin
                frontend_done_pending <= 1'b1;
            end else if (frontend_done_pending && !fifo_valid) begin
                frontend_done_pending <= 1'b0;
            end

            if (renderer.lane_setup_req[1])
                lane1_setup_request_cycles <=
                    lane1_setup_request_cycles + 1;
            if (renderer.lane_setup_grant[1]) begin
                lane1_setup_grants <= lane1_setup_grants + 1;
                lane1_last_grant_triangle <=
                    renderer.lane_setup_triangle[63:32];
            end
            if ((renderer.shared_setup_cache.bank0_req_grant &&
                 renderer.shared_setup_cache.bank0_request_lane == 2'd1) ||
                (renderer.shared_setup_cache.bank1_req_grant &&
                 renderer.shared_setup_cache.bank1_request_lane == 2'd1) ||
                (renderer.shared_setup_cache.bank2_req_grant &&
                 renderer.shared_setup_cache.bank2_request_lane == 2'd1) ||
                (renderer.shared_setup_cache.bank3_req_grant &&
                 renderer.shared_setup_cache.bank3_request_lane == 2'd1)) begin
                lane1_setup_bank_pushes <= lane1_setup_bank_pushes + 1;
                if (renderer.shared_setup_cache.bank0_req_grant &&
                    renderer.shared_setup_cache.bank0_request_lane == 2'd1)
                    lane1_last_push_triangle <=
                        renderer.shared_setup_cache.bank0_request_triangle;
                else if (renderer.shared_setup_cache.bank1_req_grant &&
                         renderer.shared_setup_cache.bank1_request_lane == 2'd1)
                    lane1_last_push_triangle <=
                        renderer.shared_setup_cache.bank1_request_triangle;
                else if (renderer.shared_setup_cache.bank2_req_grant &&
                         renderer.shared_setup_cache.bank2_request_lane == 2'd1)
                    lane1_last_push_triangle <=
                        renderer.shared_setup_cache.bank2_request_triangle;
                else
                    lane1_last_push_triangle <=
                        renderer.shared_setup_cache.bank3_request_triangle;
            end
            if (renderer.lane_setup_rvalid[1]) begin
                lane1_setup_response_beats <=
                    lane1_setup_response_beats + 1;
                if (renderer.lane_setup_rlast[1])
                    lane1_setup_response_last <=
                        lane1_setup_response_last + 1;
            end

            if (fifo_valid && fifo_ready) begin
                stream_tokens <= stream_tokens + 1;
                if (fifo_kind == 2'd0)
                    stream_triangles <= stream_triangles + 1;
            end

            edge_sample_increment = 0;
            edge_pass_increment = 0;
            inv_w_pass_increment = 0;
            depth_pass_increment = 0;
            fragment_output_increment = 0;
            tile_write_increment = 0;
            setup_apply_increment = 0;
            setup_intersection_increment = 0;
            raster_start_increment = 0;
            if (renderer.backend_lane0.raster_lane.state == 13'h0008) begin
                edge_sample_increment = edge_sample_increment + 4;
                edge_pass_increment = edge_pass_increment +
                    renderer.backend_lane0.raster_lane.pixel0_edge_coverage_pass +
                    renderer.backend_lane0.raster_lane.pixel1_edge_coverage_pass +
                    renderer.backend_lane0.raster_lane.pixel2_edge_coverage_pass +
                    renderer.backend_lane0.raster_lane.pixel3_edge_coverage_pass;
                inv_w_pass_increment = inv_w_pass_increment +
                    (renderer.backend_lane0.raster_lane.pixel0_edge_coverage_pass &&
                     renderer.backend_lane0.raster_lane.pixel0_inv_w_positive) +
                    (renderer.backend_lane0.raster_lane.pixel1_edge_coverage_pass &&
                     renderer.backend_lane0.raster_lane.pixel1_inv_w_positive) +
                    (renderer.backend_lane0.raster_lane.pixel2_edge_coverage_pass &&
                     renderer.backend_lane0.raster_lane.pixel2_inv_w_positive) +
                    (renderer.backend_lane0.raster_lane.pixel3_edge_coverage_pass &&
                     renderer.backend_lane0.raster_lane.pixel3_inv_w_positive);
            end
            if (renderer.backend_lane1.raster_lane.state == 13'h0008) begin
                edge_sample_increment = edge_sample_increment + 4;
                edge_pass_increment = edge_pass_increment +
                    renderer.backend_lane1.raster_lane.pixel0_edge_coverage_pass +
                    renderer.backend_lane1.raster_lane.pixel1_edge_coverage_pass +
                    renderer.backend_lane1.raster_lane.pixel2_edge_coverage_pass +
                    renderer.backend_lane1.raster_lane.pixel3_edge_coverage_pass;
                inv_w_pass_increment = inv_w_pass_increment +
                    (renderer.backend_lane1.raster_lane.pixel0_edge_coverage_pass &&
                     renderer.backend_lane1.raster_lane.pixel0_inv_w_positive) +
                    (renderer.backend_lane1.raster_lane.pixel1_edge_coverage_pass &&
                     renderer.backend_lane1.raster_lane.pixel1_inv_w_positive) +
                    (renderer.backend_lane1.raster_lane.pixel2_edge_coverage_pass &&
                     renderer.backend_lane1.raster_lane.pixel2_inv_w_positive) +
                    (renderer.backend_lane1.raster_lane.pixel3_edge_coverage_pass &&
                     renderer.backend_lane1.raster_lane.pixel3_inv_w_positive);
            end
            if (renderer.backend_lane2.raster_lane.state == 13'h0008) begin
                edge_sample_increment = edge_sample_increment + 4;
                edge_pass_increment = edge_pass_increment +
                    renderer.backend_lane2.raster_lane.pixel0_edge_coverage_pass +
                    renderer.backend_lane2.raster_lane.pixel1_edge_coverage_pass +
                    renderer.backend_lane2.raster_lane.pixel2_edge_coverage_pass +
                    renderer.backend_lane2.raster_lane.pixel3_edge_coverage_pass;
                inv_w_pass_increment = inv_w_pass_increment +
                    (renderer.backend_lane2.raster_lane.pixel0_edge_coverage_pass &&
                     renderer.backend_lane2.raster_lane.pixel0_inv_w_positive) +
                    (renderer.backend_lane2.raster_lane.pixel1_edge_coverage_pass &&
                     renderer.backend_lane2.raster_lane.pixel1_inv_w_positive) +
                    (renderer.backend_lane2.raster_lane.pixel2_edge_coverage_pass &&
                     renderer.backend_lane2.raster_lane.pixel2_inv_w_positive) +
                    (renderer.backend_lane2.raster_lane.pixel3_edge_coverage_pass &&
                     renderer.backend_lane2.raster_lane.pixel3_inv_w_positive);
            end
            if (renderer.backend_lane3.raster_lane.state == 13'h0008) begin
                edge_sample_increment = edge_sample_increment + 4;
                edge_pass_increment = edge_pass_increment +
                    renderer.backend_lane3.raster_lane.pixel0_edge_coverage_pass +
                    renderer.backend_lane3.raster_lane.pixel1_edge_coverage_pass +
                    renderer.backend_lane3.raster_lane.pixel2_edge_coverage_pass +
                    renderer.backend_lane3.raster_lane.pixel3_edge_coverage_pass;
                inv_w_pass_increment = inv_w_pass_increment +
                    (renderer.backend_lane3.raster_lane.pixel0_edge_coverage_pass &&
                     renderer.backend_lane3.raster_lane.pixel0_inv_w_positive) +
                    (renderer.backend_lane3.raster_lane.pixel1_edge_coverage_pass &&
                     renderer.backend_lane3.raster_lane.pixel1_inv_w_positive) +
                    (renderer.backend_lane3.raster_lane.pixel2_edge_coverage_pass &&
                     renderer.backend_lane3.raster_lane.pixel2_inv_w_positive) +
                    (renderer.backend_lane3.raster_lane.pixel3_edge_coverage_pass &&
                     renderer.backend_lane3.raster_lane.pixel3_inv_w_positive);
            end

            if (renderer.backend_lane0.raster_lane.fragment_input_untextured)
                depth_pass_increment = depth_pass_increment +
                    renderer.backend_lane0.raster_lane.pending_fragment_en0 +
                    renderer.backend_lane0.raster_lane.pending_fragment_en1 +
                    renderer.backend_lane0.raster_lane.pending_fragment_en2 +
                    renderer.backend_lane0.raster_lane.pending_fragment_en3;
            if (renderer.backend_lane1.raster_lane.fragment_input_untextured)
                depth_pass_increment = depth_pass_increment +
                    renderer.backend_lane1.raster_lane.pending_fragment_en0 +
                    renderer.backend_lane1.raster_lane.pending_fragment_en1 +
                    renderer.backend_lane1.raster_lane.pending_fragment_en2 +
                    renderer.backend_lane1.raster_lane.pending_fragment_en3;
            if (renderer.backend_lane2.raster_lane.fragment_input_untextured)
                depth_pass_increment = depth_pass_increment +
                    renderer.backend_lane2.raster_lane.pending_fragment_en0 +
                    renderer.backend_lane2.raster_lane.pending_fragment_en1 +
                    renderer.backend_lane2.raster_lane.pending_fragment_en2 +
                    renderer.backend_lane2.raster_lane.pending_fragment_en3;
            if (renderer.backend_lane3.raster_lane.fragment_input_untextured)
                depth_pass_increment = depth_pass_increment +
                    renderer.backend_lane3.raster_lane.pending_fragment_en0 +
                    renderer.backend_lane3.raster_lane.pending_fragment_en1 +
                    renderer.backend_lane3.raster_lane.pending_fragment_en2 +
                    renderer.backend_lane3.raster_lane.pending_fragment_en3;

            fragment_output_increment = fragment_output_increment +
                (renderer.backend_lane0.raster_lane.fragment_output_valid0 &&
                 renderer.backend_lane0.raster_lane.fragment_output_enable0) +
                (renderer.backend_lane0.raster_lane.fragment_output_valid1 &&
                 renderer.backend_lane0.raster_lane.fragment_output_enable1) +
                (renderer.backend_lane0.raster_lane.fragment_output_valid2 &&
                 renderer.backend_lane0.raster_lane.fragment_output_enable2) +
                (renderer.backend_lane0.raster_lane.fragment_output_valid3 &&
                 renderer.backend_lane0.raster_lane.fragment_output_enable3) +
                (renderer.backend_lane1.raster_lane.fragment_output_valid0 &&
                 renderer.backend_lane1.raster_lane.fragment_output_enable0) +
                (renderer.backend_lane1.raster_lane.fragment_output_valid1 &&
                 renderer.backend_lane1.raster_lane.fragment_output_enable1) +
                (renderer.backend_lane1.raster_lane.fragment_output_valid2 &&
                 renderer.backend_lane1.raster_lane.fragment_output_enable2) +
                (renderer.backend_lane1.raster_lane.fragment_output_valid3 &&
                 renderer.backend_lane1.raster_lane.fragment_output_enable3) +
                (renderer.backend_lane2.raster_lane.fragment_output_valid0 &&
                 renderer.backend_lane2.raster_lane.fragment_output_enable0) +
                (renderer.backend_lane2.raster_lane.fragment_output_valid1 &&
                 renderer.backend_lane2.raster_lane.fragment_output_enable1) +
                (renderer.backend_lane2.raster_lane.fragment_output_valid2 &&
                 renderer.backend_lane2.raster_lane.fragment_output_enable2) +
                (renderer.backend_lane2.raster_lane.fragment_output_valid3 &&
                 renderer.backend_lane2.raster_lane.fragment_output_enable3) +
                (renderer.backend_lane3.raster_lane.fragment_output_valid0 &&
                 renderer.backend_lane3.raster_lane.fragment_output_enable0) +
                (renderer.backend_lane3.raster_lane.fragment_output_valid1 &&
                 renderer.backend_lane3.raster_lane.fragment_output_enable1) +
                (renderer.backend_lane3.raster_lane.fragment_output_valid2 &&
                 renderer.backend_lane3.raster_lane.fragment_output_enable2) +
                (renderer.backend_lane3.raster_lane.fragment_output_valid3 &&
                 renderer.backend_lane3.raster_lane.fragment_output_enable3);
            tile_write_increment = tile_write_increment +
                renderer.backend_lane0.raster_tile_write_en0 +
                renderer.backend_lane0.raster_tile_write_en1 +
                renderer.backend_lane0.raster_tile_write_en2 +
                renderer.backend_lane0.raster_tile_write_en3 +
                renderer.backend_lane1.raster_tile_write_en0 +
                renderer.backend_lane1.raster_tile_write_en1 +
                renderer.backend_lane1.raster_tile_write_en2 +
                renderer.backend_lane1.raster_tile_write_en3 +
                renderer.backend_lane2.raster_tile_write_en0 +
                renderer.backend_lane2.raster_tile_write_en1 +
                renderer.backend_lane2.raster_tile_write_en2 +
                renderer.backend_lane2.raster_tile_write_en3 +
                renderer.backend_lane3.raster_tile_write_en0 +
                renderer.backend_lane3.raster_tile_write_en1 +
                renderer.backend_lane3.raster_tile_write_en2 +
                renderer.backend_lane3.raster_tile_write_en3;
            if (renderer.backend_lane0.state == 4'd6) begin
                setup_apply_increment = setup_apply_increment + 1;
                setup_intersection_increment = setup_intersection_increment +
                    renderer.backend_lane0.setup_intersects_tile_q;
            end
            if (renderer.backend_lane1.state == 4'd6) begin
                setup_apply_increment = setup_apply_increment + 1;
                setup_intersection_increment = setup_intersection_increment +
                    renderer.backend_lane1.setup_intersects_tile_q;
            end
            if (renderer.backend_lane2.state == 4'd6) begin
                setup_apply_increment = setup_apply_increment + 1;
                setup_intersection_increment = setup_intersection_increment +
                    renderer.backend_lane2.setup_intersects_tile_q;
            end
            if (renderer.backend_lane3.state == 4'd6) begin
                setup_apply_increment = setup_apply_increment + 1;
                setup_intersection_increment = setup_intersection_increment +
                    renderer.backend_lane3.setup_intersects_tile_q;
            end
            raster_start_increment = raster_start_increment +
                renderer.backend_lane0.raster_lane_start +
                renderer.backend_lane1.raster_lane_start +
                renderer.backend_lane2.raster_lane_start +
                renderer.backend_lane3.raster_lane_start;
            if (!frontend_start) begin
                raster_edge_samples <= raster_edge_samples +
                    edge_sample_increment;
                raster_edge_passes <= raster_edge_passes +
                    edge_pass_increment;
                raster_inv_w_passes <= raster_inv_w_passes +
                    inv_w_pass_increment;
                raster_depth_passes <= raster_depth_passes +
                    depth_pass_increment;
                raster_fragment_outputs <= raster_fragment_outputs +
                    fragment_output_increment;
                raster_tile_writes <= raster_tile_writes +
                    tile_write_increment;
                backend_setup_applies <= backend_setup_applies +
                    setup_apply_increment;
                backend_setup_intersections <= backend_setup_intersections +
                    setup_intersection_increment;
                backend_raster_starts <= backend_raster_starts +
                    raster_start_increment;
            end
        end
    end

    task scan_framebuffer;
        begin
            changed_pixels = 0;
            min_x = ACTIVE_WIDTH;
            max_x = -1;
            min_y = ACTIVE_HEIGHT;
            max_y = -1;
            framebuffer_hash = 64'hcbf2_9ce4_8422_2325;
            for (i = 0; i < FRAMEBUFFER_WORDS; i = i + 1) begin
                for (pixel = 0; pixel < 4; pixel = pixel + 1) begin
                    framebuffer_hash =
                        {framebuffer_hash[62:0], framebuffer_hash[63]} ^
                        memory[framebuffer_word_base + i][pixel*32 +: 32];
                    if (memory[framebuffer_word_base + i]
                              [pixel*32 +: 32] != CLEAR_COLOR) begin
                        changed_pixels = changed_pixels + 1;
                        if (((i * 4 + pixel) % ACTIVE_WIDTH) < min_x)
                            min_x = (i * 4 + pixel) % ACTIVE_WIDTH;
                        if (((i * 4 + pixel) % ACTIVE_WIDTH) > max_x)
                            max_x = (i * 4 + pixel) % ACTIVE_WIDTH;
                        if (((i * 4 + pixel) / ACTIVE_WIDTH) < min_y)
                            min_y = (i * 4 + pixel) / ACTIVE_WIDTH;
                        if (((i * 4 + pixel) / ACTIVE_WIDTH) > max_y)
                            max_y = (i * 4 + pixel) / ACTIVE_WIDTH;
                    end
                end
            end
        end
    endtask

    task load_frame_inputs;
        input integer frame_index;
        integer sequence_base;
        begin
            sequence_base = frame_index * SEQUENCE_FRAME_SLOT_WORDS;
            for (copy_word = 0; copy_word < SOURCE_VERTEX_WORDS;
                 copy_word = copy_word + 1) begin
                memory[(SOURCE_VERTEX_BASE >> 4) + copy_word] =
                    sequence_memory[sequence_base + copy_word];
            end
            for (copy_word = 0; copy_word < SOURCE_DRAW_WORDS;
                 copy_word = copy_word + 1) begin
                memory[(SOURCE_DRAW_BASE >> 4) + copy_word] =
                    sequence_memory[
                        sequence_base + SEQUENCE_DRAW_OFFSET_WORDS +
                        copy_word];
            end
        end
    endtask

    task report_pipeline_state;
        input integer frame_index;
        begin
            $display("STATE frame=%0d renderer=%0d busy=%0d done=%0d error=%0d tri=%0d meta=%0d tile=%0d iter=%0d queue=%0d remaining=%0d",
                     frame_index, renderer.state, renderer_busy,
                     renderer_done, renderer_error,
                     renderer.active_triangle_count_q, renderer.meta_index,
                     renderer.tile_index, renderer.iter_tile_index,
                     renderer.nonempty_queue_count,
                     renderer.backend_dispatch_remaining);
            $display("STATE AXI frontend_active=%0d frontend_rvalid=%0d renderer_arvalid=%0d renderer_read_active=%0d renderer_rvalid=%0d renderer_write_active=%0d renderer_bvalid=%0d list_active=%b requests=%b%b%b write_grant=%0d fb_clear=%0d fifo=%0d pending=%0d",
                     frontend_read_active, frontend_rvalid,
                     renderer.m_axi_arvalid, renderer_read_active,
                     renderer_rvalid, renderer_write_active,
                     renderer_bvalid, renderer.backend_list_read_active,
                     renderer.backend_list_request_valid,
                     renderer.backend_setup_request_valid,
                     renderer.backend_l2_request_valid,
                     renderer.backend_write_grant_valid,
                     renderer.fb_clear_busy, fifo_valid,
                     frontend_done_pending);
            $display("STATE lanes backend={%0d,%0d,%0d,%0d} busy=%b reserved=%b raster={%h,%h,%h,%h} raster_busy=%b",
                     renderer.backend_lane0.state,
                     renderer.backend_lane1.state,
                     renderer.backend_lane2.state,
                     renderer.backend_lane3.state,
                     {renderer.lane3_busy, renderer.lane2_busy,
                      renderer.lane1_busy, renderer.lane0_busy},
                     {renderer.backend_lane3_reserved,
                      renderer.backend_lane2_reserved,
                      renderer.backend_lane1_reserved,
                      renderer.backend_lane0_reserved},
                     renderer.backend_lane0.raster_lane.state,
                     renderer.backend_lane1.raster_lane.state,
                     renderer.backend_lane2.raster_lane.state,
                     renderer.backend_lane3.raster_lane.state,
                     {renderer.backend_lane3.raster_lane_busy,
                      renderer.backend_lane2.raster_lane_busy,
                     renderer.backend_lane1.raster_lane_busy,
                     renderer.backend_lane0.raster_lane_busy});
            $display("STATE setup lane_req=%b grant=%b rsp=%b lane1_req_q=%0d lane1_tri=%0d lane1_fill=%0d lane1_rsp_q=%0d cache_busy=%0d mem_req=%0d mem_id=%0d bank_req=%b",
                     renderer.lane_setup_req, renderer.lane_setup_grant,
                     renderer.lane_setup_rvalid,
                     renderer.backend_lane1.setup_req_q,
                     renderer.backend_lane1.setup_req_triangle_q,
                     renderer.backend_lane1.setup_fill_beat,
                     renderer.backend_lane1.setup_rvalid_q,
                     renderer.setup_cache_busy,
                     renderer.shared_setup_cache.mem_read_req,
                     renderer.shared_setup_cache.mem_read_id,
                     {renderer.shared_setup_cache.bank3_request_valid,
                      renderer.shared_setup_cache.bank2_request_valid,
                      renderer.shared_setup_cache.bank1_request_valid,
                      renderer.shared_setup_cache.bank0_request_valid});
            $display("STATE setup lane1 ledger request_cycles=%0d grants=%0d bank_pushes=%0d response_beats=%0d response_last=%0d last_grant_tri=%0d last_push_tri=%0d",
                     lane1_setup_request_cycles, lane1_setup_grants,
                     lane1_setup_bank_pushes, lane1_setup_response_beats,
                     lane1_setup_response_last, lane1_last_grant_triangle,
                     lane1_last_push_triangle);
            $display("STATE setup bank0 lookup=%0d queue=%0d mshr={v%0d i%0d c%0d w%b} rsp={a%0d p%0d v%0d lane%0d beat%0d} bank1 lookup=%0d queue=%0d mshr={v%0d i%0d c%0d w%b} rsp={a%0d p%0d v%0d lane%0d beat%0d}",
                     renderer.shared_setup_cache.bank0.lookup_state,
                     renderer.shared_setup_cache.bank0.queue_count,
                     renderer.shared_setup_cache.bank0.mshr_valid,
                     renderer.shared_setup_cache.bank0.mshr_issued,
                     renderer.shared_setup_cache.bank0.mshr_complete,
                     renderer.shared_setup_cache.bank0.mshr_waiters,
                     renderer.shared_setup_cache.bank0.response_active,
                     renderer.shared_setup_cache.bank0.response_prime,
                     renderer.shared_setup_cache.bank0.response_data_valid,
                     renderer.shared_setup_cache.bank0.response_lane,
                     renderer.shared_setup_cache.bank0.response_beat,
                     renderer.shared_setup_cache.bank1.lookup_state,
                     renderer.shared_setup_cache.bank1.queue_count,
                     renderer.shared_setup_cache.bank1.mshr_valid,
                     renderer.shared_setup_cache.bank1.mshr_issued,
                     renderer.shared_setup_cache.bank1.mshr_complete,
                     renderer.shared_setup_cache.bank1.mshr_waiters,
                     renderer.shared_setup_cache.bank1.response_active,
                     renderer.shared_setup_cache.bank1.response_prime,
                     renderer.shared_setup_cache.bank1.response_data_valid,
                     renderer.shared_setup_cache.bank1.response_lane,
                     renderer.shared_setup_cache.bank1.response_beat);
            $display("STATE setup bank2 lookup=%0d queue=%0d mshr={v%0d i%0d c%0d w%b} rsp={a%0d p%0d v%0d lane%0d beat%0d} bank3 lookup=%0d queue=%0d mshr={v%0d i%0d c%0d w%b} rsp={a%0d p%0d v%0d lane%0d beat%0d}",
                     renderer.shared_setup_cache.bank2.lookup_state,
                     renderer.shared_setup_cache.bank2.queue_count,
                     renderer.shared_setup_cache.bank2.mshr_valid,
                     renderer.shared_setup_cache.bank2.mshr_issued,
                     renderer.shared_setup_cache.bank2.mshr_complete,
                     renderer.shared_setup_cache.bank2.mshr_waiters,
                     renderer.shared_setup_cache.bank2.response_active,
                     renderer.shared_setup_cache.bank2.response_prime,
                     renderer.shared_setup_cache.bank2.response_data_valid,
                     renderer.shared_setup_cache.bank2.response_lane,
                     renderer.shared_setup_cache.bank2.response_beat,
                     renderer.shared_setup_cache.bank3.lookup_state,
                     renderer.shared_setup_cache.bank3.queue_count,
                     renderer.shared_setup_cache.bank3.mshr_valid,
                     renderer.shared_setup_cache.bank3.mshr_issued,
                     renderer.shared_setup_cache.bank3.mshr_complete,
                     renderer.shared_setup_cache.bank3.mshr_waiters,
                     renderer.shared_setup_cache.bank3.response_active,
                     renderer.shared_setup_cache.bank3.response_prime,
                     renderer.shared_setup_cache.bank3.response_data_valid,
                     renderer.shared_setup_cache.bank3.response_lane,
                     renderer.shared_setup_cache.bank3.response_beat);
        end
    endtask

    task check_pipeline_quiescent;
        input integer frame_index;
        begin
            while (renderer_done)
                @(negedge clk);
            repeat (2) @(negedge clk);
            if (renderer_busy || renderer.state != 7'd0 ||
                frontend_read_active || frontend_rvalid ||
                renderer_read_active || renderer_rvalid ||
                renderer_write_active || renderer_bvalid ||
                fifo_valid ||
                renderer.m_axi_arvalid ||
                renderer.backend_list_read_active != 4'b0000 ||
                renderer.backend_list_request_valid ||
                renderer.backend_setup_request_valid ||
                renderer.backend_l2_request_valid ||
                renderer.backend_write_grant_valid ||
                renderer.fb_clear_busy || renderer.setup_cache_busy ||
                renderer.texture_l2_busy ||
                renderer.lane0_busy || renderer.lane1_busy ||
                renderer.lane2_busy || renderer.lane3_busy ||
                renderer.backend_lane0_reserved ||
                renderer.backend_lane1_reserved ||
                renderer.backend_lane2_reserved ||
                renderer.backend_lane3_reserved ||
                renderer.backend_lane0.raster_lane_busy ||
                renderer.backend_lane1.raster_lane_busy ||
                renderer.backend_lane2.raster_lane_busy ||
                renderer.backend_lane3.raster_lane_busy) begin
                $display("FAIL cube pipeline did not quiesce after frame=%0d",
                         frame_index);
                report_pipeline_state(frame_index);
                $finish;
            end
        end
    endtask

    task run_frame;
        input integer frame_index;
        integer frame_cycles;
        begin
            while (renderer_done)
                @(negedge clk);
            load_frame_inputs(frame_index);
            if (frame_index[0]) begin
                renderer_target_base = TARGET1_BASE;
                framebuffer_word_base = TARGET1_MEMORY_BASE;
            end else begin
                renderer_target_base = TARGET0_BASE;
                framebuffer_word_base = TARGET0_MEMORY_BASE;
            end

            @(negedge clk);
            frontend_start = 1'b1;
            @(negedge clk);
            frontend_start = 1'b0;
            if (frontend_done_pending || frontend_done) begin
                $display("FAIL cube pipeline frontend terminal state survived frame=%0d restart pending=%0d done=%0d",
                         frame_index, frontend_done_pending, frontend_done);
                report_pipeline_state(frame_index);
                $finish;
            end
            renderer_start = 1'b1;
            @(negedge clk);
            renderer_start = 1'b0;

            frame_cycles = 0;
            while (!renderer_done && frame_cycles < FRAME_TIMEOUT_CYCLES) begin
                @(negedge clk);
                frame_cycles = frame_cycles + 1;
            end
            #1;
            if (!renderer_done) begin
                $display("FAIL cube pipeline frame=%0d timed out after %0d cycles",
                         frame_index, frame_cycles);
                report_pipeline_state(frame_index);
                $finish;
            end
            scan_framebuffer;
            if (!renderer_done || renderer_error || frontend_error ||
                frontend_vertex_count != 32'd36 ||
                frontend_triangle_count != EXPECTED_TRIANGLES ||
                stream_tokens != EXPECTED_TOKENS ||
                stream_triangles != EXPECTED_TRIANGLES ||
                renderer.active_triangle_count_q != EXPECTED_TRIANGLES ||
                debug_tile_list_write_count == 0 ||
                debug_nonempty_tile_count == 0 ||
                debug_tiles_processed == 0 || debug_nonempty_tiles == 0 ||
                changed_pixels == 0) begin
                $display("FAIL cube pipeline frame=%0d done=%0d renderer_error=%0d frontend_error=%0d frontend_vertices=%0d frontend_triangles=%0d stream_tokens=%0d stream_triangles=%0d active_triangles=%0d tile_writes=%0d nonempty=%0d processed=%0d backend_nonempty=%0d changed=%0d bbox=(%0d,%0d)-(%0d,%0d) state=%0d code=%0d resp=%h error_triangles=%0d cycles=%0d",
                         frame_index, renderer_done, renderer_error,
                         frontend_error, frontend_vertex_count,
                         frontend_triangle_count, stream_tokens,
                         stream_triangles, renderer.active_triangle_count_q,
                         debug_tile_list_write_count,
                         debug_nonempty_tile_count, debug_tiles_processed,
                         debug_nonempty_tiles, changed_pixels,
                         min_x, min_y, max_x, max_y, debug_error_state,
                         debug_error_code, debug_error_axi_resp,
                         debug_error_triangle_count, frame_cycles);
                $display("RASTER edge_samples=%0d edge_pass=%0d inv_w_pass=%0d depth_pass=%0d fragment_out=%0d tile_write=%0d",
                         raster_edge_samples, raster_edge_passes,
                         raster_inv_w_passes, raster_depth_passes,
                         raster_fragment_outputs, raster_tile_writes);
                $display("BACKEND setup_apply=%0d intersects=%0d raster_start=%0d",
                         backend_setup_applies,
                         backend_setup_intersections,
                         backend_raster_starts);
                $finish;
            end
            if (previous_framebuffer_hash_valid &&
                framebuffer_hash == previous_framebuffer_hash) begin
                $display("FAIL consecutive cube frames produced identical framebuffer hash=%h",
                         framebuffer_hash);
                $finish;
            end
            previous_framebuffer_hash = framebuffer_hash;
            previous_framebuffer_hash_valid = 1'b1;
            $display("PASS cube pipeline frame=%0d triangles=%0d tile_writes=%0d nonempty=%0d changed=%0d bbox=(%0d,%0d)-(%0d,%0d) hash=%h cycles=%0d",
                     frame_index, renderer.active_triangle_count_q,
                     debug_tile_list_write_count, debug_nonempty_tile_count,
                     changed_pixels, min_x, min_y, max_x, max_y,
                     framebuffer_hash, frame_cycles);
            check_pipeline_quiescent(frame_index);
        end
    endtask

    initial begin
        for (i = 0; i < MEMORY_WORDS; i = i + 1)
            memory[i] = 128'd0;
        $readmemh("cube_sequence_memory.mem", sequence_memory);
        repeat (8) @(negedge clk);
        resetn = 1'b1;
        repeat (4) @(negedge clk);
        for (frame = 0; frame < FRAME_COUNT; frame = frame + 1)
            run_frame(frame);
        $display("PASS exact UMD cube reaches Fury tile renderer for %0d consecutive frames with persistent DDR scratch and alternating framebuffers",
                 FRAME_COUNT);
        $finish;
    end
endmodule
