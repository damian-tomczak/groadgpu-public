`timescale 1ns / 1ps

// Exercise the production command validators and the instantiated metadata
// RAM at the native maximum. This is a functional boundary regression, not a
// full rendering, PCIe, resource-usage or timing-closure test.
module tb_mygpu_native_resolution #(
    parameter integer FURY_PROFILE = 1
);
    reg clk = 0;
    reg gpu_resetn = 0;
    always #4 clk = ~clk;
    reg [31:0] command_type = 0;
    reg [127:0] command_beat0 = {64'h0000_0000_8f00_0000, 64'd0};
    reg [127:0] command_beat1 = 0;
    reg framebuffer_valid = 0;
    reg [15:0] framebuffer_width = 0, framebuffer_height = 0;
    reg [15:0] active_width = 0, active_height = 0;
    reg [12:0] metadata_addr = 0;
    reg metadata_we = 0;
    reg [31:0] metadata_value = 0;
    integer width, height, padded_height, mode, x, y, index;

    // Drive only the validation/metadata boundary. Release the GPU domain
    // after initialization so the real metadata write queue captures commands.
    // The host remains in reset and all AXI inputs idle: no rendering starts.
    mygpu_raster_core #(.FURY_PROFILE(FURY_PROFILE)) dut (
        .s_axi_aclk(clk), .s_axi_aresetn(1'b0),
        .gpu_clk(clk), .gpu_resetn(gpu_resetn),
        .tmu_clk(clk), .tmu_resetn(1'b0),
        .s_axi_awid(6'd0), .s_axi_awaddr(64'd0), .s_axi_awlen(8'd0),
        .s_axi_awsize(3'd4), .s_axi_awburst(2'd1), .s_axi_awlock(1'b0),
        .s_axi_awcache(4'd0), .s_axi_awprot(3'd0), .s_axi_awqos(4'd0),
        .s_axi_awvalid(1'b0), .s_axi_wdata(128'd0), .s_axi_wstrb(16'd0),
        .s_axi_wlast(1'b0), .s_axi_wvalid(1'b0), .s_axi_bready(1'b0),
        .s_axi_arid(6'd0), .s_axi_araddr(64'd0), .s_axi_arlen(8'd0),
        .s_axi_arsize(3'd4), .s_axi_arburst(2'd1), .s_axi_arlock(1'b0),
        .s_axi_arcache(4'd0), .s_axi_arprot(3'd0), .s_axi_arqos(4'd0),
        .s_axi_arvalid(1'b0), .s_axi_rready(1'b0),
        .m_axi_awready(1'b0), .m_axi_wready(1'b0),
        .m_axi_bid(4'd0), .m_axi_bresp(2'd0), .m_axi_bvalid(1'b0),
        .m_axi_arready(1'b0), .m_axi_rid(4'd0), .m_axi_rdata(128'd0),
        .m_axi_rresp(2'd0), .m_axi_rlast(1'b0), .m_axi_rvalid(1'b0)
    );

    task check_framebuffer(input integer w, input integer h,
                           input integer stride, input bit valid_expected);
        begin
            framebuffer_valid = 0;
            command_type = dut.CMD_SET_FRAMEBUFFER;
            command_beat1 = {32'd0, 32'(stride), 32'(h), 32'(w)};
            #1;
            if (dut.cmd_fetch2_framebuffer_invalid !== !valid_expected)
                $fatal(1, "framebuffer validation %0dx%0d stride=%0d expected valid=%b", w, h, stride, valid_expected);
        end
    endtask

    task check_present(input integer w, input integer h,
                       input integer stride, input bit valid_expected);
        begin
            framebuffer_valid = 1;
            command_type = dut.CMD_SET_PRESENT_TARGET;
            command_beat1 = {32'd0, 32'(stride), 32'(h), 32'(w)};
            #1;
            if (dut.cmd_fetch2_present_invalid !== !valid_expected)
                $fatal(1, "present validation %0dx%0d stride=%0d FB=%0dx%0d expected valid=%b", w, h, stride, framebuffer_width, framebuffer_height, valid_expected);
        end
    endtask

    initial begin
        force dut.cmd_type = command_type;
        force dut.cmd_beat0 = command_beat0;
        force dut.cmd_beat1 = command_beat1;
        force dut.cmd_framebuffer_valid = framebuffer_valid;
        force dut.cmd_present_valid = 1'b0;
        force dut.cmd_framebuffer_width = framebuffer_width;
        force dut.cmd_framebuffer_height = framebuffer_height;
        force dut.cmd_present_width = active_width;
        force dut.cmd_present_height = active_height;
        force dut.streaming_renderer.tile_metadata_read_addr = metadata_addr;
        force dut.streaming_renderer.tile_bins.tile_metadata_write_addr = metadata_addr;
        force dut.streaming_renderer.tile_bins.tile_metadata_count_we = metadata_we;
        force dut.streaming_renderer.tile_bins.tile_metadata_offset_we = metadata_we;
        force dut.streaming_renderer.tile_bins.tile_metadata_tail_we = metadata_we;
        force dut.streaming_renderer.tile_bins.tile_metadata_cursor_we = metadata_we;
        force dut.streaming_renderer.tile_bins.tile_metadata_count_wdata = metadata_value;
        force dut.streaming_renderer.tile_bins.tile_metadata_offset_wdata = metadata_value ^ 32'h12340000;
        force dut.streaming_renderer.tile_bins.tile_metadata_tail_wdata = metadata_value ^ 32'h56780000;
        force dut.streaming_renderer.tile_bins.tile_metadata_cursor_wdata = metadata_value ^ 32'h9abc0000;
        repeat (5) @(negedge clk);
        gpu_resetn = 1;
        repeat (5) @(negedge clk);
        if (dut.RASTER_VERSION !== (FURY_PROFILE ? 32'h000f00a2 : 32'h000e0099) ||
            dut.vram_present_blit.SCALE_FACTOR != 1)
            $fatal(1, "native version/present configuration mismatch");

        for (mode = 0; mode < 5; mode = mode + 1) begin
            case (mode)
                0: begin width = 640; height = 360; end
                1: begin width = 800; height = 450; end
                2: begin width = 960; height = 540; end
                3: begin width = 1280; height = 720; end
                4: begin width = 1600; height = 900; end
            endcase
            padded_height = (height + 15) & ~15;
            framebuffer_width = width;
            framebuffer_height = padded_height;
            active_width = width;
            active_height = height;
            check_framebuffer(width, padded_height, width * 4, 1);
            check_framebuffer(width, padded_height - 1, width * 4, 0);
            check_framebuffer(width, padded_height, width * 4 + 64, 0);
            check_present(width, height, width * 4, 1);
            if (dut.vram_present_blit.source_width !== active_width ||
                dut.vram_present_blit.source_height !== active_height)
                $fatal(1, "present copy consumed half dimensions or padded rows");
            check_present(width, padded_height - 15, width * 4, 1);
            check_present(width, padded_height - 16, width * 4, 0);
            check_present(width, padded_height + 1, width * 4, 0);
            check_present(width - 16, height, width * 4, 0);
            check_present(width, height, width * 4 - 64, 0);
            check_present(width, height, width * 4 + 16, 0);
            // Tile metadata always uses the 100-column physical pitch even
            // for narrower runtime targets; check every active tile address.
            for (y = 0; y < padded_height / 16; y = y + 1)
                for (x = 0; x < width / 16; x = x + 1)
                    if (dut.streaming_renderer.tile_index_for(x, y) !== 13'(y * 100 + x))
                        $fatal(1, "tile index aliases at mode=%0d x=%0d y=%0d", mode, x, y);
        end
        check_framebuffer(1616, 912, 6464, 0);
        check_framebuffer(1600, 928, 6400, 0);
        framebuffer_width = 1600; framebuffer_height = 912;
        check_present(1600, 901, 6400, 0);
        check_present(1600, 900, 6464, 0);
        $display("PASS native core command limits, active/padded heights and tile indices for five modes");

        if (dut.streaming_renderer.TILE_COUNT != 5700 ||
            dut.streaming_renderer.tile_bins.tile_metadata_store.STORAGE_DEPTH < 5700)
            $fatal(1, "metadata capacity too small for 100x57 tiles");
        // Write the complete physical range before reading it. Address 4096
        // must not alias 0, nor 5699 alias 1603, in any of the four fields.
        for (index = 0; index < 5700; index = index + 1) begin
            @(negedge clk);
            metadata_addr = index;
            metadata_value = 32'habcd0000 + index;
            metadata_we = 1;
        end
        @(negedge clk); metadata_we = 0;
        // Retire the final queued write before checking the physical memory.
        @(negedge clk);
        for (index = 0; index < 5700; index = index + 1) begin
            metadata_addr = index;
            // Renderer address boundary plus the store's three read stages.
            repeat (4) @(negedge clk);
            metadata_value = 32'habcd0000 + index;
            if (dut.streaming_renderer.tile_metadata_count_rdata !== metadata_value ||
                dut.streaming_renderer.tile_metadata_offset_rdata !== (metadata_value ^ 32'h12340000) ||
                dut.streaming_renderer.tile_metadata_tail_rdata !== (metadata_value ^ 32'h56780000) ||
                dut.streaming_renderer.tile_metadata_cursor_rdata !== (metadata_value ^ 32'h9abc0000))
                $fatal(1, "metadata alias/data mismatch at tile %0d", index);
        end
        $display("PASS native metadata preserves all four fields at all 5700 tile addresses");
        $finish;
    end

    initial begin
        repeat (30000) @(posedge clk);
        $fatal(1, "native resolution watchdog");
    end
endmodule

module tb_mygpu_native_triangle;
    reg clk = 0, resetn = 0, start = 0;
    always #4 clk = ~clk;
    reg [15:0] width = 1600, height = 912;
    reg signed [15:0] x0, x1, x2, y0, y1, y2;
    wire done, visible;
    wire [15:0] min_x, min_y, max_x, max_y;
    wire signed [31:0] a0, b0, c0, a1, b1, c1, a2, b2, c2;
    integer w, h, mode, orientation, k;
    integer px[0:2], py[0:2];
    integer edge_a[0:2], edge_b[0:2], edge_c[0:2];

    mygpu_triangle_setup #(.FB_WIDTH(1600), .FB_HEIGHT(912)) dut (
        .clk(clk), .resetn(resetn), .start(start),
        .framebuffer_width(width), .framebuffer_height(height),
        .z_setup_mode(1'b0), .in_color(32'hff123456),
        .in_x0(x0), .in_y0(y0), .in_z0(32'd0),
        .in_x1(x1), .in_y1(y1), .in_z1(32'd0),
        .in_x2(x2), .in_y2(y2), .in_z2(32'd0),
        .in_z_dx(32'd0), .in_z_dy(32'd0), .in_z_c(32'd0),
        .busy(), .done(done), .visible(visible), .out_color(),
        .out_min_x(min_x), .out_min_y(min_y), .out_max_x(max_x), .out_max_y(max_y),
        .out_a0(a0), .out_b0(b0), .out_c0(c0),
        .out_a1(a1), .out_b1(b1), .out_c1(c1),
        .out_a2(a2), .out_b2(b2), .out_c2(c2),
        .out_z_dx(), .out_z_dy(), .out_z_c()
    );

    initial begin
        repeat (5) @(negedge clk); resetn = 1;
        for (mode = 0; mode < 6; mode = mode + 1) begin
            case (mode)
                0: begin w = 640; h = 360; end
                1: begin w = 800; h = 450; end
                2: begin w = 960; h = 540; end
                3: begin w = 1280; h = 720; end
                4: begin w = 1600; h = 900; end
                5: begin w = 1600; h = 912; end
            endcase
            width = w; height = h;
            for (orientation = 0; orientation < 2; orientation = orientation + 1) begin
                // Cross the bottom/right boundary in both windings. Integer
                // reference arithmetic derives edges independently from RTL.
                px[0] = w - 8; py[0] = h - 8;
                px[1] = orientation == 0 ? w + 1 : w - 8;
                py[1] = orientation == 0 ? h - 8 : h + 1;
                px[2] = orientation == 0 ? w - 8 : w + 1;
                py[2] = orientation == 0 ? h + 1 : h - 8;
                for (k = 0; k < 3; k = k + 1) begin
                    edge_a[k] = (py[(k + 1) % 3] - py[(k + 2) % 3]) * 256;
                    edge_b[k] = (px[(k + 2) % 3] - px[(k + 1) % 3]) * 256;
                    edge_c[k] = (px[(k + 1) % 3] * py[(k + 2) % 3] -
                                 px[(k + 2) % 3] * py[(k + 1) % 3]) * 256 +
                                (edge_a[k] + edge_b[k]) / 2;
                    if (orientation != 0) begin
                        edge_a[k] = -edge_a[k]; edge_b[k] = -edge_b[k]; edge_c[k] = -edge_c[k];
                    end
                end
                x0 = px[0] * 16; y0 = py[0] * 16;
                x1 = px[1] * 16; y1 = py[1] * 16;
                x2 = px[2] * 16; y2 = py[2] * 16;
                @(negedge clk); start = 1;
                @(negedge clk); start = 0;
                wait (done); @(negedge clk);
                if (!visible || min_x !== 16'(w - 8) || min_y !== 16'(h - 8) ||
                    max_x !== 16'(w - 1) || max_y !== 16'(h - 1) ||
                    a0 !== edge_a[0] || b0 !== edge_b[0] || c0 !== edge_c[0] ||
                    a1 !== edge_a[1] || b1 !== edge_b[1] || c1 !== edge_c[1] ||
                    a2 !== edge_a[2] || b2 !== edge_b[2] || c2 !== edge_c[2])
                    $fatal(1, "large-coordinate triangle %0dx%0d winding=%0d bbox=%0d,%0d..%0d,%0d", w, h, orientation, min_x, min_y, max_x, max_y);
            end
        end
        $display("PASS native triangle edges and clipping at all five modes and padded 1600x912 in both windings");
        $finish;
    end
    initial begin
        repeat (3000) @(posedge clk);
        $fatal(1, "native triangle watchdog");
    end
endmodule
