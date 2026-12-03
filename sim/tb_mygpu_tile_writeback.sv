`timescale 1ns / 1ps

// Real raster/fragment, banked BRAM and writer, with an independent pixel
// scoreboard. Synthetic tests use a coordinate-encoded texture with queued
// responses. The captured Quake geometry uses the Fury TMU and CDC with a
// uniform texture. The DDR model checks every accepted AW/W/B burst pixel.
module tb_mygpu_tile_writeback #(
    parameter integer TEXTURE_BINDING_TEST = 0,
    parameter integer QUAKE_PAIR_TEST = 0,
    parameter integer QUAKE_PAIR_PROBE = 1
);
    `include "texture_binding_ref.svh"
    wire binding_case = TEXTURE_BINDING_TEST != 0;
    wire pair_case = QUAKE_PAIR_TEST != 0;
    `include "quake_pair_observer.svh"
    reg [127:0] binding_desc=0;
    reg clk = 0;
    always #1.25 clk = ~clk;
    reg tmu_clk = 0;
    always #1.041667 tmu_clk = ~tmu_clk;
    reg resetn = 0, start = 0, clear_valid = 0, writer_start = 0;
    reg textured = 0;
    reg [22:0] pipeline_state = 23'h13;
    reg [10:0] min_x = 0, max_x = 15, tile_x = 0;
    reg [9:0] min_y = 0, max_y = 15, tile_y = 0;
    reg [31:0] z = 100;
    localparam [31:0] CLEAR = 32'hff808080;
    localparam [63:0] BASE = 64'h90000000;
    localparam integer STRIDE = 2560;
    integer tile_number = 0, draw_number = 0, cycle = 0;
    reg alpha_pattern = 0;
    reg quake_case = 0, setup_start = 0;
    wire geometry_done, varying_done, geometry_visible, varying_saturated;
    reg geometry_seen = 0, varying_seen = 0;
    wire [15:0] qmin_x, qmax_x, qmin_y, qmax_y;
    wire signed [31:0] qa0,qb0,qc0,qa1,qb1,qc1,qa2,qb2,qc2;
    wire signed [31:0] qzdx,qzdy,qzc,qudx,qudy,quc,qvdx,qvdy,qvc,qidx,qidy,qic;
    wire [255:0] qvertex0 = pair_case ? pair_records[4*draw_number+1] :
        {64'd0,32'hffffffff,32'd203,(draw_number ? 32'sd30 : -32'sd406),
         (draw_number ? 32'sd23 : -32'sd2664),32'd16579840,16'd345,16'd1903};
    wire [255:0] qvertex1 = pair_case ? pair_records[4*draw_number+2] :
        {64'd0,32'hffffffff,32'd172,(draw_number ? 32'sd25 : -32'sd343),
         (draw_number ? 32'sd10 : -32'sd2554),32'd16611968,16'd650,16'd5297};
    wire [255:0] qvertex2 = pair_case ? pair_records[4*draw_number+3] :
        {64'd0,32'hffffffff,32'd166,(draw_number ? 32'sd31 : -32'sd114),
         (draw_number ? 32'sd10 : -32'sd2470),32'd16617728,16'd2890,16'd5288};
    // Post-clip FPGA triangles 8/111, trace bb8f219e6c5cb8a4, 2026-09-07.
    // It covers the erroneous render pixel (323,174), presentation (646,348).
    mygpu_triangle_setup geom (
        .clk(clk), .resetn(resetn), .start(setup_start),
        .framebuffer_width(16'd640), .framebuffer_height(16'd360),
        .z_setup_mode(1'b1), .in_color(32'hffffffff),
        .in_x0(qvertex0[15:0]), .in_y0(qvertex0[31:16]), .in_z0(qvertex0[63:32]),
        .in_x1(qvertex1[15:0]), .in_y1(qvertex1[31:16]), .in_z1(qvertex1[63:32]),
        .in_x2(qvertex2[15:0]), .in_y2(qvertex2[31:16]), .in_z2(qvertex2[63:32]),
        .in_z_dx(32'd0), .in_z_dy(32'd0), .in_z_c(32'd0),
        .done(geometry_done), .visible(geometry_visible),
        .out_min_x(qmin_x), .out_max_x(qmax_x),
        .out_min_y(qmin_y), .out_max_y(qmax_y),
        .out_a0(qa0), .out_b0(qb0), .out_c0(qc0),
        .out_a1(qa1), .out_b1(qb1), .out_c1(qc1),
        .out_a2(qa2), .out_b2(qb2), .out_c2(qc2),
        .out_z_dx(qzdx), .out_z_dy(qzdy), .out_z_c(qzc)
    );
    mygpu_varying_setup #(.VARYING_FRACTION_BITS(8)) varying (
        .clk(clk), .resetn(resetn), .start(setup_start), .texture_enable(1'b1),
        .in_x0(qvertex0[15:0]), .in_y0(qvertex0[31:16]),
        .in_u_over_w0(qvertex0[95:64]), .in_v_over_w0(qvertex0[127:96]),
        .in_inv_w0(qvertex0[159:128]), .in_color0(qvertex0[191:160]),
        .in_x1(qvertex1[15:0]), .in_y1(qvertex1[31:16]),
        .in_u_over_w1(qvertex1[95:64]), .in_v_over_w1(qvertex1[127:96]),
        .in_inv_w1(qvertex1[159:128]), .in_color1(qvertex1[191:160]),
        .in_x2(qvertex2[15:0]), .in_y2(qvertex2[31:16]),
        .in_u_over_w2(qvertex2[95:64]), .in_v_over_w2(qvertex2[127:96]),
        .in_inv_w2(qvertex2[159:128]), .in_color2(qvertex2[191:160]),
        .out_u_dx(qudx), .out_u_dy(qudy), .out_u_c(quc),
        .out_v_dx(qvdx), .out_v_dy(qvdy), .out_v_c(qvc),
        .out_inv_w_dx(qidx), .out_inv_w_dy(qidy), .out_inv_w_c(qic),
        .done(varying_done), .saturation_event(varying_saturated)
    );
    always @(posedge clk) begin
        if (setup_start) begin
            geometry_seen <= 0; varying_seen <= 0;
        end else begin
            if (geometry_done) geometry_seen <= 1;
            if (varying_done) varying_seen <= 1;
        end
    end
    reg [31:0] rng = 32'h31415926;
    wire signed [31:0] u_origin = -($signed({21'd0,tile_x}) <<< 24);
    wire signed [31:0] v_origin = -($signed({22'd0,tile_y}) <<< 24);
    wire [5:0] rd_addr [0:3], wr_addr [0:3];
    wire rd_valid [0:3], wr_en [0:3], wr_z_en [0:3];
    wire [31:0] rd_color [0:3], rd_depth [0:3];
    wire [31:0] wr_color [0:3], wr_depth [0:3];
    wire [31:0] tex_u [0:3], tex_v [0:3];
    wire tex_valid;
    wire [3:0] tex_mask;
    reg tex_ready = 0, tex_rsp_valid = 0;
    reg [31:0] tex_rsp [0:3];
    wire actual_ready, actual_valid, actual_error, descriptor_ready;
    reg descriptor_valid = 0;
    wire [31:0] actual_texel [0:3];
    wire [31:0] selected_texel [0:3];
    wire use_actual_tmu = quake_case || binding_case;
    wire selected_ready = use_actual_tmu ? actual_ready : tex_ready;
    wire selected_valid = use_actual_tmu ? actual_valid : tex_rsp_valid;
    wire actual_mem_req, actual_mem_ready;
    wire [63:0] actual_mem_addr;
    reg actual_mem_active = 0, actual_mem_valid = 0;
    reg [63:0] actual_mem_address;
    integer actual_reqs = 0, actual_rsps = 0;
    wire actual_mem_grant = actual_mem_req && !actual_mem_active && rng[17];
    genvar k;
    generate for (k=0;k<4;k=k+1) begin : response_mux
        assign selected_texel[k] = use_actual_tmu ? actual_texel[k] : tex_rsp[k];
    end endgenerate
    mygpu_texture_clock_bridge #(.FURY_PROFILE(1)) tmu (
        .gpu_clk(clk), .gpu_resetn(resetn), .tmu_clk(tmu_clk), .tmu_resetn(resetn),
        .flush(1'b0), .texture_descriptor(pair_case ? pair_descriptor : binding_case ? binding_desc :
            128'h0000000100400040_0000000098000000),
        .descriptor_valid(descriptor_valid), .descriptor_ready(descriptor_ready),
        .req_valid(tex_valid && use_actual_tmu), .req_ready(actual_ready), .req_mask(tex_mask),
        .req_u0(tex_u[0]), .req_v0(tex_v[0]), .req_u1(tex_u[1]), .req_v1(tex_v[1]),
        .req_u2(tex_u[2]), .req_v2(tex_v[2]), .req_u3(tex_u[3]), .req_v3(tex_v[3]),
        .rsp_valid(actual_valid), .rsp_error(actual_error),
        .rsp_texel0(actual_texel[0]), .rsp_texel1(actual_texel[1]),
        .rsp_texel2(actual_texel[2]), .rsp_texel3(actual_texel[3]),
        .mem_read_req(actual_mem_req), .mem_read_addr(actual_mem_addr),
        .mem_read_grant(actual_mem_grant), .mem_read_rvalid(actual_mem_valid),
        .mem_read_rready(actual_mem_ready), .mem_read_rresp(2'b00),
        .mem_read_rdata(pair_case && actual_mem_active ? pair_memory_line(actual_mem_address) :
            binding_case && actual_mem_active ?
            binding_memory_line(actual_mem_address) : {4{32'hff010100}})
    );
    always @(posedge clk) if (resetn) begin
        if (use_actual_tmu && tex_valid && actual_ready) actual_reqs = actual_reqs+1;
        if (actual_valid) actual_rsps = actual_rsps+1;
        if (actual_error) $fatal(1, "actual TMU error");
        if (actual_mem_grant) begin
            if (pair_case ? (actual_mem_addr<64'h98000000 || actual_mem_addr>=64'h98100000) :
                binding_case ? binding_resource(actual_mem_addr)<0 :
                (actual_mem_addr < 64'h98000000 || actual_mem_addr >= 64'h98004000))
                $fatal(1, "TMU read outside fixture: %h", actual_mem_addr);
            actual_mem_address <= actual_mem_addr;
            actual_mem_active <= 1;
        end
        if (actual_mem_active && !actual_mem_valid && rng[18])
            actual_mem_valid <= 1;
        if (actual_mem_valid && actual_mem_ready) begin
            actual_mem_valid <= 0;
            // L2-facing requests return one 128-bit cache line, not a burst.
            actual_mem_active <= 0;
        end
    end
    wire busy, done, error, writer_busy, writer_done, writer_error;
    wire [7:0] flush_index;
    wire [127:0] flush_data, wdata;
    wire [63:0] awaddr;
    wire [7:0] awlen;
    wire [2:0] awsize;
    wire [1:0] awburst;
    wire [15:0] wstrb;
    wire awvalid, wvalid, wlast, bready;
    reg awready = 0, wready = 0, bvalid = 0;
    wire flush_mode = writer_start || writer_busy;

    mygpu_tile_raster_lane #(
        .TILE_READ_LATENCY(1), .VARYING_FRACTION_BITS(8),
        .PIPELINED_TEXTURE_QUEUE_READ(1)
    ) raster (
        .clk(clk), .resetn(resetn), .start(start),
        .setup_color(32'hffffffff), .setup_texture_enable(textured),
        .setup_pipeline_state(pipeline_state), .setup_clear_color(CLEAR),
        .clip_min_x_abs(min_x), .clip_max_x_abs(max_x),
        .clip_min_y_abs(min_y), .clip_max_y_abs(max_y),
        .setup_a0(quake_case ? qa0 : 32'sd0), .setup_b0(quake_case ? qb0 : 32'sd0),
        .setup_c0(quake_case ? qc0 : 32'sd1),
        .setup_a1(quake_case ? qa1 : 32'sd0), .setup_b1(quake_case ? qb1 : 32'sd0),
        .setup_c1(quake_case ? qc1 : 32'sd1),
        .setup_a2(quake_case ? qa2 : 32'sd0), .setup_b2(quake_case ? qb2 : 32'sd0),
        .setup_c2(quake_case ? qc2 : 32'sd1),
        .setup_z_dx(quake_case ? qzdx : 32'sd0), .setup_z_dy(quake_case ? qzdy : 32'sd0),
        .setup_z_c(quake_case ? qzc : z),
        .setup_u_dx(quake_case ? qudx : binding_case ? 32'sh00080000 : 32'sh01000000),
        .setup_u_dy(quake_case ? qudy : 32'sd0), .setup_u_c(quake_case ? quc :
            binding_case ? -($signed({21'd0,tile_x}) <<< 19)+32'sh40000 : u_origin),
        .setup_v_dx(quake_case ? qvdx : 32'sd0),
        .setup_v_dy(quake_case ? qvdy : binding_case ? 32'sh00080000 : 32'sh01000000),
        .setup_v_c(quake_case ? qvc : binding_case ?
            -($signed({22'd0,tile_y}) <<< 19)+32'sh40000 : v_origin),
        .setup_inv_w_dx(quake_case ? qidx : 32'sd0), .setup_inv_w_dy(quake_case ? qidy : 32'sd0),
        .setup_inv_w_c(quake_case ? qic : 32'sh01000000),
        .setup_color_fractional(1'b0),
        .setup_color_a_dx(16'sd0), .setup_color_a_dy(16'sd0),
        .setup_color_a_c(32'sd255),
        .setup_color_r_dx(use_actual_tmu ? 16'sd0 : 16'sd1), .setup_color_r_dy(16'sd0),
        .setup_color_r_c(use_actual_tmu ? 32'd255 : 32'd32 + draw_number*32 - tile_x),
        .setup_color_g_dx(16'sd0), .setup_color_g_dy(use_actual_tmu ? 16'sd0 : 16'sd1),
        .setup_color_g_c(use_actual_tmu ? 32'd255 : 32'd64 - tile_y),
        .setup_color_b_dx(16'sd0), .setup_color_b_dy(16'sd0),
        .setup_color_b_c(use_actual_tmu ? 32'd255 : 32'd16 + tile_number),
        .probe_enable(pair_case ? QUAKE_PAIR_PROBE && tile_number[0] : tile_number == 9),
        .probe_x(pair_case ? 11'd249 : 11'd323), .probe_y(pair_case ? 10'd178 : 10'd174),
        .setup_triangle_index(pair_case ? (draw_number ? 32'd112 : 32'd9) :
            quake_case ? (draw_number ? 32'd111 : 32'd8) : draw_number),
        .setup_texture_index(pair_case ? pair_slot : binding_case ? {11'd0,draw_number[0]} : 12'd0),
        .texture_req_valid(tex_valid), .texture_req_ready(selected_ready),
        .texture_req_mask(tex_mask), .texture_rsp_valid(selected_valid),
        .texture_rsp_error(use_actual_tmu ? actual_error : 1'b0), .texture_rsp_debug(32'd0),
        .perspective_req_ready(1'b0), .perspective_rsp_valid(1'b0),
        .perspective_rsp_error(1'b0),
        .perspective_rsp_u0(32'd0), .perspective_rsp_v0(32'd0),
        .perspective_rsp_u1(32'd0), .perspective_rsp_v1(32'd0),
        .perspective_rsp_u2(32'd0), .perspective_rsp_v2(32'd0),
        .perspective_rsp_u3(32'd0), .perspective_rsp_v3(32'd0),
        .tile_read_addr0(rd_addr[0]),
        .tile_read_valid0(rd_valid[0]),
        .tile_read_depth0(rd_depth[0]),
        .tile_read_color0(rd_color[0]),
        .tile_write_en0(wr_en[0]),
        .tile_write_depth_en0(wr_z_en[0]),
        .tile_write_addr0(wr_addr[0]),
        .tile_write_depth0(wr_depth[0]),
        .tile_write_color0(wr_color[0]),
        .texture_req_u0(tex_u[0]), .texture_req_v0(tex_v[0]),
        .texture_rsp_texel0(selected_texel[0]),
        .tile_read_addr1(rd_addr[1]),
        .tile_read_valid1(rd_valid[1]),
        .tile_read_depth1(rd_depth[1]),
        .tile_read_color1(rd_color[1]),
        .tile_write_en1(wr_en[1]),
        .tile_write_depth_en1(wr_z_en[1]),
        .tile_write_addr1(wr_addr[1]),
        .tile_write_depth1(wr_depth[1]),
        .tile_write_color1(wr_color[1]),
        .texture_req_u1(tex_u[1]), .texture_req_v1(tex_v[1]),
        .texture_rsp_texel1(selected_texel[1]),
        .tile_read_addr2(rd_addr[2]),
        .tile_read_valid2(rd_valid[2]),
        .tile_read_depth2(rd_depth[2]),
        .tile_read_color2(rd_color[2]),
        .tile_write_en2(wr_en[2]),
        .tile_write_depth_en2(wr_z_en[2]),
        .tile_write_addr2(wr_addr[2]),
        .tile_write_depth2(wr_depth[2]),
        .tile_write_color2(wr_color[2]),
        .texture_req_u2(tex_u[2]), .texture_req_v2(tex_v[2]),
        .texture_rsp_texel2(selected_texel[2]),
        .tile_read_addr3(rd_addr[3]),
        .tile_read_valid3(rd_valid[3]),
        .tile_read_depth3(rd_depth[3]),
        .tile_read_color3(rd_color[3]),
        .tile_write_en3(wr_en[3]),
        .tile_write_depth_en3(wr_z_en[3]),
        .tile_write_addr3(wr_addr[3]),
        .tile_write_depth3(wr_depth[3]),
        .tile_write_color3(wr_color[3]),
        .texture_req_u3(tex_u[3]), .texture_req_v3(tex_v[3]),
        .texture_rsp_texel3(selected_texel[3]),
        .busy(busy), .done(done), .error(error)
    );
    mygpu_tile_store_bram store (
        .clk(clk), .resetn(resetn), .clear_valid(clear_valid),
        .clear_color(CLEAR), .flush_mode(flush_mode),
        .raster_read_addr0(rd_addr[0]),
        .raster_read_valid0(rd_valid[0]),
        .raster_read_depth0(rd_depth[0]),
        .raster_read_color0(rd_color[0]),
        .raster_write_en0(wr_en[0]),
        .raster_write_depth_en0(wr_z_en[0]),
        .raster_write_addr0(wr_addr[0]),
        .raster_write_depth0(wr_depth[0]),
        .raster_write_color0(wr_color[0]),
        .raster_read_addr1(rd_addr[1]),
        .raster_read_valid1(rd_valid[1]),
        .raster_read_depth1(rd_depth[1]),
        .raster_read_color1(rd_color[1]),
        .raster_write_en1(wr_en[1]),
        .raster_write_depth_en1(wr_z_en[1]),
        .raster_write_addr1(wr_addr[1]),
        .raster_write_depth1(wr_depth[1]),
        .raster_write_color1(wr_color[1]),
        .raster_read_addr2(rd_addr[2]),
        .raster_read_valid2(rd_valid[2]),
        .raster_read_depth2(rd_depth[2]),
        .raster_read_color2(rd_color[2]),
        .raster_write_en2(wr_en[2]),
        .raster_write_depth_en2(wr_z_en[2]),
        .raster_write_addr2(wr_addr[2]),
        .raster_write_depth2(wr_depth[2]),
        .raster_write_color2(wr_color[2]),
        .raster_read_addr3(rd_addr[3]),
        .raster_read_valid3(rd_valid[3]),
        .raster_read_depth3(rd_depth[3]),
        .raster_read_color3(rd_color[3]),
        .raster_write_en3(wr_en[3]),
        .raster_write_depth_en3(wr_z_en[3]),
        .raster_write_addr3(wr_addr[3]),
        .raster_write_depth3(wr_depth[3]),
        .raster_write_color3(wr_color[3]),
        .flush_read_index(flush_index), .flush_read_data(flush_data)
    );
    mygpu_framebuffer_writer writer (
        .clk(clk), .resetn(resetn), .start(writer_start),
        .target_base_addr(BASE), .framebuffer_stride_bytes(32'd2560),
        .tile_x_base(tile_x), .tile_y_base(tile_y),
        .tile_read_index(flush_index), .tile_read_data(flush_data),
        .busy(writer_busy), .done(writer_done), .error(writer_error),
        .m_axi_awaddr(awaddr), .m_axi_awlen(awlen), .m_axi_awsize(awsize),
        .m_axi_awburst(awburst), .m_axi_awvalid(awvalid), .m_axi_awready(awready),
        .m_axi_wdata(wdata), .m_axi_wstrb(wstrb), .m_axi_wlast(wlast),
        .m_axi_wvalid(wvalid), .m_axi_wready(wready),
        .m_axi_bresp(2'b00), .m_axi_bvalid(bvalid), .m_axi_bready(bready)
    );

    function [31:0] pixel_color(input integer x, y);
        reg [7:0] a, r, g, b;
        begin
            a = alpha_pattern && ((x + 2*y) % 5 == 0) ? 0 : 255;
            r = 32 + draw_number*32 + x;
            g = 64 + y;
            b = 16 + tile_number;
            // Quake case isolates coverage/storage from the actual texture cache.
            pixel_color = quake_case ? 32'hff010100 : binding_case ?
                binding_texel((tile_number>=4 ? 2 : 0)+draw_number%2,0,x,y) : {a, r, g, b};
        end
    endfunction

    reg [31:0] expected_color [0:255], expected_z [0:255];
    reg [31:0] observed_color [0:255], observed_z [0:255];
    reg [255:0] expected_writes, observed_writes;
    integer bank_writes [0:3];
    integer tx_head = 0, tx_tail = 0, due [0:2047];
    reg [31:0] queued_texels [0:2047][0:3];
    integer b, x, y, p, delay_mode = 0, max_inflight = 0;
    integer tex_stalls = 0, aw_stalls = 0, w_stalls = 0;
    integer reqs = 0, rsps = 0;

    // Observe the selected quad without forcing internal DUT signals. Its
    // odd-x/even-y pixel is bank1, address {14>>1,3>>1}=57.
    always @(posedge clk) if (resetn && quake_case && !pair_case) begin
        if (raster.state == raster.ST_RUN && raster.scan_x_rel == 2 &&
            raster.scan_y_rel == 14)
            $display("PIXEL coverage tile=%0d xy=323,174 bank=1 edge=%b inv_w=%b stored_z=%h",
                tile_number, raster.pixel1_edge_coverage_pass,
                raster.pixel1_inv_w_positive, rd_depth[1]);
        if (raster.fragment_input_valid && raster.fragment_input_addr1 == 57)
            $display("PIXEL fragment tile=%0d enable=%b z=%h texel=%h primary=%h",
                tile_number, raster.fragment_input_enable1, raster.fragment_input_depth1,
                actual_texel[1], raster.fragment_input_primary1);
        if (wr_en[1] && wr_addr[1] == 57)
            $display("PIXEL bank-write tile=%0d addr=57 color=%h z=%h", tile_number,wr_color[1],wr_depth[1]);
        if (wvalid && wready && writer.flush_y_rel == 14 && writer.flush_x_rel == 0)
            $display("PIXEL DDR tile=%0d xy=323,174 color=%h", tile_number,wdata[127:96]);
    end

    // Nonblocking responses model the registered GPU-side TMU interface.
    always @(posedge clk) if (resetn) begin
        cycle = cycle + 1;
        if (raster.perspective_pipeline_valid &&
            $isunknown({raster.perspective_pipeline_error,
                        raster.perspective_pipeline_u0,raster.perspective_pipeline_v0}))
            $fatal(1, "unknown perspective output err=%b u=%h v=%h", raster.perspective_pipeline_error,
                raster.perspective_pipeline_u0, raster.perspective_pipeline_v0);
        rng <= {rng[30:0], rng[31]^rng[21]^rng[1]^rng[0]};
        tex_ready <= delay_mode == 0 || rng[2:0] == 0;
        tex_rsp_valid <= 0;
        if (tex_valid && !selected_ready) tex_stalls = tex_stalls + 1;
        if (!use_actual_tmu && tex_valid && tex_ready) begin
            if (tx_tail == 2048) $fatal(1, "TMU test queue overflow");
            for (integer k = 0; k < 4; k = k+1) begin
                x = $signed(tex_u[k]) >>> 16;
                y = $signed(tex_v[k]) >>> 16;
                if (!quake_case && tex_mask[k] && (x < 0 || x > 15 || y < 0 || y > 15))
                    $fatal(1, "UV outside tile bank=%0d u=%h v=%h", k, tex_u[k], tex_v[k]);
                queued_texels[tx_tail][k] = pixel_color(x,y);
            end
            due[tx_tail] = cycle + (delay_mode == 0 ? 2 : 50 + rng[7:3]);
            tx_tail = tx_tail + 1;
            reqs = reqs + 1;
        end
        if (tx_tail-tx_head > max_inflight) max_inflight = tx_tail-tx_head;
        if (use_actual_tmu && actual_reqs-actual_rsps > max_inflight)
            max_inflight=actual_reqs-actual_rsps;
        if (tx_head < tx_tail && cycle >= due[tx_head] &&
            (delay_mode == 0 || rng[8])) begin
            tex_rsp_valid <= 1;
            for (integer k = 0; k < 4; k = k+1)
                tex_rsp[k] <= queued_texels[tx_head][k];
            tx_head = tx_head + 1;
            rsps = rsps + 1;
        end
        for (integer k = 0; k < 4; k = k+1) if (wr_en[k]) begin
            p = (wr_addr[k]/8*2 + k/2)*16 + wr_addr[k]%8*2 + k%2;
            if (flush_mode || !expected_writes[p] || observed_writes[p] ||
                (!pair_case && wr_color[k] !== expected_color[p]) ||
                wr_z_en[k] !== pipeline_state[1] ||
                (wr_z_en[k] && wr_depth[k] !== expected_z[p]))
                $fatal(1, "tile=%0d draw=%0d bank=%0d pixel=(%0d,%0d) write color=%h expected=%h z=%h expected=%h duplicate=%b allowed=%b",
                    tile_number, draw_number, k, p%16, p/16, wr_color[k],
                    expected_color[p], wr_depth[k], expected_z[p],
                    observed_writes[p], expected_writes[p]);
            observed_writes[p] = 1;
            observed_color[p] = wr_color[k];
            // Pair colors are checked independently from the logged UV/texel
            // stream by check_quake_pair.py; this scoreboard checks storage.
            if (pair_case) expected_color[p] = wr_color[k];
            if (wr_z_en[k]) observed_z[p] = wr_depth[k];
            bank_writes[k] = bank_writes[k] + 1;
        end
        if (error || writer_error) $fatal(1, "RTL error raster=%b writer=%b", error, writer_error);
        if (cycle > 200000) $fatal(1,
            "test timeout tile=%0d draw=%0d state=%h xy=%0d,%0d quads=%0d persp=%0d/%0d tex=%0d/%0d req/rsp=%0d/%0d dispatch=%b/%b pending=%b",
            tile_number, draw_number, raster.state, raster.scan_x_rel, raster.scan_y_rel,
            raster.quad_total_count, raster.perspective_wait_count,
            raster.perspective_inflight_count, raster.texture_ready_count,
            raster.texture_inflight_count, reqs, rsps,
            raster.recurrence_dispatch_q, raster.dispatch_can_advance_q,
            raster.pending_quad_coverage_nonempty_q);
    end

    // AXI sink: ordered row bursts, independent randomized backpressure.
    integer rows = 0, beat = 0, beats = 0, response_due = 0;
    reg have_aw = 0, pending_b = 0, stalled_w = 0, stalled_aw = 0;
    reg [127:0] held_data;
    reg [63:0] held_addr;
    reg held_last;
    always @(posedge clk) if (resetn) begin
        awready <= !have_aw && !pending_b && !bvalid && rng[10];
        wready <= have_aw && rng[11];
        if (stalled_w && (!wvalid || wdata !== held_data || wlast !== held_last))
            $fatal(1, "unstable W under backpressure");
        if (stalled_aw && (!awvalid || awaddr !== held_addr))
            $fatal(1, "unstable AW under backpressure");
        stalled_w = wvalid && !wready;
        stalled_aw = awvalid && !awready;
        held_data = wdata; held_last = wlast; held_addr = awaddr;
        if (stalled_w) w_stalls = w_stalls + 1;
        if (stalled_aw) aw_stalls = aw_stalls + 1;
        if (awvalid && awready) begin
            if (have_aw || awaddr !== BASE + (tile_y+rows)*STRIDE + tile_x*4 ||
                awlen !== 3 || awsize !== 4 || awburst !== 1)
                $fatal(1, "incorrect row burst row=%0d addr=%h", rows, awaddr);
            have_aw = 1;
            beat = 0;
            awready <= 0;
        end
        if (wvalid && wready) begin
            if (!have_aw || wstrb !== 16'hffff || wlast !== (beat == 3))
                $fatal(1, "incorrect W protocol");
            for (integer k = 0; k < 4; k = k+1) begin
                p = rows*16 + beat*4 + k;
                if (wdata[k*32 +: 32] !== expected_color[p])
                    $fatal(1, "DDR tile=%0d pixel=(%0d,%0d) data=%h expected=%h",
                        tile_number, p%16, p/16, wdata[k*32 +: 32], expected_color[p]);
            end
            beats = beats + 1;
            if (wlast) begin
                have_aw = 0; pending_b = 1;
                response_due = cycle + 3 + rng[15:12];
                rows = rows + 1;
                wready <= 0;
            end else beat = beat + 1;
        end
        if (pending_b && cycle >= response_due) begin
            bvalid <= 1; pending_b = 0;
        end
        if (bvalid && bready) bvalid <= 0;
    end

    function automatic bit quake_covered(input integer x, y);
        integer px, py;
        longint e0,e1,e2;
        begin
            px=x*16+8; py=y*16+8;
            e0=(5297-1903)*(py-345)-(650-345)*(px-1903);
            e1=(5288-5297)*(py-650)-(2890-650)*(px-5297);
            e2=(1903-5288)*(py-2890)-(345-2890)*(px-5288);
            // This fixture has no pixel centre exactly on an edge.
            quake_covered=e0>0 && e1>0 && e2>0;
        end
    endfunction

    task draw(input integer which, lo_x, hi_x, lo_y, hi_y, depth,
              input bit alpha, color_only);
        integer i, lx, ly;
        reg [31:0] color;
        begin
            @(negedge clk);
            draw_number = which; alpha_pattern = alpha; z = depth;
            min_x = tile_x + lo_x; max_x = tile_x + hi_x;
            min_y = tile_y + lo_y; max_y = tile_y + hi_y;
            pipeline_state = color_only ? 23'h10 : 23'h13;
            if (alpha) pipeline_state = pipeline_state | 23'h400204; // GREATER, ref 128
            if (quake_case) pipeline_state = which ? 23'h552239 : 23'h550233;
            if (pair_case) pipeline_state = pair_records[4*which][22:0];
            expected_writes = 0; observed_writes = 0;
            for (ly=lo_y; ly<=hi_y; ly=ly+1)
                for (lx=lo_x; lx<=hi_x; lx=lx+1) begin
                    i = ly*16+lx; color = pixel_color(lx,ly);
                    if ((pair_case ? pair_covered(tile_x+lx,tile_y+ly) :
                         !quake_case || quake_covered(tile_x+lx,tile_y+ly)) &&
                        (!pipeline_state[0] || (pair_case ?
                         qzc+qzdx*(tile_x+lx)+qzdy*(tile_y+ly) <= expected_z[i] : depth < expected_z[i])) &&
                        (!alpha || color[31:24] > 128)) begin
                        if (!pair_case) expected_color[i] = color;
                        if (pipeline_state[1]) expected_z[i] = quake_case ?
                            qzc + qzdx*(tile_x+lx) + qzdy*(tile_y+ly) : depth;
                        expected_writes[i] = 1;
                    end
                end
            start = 1;
            @(negedge clk);
            start = 0;
            wait(done);
            @(negedge clk);
            // done may coincide with the last registered bank write.
            @(negedge clk);
            if (observed_writes !== expected_writes)
                $fatal(1, "missing writes tile=%0d draw=%0d expected=%h seen=%h",
                    tile_number, draw_number, expected_writes, observed_writes);
            for (i=0; i<256; i=i+1)
                if (observed_color[i] !== expected_color[i] || observed_z[i] !== expected_z[i])
                    $fatal(1, "scoreboard tile=%0d pixel=%0d", tile_number, i);
        end
    endtask

    task prepare_captured_triangle(input integer which);
        begin
            @(negedge clk);
            draw_number=which;
            setup_start=1;
            @(negedge clk);
            setup_start=0;
            wait(geometry_seen && varying_seen);
            @(negedge clk);
            if (!geometry_visible || varying_saturated)
                $fatal(1, "captured triangle setup failed");
            descriptor_valid = 1;
            do @(posedge clk); while (!descriptor_ready);
            @(negedge clk);
            descriptor_valid = 0;
        end
    endtask

    initial begin
        for (integer k=0;k<4;k=k+1) bank_writes[k]=0;
        repeat(4) @(negedge clk);
        resetn = 1;
        for (tile_number=0;tile_number<(pair_case ? 2 : binding_case ? 8 : 10);tile_number=tile_number+1) begin
            // Includes the tile containing the erroneous Quake pixel (323,174).
            tile_x = tile_number[0] ? 320 : 0;
            tile_y = tile_number[0] ? 160 : 0;
            quake_case = pair_case || tile_number >= 8;
            if (quake_case) begin
                tile_x=pair_case ? 240 : 320; tile_y=pair_case ? 176 : 160;
                prepare_captured_triangle(0);
            end
            textured = pair_case || binding_case || tile_number >= 2;
            delay_mode = tile_number % 2;
            @(negedge clk);
            clear_valid = 1;
            for (integer i=0;i<256;i=i+1) begin
                expected_color[i]=CLEAR; observed_color[i]=CLEAR;
                expected_z[i]=32'h7fffffff; observed_z[i]=32'h7fffffff;
            end
            @(negedge clk);
            clear_valid = 0;
            repeat(2) @(negedge clk);
            if (pair_case) begin
                for (integer pass=0;pass<2;pass++) begin
                    if (pass) prepare_captured_triangle(pass);
                    $display("PAIR_SETUP %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %h",
                        tile_number,pass,qzdx,qzdy,qzc,qudx,qudy,quc,qvdx,qvdy,qvc,qidx,qidy,qic);
                    draw(pass,0,15,0,15,100,0,0);
                    $display("PAIR_PIXEL %0d %0d %h %h",tile_number,pass,
                        observed_color[2*16+9],observed_z[2*16+9]);
                end
            end else if (binding_case) begin
                // A/B/A without a cache flush or clearing the destination.
                // Each pass must produce its own expected writes before the
                // final tile is copied through the real AXI writer.
                for (integer pass=0;pass<3;pass++) begin
                    @(negedge clk);
                    binding_desc=binding_descriptor((tile_number>=4 ? 2 : 0)+pass%2,0);
                    descriptor_valid=1;
                    do @(posedge clk); while (!descriptor_ready);
                    @(negedge clk);
                    descriptor_valid=0;
                    draw(pass,0,15,0,15,100-pass*10,0,0);
                end
            end else if (quake_case) begin
                draw(0,0,qmax_x-320,0,15,100,0,0);
                if (observed_color[14*16+3] !== 32'hff010100)
                    $fatal(1, "Quake probe pixel not written");
                $display("Quake triangle 8 pixel (323,174): expected/written=%h", observed_color[14*16+3]);
                prepare_captured_triangle(1);
                draw(1,0,qmax_x-320,0,15,100,0,0);
                $display("Quake triangle 111 lightmap pixel (323,174): expected/written=%h", observed_color[14*16+3]);
            end else if (tile_number < 6) begin
                draw(0,0,15,0,15,100,0,0);
                draw(1,1,13,1,14,50,textured,0);
                draw(2,0,15,0,15,200,0,0); // rejected by stored Z
                draw(3,3,3,14,14,250,0,1); // bank1 color-only at Quake probe point
            end else begin
                draw(0,1,13,2,14,100,textured,0); // cleared holes, consecutive tiles
            end
            @(negedge clk);
            rows = 0; beats = 0; writer_start = 1;
            @(negedge clk);
            writer_start = 0;
            wait(writer_done);
            @(negedge clk);
            if (rows != 16 || beats != 64 || have_aw || pending_b || bvalid)
                $fatal(1, "incomplete DDR flush");
            $display("tile=%0d textured=%b delay=%0d PASS 256 DDR pixels", tile_number, textured, delay_mode);
        end
        if (max_inflight < 2 || reqs != rsps || (!binding_case && !pair_case && !tex_stalls) || !aw_stalls || !w_stalls)
            $fatal(1, "coverage missing inflight=%0d req/rsp=%0d/%0d stalls=%0d/%0d/%0d",
                max_inflight,reqs,rsps,tex_stalls,aw_stalls,w_stalls);
        for (integer k=0;k<4;k=k+1) if (bank_writes[k] < (pair_case ? 1 : 64))
            $fatal(1, "bank %0d not exercised", k);
        if (actual_reqs == 0 || actual_reqs != actual_rsps)
            $fatal(1, "actual TMU requests/responses %0d/%0d", actual_reqs, actual_rsps);
        $display("Fury TMU + CDC: %0d requests/responses", actual_rsps);
        if (pair_case)
            $display("PASS Quake pair RTL storage and coverage: triangles 9/112, probe off/on; run independent texture/fragment checker");
        else if (binding_case)
            $display("PASS Fury texture binding raster -> BRAM -> AXI: ARGB+INDEX8 A/B/A, 8 tiles, 6144 bank writes, 2048 DDR pixels, inflight=%0d banks=%0d/%0d/%0d/%0d",
                max_inflight,bank_writes[0],bank_writes[1],bank_writes[2],bank_writes[3]);
        else $display("PASS raster -> BRAM -> AXI: 10 tiles, 2560 pixels, captured Quake geometry with/without probe, masks/depth/alpha, TMU inflight=%0d stalls=%0d AW=%0d W=%0d banks=%0d/%0d/%0d/%0d",
            max_inflight,tex_stalls,aw_stalls,w_stalls,bank_writes[0],bank_writes[1],bank_writes[2],bank_writes[3]);
        $finish;
    end
endmodule

module tb_mygpu_texture_binding_raster;
    tb_mygpu_tile_writeback #(.TEXTURE_BINDING_TEST(1)) testbench ();
endmodule

module tb_mygpu_quake_pair #(parameter integer PROBE = 1);
    tb_mygpu_tile_writeback #(.QUAKE_PAIR_TEST(1),.QUAKE_PAIR_PROBE(PROBE)) testbench ();
endmodule
