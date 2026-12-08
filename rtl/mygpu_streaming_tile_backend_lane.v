`timescale 1ns / 1ps

module mygpu_streaming_tile_backend_lane #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer TILE_PAGE_BEATS = 4,
    parameter integer TILE_PAGE_WORD_WIDTH = DATA_WIDTH * TILE_PAGE_BEATS,
    parameter integer M_AXI_ID_WIDTH = 4,
    parameter integer TILE_WIDTH = 16,
    parameter integer TILE_HEIGHT = 16,
    parameter integer AXI_PIXELS_PER_BEAT = 4,
    parameter integer FB_STRIDE_BYTES = 5120,
    parameter integer STRB_WIDTH = DATA_WIDTH / 8,
    parameter integer TILE_INDEX_WIDTH = 12,
    parameter integer TILE_X_WIDTH = 7,
    parameter integer TILE_Y_WIDTH = 6,
    parameter integer FURY_TMU_PROFILE = 0,
    parameter signed [31:0] DEPTH_CLEAR = 32'sh7fff_ffff,
    parameter integer ENABLE_FRAGMENT_PROBE = 1
) (
    input wire clk,
    input wire resetn,
    input wire tmu_clk,
    input wire tmu_resetn,

    input wire start,
    input wire [31:0] clear_color,
    input wire [63:0] target_base_addr,
    input wire [31:0] framebuffer_stride_bytes,
    input wire [63:0] tile_list_base_addr,
    input wire [TILE_INDEX_WIDTH-1:0] start_tile_index,
    input wire [TILE_X_WIDTH-1:0] start_tile_col,
    input wire [TILE_Y_WIDTH-1:0] start_tile_row,
    input wire [31:0] start_tile_count,
    input wire [31:0] start_tile_offset,
    input wire [TILE_PAGE_WORD_WIDTH-1:0] start_small_list_data,
    input wire [31:0] triangle_count,
    input wire fragment_probe_clear,
    input wire [31:0] fragment_probe_sequence,
    input wire fragment_probe_enable,
    input wire [10:0] fragment_probe_x,
    input wire [9:0] fragment_probe_y,

    input wire texture_cache_flush,
    output wire texture_req_valid,
    output wire texture_req_ready,
    output wire texture_rsp_valid,
    output wire texture_mem_read_req,
    output wire [ADDR_WIDTH-1:0] texture_mem_read_addr,
    input wire texture_mem_read_grant,
    input wire [DATA_WIDTH-1:0] texture_mem_read_rdata,
    input wire [1:0] texture_mem_read_rresp,
    input wire texture_mem_read_rvalid,
    output wire texture_mem_read_rready,
    output wire [31:0] texture_cache_debug_hits,
    output wire [31:0] texture_cache_debug_misses,
    output wire [31:0] texture_cache_debug_fills,
    output wire [31:0] texture_cache_debug_flushes,
    output wire [31:0] texture_cache_debug_mshr_allocations,
    output wire [31:0] texture_cache_debug_mshr_coalesces,
    output wire [31:0] texture_cache_debug_hit_under_miss_cycles,
    output wire [31:0] texture_cache_debug_mshr_max_occupancy,
    output wire [2:0] texture_inflight_level,

    output wire perspective_req_valid,
    output wire perspective_req_ready,
    output wire perspective_rsp_valid,

    output wire list_read_req,
    output wire [ADDR_WIDTH-1:0] list_read_addr,
    output wire [7:0] list_read_len,
    input wire list_read_grant,
    input wire [DATA_WIDTH-1:0] list_read_rdata,
    input wire [1:0] list_read_rresp,
    input wire list_read_rvalid,
    output wire list_read_rready,

    output wire setup_req,
    output wire [31:0] setup_req_triangle,
    input wire setup_grant,
    input wire [DATA_WIDTH-1:0] setup_rdata,
    input wire [1:0] setup_rresp,
    input wire setup_rlast,
    input wire setup_rvalid,

    output wire [M_AXI_ID_WIDTH-1:0] m_axi_awid,
    output wire [ADDR_WIDTH-1:0] m_axi_awaddr,
    output wire [7:0] m_axi_awlen,
    output wire [2:0] m_axi_awsize,
    output wire [1:0] m_axi_awburst,
    output wire m_axi_awlock,
    output wire [3:0] m_axi_awcache,
    output wire [2:0] m_axi_awprot,
    output wire [3:0] m_axi_awqos,
    output wire m_axi_awvalid,
    input wire m_axi_awready,

    output wire [DATA_WIDTH-1:0] m_axi_wdata,
    output wire [STRB_WIDTH-1:0] m_axi_wstrb,
    output wire m_axi_wlast,
    output wire m_axi_wvalid,
    input wire m_axi_wready,

    input wire [1:0] m_axi_bresp,
    input wire m_axi_bvalid,
    output wire m_axi_bready,

    output wire write_active,
    output wire tile_fetch_active,
    output wire raster_active,
    output reg busy,
    output reg done,
    output reg error,
    output reg [31:0] debug_error_code,
    output reg [31:0] debug_error_tri_index,
    output reg [31:0] debug_error_tile_index,
    output reg [31:0] debug_error_list_pos,
    output reg [31:0] debug_error_tile_list_end,
    output reg [31:0] debug_error_tile_count,
    output reg [31:0] debug_error_tile_offset,
    output reg [31:0] debug_error_axi_resp,
    output reg [31:0] debug_error_list_word,
    output reg [31:0] debug_error_list_read_addr,
    output reg [31:0] debug_error_setup_read_addr,
    output reg [31:0] debug_tiles_done,
    output reg [31:0] debug_nonempty_tiles,
    output reg [31:0] debug_busy_cycles,
    output reg [31:0] debug_raster_cycles,
    output reg [31:0] debug_writer_cycles,
    output reg [31:0] debug_aw_stall_cycles,
    output reg [31:0] debug_w_stall_cycles,
    output reg [1:0] debug_writer_last_bresp,
    output reg skipped_write,
    output wire tile_prefetch_current_hit,
    output wire tile_prefetch_next_hit,
    output wire tile_prefetch_request,
    output wire tile_prefetch_completion,
    output wire tile_prefetch_wait,
    output wire fragment_probe_result_valid,
    output wire [1215:0] fragment_probe_result_data
);

    // Each backend lane owns a local reset release point. This keeps the
    // raster-state and tile-page control enables physically local at 400 MHz
    // while preserving the external reset protocol and lane behavior.
    reg reset_release_q;
    (* max_fanout = 128 *) reg resetn_local_q;
    wire resetn_local = resetn_local_q;

    always @(posedge clk) begin
        if (!resetn) begin
            reset_release_q <= 1'b0;
            resetn_local_q <= 1'b0;
        end else begin
            reset_release_q <= 1'b1;
            resetn_local_q <= reset_release_q;
        end
    end

    // The BD proc_sys_reset output is already synchronous to tmu_clk. Keep the
    // lane-local release pipeline fully synchronous as well: using that
    // synchronous level on FDRE CLR pins created long recovery paths across
    // the 480 MHz TMU region after placement.
    (* ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *)
    reg tmu_reset_release_q;
    (* ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO", max_fanout = 128 *)
    reg tmu_resetn_local_q;
    wire tmu_resetn_local = tmu_resetn_local_q;

    always @(posedge tmu_clk) begin
        if (!tmu_resetn) begin
            tmu_reset_release_q <= 1'b0;
            tmu_resetn_local_q <= 1'b0;
        end else begin
            tmu_reset_release_q <= 1'b1;
            tmu_resetn_local_q <= tmu_reset_release_q;
        end
    end

    localparam integer TILE_PIXELS = TILE_WIDTH * TILE_HEIGHT;
    localparam integer TILE_BANK_PIXELS = TILE_PIXELS / 4;
    localparam integer TILE_PAGE_MAX_ENTRIES_INT = 14;
    localparam integer TILE_PAGE_ENTRY_BITS =
        TILE_PAGE_MAX_ENTRIES_INT * 32;
    localparam integer TILE_PAGE_LINK_WIDTH = 32;
    localparam integer TILE_PAGE_FINAL_BEAT_BASE =
        DATA_WIDTH * (TILE_PAGE_BEATS - 1);
    localparam integer TILE_PAGE_FINAL_COUNT_LSB =
        TILE_PAGE_ENTRY_BITS + TILE_PAGE_LINK_WIDTH -
        TILE_PAGE_FINAL_BEAT_BASE;
    localparam integer TILE_PAGE_FINAL_NEXT_LSB =
        TILE_PAGE_ENTRY_BITS - TILE_PAGE_FINAL_BEAT_BASE;
    localparam [1:0] TILE_PAGE_LAST_BEAT = TILE_PAGE_BEATS - 1;
    localparam [31:0] TILE_PAGE_NULL = 32'hffff_ffff;
    localparam [3:0] TILE_PAGE_MAX_ENTRIES = 4'd14;
    localparam [1:0] AXI_RESP_OKAY = 2'b00;
    localparam [3:0] TILE_LAST_X = TILE_WIDTH - 1;
    localparam [3:0] TILE_LAST_Y = TILE_HEIGHT - 1;
    localparam integer SETUP_RECORD_BEATS = 10;
    localparam integer SETUP_RECORD_STRIDE_SHIFT = 8;

    localparam [31:0] ERR_TILE_LIST_R = 32'd9;
    localparam [31:0] ERR_RASTER_SETUP_R = 32'd10;
    localparam [31:0] ERR_WRITER = 32'd11;
    localparam [31:0] ERR_TILE_LIST_TRI_INDEX = 32'd13;
    localparam [31:0] ERR_TEXTURE_R = 32'd16;

    localparam [3:0] B_IDLE = 4'd0;
    localparam [3:0] B_LIST_CHECK = 4'd1;
    localparam [3:0] B_LIST_AR = 4'd2;
    localparam [3:0] B_LIST_R = 4'd3;
    localparam [3:0] B_SETUP_REQ = 4'd4;
    localparam [3:0] B_SETUP_R = 4'd5;
    localparam [3:0] B_SETUP_APPLY = 4'd6;
    localparam [3:0] B_RASTER_START = 4'd7;
    localparam [3:0] B_RASTER_WAIT = 4'd8;
    localparam [3:0] B_NEXT_PRIM = 4'd9;
    localparam [3:0] B_WRITE_START = 4'd10;
    localparam [3:0] B_WRITE_WAIT = 4'd11;
    localparam [3:0] B_DONE = 4'd12;
    localparam [3:0] B_ERROR = 4'd13;
    localparam [3:0] B_LIST_APPLY = 4'd14;
    localparam [3:0] B_ERROR_CAPTURE = 4'd15;

    (* EXTRACT_ENABLE = "NO" *) reg [3:0] state;
    reg [TILE_INDEX_WIDTH-1:0] tile_index_q;
    reg [31:0] tile_count_q;
    reg [31:0] triangle_count_q;
    reg [31:0] tile_offset_q;
    reg tile_needs_write_q;
    reg [10:0] tile_x_base_q;
    reg [9:0] tile_y_base_q;
    reg setup_intersects_tile_q;
    reg [31:0] list_pos;
    reg [31:0] next_list_pos;
    reg [31:0] tile_list_end;
    reg tile_small_list;
    reg [TILE_PAGE_WORD_WIDTH-1:0] tile_small_list_data;
    wire [TILE_PAGE_WORD_WIDTH-1:0] tile_list_cache_data;
    wire tile_list_cache_valid;
    wire [31:0] tile_page_index;
    wire [31:0] tile_page_next;
    wire [3:0] tile_page_entry_count;
    reg [3:0] tile_page_entry_index;
    reg tile_page_last_entry_q;
    reg [31:0] tile_list_candidate_q;
    reg [31:0] tile_list_word;
    reg tile_list_word_in_range_q;
    reg [31:0] tri_index;
    (* DONT_TOUCH = "TRUE" *) reg setup_req_q;
    reg [31:0] setup_req_triangle_q;
    reg tile_page_advance;
    wire tile_page_prefetch_error;
    wire [1:0] tile_page_prefetch_error_resp;
    reg [4:0] pending_error_code;
    reg [1:0] pending_error_axi_resp;
    reg pending_error_writer_error_seen;
    reg pending_error_writer_error;
    reg pending_error_list_read_rvalid;
    reg pending_error_bvalid;
    reg [4:0] error_sample_code;
    reg [1:0] error_sample_axi_resp;

    reg [3:0] setup_fill_beat;
    // Terminate the shared setup-cache return network inside each backend.
    // The cache has no response backpressure, so this elastic boundary adds
    // one cycle without reducing its one-beat-per-cycle throughput. Keeping
    // the response register in the consumer hierarchy prevents the central
    // bank/lane mux from directly driving hundreds of setup register enables
    // spread across the device at 400 MHz.
    (* DONT_TOUCH = "TRUE" *) reg setup_rvalid_q;
    reg [DATA_WIDTH-1:0] setup_rdata_q;
    reg [1:0] setup_rresp_q;
    reg setup_rlast_q;

    reg [31:0] setup_color_reg;
    reg setup_texture_reg;
    reg [22:0] setup_pipeline_state_reg;
    reg [11:0] setup_texture_index_reg;
    reg [127:0] setup_texture_descriptor_reg;
    wire signed [31:0] texture_req_u0;
    wire signed [31:0] texture_req_v0;
    wire signed [31:0] texture_req_u1;
    wire signed [31:0] texture_req_v1;
    wire signed [31:0] texture_req_u2;
    wire signed [31:0] texture_req_v2;
    wire signed [31:0] texture_req_u3;
    wire signed [31:0] texture_req_v3;
    wire [3:0] texture_req_mask;
    wire texture_rsp_error;
    wire [31:0] texture_rsp_texel0;
    wire [31:0] texture_rsp_texel1;
    wire [31:0] texture_rsp_texel2;
    wire [31:0] texture_rsp_texel3;
    wire [31:0] texture_rsp_debug;
    wire texture_descriptor_ready;
    reg [15:0] setup_min_x_reg;
    reg [15:0] setup_min_y_reg;
    reg [15:0] setup_max_x_reg;
    reg [15:0] setup_max_y_reg;
    reg setup_visible_reg;
    reg signed [31:0] setup_a0_reg;
    reg signed [31:0] setup_b0_reg;
    reg signed [31:0] setup_c0_reg;
    reg signed [31:0] setup_a1_reg;
    reg signed [31:0] setup_b1_reg;
    reg signed [31:0] setup_c1_reg;
    reg signed [31:0] setup_a2_reg;
    reg signed [31:0] setup_b2_reg;
    reg signed [31:0] setup_c2_reg;
    reg signed [31:0] setup_z_dx_reg;
    reg signed [31:0] setup_z_dy_reg;
    reg signed [31:0] setup_z_c_reg;
    reg signed [31:0] setup_u_dx_reg;
    reg setup_precision_boost_reg;
    reg setup_color_fractional_reg;
    reg signed [31:0] setup_u_dy_reg;
    reg signed [31:0] setup_u_c_reg;
    reg signed [31:0] setup_v_dx_reg;
    reg signed [31:0] setup_v_dy_reg;
    reg signed [31:0] setup_v_c_reg;
    reg signed [31:0] setup_inv_w_dx_reg;
    reg signed [31:0] setup_inv_w_dy_reg;
    reg signed [31:0] setup_inv_w_c_reg;
    reg signed [15:0] setup_color_a_dx_reg;
    reg signed [15:0] setup_color_a_dy_reg;
    reg signed [31:0] setup_color_a_c_reg;
    reg signed [15:0] setup_color_r_dx_reg;
    reg signed [15:0] setup_color_r_dy_reg;
    reg signed [31:0] setup_color_r_c_reg;
    reg signed [15:0] setup_color_g_dx_reg;
    reg signed [15:0] setup_color_g_dy_reg;
    reg signed [31:0] setup_color_g_c_reg;
    reg signed [15:0] setup_color_b_dx_reg;
    reg signed [15:0] setup_color_b_dy_reg;
    reg signed [31:0] setup_color_b_c_reg;

    reg raster_lane_start;
    wire raster_lane_busy;
    wire raster_lane_done;
    wire raster_lane_error;
    wire [5:0] raster_tile_read_addr0;
    wire raster_tile_read_valid0;
    wire signed [31:0] raster_tile_read_depth0;
    wire [31:0] raster_tile_read_color0;
    wire [5:0] raster_tile_read_addr1;
    wire raster_tile_read_valid1;
    wire signed [31:0] raster_tile_read_depth1;
    wire [31:0] raster_tile_read_color1;
    wire [5:0] raster_tile_read_addr2;
    wire raster_tile_read_valid2;
    wire signed [31:0] raster_tile_read_depth2;
    wire [31:0] raster_tile_read_color2;
    wire [5:0] raster_tile_read_addr3;
    wire raster_tile_read_valid3;
    wire signed [31:0] raster_tile_read_depth3;
    wire [31:0] raster_tile_read_color3;
    wire raster_tile_write_en0;
    wire raster_tile_write_depth_en0;
    wire [5:0] raster_tile_write_addr0;
    wire signed [31:0] raster_tile_write_depth0;
    wire [31:0] raster_tile_write_color0;
    wire raster_tile_write_en1;
    wire raster_tile_write_depth_en1;
    wire [5:0] raster_tile_write_addr1;
    wire signed [31:0] raster_tile_write_depth1;
    wire [31:0] raster_tile_write_color1;
    wire raster_tile_write_en2;
    wire raster_tile_write_depth_en2;
    wire [5:0] raster_tile_write_addr2;
    wire signed [31:0] raster_tile_write_depth2;
    wire [31:0] raster_tile_write_color2;
    wire raster_tile_write_en3;
    wire raster_tile_write_depth_en3;
    wire [5:0] raster_tile_write_addr3;
    wire signed [31:0] raster_tile_write_depth3;
    wire [31:0] raster_tile_write_color3;
    wire raster_probe_result_valid;
    wire [31:0] raster_probe_result_status;
    wire raster_probe_result_output_enabled;
    wire raster_probe_result_textured;
    wire [1:0] raster_probe_result_pixel;
    wire [31:0] raster_probe_result_triangle;
    wire signed [31:0] raster_probe_result_u_over_w;
    wire signed [31:0] raster_probe_result_v_over_w;
    wire signed [31:0] raster_probe_result_inv_w;
    wire signed [31:0] raster_probe_result_u;
    wire signed [31:0] raster_probe_result_v;
    wire [31:0] raster_probe_result_texel;
    wire [31:0] raster_probe_result_primary;
    wire [31:0] raster_probe_result_destination;
    wire [31:0] raster_probe_result_final;
    wire signed [31:0] raster_probe_result_depth;
    wire [31:0] raster_probe_result_texture_debug;
    wire [31:0] raster_probe_result_pipeline_state;
    wire signed [31:0] raster_probe_result_stored_depth;
    wire [31:0] raster_probe_result_texture_index;
    wire signed [31:0] raster_probe_result_u_dx;
    wire signed [31:0] raster_probe_result_u_dy;
    wire signed [31:0] raster_probe_result_u_c;
    wire signed [31:0] raster_probe_result_v_dx;
    wire signed [31:0] raster_probe_result_v_dy;
    wire signed [31:0] raster_probe_result_v_c;

    wire watch_active, watch_rop_valid, watch_store_valid;
    wire [1:0] watch_bank;
    wire [5:0] watch_addr;
    wire [31:0] watch_rop_triangle, watch_rop_color, watch_rop_depth;
    wire [511:0] watch_rop_details;
    wire [31:0] raster_write_triangle;
    wire [127:0] watch_store_data;
    wire [3:0] writer_tile_valid_mask;
    wire writer_tile_capture;
    wire [7:0] writer_tile_read_index;
    wire [DATA_WIDTH-1:0] writer_tile_read_data;

    generate if (ENABLE_FRAGMENT_PROBE != 0) begin : pixel_capture
    mygpu_pixel_write_probe pixel_probe (
        .clk(clk), .resetn(resetn_local), .clear(fragment_probe_clear),
        .tile_start(state == B_IDLE && start), .tile_done(done), .tile_error(error),
        .enable(ENABLE_FRAGMENT_PROBE != 0 && fragment_probe_enable),
        .x(fragment_probe_x), .y(fragment_probe_y),
        .tile_col({{(7-TILE_X_WIDTH){1'b0}}, start_tile_col}),
        .tile_row({{(6-TILE_Y_WIDTH){1'b0}}, start_tile_row}),
        .tile_index({{(32-TILE_INDEX_WIDTH){1'b0}}, start_tile_index}),
        .sequence_id(fragment_probe_sequence),
        .active(watch_active), .bank(watch_bank), .bank_addr(watch_addr),
        .rop_valid(watch_rop_valid), .rop_triangle(watch_rop_triangle),
        .rop_color(watch_rop_color), .rop_depth(watch_rop_depth),
        .rop_details(watch_rop_details |
            (FURY_TMU_PROFILE != 0 ? (512'h8 << 32) : 512'd0)),
        .store_valid(watch_store_valid), .store_data(watch_store_data),
        .flush_capture(writer_tile_capture), .flush_index(writer_tile_read_index),
        .flush_data(writer_tile_read_data), .flush_valid_mask(writer_tile_valid_mask),
        .awvalid(m_axi_awvalid), .awready(m_axi_awready), .awaddr(m_axi_awaddr),
        .wvalid(m_axi_wvalid), .wready(m_axi_wready),
        .wdata(m_axi_wdata), .wstrb(m_axi_wstrb),
        .result_valid(fragment_probe_result_valid),
        .result_data(fragment_probe_result_data[703:0]),
        .result_details(fragment_probe_result_data[1215:704])
    );
    end else begin : no_pixel_capture
        assign watch_active = 1'b0;
        assign watch_bank = 2'd0;
        assign watch_addr = 6'd0;
        assign fragment_probe_result_valid = 1'b0;
        assign fragment_probe_result_data = 1216'd0;
    end endgenerate

    reg writer_start;
    wire writer_busy;
    wire writer_done;
    wire writer_error;
    reg writer_error_seen;
    wire [31:0] writer_aw_stall_cycles;
    wire [31:0] writer_w_stall_cycles;
    wire [1:0] writer_last_bresp;

    wire [10:0] tile_x_base = tile_x_base_q;
    wire [9:0] tile_y_base = tile_y_base_q;
    wire [10:0] tile_max_x_abs = tile_x_base + TILE_LAST_X;
    wire [9:0] tile_max_y_abs = tile_y_base + TILE_LAST_Y;
    wire setup_intersects_tile =
        setup_visible_reg &&
        setup_min_x_reg[10:0] <= tile_max_x_abs &&
        setup_max_x_reg[10:0] >= tile_x_base &&
        setup_min_y_reg[9:0] <= tile_max_y_abs &&
        setup_max_y_reg[9:0] >= tile_y_base;
    wire [10:0] tri_clip_min_x =
        setup_min_x_reg[10:0] > tile_x_base ?
            setup_min_x_reg[10:0] : tile_x_base;
    wire [10:0] tri_clip_max_x =
        setup_max_x_reg[10:0] < tile_max_x_abs ?
            setup_max_x_reg[10:0] : tile_max_x_abs;
    wire [9:0] tri_clip_min_y =
        setup_min_y_reg[9:0] > tile_y_base ?
            setup_min_y_reg[9:0] : tile_y_base;
    wire [9:0] tri_clip_max_y =
        setup_max_y_reg[9:0] < tile_max_y_abs ?
            setup_max_y_reg[9:0] : tile_max_y_abs;

    wire [31:0] tile_list_cached_entry =
        select_list_entry(tile_list_cache_data, tile_page_entry_index);
    wire [31:0] tile_list_small_entry =
        select_list_entry(tile_small_list_data, next_list_pos[3:0]);
    wire [31:0] tile_list_selected_entry = tile_small_list ?
        tile_list_small_entry : tile_list_cached_entry;

    // Select the next ID while the previous primitive is in setup or raster.
    // The first inline ID is available at start. DDR pages are selected in
    // LIST_AR/R when current_valid returns, including after page promotion.
    // At LIST_CHECK the same registered ID feeds both the word and its check.
    always @(posedge clk) begin
        tile_list_candidate_q <= (state == B_IDLE) ?
            start_small_list_data[31:0] : tile_list_selected_entry;
        tile_list_word <= tile_list_candidate_q;
        tile_list_word_in_range_q <= tile_list_candidate_q < triangle_count_q;
        if (state == B_LIST_CHECK)
            tile_page_last_entry_q <=
                tile_page_entry_index + 4'd1 >= tile_page_entry_count;
    end

    assign setup_req = setup_req_q;
    assign setup_req_triangle = setup_req_triangle_q;
    assign write_active = writer_busy || state == B_WRITE_START ||
        state == B_WRITE_WAIT;
    assign tile_fetch_active = state == B_LIST_AR || state == B_LIST_R ||
        state == B_SETUP_REQ || state == B_SETUP_R;
    assign raster_active = state == B_RASTER_START || state == B_RASTER_WAIT;

    wire tile_page_current_access =
        state == B_LIST_CHECK && !tile_small_list &&
        list_pos != tile_list_end && tile_list_cache_valid;

    // Capture the setup-cache command beside its producer. This preserves the
    // request/grant protocol while keeping the lane FSM decode out of the
    // four-bank cache arbitration and payload enables.
    always @(posedge clk) begin
        if (!resetn_local) begin
            setup_req_q <= 1'b0;
            setup_req_triangle_q <= 32'd0;
        end else if (state == B_LIST_APPLY &&
                     tile_list_word_in_range_q) begin
            setup_req_q <= 1'b1;
            setup_req_triangle_q <= tile_list_word;
        end else if (setup_grant || tile_page_prefetch_error ||
                     state == B_IDLE || state == B_ERROR_CAPTURE ||
                     state == B_ERROR) begin
            setup_req_q <= 1'b0;
        end
    end

    function [31:0] select_list_entry;
        input [TILE_PAGE_WORD_WIDTH-1:0] word;
        input [3:0] slot;
        begin
            case (slot)
                4'd0: select_list_entry = word[31:0];
                4'd1: select_list_entry = word[63:32];
                4'd2: select_list_entry = word[95:64];
                4'd3: select_list_entry = word[127:96];
                4'd4: select_list_entry = word[159:128];
                4'd5: select_list_entry = word[191:160];
                4'd6: select_list_entry = word[223:192];
                4'd7: select_list_entry = word[255:224];
                4'd8: select_list_entry = word[287:256];
                4'd9: select_list_entry = word[319:288];
                4'd10: select_list_entry = word[351:320];
                4'd11: select_list_entry = word[383:352];
                4'd12: select_list_entry = word[415:384];
                default: select_list_entry = word[447:416];
            endcase
        end
    endfunction

    mygpu_tile_page_prefetch #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .PAGE_BEATS(TILE_PAGE_BEATS),
        .PAGE_WORD_WIDTH(TILE_PAGE_WORD_WIDTH)
    ) tile_page_prefetch (
        .clk(clk),
        .resetn(resetn_local),
        .start(start),
        .enable(start_tile_count > 32'd14),
        .list_base_addr(tile_list_base_addr),
        .first_page_index(start_tile_offset),
        .advance_page(tile_page_advance),
        .current_access(tile_page_current_access),
        .current_valid(tile_list_cache_valid),
        .current_data(tile_list_cache_data),
        .current_page_index(tile_page_index),
        .current_next_page(tile_page_next),
        .current_entry_count(tile_page_entry_count),
        .list_read_req(list_read_req),
        .list_read_addr(list_read_addr),
        .list_read_len(list_read_len),
        .list_read_grant(list_read_grant),
        .list_read_rdata(list_read_rdata),
        .list_read_rresp(list_read_rresp),
        .list_read_rvalid(list_read_rvalid),
        .list_read_rready(list_read_rready),
        .current_hit_event(tile_prefetch_current_hit),
        .next_hit_event(tile_prefetch_next_hit),
        .request_event(tile_prefetch_request),
        .completion_event(tile_prefetch_completion),
        .wait_event(tile_prefetch_wait),
        .error(tile_page_prefetch_error),
        .error_resp(tile_page_prefetch_error_resp)
    );

    // Sample an error payload every clock instead of conditionally enabling
    // six diagnostic registers from every error branch in the lane FSM. The
    // payload selected in the detection cycle is consumed one cycle later in
    // B_ERROR_CAPTURE. This keeps list-position and page-decision logic out of
    // a shared clock-enable cone without changing error priority or contents.
    always @* begin
        error_sample_code = ERR_TILE_LIST_R[4:0];
        error_sample_axi_resp = tile_page_prefetch_error_resp;
        if (!tile_page_prefetch_error) begin
            case (state)
                B_LIST_CHECK: begin
                    error_sample_code = ERR_TILE_LIST_R[4:0];
                    error_sample_axi_resp = AXI_RESP_OKAY;
                end
                B_LIST_APPLY: begin
                    error_sample_code = ERR_TILE_LIST_TRI_INDEX[4:0];
                    error_sample_axi_resp = AXI_RESP_OKAY;
                end
                B_SETUP_R: begin
                    error_sample_code = ERR_RASTER_SETUP_R[4:0];
                    error_sample_axi_resp = setup_rresp_q;
                end
                B_RASTER_WAIT: begin
                    error_sample_code = ERR_TEXTURE_R[4:0];
                    error_sample_axi_resp = AXI_RESP_OKAY;
                end
                B_WRITE_WAIT: begin
                    error_sample_code = ERR_WRITER[4:0];
                    error_sample_axi_resp = writer_last_bresp;
                end
                default: begin
                    error_sample_code = ERR_TILE_LIST_R[4:0];
                    error_sample_axi_resp = AXI_RESP_OKAY;
                end
            endcase
        end
    end

    always @(posedge clk) begin
        pending_error_code <= error_sample_code;
        pending_error_axi_resp <= error_sample_axi_resp;
        pending_error_writer_error_seen <= writer_error_seen;
        pending_error_writer_error <= writer_error;
        pending_error_list_read_rvalid <= list_read_rvalid;
        pending_error_bvalid <= m_axi_bvalid;
    end

    task enter_lane_error;
        begin
            state <= B_ERROR_CAPTURE;
        end
    endtask

    mygpu_tile_store_bram #(
        .DATA_WIDTH(DATA_WIDTH),
        .DEPTH_CLEAR(DEPTH_CLEAR)
    ) tile_store (
        .clk(clk),
        .resetn(resetn_local),
        .clear_valid(state == B_IDLE && start),
        .clear_color(clear_color),
        .flush_mode(write_active),
        .raster_read_addr0(raster_tile_read_addr0),
        .raster_read_valid0(raster_tile_read_valid0),
        .raster_read_depth0(raster_tile_read_depth0),
        .raster_read_color0(raster_tile_read_color0),
        .raster_write_en0(raster_tile_write_en0),
        .raster_write_depth_en0(raster_tile_write_depth_en0),
        .raster_write_addr0(raster_tile_write_addr0),
        .raster_write_depth0(raster_tile_write_depth0),
        .raster_write_color0(raster_tile_write_color0),
        .raster_read_addr1(raster_tile_read_addr1),
        .raster_read_valid1(raster_tile_read_valid1),
        .raster_read_depth1(raster_tile_read_depth1),
        .raster_read_color1(raster_tile_read_color1),
        .raster_write_en1(raster_tile_write_en1),
        .raster_write_depth_en1(raster_tile_write_depth_en1),
        .raster_write_addr1(raster_tile_write_addr1),
        .raster_write_depth1(raster_tile_write_depth1),
        .raster_write_color1(raster_tile_write_color1),
        .raster_read_addr2(raster_tile_read_addr2),
        .raster_read_valid2(raster_tile_read_valid2),
        .raster_read_depth2(raster_tile_read_depth2),
        .raster_read_color2(raster_tile_read_color2),
        .raster_write_en2(raster_tile_write_en2),
        .raster_write_depth_en2(raster_tile_write_depth_en2),
        .raster_write_addr2(raster_tile_write_addr2),
        .raster_write_depth2(raster_tile_write_depth2),
        .raster_write_color2(raster_tile_write_color2),
        .raster_read_addr3(raster_tile_read_addr3),
        .raster_read_valid3(raster_tile_read_valid3),
        .raster_read_depth3(raster_tile_read_depth3),
        .raster_read_color3(raster_tile_read_color3),
        .raster_write_en3(raster_tile_write_en3),
        .raster_write_depth_en3(raster_tile_write_depth_en3),
        .raster_write_addr3(raster_tile_write_addr3),
        .raster_write_depth3(raster_tile_write_depth3),
        .raster_write_color3(raster_tile_write_color3),
        .flush_read_index(writer_tile_read_index),
        .flush_read_data(writer_tile_read_data),
        .flush_read_valid_mask(writer_tile_valid_mask),
        .watch_enable(watch_active), .watch_bank(watch_bank), .watch_addr(watch_addr),
        .write_triangle(raster_write_triangle),
        .watch_valid(watch_store_valid), .watch_data(watch_store_data)
    );

    // Keep the complete perspective-correction datapath inside this raster
    // lane. Only three handshake bits leave the lane for performance counters;
    // the wide quad payload no longer crosses the renderer hierarchy.
    wire signed [31:0] perspective_req_u_over_w0;
    wire signed [31:0] perspective_req_v_over_w0;
    wire signed [31:0] perspective_req_inv_w0;
    wire signed [31:0] perspective_req_u_over_w1;
    wire signed [31:0] perspective_req_v_over_w1;
    wire signed [31:0] perspective_req_inv_w1;
    wire signed [31:0] perspective_req_u_over_w2;
    wire signed [31:0] perspective_req_v_over_w2;
    wire signed [31:0] perspective_req_inv_w2;
    wire signed [31:0] perspective_req_u_over_w3;
    wire signed [31:0] perspective_req_v_over_w3;
    wire signed [31:0] perspective_req_inv_w3;
    wire perspective_rsp_error;
    wire signed [31:0] perspective_rsp_u0;
    wire signed [31:0] perspective_rsp_v0;
    wire signed [31:0] perspective_rsp_u1;
    wire signed [31:0] perspective_rsp_v1;
    wire signed [31:0] perspective_rsp_u2;
    wire signed [31:0] perspective_rsp_v2;
    wire signed [31:0] perspective_rsp_u3;
    wire signed [31:0] perspective_rsp_v3;
    wire perspective_tag_unused;

    mygpu_perspective_quad_stream #(
        .TAG_WIDTH(1),
        .FIFO_DEPTH(4)
    ) perspective_stream (
        .clk(clk),
        .resetn(resetn_local),
        .in_valid(perspective_req_valid),
        .in_ready(perspective_req_ready),
        .in_tag(1'b0),
        .in_u_over_w0(perspective_req_u_over_w0),
        .in_v_over_w0(perspective_req_v_over_w0),
        .in_inv_w0(perspective_req_inv_w0),
        .in_u_over_w1(perspective_req_u_over_w1),
        .in_v_over_w1(perspective_req_v_over_w1),
        .in_inv_w1(perspective_req_inv_w1),
        .in_u_over_w2(perspective_req_u_over_w2),
        .in_v_over_w2(perspective_req_v_over_w2),
        .in_inv_w2(perspective_req_inv_w2),
        .in_u_over_w3(perspective_req_u_over_w3),
        .in_v_over_w3(perspective_req_v_over_w3),
        .in_inv_w3(perspective_req_inv_w3),
        .out_valid(perspective_rsp_valid),
        .out_tag(perspective_tag_unused),
        .out_error(perspective_rsp_error),
        .out_u0(perspective_rsp_u0),
        .out_v0(perspective_rsp_v0),
        .out_u1(perspective_rsp_u1),
        .out_v1(perspective_rsp_v1),
        .out_u2(perspective_rsp_u2),
        .out_v2(perspective_rsp_v2),
        .out_u3(perspective_rsp_u3),
        .out_v3(perspective_rsp_v3)
    );

    // FuryGPU uses a texture domain faster than the raster core and crosses
    // complete requests/results through FIFOs. Keep the private cache and its
    // address/filter pipelines in the faster TMU domain; only the shared L2
    // and external memory scheduler remain in the GPU domain. The stable BD
    // uses 125/150 MHz and the Fury profile uses 400/480 MHz.
    mygpu_texture_clock_bridge #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .CACHE_INDEX_WIDTH(10),
        .FURY_PROFILE(FURY_TMU_PROFILE)
    ) texture_tmu (
        .gpu_clk(clk),
        .gpu_resetn(resetn_local),
        .tmu_clk(tmu_clk),
        .tmu_resetn(tmu_resetn_local),
        .flush(texture_cache_flush),
        .texture_descriptor(setup_texture_descriptor_reg),
        .descriptor_valid(state == B_SETUP_APPLY &&
                          setup_intersects_tile_q && setup_texture_reg),
        .descriptor_ready(texture_descriptor_ready),
        .req_valid(texture_req_valid),
        .req_ready(texture_req_ready),
        .req_mask(texture_req_mask),
        .req_u0(texture_req_u0),
        .req_v0(texture_req_v0),
        .req_u1(texture_req_u1),
        .req_v1(texture_req_v1),
        .req_u2(texture_req_u2),
        .req_v2(texture_req_v2),
        .req_u3(texture_req_u3),
        .req_v3(texture_req_v3),
        .rsp_valid(texture_rsp_valid),
        .rsp_error(texture_rsp_error),
        .rsp_texel0(texture_rsp_texel0),
        .rsp_texel1(texture_rsp_texel1),
        .rsp_texel2(texture_rsp_texel2),
        .rsp_texel3(texture_rsp_texel3),
        .rsp_debug(texture_rsp_debug),
        .mem_read_req(texture_mem_read_req),
        .mem_read_addr(texture_mem_read_addr),
        .mem_read_grant(texture_mem_read_grant),
        .mem_read_rdata(texture_mem_read_rdata),
        .mem_read_rresp(texture_mem_read_rresp),
        .mem_read_rvalid(texture_mem_read_rvalid),
        .mem_read_rready(texture_mem_read_rready),
        .debug_hits(texture_cache_debug_hits),
        .debug_misses(texture_cache_debug_misses),
        .debug_fills(texture_cache_debug_fills),
        .debug_flushes(texture_cache_debug_flushes),
        .debug_mshr_allocations(
            texture_cache_debug_mshr_allocations),
        .debug_mshr_coalesces(texture_cache_debug_mshr_coalesces),
        .debug_hit_under_miss_cycles(
            texture_cache_debug_hit_under_miss_cycles),
        .debug_mshr_max_occupancy(
            texture_cache_debug_mshr_max_occupancy)
    );

    mygpu_tile_raster_lane #(
        .ENABLE_WRITE_DETAILS(ENABLE_FRAGMENT_PROBE),
        .DEPTH_CLEAR(DEPTH_CLEAR),
        .TILE_READ_LATENCY(1),
        .VARYING_FRACTION_BITS(8),
        .EXTRA_PRECISION(FURY_TMU_PROFILE),
        .EXTERNAL_PERSPECTIVE(1),
        .PIPELINED_TEXTURE_QUEUE_READ(FURY_TMU_PROFILE)
    ) raster_lane (
        .clk(clk),
        .resetn(resetn_local),
        .start(raster_lane_start),
        .setup_color(setup_color_reg),
        .setup_texture_enable(setup_texture_reg),
        .setup_pipeline_state(setup_pipeline_state_reg),
        .setup_clear_color(clear_color),
        .clip_min_x_abs(tri_clip_min_x),
        .clip_max_x_abs(tri_clip_max_x),
        .clip_min_y_abs(tri_clip_min_y),
        .clip_max_y_abs(tri_clip_max_y),
        .setup_a0(setup_a0_reg),
        .setup_b0(setup_b0_reg),
        .setup_c0(setup_c0_reg),
        .setup_a1(setup_a1_reg),
        .setup_b1(setup_b1_reg),
        .setup_c1(setup_c1_reg),
        .setup_a2(setup_a2_reg),
        .setup_b2(setup_b2_reg),
        .setup_c2(setup_c2_reg),
        .setup_z_dx(setup_z_dx_reg),
        .setup_z_dy(setup_z_dy_reg),
        .setup_z_c(setup_z_c_reg),
        .setup_precision_boost(setup_precision_boost_reg),
        .setup_color_fractional(setup_color_fractional_reg),
        .setup_u_dx(setup_u_dx_reg),
        .setup_u_dy(setup_u_dy_reg),
        .setup_u_c(setup_u_c_reg),
        .setup_v_dx(setup_v_dx_reg),
        .setup_v_dy(setup_v_dy_reg),
        .setup_v_c(setup_v_c_reg),
        .setup_inv_w_dx(setup_inv_w_dx_reg),
        .setup_inv_w_dy(setup_inv_w_dy_reg),
        .setup_inv_w_c(setup_inv_w_c_reg),
        .setup_color_a_dx(setup_color_a_dx_reg),
        .setup_color_a_dy(setup_color_a_dy_reg),
        .setup_color_a_c(setup_color_a_c_reg),
        .setup_color_r_dx(setup_color_r_dx_reg),
        .setup_color_r_dy(setup_color_r_dy_reg),
        .setup_color_r_c(setup_color_r_c_reg),
        .setup_color_g_dx(setup_color_g_dx_reg),
        .setup_color_g_dy(setup_color_g_dy_reg),
        .setup_color_g_c(setup_color_g_c_reg),
        .setup_color_b_dx(setup_color_b_dx_reg),
        .setup_color_b_dy(setup_color_b_dy_reg),
        .setup_color_b_c(setup_color_b_c_reg),
        .probe_enable(1'b0),
        .write_watch_enable(watch_active), .write_watch_bank(watch_bank),
        .write_watch_addr(watch_addr), .write_watch_valid(watch_rop_valid),
        .write_watch_triangle(watch_rop_triangle), .write_watch_color(watch_rop_color),
        .write_watch_depth(watch_rop_depth), .tile_write_triangle(raster_write_triangle),
        .write_watch_details(watch_rop_details),
        .probe_x(fragment_probe_x),
        .probe_y(fragment_probe_y),
        .setup_triangle_index(tri_index),
        .setup_texture_index(setup_texture_index_reg),
        .texture_req_valid(texture_req_valid),
        .texture_req_ready(texture_req_ready),
        .texture_req_u0(texture_req_u0),
        .texture_req_v0(texture_req_v0),
        .texture_req_u1(texture_req_u1),
        .texture_req_v1(texture_req_v1),
        .texture_req_u2(texture_req_u2),
        .texture_req_v2(texture_req_v2),
        .texture_req_u3(texture_req_u3),
        .texture_req_v3(texture_req_v3),
        .texture_req_mask(texture_req_mask),
        .texture_rsp_valid(texture_rsp_valid),
        .texture_rsp_error(texture_rsp_error),
        .texture_rsp_texel0(texture_rsp_texel0),
        .texture_rsp_texel1(texture_rsp_texel1),
        .texture_rsp_texel2(texture_rsp_texel2),
        .texture_rsp_texel3(texture_rsp_texel3),
        .texture_rsp_debug(texture_rsp_debug),
        .perspective_req_valid(perspective_req_valid),
        .perspective_req_ready(perspective_req_ready),
        .perspective_req_u_over_w0(perspective_req_u_over_w0),
        .perspective_req_v_over_w0(perspective_req_v_over_w0),
        .perspective_req_inv_w0(perspective_req_inv_w0),
        .perspective_req_u_over_w1(perspective_req_u_over_w1),
        .perspective_req_v_over_w1(perspective_req_v_over_w1),
        .perspective_req_inv_w1(perspective_req_inv_w1),
        .perspective_req_u_over_w2(perspective_req_u_over_w2),
        .perspective_req_v_over_w2(perspective_req_v_over_w2),
        .perspective_req_inv_w2(perspective_req_inv_w2),
        .perspective_req_u_over_w3(perspective_req_u_over_w3),
        .perspective_req_v_over_w3(perspective_req_v_over_w3),
        .perspective_req_inv_w3(perspective_req_inv_w3),
        .perspective_rsp_valid(perspective_rsp_valid),
        .perspective_rsp_error(perspective_rsp_error),
        .perspective_rsp_u0(perspective_rsp_u0),
        .perspective_rsp_v0(perspective_rsp_v0),
        .perspective_rsp_u1(perspective_rsp_u1),
        .perspective_rsp_v1(perspective_rsp_v1),
        .perspective_rsp_u2(perspective_rsp_u2),
        .perspective_rsp_v2(perspective_rsp_v2),
        .perspective_rsp_u3(perspective_rsp_u3),
        .perspective_rsp_v3(perspective_rsp_v3),
        .tile_read_addr0(raster_tile_read_addr0),
        .tile_read_valid0(raster_tile_read_valid0),
        .tile_read_depth0(raster_tile_read_depth0),
        .tile_read_color0(raster_tile_read_color0),
        .tile_read_addr1(raster_tile_read_addr1),
        .tile_read_valid1(raster_tile_read_valid1),
        .tile_read_depth1(raster_tile_read_depth1),
        .tile_read_color1(raster_tile_read_color1),
        .tile_read_addr2(raster_tile_read_addr2),
        .tile_read_valid2(raster_tile_read_valid2),
        .tile_read_depth2(raster_tile_read_depth2),
        .tile_read_color2(raster_tile_read_color2),
        .tile_read_addr3(raster_tile_read_addr3),
        .tile_read_valid3(raster_tile_read_valid3),
        .tile_read_depth3(raster_tile_read_depth3),
        .tile_read_color3(raster_tile_read_color3),
        .tile_write_en0(raster_tile_write_en0),
        .tile_write_depth_en0(raster_tile_write_depth_en0),
        .tile_write_addr0(raster_tile_write_addr0),
        .tile_write_depth0(raster_tile_write_depth0),
        .tile_write_color0(raster_tile_write_color0),
        .tile_write_en1(raster_tile_write_en1),
        .tile_write_depth_en1(raster_tile_write_depth_en1),
        .tile_write_addr1(raster_tile_write_addr1),
        .tile_write_depth1(raster_tile_write_depth1),
        .tile_write_color1(raster_tile_write_color1),
        .tile_write_en2(raster_tile_write_en2),
        .tile_write_depth_en2(raster_tile_write_depth_en2),
        .tile_write_addr2(raster_tile_write_addr2),
        .tile_write_depth2(raster_tile_write_depth2),
        .tile_write_color2(raster_tile_write_color2),
        .tile_write_en3(raster_tile_write_en3),
        .tile_write_depth_en3(raster_tile_write_depth_en3),
        .tile_write_addr3(raster_tile_write_addr3),
        .tile_write_depth3(raster_tile_write_depth3),
        .tile_write_color3(raster_tile_write_color3),
        .probe_result_valid(raster_probe_result_valid),
        .probe_result_status(raster_probe_result_status),
        .probe_result_output_enabled(
            raster_probe_result_output_enabled),
        .probe_result_textured(raster_probe_result_textured),
        .probe_result_pixel(raster_probe_result_pixel),
        .probe_result_triangle(raster_probe_result_triangle),
        .probe_result_u_over_w(raster_probe_result_u_over_w),
        .probe_result_v_over_w(raster_probe_result_v_over_w),
        .probe_result_inv_w(raster_probe_result_inv_w),
        .probe_result_u(raster_probe_result_u),
        .probe_result_v(raster_probe_result_v),
        .probe_result_texel(raster_probe_result_texel),
        .probe_result_primary(raster_probe_result_primary),
        .probe_result_destination(raster_probe_result_destination),
        .probe_result_final(raster_probe_result_final),
        .probe_result_depth(raster_probe_result_depth),
        .probe_result_texture_debug(raster_probe_result_texture_debug),
        .probe_result_pipeline_state(raster_probe_result_pipeline_state),
        .probe_result_stored_depth(raster_probe_result_stored_depth),
        .probe_result_texture_index(raster_probe_result_texture_index),
        .probe_result_u_dx(raster_probe_result_u_dx),
        .probe_result_u_dy(raster_probe_result_u_dy),
        .probe_result_u_c(raster_probe_result_u_c),
        .probe_result_v_dx(raster_probe_result_v_dx),
        .probe_result_v_dy(raster_probe_result_v_dy),
        .probe_result_v_c(raster_probe_result_v_c),
        .debug_texture_inflight(texture_inflight_level),
        .busy(raster_lane_busy),
        .done(raster_lane_done),
        .error(raster_lane_error)
    );

    mygpu_framebuffer_writer #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .M_AXI_ID_WIDTH(M_AXI_ID_WIDTH),
        .TILE_WIDTH(TILE_WIDTH),
        .TILE_HEIGHT(TILE_HEIGHT),
        .AXI_PIXELS_PER_BEAT(AXI_PIXELS_PER_BEAT),
        .FB_STRIDE_BYTES(FB_STRIDE_BYTES),
        .STRB_WIDTH(STRB_WIDTH)
    ) writer (
        .clk(clk),
        .resetn(resetn_local),
        .start(writer_start),
        .target_base_addr(target_base_addr),
        .framebuffer_stride_bytes(framebuffer_stride_bytes),
        .tile_x_base(tile_x_base),
        .tile_y_base(tile_y_base),
        .tile_read_index(writer_tile_read_index),
        .tile_read_data(writer_tile_read_data),
        .tile_read_capture(writer_tile_capture),
        .busy(writer_busy),
        .done(writer_done),
        .error(writer_error),
        .m_axi_awid(m_axi_awid),
        .m_axi_awaddr(m_axi_awaddr),
        .m_axi_awlen(m_axi_awlen),
        .m_axi_awsize(m_axi_awsize),
        .m_axi_awburst(m_axi_awburst),
        .m_axi_awlock(m_axi_awlock),
        .m_axi_awcache(m_axi_awcache),
        .m_axi_awprot(m_axi_awprot),
        .m_axi_awqos(m_axi_awqos),
        .m_axi_awvalid(m_axi_awvalid),
        .m_axi_awready(m_axi_awready),
        .m_axi_wdata(m_axi_wdata),
        .m_axi_wstrb(m_axi_wstrb),
        .m_axi_wlast(m_axi_wlast),
        .m_axi_wvalid(m_axi_wvalid),
        .m_axi_wready(m_axi_wready),
        .m_axi_bresp(m_axi_bresp),
        .m_axi_bvalid(m_axi_bvalid),
        .m_axi_bready(m_axi_bready),
        .debug_aw_stall_cycles(writer_aw_stall_cycles),
        .debug_w_stall_cycles(writer_w_stall_cycles),
        .debug_last_bresp(writer_last_bresp)
    );

    always @(posedge clk) begin
        if (!resetn_local) begin
            setup_rvalid_q <= 1'b0;
        end else begin
            setup_rvalid_q <= setup_rvalid;
            if (setup_rvalid) begin
                setup_rdata_q <= setup_rdata;
                setup_rresp_q <= setup_rresp;
                setup_rlast_q <= setup_rlast;
            end
        end
    end

    // A backend start is the visibility boundary for the complete tile-job
    // payload. The FSM and busy token remain resettable, while these values
    // stay unchanged until the lane accepts its next job.
    always @(posedge clk) begin
        if (state == B_IDLE && start) begin
            tile_index_q <= start_tile_index;
            tile_count_q <= start_tile_count;
            triangle_count_q <= triangle_count;
            tile_offset_q <= start_tile_offset;
            tile_x_base_q <= {start_tile_col, 4'b0000};
            tile_y_base_q <= {start_tile_row, 4'b0000};
            tile_small_list_data <= start_small_list_data;
        end
    end

    // Error state is the visibility token for this diagnostic payload. Keep
    // the wide snapshot out of reset and out of the backend's main write mux;
    // B_ERROR_CAPTURE still occurs one cycle after an error is queued.
    always @(posedge clk) begin
        if (state == B_ERROR_CAPTURE) begin
            debug_error_code <= {27'd0, pending_error_code};
            debug_error_tri_index <= tri_index;
            debug_error_tile_index <=
                {{(32-TILE_INDEX_WIDTH){1'b0}}, tile_index_q};
            debug_error_list_pos <= list_pos;
            debug_error_tile_list_end <= tile_list_end;
            debug_error_tile_count <= tile_count_q;
            debug_error_tile_offset <= tile_offset_q;
            debug_error_axi_resp <= {
                27'd0,
                pending_error_writer_error_seen,
                pending_error_writer_error,
                pending_error_list_read_rvalid,
                pending_error_bvalid,
                pending_error_axi_resp
            };
            debug_error_list_word <= tile_list_word;
            debug_error_list_read_addr <= list_read_addr[31:0];
            debug_error_setup_read_addr <=
                32'h9100_0000 +
                (tri_index << SETUP_RECORD_STRIDE_SHIFT);
        end
    end

    // Setup coefficients are payload guarded by the setup-response state and
    // its valid beat. Keep their wide write ports independent of the backend
    // reset/FSM process so the shared response boundary terminates locally.
    always @(posedge clk) begin
        if (state == B_SETUP_R && setup_rvalid_q &&
            setup_rresp_q == AXI_RESP_OKAY) begin
            case (setup_fill_beat)
                4'd0: begin
                    setup_color_reg <= setup_rdata_q[31:0];
                    setup_min_x_reg <= setup_rdata_q[47:32];
                    setup_min_y_reg <= setup_rdata_q[63:48];
                    setup_max_x_reg <= setup_rdata_q[79:64];
                    setup_max_y_reg <= setup_rdata_q[95:80];
                    setup_visible_reg <= setup_rdata_q[96];
                    setup_texture_reg <= setup_rdata_q[97];
                    setup_pipeline_state_reg <= setup_rdata_q[120:98];
                end
                4'd1: begin
                    setup_a0_reg <= setup_rdata_q[31:0];
                    setup_b0_reg <= setup_rdata_q[63:32];
                    setup_c0_reg <= setup_rdata_q[95:64];
                    setup_a1_reg <= setup_rdata_q[127:96];
                end
                4'd2: begin
                    setup_b1_reg <= setup_rdata_q[31:0];
                    setup_c1_reg <= setup_rdata_q[63:32];
                    setup_a2_reg <= setup_rdata_q[95:64];
                    setup_b2_reg <= setup_rdata_q[127:96];
                end
                4'd3: begin
                    setup_c2_reg <= setup_rdata_q[31:0];
                    setup_z_dx_reg <= setup_rdata_q[63:32];
                    setup_z_dy_reg <= setup_rdata_q[95:64];
                    setup_z_c_reg <= setup_rdata_q[127:96];
                end
                4'd4: begin
                    setup_precision_boost_reg <= setup_rdata_q[108];
                    setup_color_fractional_reg <= setup_rdata_q[109];
                    setup_u_dx_reg <= setup_rdata_q[31:0];
                    setup_u_dy_reg <= setup_rdata_q[63:32];
                    setup_u_c_reg <= setup_rdata_q[95:64];
                    setup_texture_index_reg <= setup_rdata_q[107:96];
                end
                4'd5: begin
                    setup_v_dx_reg <= setup_rdata_q[31:0];
                    setup_v_dy_reg <= setup_rdata_q[63:32];
                    setup_v_c_reg <= setup_rdata_q[95:64];
                end
                4'd6: begin
                    setup_inv_w_dx_reg <= setup_rdata_q[31:0];
                    setup_inv_w_dy_reg <= setup_rdata_q[63:32];
                    setup_inv_w_c_reg <= setup_rdata_q[95:64];
                end
                4'd7: begin
                    setup_color_a_dx_reg <= setup_rdata_q[15:0];
                    setup_color_a_dy_reg <= setup_rdata_q[31:16];
                    setup_color_a_c_reg <= setup_rdata_q[63:32];
                    setup_color_r_dx_reg <= setup_rdata_q[79:64];
                    setup_color_r_dy_reg <= setup_rdata_q[95:80];
                    setup_color_r_c_reg <= setup_rdata_q[127:96];
                end
                4'd8: begin
                    setup_color_g_dx_reg <= setup_rdata_q[15:0];
                    setup_color_g_dy_reg <= setup_rdata_q[31:16];
                    setup_color_g_c_reg <= setup_rdata_q[63:32];
                    setup_color_b_dx_reg <= setup_rdata_q[79:64];
                    setup_color_b_dy_reg <= setup_rdata_q[95:80];
                    setup_color_b_c_reg <= setup_rdata_q[127:96];
                end
                default: begin
                    setup_texture_descriptor_reg <= setup_rdata_q;
                end
            endcase
        end
    end

    always @(posedge clk) begin
        if (!resetn_local) begin
            state <= B_IDLE;
            tile_needs_write_q <= 1'b0;
            setup_intersects_tile_q <= 1'b0;
            list_pos <= 32'd0;
            next_list_pos <= 32'd0;
            tile_list_end <= 32'd0;
            tile_small_list <= 1'b0;
            tile_page_entry_index <= 4'd0;
            tri_index <= 32'd0;
            tile_page_advance <= 1'b0;
            setup_fill_beat <= 4'd0;
            raster_lane_start <= 1'b0;
            writer_start <= 1'b0;
            writer_error_seen <= 1'b0;
            busy <= 1'b0;
            done <= 1'b0;
            error <= 1'b0;
            debug_tiles_done <= 32'd0;
            debug_nonempty_tiles <= 32'd0;
            debug_busy_cycles <= 32'd0;
            debug_raster_cycles <= 32'd0;
            debug_writer_cycles <= 32'd0;
            debug_aw_stall_cycles <= 32'd0;
            debug_w_stall_cycles <= 32'd0;
            debug_writer_last_bresp <= AXI_RESP_OKAY;
            skipped_write <= 1'b0;
        end else begin
            done <= 1'b0;
            skipped_write <= 1'b0;
            raster_lane_start <= 1'b0;
            writer_start <= 1'b0;
            tile_page_advance <= 1'b0;
            setup_intersects_tile_q <= setup_intersects_tile;
            if (writer_error) begin
                writer_error_seen <= 1'b1;
            end
            debug_aw_stall_cycles <= writer_aw_stall_cycles;
            debug_w_stall_cycles <= writer_w_stall_cycles;
            debug_writer_last_bresp <= writer_last_bresp;
            if (busy) begin
                debug_busy_cycles <= debug_busy_cycles + 32'd1;
                if (state == B_RASTER_START || state == B_RASTER_WAIT) begin
                    debug_raster_cycles <= debug_raster_cycles + 32'd1;
                end
                if (write_active) begin
                    debug_writer_cycles <= debug_writer_cycles + 32'd1;
                end
            end

            if (tile_page_prefetch_error &&
                state != B_IDLE && state != B_ERROR_CAPTURE &&
                state != B_ERROR) begin
                enter_lane_error;
            end else case (state)
                B_IDLE: begin
                    busy <= 1'b0;
                    writer_error_seen <= 1'b0;
                    if (start) begin
                        error <= 1'b0;
                        tile_needs_write_q <= start_tile_count != 32'd0;
                        list_pos <= 32'd0;
                        next_list_pos <= 32'd0;
                        tile_list_end <= start_tile_count;
                        tile_small_list <= start_tile_count <= 32'd14;
                        tile_page_entry_index <= 4'd0;
                        tri_index <= 32'd0;
                        setup_fill_beat <= 4'd0;
                        writer_error_seen <= 1'b0;
                        busy <= 1'b1;
                        state <= B_LIST_CHECK;
                        if (start_tile_count != 32'd0) begin
                            debug_nonempty_tiles <= debug_nonempty_tiles + 32'd1;
                        end
                    end
                end

                B_LIST_CHECK: begin
                    if (list_pos == tile_list_end) begin
                        if (tile_needs_write_q) begin
                            state <= B_WRITE_START;
                        end else begin
                            debug_tiles_done <= debug_tiles_done + 32'd1;
                            skipped_write <= 1'b1;
                            state <= B_DONE;
                        end
                    end else if (tile_page_advance) begin
                        // The prefetcher consumes this registered pulse on
                        // this edge. Its old current_valid/data still name the
                        // exhausted page; do not latch entry zero from it.
                        state <= B_LIST_CHECK;
                    end else if (tile_small_list) begin
                        next_list_pos <= list_pos + 32'd1;
                        state <= B_LIST_APPLY;
                    end else if (tile_page_index == TILE_PAGE_NULL) begin
                        enter_lane_error;
                    end else if (tile_list_cache_valid) begin
                        next_list_pos <= list_pos + 32'd1;
                        state <= B_LIST_APPLY;
                    end else begin
                        state <= B_LIST_AR;
                    end
                end

                B_LIST_APPLY: begin
                    tri_index <= tile_list_word;
                    // Preselect the successor, but keep the current page until
                    // this primitive retires. Errors still report list_pos.
                    if (!tile_small_list)
                        tile_page_entry_index <= tile_page_last_entry_q ?
                            4'd0 : tile_page_entry_index + 4'd1;
                    if (!tile_list_word_in_range_q) begin
                        enter_lane_error;
                    end else begin
                        state <= B_SETUP_REQ;
                    end
                end

                B_LIST_AR: begin
                    if (tile_list_cache_valid) begin
                        state <= B_LIST_CHECK;
                    end else begin
                        state <= B_LIST_R;
                    end
                end

                B_LIST_R: begin
                    if (tile_list_cache_valid) begin
                        tile_page_entry_index <= 4'd0;
                        state <= B_LIST_CHECK;
                    end
                end

                B_SETUP_REQ: begin
                    if (setup_grant) begin
                        setup_fill_beat <= 4'd0;
                        state <= B_SETUP_R;
                    end
                end

                B_SETUP_R: begin
                    if (setup_rvalid_q) begin
                        if (setup_rresp_q != AXI_RESP_OKAY) begin
                            enter_lane_error;
                        end else begin
                            if (setup_rlast_q ||
                                setup_fill_beat ==
                                    SETUP_RECORD_BEATS - 1) begin
                                setup_fill_beat <= 4'd0;
                                state <= B_SETUP_APPLY;
                            end else begin
                                setup_fill_beat <= setup_fill_beat + 4'd1;
                            end
                        end
                    end
                end

                B_SETUP_APPLY: begin
                    if (!setup_intersects_tile_q) begin
                        state <= B_NEXT_PRIM;
                    end else if (!setup_texture_reg ||
                                 texture_descriptor_ready) begin
                        state <= B_RASTER_START;
                    end
                end

                B_RASTER_START: begin
                    raster_lane_start <= 1'b1;
                    state <= B_RASTER_WAIT;
                end

                B_RASTER_WAIT: begin
                    if (raster_lane_done) begin
                        if (raster_lane_error) begin
                            enter_lane_error;
                        end else begin
                            state <= B_NEXT_PRIM;
                        end
                    end
                end

                B_NEXT_PRIM: begin
                    list_pos <= next_list_pos;
                    tile_page_advance <= !tile_small_list && tile_page_last_entry_q;
                    state <= B_LIST_CHECK;
                end

                B_WRITE_START: begin
                    writer_start <= 1'b1;
                    state <= B_WRITE_WAIT;
                end

                B_WRITE_WAIT: begin
                    if (writer_done) begin
                        if (writer_error_seen || writer_error) begin
                            enter_lane_error;
                        end else begin
                            debug_tiles_done <= debug_tiles_done + 32'd1;
                            state <= B_DONE;
                        end
                    end
                end

                B_DONE: begin
                    busy <= 1'b0;
                    done <= 1'b1;
                    state <= B_IDLE;
                end

                B_ERROR_CAPTURE: begin
                    // Error detection is intentionally separated from this
                    // wide diagnostic snapshot. Keeping it off the producer
                    // cycle prevents debug-only muxing from becoming a
                    // raster timing path while preserving the full context.
                    error <= 1'b1;
                    state <= B_ERROR;
                end

                B_ERROR: begin
                    busy <= 1'b0;
                    state <= B_IDLE;
                end

                default: begin
                    busy <= 1'b0;
                    state <= B_IDLE;
                end
            endcase
        end
    end
endmodule
