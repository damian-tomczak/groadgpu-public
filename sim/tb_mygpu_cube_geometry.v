`timescale 1ns / 1ps

module tb_mygpu_cube_geometry;
    localparam [63:0] SOURCE_VERTEX_BASE = 64'h1000;
    localparam [63:0] SOURCE_DRAW_BASE = 64'h4000;
    localparam integer EXPECTED_TRIANGLES = 12;
    localparam integer EXPECTED_TOKENS = EXPECTED_TRIANGLES * 4;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    reg frame_active = 1'b0;
    wire busy;
    wire frontend_done;
    wire frontend_error;
    wire [31:0] output_vertex_count;
    wire [31:0] output_triangle_count;
    wire raw_stream_valid;
    wire raw_stream_ready;
    wire [1:0] raw_stream_kind;
    wire [255:0] raw_stream_data;

    wire [63:0] m_axi_araddr;
    wire [7:0] m_axi_arlen;
    wire m_axi_arvalid;
    wire m_axi_arready;
    reg [127:0] m_axi_rdata = 128'd0;
    reg [3:0] m_axi_rid = 4'hf;
    reg [1:0] m_axi_rresp = 2'b00;
    reg m_axi_rlast = 1'b0;
    reg m_axi_rvalid = 1'b0;
    wire m_axi_rready;

    reg [127:0] memory [0:2047];
    reg [255:0] expected_tokens [0:EXPECTED_TOKENS-1];
    reg read_active = 1'b0;
    reg [63:0] read_base = 64'd0;
    reg [7:0] read_len = 8'd0;
    reg [7:0] read_beat = 8'd0;
    reg [15:0] lfsr = 16'h1ace;
    integer cycle_count = 0;
    integer observed_tokens = 0;
    integer observed_triangles = 0;
    integer observed_draw_reads = 0;
    integer observed_vertex_reads = 0;
    integer min_x = 32767;
    integer max_x = -32768;
    integer min_y = 32767;
    integer max_y = -32768;
    integer expected_min_x;
    integer expected_max_x;
    integer expected_min_y;
    integer expected_max_y;
    integer i;

    wire [257:0] fifo_input = {raw_stream_kind, raw_stream_data};
    wire [257:0] fifo_output;
    wire fifo_valid;
    wire fifo_ready;
    wire sink_ready = frame_active && lfsr[3:1] != 3'b000;
    reg done_pending = 1'b0;
    wire integrated_done = done_pending && !fifo_valid;

    reg raw_stalled = 1'b0;
    reg [257:0] raw_stalled_data = 258'd0;
    reg sink_stalled = 1'b0;
    reg [257:0] sink_stalled_data = 258'd0;

    wire [1:0] fifo_kind = fifo_output[257:256];
    wire [255:0] fifo_data = fifo_output[255:0];

    wire [31:0] unused_debug_clip_coord_saturations;
    wire [31:0] unused_debug_uv_saturations;
    wire [31:0] unused_debug_clip_distance_overflows;
    wire [31:0] unused_debug_clip_attribute_overflows;
    wire [31:0] unused_debug_clip_intersections;
    wire [31:0] debug_clipped_primitives;
    wire [31:0] debug_total_cycles;
    wire [31:0] unused_debug_vertex_read_cycles;
    wire [31:0] unused_debug_transform_cycles;
    wire [31:0] unused_debug_vertex_write_cycles;
    wire [31:0] unused_debug_primitive_read_cycles;
    wire [31:0] unused_debug_clip_cycles;
    wire [31:0] unused_debug_primitive_write_cycles;
    wire [31:0] unused_debug_axi_read_wait_cycles;
    wire [31:0] unused_debug_axi_write_wait_cycles;
    wire [31:0] debug_vertex_cache_hits;
    wire [31:0] debug_vertex_cache_misses;
    wire [31:0] debug_axi_read_bursts;
    wire [31:0] unused_debug_axi_write_bursts;
    wire unused_vertex_phase_active;
    wire unused_primitive_phase_active;

    always #1.25 clk = ~clk;

    assign m_axi_arready = !read_active && lfsr[0];

    mygpu_geometry_frontend dut (
        .clk(clk),
        .resetn(resetn),
        .start(start),
        .source_vertex_base(SOURCE_VERTEX_BASE),
        .source_vertex_count(32'd36),
        .source_draw_base(SOURCE_DRAW_BASE),
        .source_draw_count(32'd1),
        .expected_triangle_count(EXPECTED_TRIANGLES),
        .busy(busy),
        .done(frontend_done),
        .error(frontend_error),
        .output_vertex_count(output_vertex_count),
        .output_triangle_count(output_triangle_count),
        .debug_clip_coord_saturations(unused_debug_clip_coord_saturations),
        .debug_uv_saturations(unused_debug_uv_saturations),
        .debug_clip_distance_overflows(
            unused_debug_clip_distance_overflows),
        .debug_clip_attribute_overflows(
            unused_debug_clip_attribute_overflows),
        .debug_clip_intersections(unused_debug_clip_intersections),
        .debug_clipped_primitives(debug_clipped_primitives),
        .debug_total_cycles(debug_total_cycles),
        .debug_vertex_read_cycles(unused_debug_vertex_read_cycles),
        .debug_transform_cycles(unused_debug_transform_cycles),
        .debug_vertex_write_cycles(unused_debug_vertex_write_cycles),
        .debug_primitive_read_cycles(unused_debug_primitive_read_cycles),
        .debug_clip_cycles(unused_debug_clip_cycles),
        .debug_primitive_write_cycles(unused_debug_primitive_write_cycles),
        .debug_axi_read_wait_cycles(unused_debug_axi_read_wait_cycles),
        .debug_axi_write_wait_cycles(unused_debug_axi_write_wait_cycles),
        .debug_vertex_cache_hits(debug_vertex_cache_hits),
        .debug_vertex_cache_misses(debug_vertex_cache_misses),
        .debug_axi_read_bursts(debug_axi_read_bursts),
        .debug_axi_write_bursts(unused_debug_axi_write_bursts),
        .vertex_phase_active(unused_vertex_phase_active),
        .primitive_phase_active(unused_primitive_phase_active),
        .stream_valid(raw_stream_valid),
        .stream_ready(raw_stream_ready),
        .stream_kind(raw_stream_kind),
        .stream_data(raw_stream_data),
        .m_axi_arid(),
        .m_axi_araddr(m_axi_araddr),
        .m_axi_arlen(m_axi_arlen),
        .m_axi_arsize(),
        .m_axi_arburst(),
        .m_axi_arlock(),
        .m_axi_arcache(),
        .m_axi_arprot(),
        .m_axi_arqos(),
        .m_axi_arvalid(m_axi_arvalid),
        .m_axi_arready(m_axi_arready),
        .m_axi_rid(m_axi_rid),
        .m_axi_rdata(m_axi_rdata),
        .m_axi_rresp(m_axi_rresp),
        .m_axi_rlast(m_axi_rlast),
        .m_axi_rvalid(m_axi_rvalid),
        .m_axi_rready(m_axi_rready)
    );

    mygpu_elastic_fifo2 #(
        .WIDTH(258),
        .PAYLOAD_CONTROL_REPLICAS(4)
    ) stream_fifo (
        .clk(clk),
        .resetn(resetn && !start),
        .s_data(fifo_input),
        .s_valid(raw_stream_valid),
        .s_ready(raw_stream_ready),
        .s_ready_replica(),
        .m_data(fifo_output),
        .m_valid(fifo_valid),
        .m_ready(sink_ready)
    );

    function integer abs_difference;
        input signed [31:0] lhs;
        input signed [31:0] rhs;
        reg signed [32:0] difference;
        begin
            difference = lhs - rhs;
            abs_difference = difference < 0 ? -difference : difference;
        end
    endfunction

    task fail_token;
        input [255:0] expected;
        begin
            $display("FAIL cube token=%0d kind=%0d expected=%h actual=%h",
                     observed_tokens, fifo_kind, expected, fifo_data);
            $finish;
        end
    endtask

    task check_token;
        reg [255:0] expected;
        reg [1:0] expected_kind;
        reg signed [15:0] actual_x;
        reg signed [15:0] actual_y;
        reg signed [15:0] expected_x;
        reg signed [15:0] expected_y;
        begin
            expected = expected_tokens[observed_tokens];
            expected_kind = observed_tokens[1:0];
            if (fifo_kind != expected_kind)
                fail_token(expected);
            if (expected_kind == 2'd0) begin
                if (fifo_data[99:0] !== expected[99:0])
                    fail_token(expected);
                observed_triangles = observed_triangles + 1;
            end else begin
                actual_x = fifo_data[15:0];
                actual_y = fifo_data[31:16];
                expected_x = expected[15:0];
                expected_y = expected[31:16];
                if (abs_difference(actual_x, expected_x) > 2 ||
                    abs_difference(actual_y, expected_y) > 2 ||
                    abs_difference($signed(fifo_data[63:32]),
                                   $signed(expected[63:32])) > 512 ||
                    abs_difference($signed(fifo_data[95:64]),
                                   $signed(expected[95:64])) > 8 ||
                    abs_difference($signed(fifo_data[127:96]),
                                   $signed(expected[127:96])) > 8 ||
                    abs_difference($signed(fifo_data[159:128]),
                                   $signed(expected[159:128])) > 8 ||
                    fifo_data[191:160] !== expected[191:160])
                    fail_token(expected);
                if (actual_x < min_x) min_x = actual_x;
                if (actual_x > max_x) max_x = actual_x;
                if (actual_y < min_y) min_y = actual_y;
                if (actual_y > max_y) max_y = actual_y;
            end
        end
    endtask

    task calculate_expected_bounds;
        integer token;
        reg signed [15:0] x;
        reg signed [15:0] y;
        begin
            expected_min_x = 32767;
            expected_max_x = -32768;
            expected_min_y = 32767;
            expected_max_y = -32768;
            for (token = 0; token < EXPECTED_TOKENS; token = token + 1) begin
                if (token[1:0] != 2'd0) begin
                    x = expected_tokens[token][15:0];
                    y = expected_tokens[token][31:16];
                    if (x < expected_min_x) expected_min_x = x;
                    if (x > expected_max_x) expected_max_x = x;
                    if (y < expected_min_y) expected_min_y = y;
                    if (y > expected_max_y) expected_max_y = y;
                end
            end
        end
    endtask

    task load_frame;
        input integer frame_index;
        begin
            for (i = 0; i < 2048; i = i + 1)
                memory[i] = 128'd0;
            if (frame_index == 0) begin
                $readmemh("cube_frame0_memory.mem", memory);
                $readmemh("cube_frame0_expected.mem", expected_tokens);
            end else begin
                $readmemh("cube_frame1_memory.mem", memory);
                $readmemh("cube_frame1_expected.mem", expected_tokens);
            end
            calculate_expected_bounds;
        end
    endtask

    task run_frame;
        input integer frame_index;
        integer frame_cycles;
        begin
            @(negedge clk);
            frame_active = 1'b0;
            observed_tokens = 0;
            observed_triangles = 0;
            observed_draw_reads = 0;
            observed_vertex_reads = 0;
            min_x = 32767;
            max_x = -32768;
            min_y = 32767;
            max_y = -32768;
            load_frame(frame_index);
            start = 1'b1;
            @(negedge clk);
            start = 1'b0;
            frame_active = 1'b1;
            frame_cycles = 0;
            while (!integrated_done && frame_cycles < 100000) begin
                @(negedge clk);
                frame_cycles = frame_cycles + 1;
            end
            #1;
            if (!integrated_done || frontend_error ||
                output_vertex_count != 32'd36 ||
                output_triangle_count != EXPECTED_TRIANGLES ||
                observed_tokens != EXPECTED_TOKENS ||
                observed_triangles != EXPECTED_TRIANGLES ||
                observed_draw_reads != 1 || observed_vertex_reads != 36 ||
                debug_clipped_primitives != 0 ||
                abs_difference(min_x, expected_min_x) > 2 ||
                abs_difference(max_x, expected_max_x) > 2 ||
                abs_difference(min_y, expected_min_y) > 2 ||
                abs_difference(max_y, expected_max_y) > 2) begin
                $display("FAIL cube frame=%0d done=%0d error=%0d vertices=%0d triangles=%0d tokens=%0d stream_triangles=%0d draw_reads=%0d vertex_reads=%0d clipped=%0d bbox=(%0d,%0d)-(%0d,%0d) expected=(%0d,%0d)-(%0d,%0d) cycles=%0d",
                         frame_index, integrated_done, frontend_error,
                         output_vertex_count, output_triangle_count,
                         observed_tokens, observed_triangles,
                         observed_draw_reads, observed_vertex_reads,
                         debug_clipped_primitives, min_x, min_y, max_x, max_y,
                         expected_min_x, expected_min_y,
                         expected_max_x, expected_max_y, frame_cycles);
                $finish;
            end
            $display("PASS cube frame=%0d triangles=%0d tokens=%0d bbox=(%0d,%0d)-(%0d,%0d) cycles=%0d cache=%0d/%0d bursts=%0d",
                     frame_index, observed_triangles, observed_tokens,
                     min_x, min_y, max_x, max_y, frame_cycles,
                     debug_vertex_cache_hits, debug_vertex_cache_misses,
                     debug_axi_read_bursts);
            frame_active = 1'b0;
            repeat (4) @(negedge clk);
        end
    endtask

    always @(posedge clk) begin
        if (!resetn) begin
            lfsr <= 16'h1ace;
            cycle_count <= 0;
            read_active <= 1'b0;
            read_base <= 64'd0;
            read_len <= 8'd0;
            read_beat <= 8'd0;
            m_axi_rdata <= 128'd0;
            m_axi_rid <= 4'hf;
            m_axi_rresp <= 2'b00;
            m_axi_rlast <= 1'b0;
            m_axi_rvalid <= 1'b0;
            done_pending <= 1'b0;
            raw_stalled <= 1'b0;
            sink_stalled <= 1'b0;
        end else begin
            lfsr <= {lfsr[14:0],
                     lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
            cycle_count <= cycle_count + 1;
            if (cycle_count > 250000) begin
                $display("FAIL cube geometry global timeout");
                $finish;
            end

            if (m_axi_arvalid && m_axi_arready) begin
                read_active <= 1'b1;
                read_base <= m_axi_araddr;
                read_len <= m_axi_arlen;
                read_beat <= 8'd0;
                m_axi_rvalid <= 1'b0;
                if (m_axi_araddr >= SOURCE_VERTEX_BASE &&
                    m_axi_araddr < SOURCE_DRAW_BASE) begin
                    observed_vertex_reads <= observed_vertex_reads + 1;
                    if (m_axi_arlen != 8'd1) begin
                        $display("FAIL cube vertex ARLEN=%0d", m_axi_arlen);
                        $finish;
                    end
                end else if (m_axi_araddr >= SOURCE_DRAW_BASE &&
                             m_axi_araddr < SOURCE_DRAW_BASE + 64'd112) begin
                    observed_draw_reads <= observed_draw_reads + 1;
                    if (m_axi_arlen != 8'd6) begin
                        $display("FAIL cube draw ARLEN=%0d", m_axi_arlen);
                        $finish;
                    end
                end else begin
                    $display("FAIL cube unexpected AXI read address=%h",
                             m_axi_araddr);
                    $finish;
                end
            end

            if (read_active && !m_axi_rvalid && lfsr[5]) begin
                m_axi_rdata <= memory[read_base[14:4] + read_beat];
                m_axi_rlast <= read_beat == read_len;
                m_axi_rvalid <= 1'b1;
            end else if (m_axi_rvalid && m_axi_rready) begin
                m_axi_rvalid <= 1'b0;
                if (read_beat == read_len) begin
                    read_active <= 1'b0;
                end else begin
                    read_beat <= read_beat + 1'b1;
                end
            end

            if (start)
                done_pending <= 1'b0;
            else if (frontend_done)
                done_pending <= 1'b1;
            else if (done_pending && !fifo_valid)
                done_pending <= 1'b0;

            if (raw_stream_valid && !raw_stream_ready) begin
                if (raw_stalled && raw_stalled_data !== fifo_input) begin
                    $display("FAIL raw cube stream changed under backpressure");
                    $finish;
                end
                raw_stalled <= 1'b1;
                raw_stalled_data <= fifo_input;
            end else begin
                raw_stalled <= 1'b0;
            end

            if (fifo_valid && !sink_ready) begin
                if (sink_stalled && sink_stalled_data !== fifo_output) begin
                    $display("FAIL buffered cube stream changed under backpressure");
                    $finish;
                end
                sink_stalled <= 1'b1;
                sink_stalled_data <= fifo_output;
            end else if (fifo_valid && sink_ready) begin
                sink_stalled <= 1'b0;
                if (observed_tokens >= EXPECTED_TOKENS) begin
                    $display("FAIL cube emitted too many tokens");
                    $finish;
                end
                check_token;
                observed_tokens <= observed_tokens + 1;
            end else begin
                sink_stalled <= 1'b0;
            end
        end
    end

    initial begin
        repeat (8) @(negedge clk);
        resetn = 1'b1;
        repeat (4) @(negedge clk);
        run_frame(0);
        run_frame(1);
        $display("PASS exact UMD cube geometry survives AXI/stream backpressure and consecutive launches");
        $finish;
    end
endmodule
