`timescale 1ns / 1ps

module tb_mygpu_geometry_frontend;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    reg signed [31:0] x;
    reg signed [31:0] y;
    reg signed [31:0] z;
    reg signed [31:0] u;
    reg signed [31:0] v;
    reg [511:0] mvp;
    reg signed [31:0] viewport_x;
    reg signed [31:0] viewport_y;
    reg signed [31:0] viewport_width;
    reg signed [31:0] viewport_height;
    reg signed [31:0] depth_range_near;
    reg signed [31:0] depth_range_far;
    wire busy;
    wire done;
    wire error;
    wire signed [15:0] screen_x;
    wire signed [15:0] screen_y;
    wire signed [31:0] screen_z;
    wire [5:0] clip_outcode;
    wire signed [31:0] clip_x_out;
    wire signed [31:0] clip_y_out;
    wire signed [31:0] clip_z_out;
    wire signed [31:0] clip_w_out;
    wire signed [31:0] inv_w;
    wire signed [31:0] u_over_w;
    wire signed [31:0] v_over_w;
    wire clip_coord_saturation_event;
    wire uv_saturation_event;
    reg clip_coord_saturation_seen = 1'b0;
    reg uv_saturation_seen = 1'b0;

    reg [31:0] topology;
    reg [31:0] first_vertex;
    reg [31:0] vertex_count;
    reg [31:0] triangle_index;
    wire [31:0] triangle_count;
    wire triangle_valid;
    wire [31:0] i0;
    wire [31:0] i1;
    wire [31:0] i2;

    always #4 clk = ~clk;

    always @(posedge clk) begin
        if (!resetn || start) begin
            clip_coord_saturation_seen <= 1'b0;
            uv_saturation_seen <= 1'b0;
        end else begin
            if (clip_coord_saturation_event)
                clip_coord_saturation_seen <= 1'b1;
            if (uv_saturation_event)
                uv_saturation_seen <= 1'b1;
        end
    end

    mygpu_vertex_transform transform (
        .clk(clk),
        .resetn(resetn),
        .start(start),
        .x_q16_16(x),
        .y_q16_16(y),
        .z_q16_16(z),
        .u_q17_15(u),
        .v_q17_15(v),
        .mvp_q16_16(mvp),
        .viewport_x(viewport_x),
        .viewport_y(viewport_y),
        .viewport_width(viewport_width),
        .viewport_height(viewport_height),
        .depth_range_near_q16_16(depth_range_near),
        .depth_range_far_q16_16(depth_range_far),
        .busy(busy),
        .done(done),
        .error(error),
        .screen_x(screen_x),
        .screen_y(screen_y),
        .screen_z(screen_z),
        .clip_outcode(clip_outcode),
        .clip_x_out(clip_x_out),
        .clip_y_out(clip_y_out),
        .clip_z_out(clip_z_out),
        .clip_w_out(clip_w_out),
        .inv_w(inv_w),
        .u_over_w(u_over_w),
        .v_over_w(v_over_w),
        .clip_coord_saturation_event(clip_coord_saturation_event),
        .uv_saturation_event(uv_saturation_event)
    );

    mygpu_primitive_assembler assembler (
        .topology(topology),
        .first_vertex(first_vertex),
        .vertex_count(vertex_count),
        .triangle_index(triangle_index),
        .triangle_count(triangle_count),
        .triangle_valid(triangle_valid),
        .i0(i0),
        .i1(i1),
        .i2(i2)
    );

    task run_transform;
        input signed [31:0] tx;
        input signed [31:0] ty;
        input signed [31:0] tz;
        input signed [31:0] tu;
        input signed [31:0] tv;
        input signed [15:0] expected_x;
        input signed [15:0] expected_y;
        input signed [31:0] expected_z;
        input [5:0] expected_outcode;
        input signed [31:0] expected_inv_w;
        input signed [31:0] expected_u_over_w;
        input signed [31:0] expected_v_over_w;
        integer cycles;
        begin
            @(posedge clk);
            x <= tx;
            y <= ty;
            z <= tz;
            u <= tu;
            v <= tv;
            start <= 1'b1;
            @(posedge clk);
            start <= 1'b0;
            cycles = 0;
            while (!done && cycles < 2000) begin
                @(posedge clk);
                cycles = cycles + 1;
            end
            if (!done || error || screen_x !== expected_x ||
                screen_y !== expected_y || screen_z !== expected_z ||
                clip_outcode !== expected_outcode ||
                inv_w !== expected_inv_w ||
                u_over_w !== expected_u_over_w ||
                v_over_w !== expected_v_over_w) begin
                $display("FAIL transform x=%0d y=%0d z=%0d uv=%0d,%0d -> (%0d,%0d,%0d) iw=%0d uv/w=%0d,%0d clip=%02x error=%0d cycles=%0d",
                         tx, ty, tz, tu, tv,
                         screen_x, screen_y, screen_z,
                         inv_w, u_over_w, v_over_w,
                         clip_outcode, error, cycles);
                $finish;
            end
        end
    endtask

    task expect_triangle;
        input [31:0] expected_count;
        input [31:0] expected_i0;
        input [31:0] expected_i1;
        input [31:0] expected_i2;
        begin
            #1;
            if (triangle_count !== expected_count || !triangle_valid ||
                i0 !== expected_i0 || i1 !== expected_i1 ||
                i2 !== expected_i2) begin
                $display("FAIL assembler count=%0d indices=%0d,%0d,%0d",
                         triangle_count, i0, i1, i2);
                $finish;
            end
        end
    endtask

    initial begin
        mvp = 512'd0;
        mvp[0 * 32 +: 32] = 32'sd65536;
        mvp[5 * 32 +: 32] = 32'sd65536;
        mvp[10 * 32 +: 32] = 32'sd65536;
        mvp[15 * 32 +: 32] = 32'sd65536;
        x = 0;
        y = 0;
        z = 0;
        u = 0;
        v = 0;
        viewport_x = 32'sd0;
        viewport_y = 32'sd0;
        viewport_width = 32'sd100;
        viewport_height = 32'sd100;
        depth_range_near = 32'sd0;
        depth_range_far = 32'sd65536;
        topology = 0;
        first_vertex = 0;
        vertex_count = 0;
        triangle_index = 0;

        repeat (5) @(posedge clk);
        resetn <= 1'b1;
        repeat (2) @(posedge clk);

        run_transform(32'sd0, 32'sd0, 32'sd0, 32'sd0, 32'sd0,
                      16'sd800, 16'sd800, 32'sd8388608, 6'h00,
                      32'sd65536, 32'sd0, 32'sd0);
        run_transform(32'sd65536, 32'sd0, 32'sd0,
                      32'sd49152, -32'sd8192,
                      16'sd1600, 16'sd800, 32'sd8388608, 6'h00,
                      32'sd65536, 32'sd49152, -32'sd8192);
        run_transform(32'sd131072, 32'sd0, 32'sd0,
                      -32'sd40960, 32'sd73728,
                      16'sd1600, 16'sd800, 32'sd8388608, 6'h02,
                      32'sd65536, -32'sd40960, 32'sd73728);
        if (clip_coord_saturation_seen || uv_saturation_seen) begin
            $display("FAIL normal transform reported saturation");
            $finish;
        end

        // Matrix and first polygon captured from the synchronized Quake
        // software/FPGA trace. Screen results are signed Q12.4, preserving
        // the subpixel positions consumed by edge and varying setup.
        mvp[0 * 32 +: 32] = -32'sd3613;
        mvp[1 * 32 +: 32] = -32'sd65396;
        mvp[2 * 32 +: 32] = -32'sd2284;
        mvp[3 * 32 +: 32] = -32'sd88459072;
        mvp[4 * 32 +: 32] = -32'sd5036;
        mvp[5 * 32 +: 32] = -32'sd3107;
        mvp[6 * 32 +: 32] = 32'sd96910;
        mvp[7 * 32 +: 32] = -32'sd15422966;
        mvp[8 * 32 +: 32] = 32'sd65433;
        mvp[9 * 32 +: 32] = -32'sd3730;
        mvp[10 * 32 +: 32] = 32'sd3281;
        mvp[11 * 32 +: 32] = 32'sd17750436;
        mvp[12 * 32 +: 32] = 32'sd65348;
        mvp[13 * 32 +: 32] = -32'sd3725;
        mvp[14 * 32 +: 32] = 32'sd3277;
        mvp[15 * 32 +: 32] = 32'sd18251286;
        viewport_x = 32'sd0;
        viewport_y = 32'sd48;
        viewport_width = 32'sd640;
        viewport_height = 32'sd432;
        run_transform(32'sd5242880, -32'sd101711872, 32'sd3145728,
                      32'sd40960, -32'sd24576,
                      16'sd7319, 16'sd4970, 32'sd16638592, 6'h00,
                      32'sd146, 32'sd91, -32'sd55);
        run_transform(32'sd5242880, -32'sd101711872, 32'sd12582912,
                      32'sd40960, -32'sd98304,
                      16'sd7228, 16'sd3345, 32'sd16640896, 6'h00,
                      32'sd144, 32'sd90, -32'sd216);
        run_transform(32'sd524288, -32'sd101711872, 32'sd12582912,
                      32'sd4096, -32'sd98304,
                      16'sd7675, 16'sd3131, 32'sd16613504, 6'h00,
                      32'sd171, 32'sd11, -32'sd256);
        run_transform(32'sd524288, -32'sd101711872, 32'sd3145728,
                      32'sd4096, -32'sd24576,
                      16'sd7792, 16'sd5062, 32'sd16610176, 6'h00,
                      32'sd174, 32'sd11, -32'sd65);
        if (clip_coord_saturation_seen || uv_saturation_seen) begin
            $display("FAIL Quake transform reported saturation");
            $finish;
        end

        mvp = 512'd0;
        mvp[0 * 32 +: 32] = 32'sd65536;
        mvp[5 * 32 +: 32] = 32'sd65536;
        mvp[10 * 32 +: 32] = 32'sd65536;
        mvp[15 * 32 +: 32] = 32'sd65536;
        viewport_y = 32'sd0;
        viewport_width = 32'sd100;
        viewport_height = 32'sd100;

        mvp[0 * 32 +: 32] = 32'sh7fff_ffff;
        x = 32'sh7fff_ffff;
        @(posedge clk);
        start <= 1'b1;
        @(posedge clk);
        start <= 1'b0;
        while (!done)
            @(posedge clk);
        @(posedge clk);
        if (!clip_coord_saturation_seen) begin
            $display("FAIL transform missed clip-coordinate saturation");
            $finish;
        end
        mvp[0 * 32 +: 32] = 32'sd65536;

        topology = 32'd0;
        first_vertex = 32'd10;
        vertex_count = 32'd6;
        triangle_index = 32'd1;
        expect_triangle(32'd2, 32'd13, 32'd14, 32'd15);

        topology = 32'd1;
        first_vertex = 32'd20;
        vertex_count = 32'd8;
        triangle_index = 32'd3;
        expect_triangle(32'd4, 32'd24, 32'd26, 32'd27);

        topology = 32'd2;
        first_vertex = 32'd30;
        vertex_count = 32'd6;
        triangle_index = 32'd1;
        expect_triangle(32'd4, 32'd32, 32'd31, 32'd33);

        topology = 32'd3;
        first_vertex = 32'd40;
        vertex_count = 32'd6;
        triangle_index = 32'd2;
        expect_triangle(32'd4, 32'd40, 32'd43, 32'd44);

        $display("PASS hardware vertex transform and primitive assembly");
        $finish;
    end
endmodule

module tb_mygpu_geometry_frontend_axi;
    localparam [63:0] SOURCE_VERTEX_BASE = 64'h1000;
    localparam [63:0] SOURCE_DRAW_BASE = 64'h2000;
    localparam [31:0] COLOR_A = 32'h10213243, COLOR_B = 32'h517293b4,
                      COLOR_C = 32'hba9b7c5d;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    reg [31:0] source_vertex_count = 32'd12;
    reg [31:0] source_draw_count = 32'd2;
    reg [31:0] expected_triangle_count = 32'd3;
    wire busy;
    wire done;
    wire error;
    wire [31:0] output_vertex_count;
    wire [31:0] output_triangle_count;
    wire [31:0] debug_total_cycles;
    wire [31:0] debug_vertex_cache_hits;
    wire [31:0] debug_vertex_cache_misses;
    wire [31:0] debug_axi_read_bursts;
    wire [31:0] debug_axi_write_bursts;
    wire [31:0] debug_clipped_primitives;
    wire stream_valid;
    wire stream_ready;
    wire [1:0] stream_kind;
    wire [255:0] stream_data;

    wire [63:0] m_axi_araddr;
    wire [7:0] m_axi_arlen;
    wire m_axi_arvalid;
    wire m_axi_arready;
    reg [127:0] m_axi_rdata = 128'd0;
    reg m_axi_rvalid = 1'b0;
    wire m_axi_rready;
    wire m_axi_rlast;


    reg [127:0] memory [0:2047];
    reg read_active = 1'b0;
    reg [63:0] read_base = 64'd0;
    reg [7:0] read_len = 8'd0;
    reg [7:0] read_beat = 8'd0;
    integer observed_vertex_reads = 0;
    integer observed_draw_reads = 0;
    integer observed_stream_tokens = 0;
    integer observed_stream_triangles = 0;
    integer cycle_count = 0;
    integer i;
    reg [511:0] identity_mvp;
    reg stalled_stream = 1'b0;
    reg [1:0] stalled_stream_kind = 2'd0;
    reg [255:0] stalled_stream_data = 256'd0;

    always #4 clk = ~clk;

    assign m_axi_arready = !read_active;
    assign m_axi_rlast = read_beat == read_len;
    assign stream_ready = cycle_count[2:0] == 3'b111;

    // Exact screen record for this identity transform, 64x64 viewport,
    // z=0, w=1 and legacy (no fractional varyings) vertex format.
    function [255:0] expected_record;
        input [15:0] x, y;
        input [31:0] u, v, color;
        begin
            expected_record = {64'd0, color, 32'd65536, v, u, 32'd8388608, y, x};
        end
    endfunction

    // The clipped polygon is A, midpoint(A,B), midpoint(B,C), C.
    // Records for both fan triangles include the repeated A and BC slots.
    function [255:0] expected_fan_vertex;
        input integer token;
        begin
            case (token)
                1, 5: expected_fan_vertex = expected_record(512, 768, 0, 0, COLOR_A);
                2:    expected_fan_vertex = expected_record(1024, 768, 65536, 131072, 32'h314a637c);
                3, 6: expected_fan_vertex = expected_record(1024, 512, 196608, 196608, 32'h86878889);
                7:    expected_fan_vertex = expected_record(512, 256, 262144, 131072, COLOR_C);
                default: expected_fan_vertex = 256'bx;
            endcase
        end
    endfunction

    mygpu_geometry_frontend dut (
        .clk(clk),
        .resetn(resetn),
        .start(start),
        .source_vertex_base(SOURCE_VERTEX_BASE),
        .source_vertex_count(source_vertex_count),
        .source_draw_base(SOURCE_DRAW_BASE),
        .source_draw_count(source_draw_count),
        .expected_triangle_count(expected_triangle_count),
        .busy(busy),
        .done(done),
        .error(error),
        .output_vertex_count(output_vertex_count),
        .output_triangle_count(output_triangle_count),
        .debug_total_cycles(debug_total_cycles),
        .debug_vertex_cache_hits(debug_vertex_cache_hits),
        .debug_vertex_cache_misses(debug_vertex_cache_misses),
        .debug_axi_read_bursts(debug_axi_read_bursts),
        .debug_axi_write_bursts(debug_axi_write_bursts),
        .debug_clipped_primitives(debug_clipped_primitives),
        .stream_valid(stream_valid),
        .stream_ready(stream_ready),
        .stream_kind(stream_kind),
        .stream_data(stream_data),
        .m_axi_araddr(m_axi_araddr),
        .m_axi_arlen(m_axi_arlen),
        .m_axi_arvalid(m_axi_arvalid),
        .m_axi_arready(m_axi_arready),
        .m_axi_rid(4'hf),
        .m_axi_rdata(m_axi_rdata),
        .m_axi_rresp(2'b00),
        .m_axi_rlast(m_axi_rlast),
        .m_axi_rvalid(m_axi_rvalid),
        .m_axi_rready(m_axi_rready)
    );

    always @(posedge clk) begin
        if (!resetn) begin
            read_active <= 1'b0;
            read_base <= 64'd0;
            read_len <= 8'd0;
            read_beat <= 8'd0;
            m_axi_rvalid <= 1'b0;
            m_axi_rdata <= 128'd0;
            cycle_count <= 0;
            observed_draw_reads <= 0;
            observed_vertex_reads <= 0;
            observed_stream_tokens <= 0;
            observed_stream_triangles <= 0;
            stalled_stream <= 1'b0;
            stalled_stream_kind <= 2'd0;
            stalled_stream_data <= 256'd0;
        end else begin
            cycle_count <= cycle_count + 1;
            if (cycle_count > 20000) begin
                $display("FAIL geometry AXI frontend timeout");
                $finish;
            end

            if (m_axi_arvalid && m_axi_arready) begin
                read_active <= 1'b1;
                read_base <= m_axi_araddr;
                read_len <= m_axi_arlen;
                read_beat <= 8'd0;
                m_axi_rdata <= memory[m_axi_araddr[14:4]];
                m_axi_rvalid <= 1'b1;
                if (m_axi_araddr >= SOURCE_VERTEX_BASE &&
                    m_axi_araddr < SOURCE_DRAW_BASE) begin
                    observed_vertex_reads <= observed_vertex_reads + 1;
                    if (m_axi_arlen != 8'd1) begin
                        $display("FAIL source vertex ARLEN=%0d",
                                 m_axi_arlen);
                        $finish;
                    end
                end else if (m_axi_araddr >= SOURCE_DRAW_BASE &&
                             m_axi_araddr <
                                 SOURCE_DRAW_BASE + 64'd224) begin
                    observed_draw_reads <= observed_draw_reads + 1;
                    if (m_axi_arlen != 8'd6) begin
                        $display("FAIL draw ARLEN=%0d", m_axi_arlen);
                        $finish;
                    end
                end
            end else if (m_axi_rvalid && m_axi_rready) begin
                if (read_beat == read_len) begin
                    read_active <= 1'b0;
                    m_axi_rvalid <= 1'b0;
                end else begin
                    read_beat <= read_beat + 1'b1;
                    m_axi_rdata <=
                        memory[read_base[14:4] + read_beat + 1'b1];
                end
            end

            if (stalled_stream && (stream_valid !== 1'b1 ||
                stream_kind !== stalled_stream_kind || stream_data !== stalled_stream_data)) begin
                $display("FAIL geometry stream changed under backpressure");
                $finish;
            end
            if (stream_valid && !stream_ready) begin
                stalled_stream <= 1'b1;
                stalled_stream_kind <= stream_kind;
                stalled_stream_data <= stream_data;
            end else if (stream_valid && stream_ready) begin
                stalled_stream <= 1'b0;
                if (stream_kind != observed_stream_tokens[1:0]) begin
                    $display("FAIL geometry token %0d kind=%0d",
                             observed_stream_tokens, stream_kind);
                    $finish;
                end
                if (stream_kind == 2'd0) begin
                    if (stream_data[31:0] !== (observed_stream_triangles < 2 ? COLOR_A : 32'hff00ff00) ||
                        stream_data[55] != 1'b0 ||
                        stream_data[99:68] !=
                            (observed_stream_triangles < 2 ? 32'd0 :
                             observed_stream_triangles - 1)) begin
                        $display("FAIL geometry header %0d data=%h",
                                 observed_stream_triangles, stream_data);
                        $finish;
                    end
                    observed_stream_triangles <=
                        observed_stream_triangles + 1;
                end else begin
                    if (observed_stream_tokens < 8 &&
                        stream_data !== expected_fan_vertex(observed_stream_tokens)) begin
                        $display("FAIL clipped vertex token=%0d expected=%h got=%h",
                                 observed_stream_tokens, expected_fan_vertex(observed_stream_tokens),
                                 stream_data);
                        $finish;
                    end
                    if (observed_stream_tokens >= 8 && stream_data[191:160] !== 32'hff00ff00) begin
                        $display("FAIL streamed vertex color token=%0d data=%h",
                                 observed_stream_tokens, stream_data);
                        $finish;
                    end
                end
                observed_stream_tokens <= observed_stream_tokens + 1;
            end else begin
                stalled_stream <= 1'b0;
            end
        end
    end

    initial begin
        for (i = 0; i < 2048; i = i + 1)
            memory[i] = 128'd0;

        identity_mvp = 512'd0;
        identity_mvp[0 * 32 +: 32] = 32'sd65536;
        identity_mvp[5 * 32 +: 32] = 32'sd65536;
        identity_mvp[10 * 32 +: 32] = 32'sd65536;
        identity_mvp[15 * 32 +: 32] = 32'sd65536;

        for (i = 0; i < 12; i = i + 1) begin
            memory[SOURCE_VERTEX_BASE[14:4] + i * 2] = {
                32'sd0, 32'sd0, 32'sd0, 32'sd0};
            memory[SOURCE_VERTEX_BASE[14:4] + i * 2 + 1] = {
                32'd0, 32'd0, 32'hff00ff00, 32'sd0};
        end

        // Both edges crossing the right clip plane intersect halfway.
        // The distinct colors include half-channel ties on all four lanes.
        memory[SOURCE_VERTEX_BASE[14:4] + 2 * 2] = {
            32'sd0, 32'sd0, -32'sd32768, 32'sd0};
        memory[SOURCE_VERTEX_BASE[14:4] + 3 * 2] = {
            32'sd131072, 32'sd0, -32'sd32768, 32'sd131072};
        memory[SOURCE_VERTEX_BASE[14:4] + 4 * 2] = {
            32'sd262144, 32'sd0, 32'sd32768, 32'sd0};
        memory[SOURCE_VERTEX_BASE[14:4] + 3 * 2 + 1] = {64'd0, COLOR_B, 32'sd262144};
        memory[SOURCE_VERTEX_BASE[14:4] + 4 * 2 + 1] = {64'd0, COLOR_C, 32'sd131072};

        memory[SOURCE_DRAW_BASE[14:4] + 0] = {
            32'd0, 32'd0, 32'd3, 32'd2};
        memory[SOURCE_DRAW_BASE[14:4] + 1] = identity_mvp[127:0];
        memory[SOURCE_DRAW_BASE[14:4] + 2] = identity_mvp[255:128];
        memory[SOURCE_DRAW_BASE[14:4] + 3] = identity_mvp[383:256];
        memory[SOURCE_DRAW_BASE[14:4] + 4] = identity_mvp[511:384];
        memory[SOURCE_DRAW_BASE[14:4] + 5] = {
            32'sd64, 32'sd64, 32'sd0, 32'sd0};
        memory[SOURCE_DRAW_BASE[14:4] + 6] = {
            64'd0, 32'sd65536, 32'sd0};
        memory[SOURCE_DRAW_BASE[14:4] + 7] = {
            32'd0, 32'd1, 32'd4, 32'd7};
        memory[SOURCE_DRAW_BASE[14:4] + 8] = identity_mvp[127:0];
        memory[SOURCE_DRAW_BASE[14:4] + 9] = identity_mvp[255:128];
        memory[SOURCE_DRAW_BASE[14:4] + 10] = identity_mvp[383:256];
        memory[SOURCE_DRAW_BASE[14:4] + 11] = identity_mvp[511:384];
        memory[SOURCE_DRAW_BASE[14:4] + 12] = {
            32'sd64, 32'sd64, 32'sd0, 32'sd0};
        memory[SOURCE_DRAW_BASE[14:4] + 13] = {
            64'd0, 32'sd65536, 32'sd0};

        repeat (4) @(negedge clk);
        resetn = 1'b1;
        @(negedge clk);
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;

        // Abort a partially assembled fan. Change A while reset is asserted
        // so a stale record from the interrupted draw cannot pass the check.
        wait (dut.state == dut.ST_CLIP_RECORD_COMMIT && dut.clipped_vertex_slot == 1);
        @(negedge clk);
        resetn = 1'b0;
        memory[SOURCE_VERTEX_BASE[14:4] + 2 * 2 + 1] = {64'd0, COLOR_A, 32'sd0};
        repeat (2) @(negedge clk);
        resetn = 1'b1;
        repeat (3) begin
            @(negedge clk);
            if (busy !== 1'b0 || stream_valid !== 1'b0 || done !== 1'b0)
                $fatal(1,"stale clipped vertex or completion after reset");
        end
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;

        wait (done);
        #1;
        if (error || output_vertex_count != 32'd12 ||
            output_triangle_count != 32'd4 ||
            observed_draw_reads != 2 ||
            observed_vertex_reads != 7 ||
            observed_stream_tokens != 16 ||
            observed_stream_triangles != 4 ||
            debug_clipped_primitives != 32'd1 ||
            debug_vertex_cache_hits != 32'd2 ||
            debug_vertex_cache_misses != 32'd7 ||
            debug_axi_read_bursts != 32'd9 ||
            debug_axi_write_bursts != 32'd0 ||
            debug_total_cycles == 32'd0 ||
            debug_total_cycles >= 32'd5000) begin
            $display("FAIL geometry AXI result err=%0d v=%0d t=%0d draw_ar=%0d vertex_ar=%0d tokens=%0d stream_triangles=%0d clipped=%0d hits=%0d misses=%0d read_bursts=%0d write_bursts=%0d cycles=%0d",
                     error, output_vertex_count, output_triangle_count,
                     observed_draw_reads, observed_vertex_reads,
                     observed_stream_tokens, observed_stream_triangles,
                     debug_clipped_primitives,
                     debug_vertex_cache_hits,
                     debug_vertex_cache_misses, debug_axi_read_bursts,
                     debug_axi_write_bursts, debug_total_cycles);
            $finish;
        end
        $display("PASS clipped fan emits six complete ordered vertex records after mid-clip reset under backpressure: cycles=%0d",
                 debug_total_cycles);
        // A draw whose exclusive vertex limit exceeds the command-buffer
        // vertex count must still fail after the validation decision is split
        // across two registered states.
        source_vertex_count = 32'd4;
        source_draw_count = 32'd1;
        expected_triangle_count = 32'd1;
        @(negedge clk);
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;
        wait (!done);
        wait (done);
        #1;
        if (!error || output_triangle_count != 32'd0) begin
            $display("FAIL geometry registered vertex-limit validation err=%0d triangles=%0d",
                     error, output_triangle_count);
            $finish;
        end

        // The accumulated primitive limit is independent of the vertex-range
        // checks. Reset the stream monitor and verify that the second draw is
        // rejected when it would exceed the command header's triangle count.
        source_vertex_count = 32'd12;
        source_draw_count = 32'd2;
        expected_triangle_count = 32'd1;
        observed_stream_tokens = 0;
        observed_stream_triangles = 0;
        @(negedge clk);
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;
        wait (!done);
        wait (done);
        #1;
        if (!error || output_triangle_count != 32'd2) begin
            $display("FAIL geometry registered generated-limit validation err=%0d triangles=%0d",
                     error, output_triangle_count);
            $finish;
        end

        $display("PASS read-only geometry frontend emits ordered triangle tokens and registers draw validation: cycles=%0d",
                 debug_total_cycles);
        $finish;
    end
endmodule
