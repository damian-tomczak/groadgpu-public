`timescale 1ns / 1ps

module mygpu_streaming_tile_renderer #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer M_AXI_ID_WIDTH = 4,
    parameter integer TILE_WIDTH = 16,
    parameter integer TILE_HEIGHT = 16,
    parameter integer AXI_PIXELS_PER_BEAT = 4,
    parameter integer FB_WIDTH = 1280,
    parameter integer FB_HEIGHT = 720,
    parameter integer FB_STRIDE_BYTES = 5120,
    parameter integer STRB_WIDTH = DATA_WIDTH / 8,
    parameter integer RASTER_LANES = 4,
    parameter integer FURY_TMU_PROFILE = 0,
    parameter integer FURY_GEOMETRY_ONLY = FURY_TMU_PROFILE,
    // Standalone diagnostic simulations may enable observers. The core uses 0.
    parameter integer CORRUPTION_DIAGNOSTICS = 1,
    parameter signed [31:0] DEPTH_CLEAR = 32'sh7fff_ffff
) (
    input wire clk,
    input wire resetn,
    input wire tmu_clk,
    input wire tmu_resetn,

    input wire start,
    input wire [31:0] clear_color,
    input wire [63:0] target_base_addr,
    input wire [15:0] framebuffer_width,
    input wire [15:0] framebuffer_height,
    input wire [31:0] framebuffer_stride_bytes,
    input wire [63:0] vertex_base_addr,
    input wire vertex_extended_format,
    input wire [63:0] primitive_base_addr,
    input wire [31:0] vertex_count,
    input wire [31:0] triangle_count,
    input wire texture_enable,
    input wire [63:0] texture_descriptor_base_addr,
    input wire [31:0] texture_descriptor_count,
    input wire [31:0] texture_generation,
    input wire fragment_probe_enable,
    input wire fragment_probe_clear,
    input wire [10:0] fragment_probe_x,
    input wire [9:0] fragment_probe_y,

    // Direct geometry path: one header and three extended vertex records per
    // triangle.  This bypasses the historical transformed-geometry DDR pass.
    input wire geometry_stream_enable,
    input wire geometry_stream_valid,
    output wire geometry_stream_ready,
    input wire [1:0] geometry_stream_kind,
    input wire [255:0] geometry_stream_data,
    input wire geometry_stream_done,
    input wire geometry_stream_error,
    input wire geometry_trace_enable,

    output reg busy,
    output reg done,
    output reg error,
    output reg [31:0] fragment_probe_status,
    output reg [511:0] fragment_probe_details,
    output reg [31:0] fragment_probe_triangle,
    output reg signed [31:0] fragment_probe_u_over_w,
    output reg signed [31:0] fragment_probe_v_over_w,
    output reg signed [31:0] fragment_probe_inv_w,
    output reg signed [31:0] fragment_probe_u,
    output reg signed [31:0] fragment_probe_v,
    output reg [31:0] fragment_probe_texel,
    output reg [31:0] fragment_probe_primary,
    output reg [31:0] fragment_probe_destination,
    output reg [31:0] fragment_probe_final,
    output reg signed [31:0] fragment_probe_depth,
    output reg [31:0] fragment_probe_texture_debug,
    output reg [31:0] fragment_probe_pipeline_state,
    output reg [31:0] fragment_probe_texture_index,
    output reg signed [31:0] fragment_probe_u_dx,
    output reg signed [31:0] fragment_probe_u_dy,
    output reg signed [31:0] fragment_probe_u_c,
    output reg signed [31:0] fragment_probe_v_dx,
    output reg signed [31:0] fragment_probe_v_dy,
    output reg signed [31:0] fragment_probe_v_c,
    output reg [31:0] fragment_probe_reject_status,
    output reg [31:0] fragment_probe_reject_triangle,
    output reg [31:0] fragment_probe_reject_pipeline_state,
    output reg signed [31:0] fragment_probe_reject_incoming_depth,
    output reg signed [31:0] fragment_probe_reject_stored_depth,

    output wire [M_AXI_ID_WIDTH-1:0] m_axi_arid,
    output wire [ADDR_WIDTH-1:0] m_axi_araddr,
    output wire [7:0] m_axi_arlen,
    output wire [2:0] m_axi_arsize,
    output wire [1:0] m_axi_arburst,
    output wire m_axi_arlock,
    output wire [3:0] m_axi_arcache,
    output wire [2:0] m_axi_arprot,
    output wire [3:0] m_axi_arqos,
    output reg m_axi_arvalid,
    input wire m_axi_arready,

    input wire [M_AXI_ID_WIDTH-1:0] m_axi_rid,
    input wire [DATA_WIDTH-1:0] m_axi_rdata,
    input wire [1:0] m_axi_rresp,
    input wire m_axi_rlast,
    input wire m_axi_rvalid,
    output wire m_axi_rready,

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
    input wire frontend_m_axi_awready,

    output wire [DATA_WIDTH-1:0] m_axi_wdata,
    output wire [STRB_WIDTH-1:0] m_axi_wstrb,
    output wire m_axi_wlast,
    output wire m_axi_wvalid,
    input wire m_axi_wready,

    input wire [1:0] m_axi_bresp,
    input wire m_axi_bvalid,
    output wire m_axi_bready,

    output reg [31:0] debug_phase_input_fetch_cycles,
    output reg [31:0] debug_phase_setup_cycles,
    output reg [31:0] debug_phase_bin_cycles,
    output reg [31:0] debug_phase_clear_cycles,
    output reg [31:0] debug_phase_tile_fetch_cycles,
    output reg [31:0] debug_phase_raster_cycles,
    output reg [31:0] debug_phase_write_cycles,
    output reg [31:0] debug_phase_axi_read_stall_cycles,
    output reg [31:0] debug_phase_axi_write_stall_cycles,
    output reg [31:0] debug_varying_saturations,
    output reg [31:0] debug_error_code,
    output reg [31:0] debug_error_state,
    output reg [31:0] debug_error_tri_index,
    output reg [31:0] debug_error_tile_index,
    output reg [31:0] debug_error_iter_tile_index,
    output reg [31:0] debug_error_list_pos,
    output reg [31:0] debug_error_tile_list_end,
    output reg [31:0] debug_error_tile_count,
    output reg [31:0] debug_error_tile_offset,
    output reg [31:0] debug_error_tile_cursor,
    output reg [31:0] debug_error_prefix_sum,
    output reg [31:0] debug_error_axi_resp,
    output reg [31:0] debug_error_list_word,
    output reg [31:0] debug_error_list_read_addr,
    output reg [31:0] debug_error_setup_read_addr,
    output reg [31:0] debug_error_triangle_count,
    output reg [31:0] debug_tile_list_write_count,
    output reg [31:0] debug_error_tile_list_write_count,
    output reg [31:0] debug_last_tile_list_write_addr,
    output reg [31:0] debug_last_tile_list_write_word,
    output reg [31:0] debug_small_tile_count,
    output reg [31:0] debug_small_tile_entries,
    output reg [31:0] debug_ddr_tile_flush_count,
    output reg [31:0] debug_ddr_tile_fetch_count,
    output reg [31:0] debug_tile_hist_le4,
    output reg [31:0] debug_tile_hist_5_8,
    output reg [31:0] debug_tile_hist_9_16,
    output reg [31:0] debug_tile_hist_17_32,
    output reg [31:0] debug_tile_hist_gt32,
    output reg [31:0] debug_nonempty_tile_count,
    output reg [31:0] debug_tile_entry_total,
    output reg [31:0] debug_page_write_count,
    output reg [31:0] debug_page_alloc_count,
    output reg [31:0] debug_page_full_count,
    output reg [31:0] debug_page_partial_count,
    output reg [31:0] debug_lane0_tiles_dispatched,
    output reg [31:0] debug_lane1_tiles_dispatched,
    output reg [31:0] debug_lane2_tiles_dispatched,
    output reg [31:0] debug_lane3_tiles_dispatched,
    output reg [31:0] debug_lane0_tiles_done,
    output reg [31:0] debug_lane1_tiles_done,
    output reg [31:0] debug_lane2_tiles_done,
    output reg [31:0] debug_lane3_tiles_done,
    output reg [31:0] debug_lane0_busy_cycles,
    output reg [31:0] debug_lane1_busy_cycles,
    output reg [31:0] debug_lane2_busy_cycles,
    output reg [31:0] debug_lane3_busy_cycles,
    output reg [31:0] debug_lane0_wait_tile_fetch_cycles,
    output reg [31:0] debug_lane1_wait_tile_fetch_cycles,
    output reg [31:0] debug_lane2_wait_tile_fetch_cycles,
    output reg [31:0] debug_lane3_wait_tile_fetch_cycles,
    output reg [31:0] debug_lane0_wait_writeback_cycles,
    output reg [31:0] debug_lane1_wait_writeback_cycles,
    output reg [31:0] debug_lane2_wait_writeback_cycles,
    output reg [31:0] debug_lane3_wait_writeback_cycles,
    output reg [31:0] debug_lane0_raster_cycles,
    output reg [31:0] debug_lane1_raster_cycles,
    output reg [31:0] debug_lane2_raster_cycles,
    output reg [31:0] debug_lane3_raster_cycles,
    output reg [31:0] debug_lane0_writer_cycles,
    output reg [31:0] debug_lane1_writer_cycles,
    output reg [31:0] debug_lane2_writer_cycles,
    output reg [31:0] debug_lane3_writer_cycles,
    output reg [31:0] debug_lane0_aw_stall_cycles,
    output reg [31:0] debug_lane1_aw_stall_cycles,
    output reg [31:0] debug_lane2_aw_stall_cycles,
    output reg [31:0] debug_lane3_aw_stall_cycles,
    output reg [31:0] debug_lane0_w_stall_cycles,
    output reg [31:0] debug_lane1_w_stall_cycles,
    output reg [31:0] debug_lane2_w_stall_cycles,
    output reg [31:0] debug_lane3_w_stall_cycles,
    output reg [31:0] debug_rd_arb_lane0_grants,
    output reg [31:0] debug_rd_arb_lane1_grants,
    output reg [31:0] debug_rd_arb_lane2_grants,
    output reg [31:0] debug_rd_arb_lane3_grants,
    output reg [31:0] debug_wr_arb_lane0_grants,
    output reg [31:0] debug_wr_arb_lane1_grants,
    output reg [31:0] debug_wr_arb_lane2_grants,
    output reg [31:0] debug_wr_arb_lane3_grants,
    output reg [31:0] debug_arb_wait_cycles,
    output reg [31:0] debug_scheduler_max_outstanding,
    output reg [31:0] debug_tiles_processed,
    output reg [31:0] debug_empty_tiles,
    output reg [31:0] debug_nonempty_tiles,
    output reg [31:0] debug_lane0_skipped_write_tiles,
    output reg [31:0] debug_lane1_skipped_write_tiles,
    output reg [31:0] debug_lane2_skipped_write_tiles,
    output reg [31:0] debug_lane3_skipped_write_tiles,
    output reg [31:0] debug_fb_clear_bursts,
    output reg [31:0] debug_fb_clear_beats,
    // Reserved ABI words. The former duplicate speculative frontend was
    // removed; these stay tied to zero so existing debug readers remain valid.
    output wire [31:0] debug_frontend_prefetch_requests,
    output wire [31:0] debug_frontend_prefetch_hits,
    output wire [31:0] debug_frontend_prefetch_misses,
    output wire [31:0] debug_frontend_prefetch_completions,
    output wire [31:0] debug_frontend_prefetch_busy_cycles,
    output wire [31:0] debug_frontend_prefetch_wait_cycles,
    output wire [31:0] debug_frontend_prefetch_ar_stall_cycles,
    output wire [31:0] debug_frontend_prefetch_r_stall_cycles,
    output reg [31:0] debug_frontend_vertex_cache_hits,
    output reg [31:0] debug_frontend_vertex_cache_misses,
    output reg [31:0] debug_tile_prefetch_current_hits,
    output reg [31:0] debug_tile_prefetch_next_hits,
    output reg [31:0] debug_tile_prefetch_requests,
    output reg [31:0] debug_tile_prefetch_completions,
    output reg [31:0] debug_tile_prefetch_wait_cycles,
    output wire [31:0] debug_texture_cache_hits,
    output wire [31:0] debug_texture_cache_misses,
    output wire [31:0] debug_texture_cache_fills,
    output wire [31:0] debug_texture_cache_flushes,
    output wire [31:0] debug_texture_mshr_allocations,
    output wire [31:0] debug_texture_mshr_coalesces,
    output wire [31:0] debug_texture_hit_under_miss_cycles,
    output wire [31:0] debug_texture_mshr_max_occupancy,
    output wire [31:0] debug_texture_l2_hits,
    output wire [31:0] debug_texture_l2_misses,
    output wire [31:0] debug_texture_l2_fills,
    output wire [31:0] debug_texture_l2_flushes,
    output wire [31:0] debug_texture_l2_mem_reads,
    output wire [31:0] debug_texture_l2_bank_stalls,
    output wire [31:0] debug_texture_l2_max_outstanding,
    output wire [31:0] debug_texture_l2_parallel_cycles,
    output reg [31:0] debug_texture_context_sum_cycles,
    output reg [31:0] debug_texture_context_active_cycles,
    output reg [31:0] debug_texture_context_parallel_cycles,
    output reg [31:0] debug_texture_context_full_cycles,
    output reg [31:0] debug_texture_context_max_inflight,
    output wire [31:0] debug_setup_cache_hits,
    output wire [31:0] debug_setup_cache_misses,
    output wire [31:0] debug_setup_cache_fills,
    output wire [31:0] debug_setup_cache_coalesced,
    output wire [31:0] debug_perspective_requests,
    output wire [31:0] debug_perspective_req_stall_cycles,
    output wire [31:0] debug_perspective_rsp_wait_cycles,
    output wire [31:0] debug_texture_requests,
    output wire [31:0] debug_texture_req_stall_cycles,
    output wire [31:0] debug_texture_rsp_wait_cycles,
    output wire [31:0] debug_setup_req_stall_cycles,
    output wire [31:0] debug_setup_rsp_wait_cycles
);

    localparam integer TILE_COLUMNS = FB_WIDTH / TILE_WIDTH;
    localparam integer TILE_ROWS = FB_HEIGHT / TILE_HEIGHT;
    localparam integer TILE_COUNT = TILE_COLUMNS * TILE_ROWS;
    localparam integer TILE_X_WIDTH = $clog2(TILE_COLUMNS);
    localparam integer TILE_Y_WIDTH = $clog2(TILE_ROWS);
    localparam integer TILE_INDEX_WIDTH = $clog2(TILE_COUNT);
    localparam integer TILE_QUEUE_WIDTH =
        TILE_INDEX_WIDTH + TILE_X_WIDTH + TILE_Y_WIDTH;
    localparam integer SETUP_RECORD_BEATS = 10;
    localparam integer SETUP_RECORD_STRIDE_SHIFT = 8;
    localparam integer VERTEX_CACHE_ENTRIES = 4;
    localparam integer TEXTURE_DESCRIPTOR_CACHE_ENTRIES = 16;
    localparam integer PRETRANSFORMED_FRONTEND_ENABLED =
        FURY_GEOMETRY_ONLY == 0;
    localparam [31:0] PROBE_STATUS_VALID = 32'h0000_0001;
    localparam [31:0] PROBE_STATUS_COVERAGE_PASS = 32'h0020_0000;
    localparam [31:0] PROBE_STATUS_DEPTH_PASS = 32'h0040_0000;
    localparam [M_AXI_ID_WIDTH-1:0] BACKEND_LIST_READ_ID_BASE = 4'd4;
    localparam [M_AXI_ID_WIDTH-1:0] BACKEND_SETUP_READ_ID_BASE = 4'd0;
    localparam [M_AXI_ID_WIDTH-1:0] BACKEND_L2_READ_ID_BASE = 4'd8;

    localparam [ADDR_WIDTH-1:0] SETUP_BASE_ADDR =
        {{(ADDR_WIDTH-32){1'b0}}, 32'h9100_0000};
    localparam [ADDR_WIDTH-1:0] STREAM_TILE_LIST_BASE_ADDR =
        {{(ADDR_WIDTH-32){1'b0}}, 32'h9500_0000};
    localparam integer TILE_PAGE_BEATS = 4;
    localparam integer TILE_PAGE_WORD_WIDTH = DATA_WIDTH * TILE_PAGE_BEATS;
    localparam integer TILE_PAGE_ADDR_SHIFT = 6;
    localparam integer TILE_PAGE_MAX_ENTRIES_INT = 14;
    localparam integer TILE_PAGE_ENTRY_BITS =
        TILE_PAGE_MAX_ENTRIES_INT * 32;
    localparam integer TILE_PAGE_LINK_WIDTH = 32;
    localparam integer TILE_PAGE_META_WIDTH = 4 + TILE_PAGE_LINK_WIDTH;
    localparam integer TILE_PAGE_META_PAD_WIDTH =
        TILE_PAGE_WORD_WIDTH - TILE_PAGE_ENTRY_BITS - TILE_PAGE_META_WIDTH;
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
    localparam [TILE_INDEX_WIDTH-1:0] TILE_LAST = TILE_COUNT - 1;

    assign debug_frontend_prefetch_requests = 32'd0;
    assign debug_frontend_prefetch_hits = 32'd0;
    assign debug_frontend_prefetch_misses = 32'd0;
    assign debug_frontend_prefetch_completions = 32'd0;
    assign debug_frontend_prefetch_busy_cycles = 32'd0;
    assign debug_frontend_prefetch_wait_cycles = 32'd0;
    assign debug_frontend_prefetch_ar_stall_cycles = 32'd0;
    assign debug_frontend_prefetch_r_stall_cycles = 32'd0;

    reg [TILE_X_WIDTH-1:0] active_tile_columns;
    reg [TILE_INDEX_WIDTH-1:0] active_tile_last;
    reg [TILE_X_WIDTH-1:0] launch_tile_columns_q;
    reg [TILE_Y_WIDTH-1:0] launch_tile_rows_q;
    reg [TILE_INDEX_WIDTH-1:0] launch_tile_count_q;
    wire launch_tile_count_valid;
    wire [TILE_X_WIDTH+TILE_Y_WIDTH-1:0]
        launch_tile_count_product;
    reg [15:0] framebuffer_width_q;
    reg [15:0] framebuffer_height_q;
    reg [31:0] framebuffer_stride_bytes_q;

    localparam [6:0] ST_IDLE = 7'd0;
    localparam [6:0] ST_CLEAR_META = 7'd1;
    localparam [6:0] ST_FB_CLEAR_WAIT = 7'd2;
    localparam [6:0] ST_CONFIG_VALIDATE = 7'd3;
    localparam [6:0] ST_PASS1_PRIM_AR = 7'd4;
    localparam [6:0] ST_PASS1_PRIM_R = 7'd5;
    localparam [6:0] ST_PASS1_V0_AR = 7'd6;
    localparam [6:0] ST_PASS1_V0_R = 7'd7;
    localparam [6:0] ST_PASS1_V1_AR = 7'd8;
    localparam [6:0] ST_PASS1_V1_R = 7'd9;
    localparam [6:0] ST_PASS1_V2_AR = 7'd10;
    localparam [6:0] ST_PASS1_V2_R = 7'd11;
    localparam [6:0] ST_SETUP_START = 7'd12;
    localparam [6:0] ST_SETUP_WAIT = 7'd13;
    localparam [6:0] ST_SETUP_WRITE_AW = 7'd14;
    localparam [6:0] ST_SETUP_WRITE_W = 7'd15;
    localparam [6:0] ST_SETUP_WRITE_B = 7'd16;
    localparam [6:0] ST_BIN_LIST_AW = 7'd19;
    localparam [6:0] ST_BIN_LIST_W = 7'd20;
    localparam [6:0] ST_BIN_LIST_B = 7'd21;
    localparam [6:0] ST_BIN_CURSOR_READ = 7'd22;
    localparam [6:0] ST_BIN_LIST_NEXT_TILE = 7'd24;
    localparam [6:0] ST_PASS1_VERTEX_CACHE_WAIT = 7'd25;
    localparam [6:0] ST_NEXT_TRI = 7'd26;
    localparam [6:0] ST_TILE_CLEAR = 7'd27;
    localparam [6:0] ST_TILE_META_READ = 7'd28;
    localparam [6:0] ST_TILE_META_LOAD = 7'd29;
    localparam [6:0] ST_SETUP_RECORD_CONSUME = 7'd37;
    localparam [6:0] ST_DONE = 7'd42;
    localparam [6:0] ST_PREFIX_READ = 7'd43;
    localparam [6:0] ST_PREFIX_WRITE = 7'd44;
    localparam [6:0] ST_BIN_FINALIZE = 7'd45;
    localparam [6:0] ST_BIN_APPEND = 7'd48;
    localparam [6:0] ST_FLUSH_PARTIAL_READ = 7'd49;
    localparam [6:0] ST_FLUSH_PARTIAL_CHECK = 7'd50;
    localparam [6:0] ST_FLUSH_PARTIAL_AW = 7'd51;
    localparam [6:0] ST_FLUSH_PARTIAL_W = 7'd52;
    localparam [6:0] ST_FLUSH_PARTIAL_B = 7'd53;
    localparam [6:0] ST_FLUSH_PARTIAL_NEXT = 7'd54;
    localparam [6:0] ST_PASS1_VERTEX_VALIDATE = 7'd55;
    localparam [6:0] ST_BIN_DEFERRED_COMMIT = 7'd59;
    localparam [6:0] ST_WC_FLUSH_AW = 7'd60;
    localparam [6:0] ST_WC_FLUSH_W = 7'd61;
    localparam [6:0] ST_WC_FLUSH_B = 7'd62;
    localparam [6:0] ST_BIN_LIST_COMMIT_PAGE = 7'd63;
    localparam [6:0] ST_FLUSH_PARTIAL_COMMIT_PAGE = 7'd64;
    localparam [6:0] ST_TILE_QUEUE_READ = 7'd65;
    localparam [6:0] ST_TILE_QUEUE_LOAD = 7'd66;
    localparam [6:0] ST_PASS1_DESC_AR = 7'd67;
    localparam [6:0] ST_PASS1_DESC_R = 7'd68;
    localparam [6:0] ST_PASS1_V0_ATTR_AR = 7'd69;
    localparam [6:0] ST_PASS1_V0_ATTR_R = 7'd70;
    localparam [6:0] ST_PASS1_V1_ATTR_AR = 7'd71;
    localparam [6:0] ST_PASS1_V1_ATTR_R = 7'd72;
    localparam [6:0] ST_PASS1_V2_ATTR_AR = 7'd73;
    localparam [6:0] ST_PASS1_V2_ATTR_R = 7'd74;
    localparam [6:0] ST_PAGE_LINK_AW = 7'd75;
    localparam [6:0] ST_PAGE_LINK_W = 7'd76;
    localparam [6:0] ST_PAGE_LINK_B = 7'd77;
    localparam [6:0] ST_BIN_CURSOR_WAIT = 7'd80;
    localparam [6:0] ST_PREFIX_WAIT = 7'd81;
    localparam [6:0] ST_FLUSH_PARTIAL_WAIT = 7'd82;
    localparam [6:0] ST_TILE_META_WAIT = 7'd83;
    localparam [6:0] ST_TILE_META_DISPATCH = 7'd84;
    localparam [6:0] ST_TILE_QUEUE_DECODE = 7'd85;
    localparam [6:0] ST_FLUSH_PARTIAL_DECODE = 7'd86;
    localparam [6:0] ST_PASS1_DESC_CACHE_CHECK = 7'd88;
    localparam [6:0] ST_PASS1_PRIM_DECODE = 7'd89;
    localparam [6:0] ST_STREAM_HEADER = 7'd90;
    localparam [6:0] ST_STREAM_HEADER_DECODE = 7'd91;
    localparam [6:0] ST_STREAM_DESC_CACHE_CHECK = 7'd92;
    localparam [6:0] ST_STREAM_DESC_AR = 7'd93;
    localparam [6:0] ST_STREAM_DESC_R = 7'd94;
    localparam [6:0] ST_STREAM_V0 = 7'd95;
    localparam [6:0] ST_STREAM_V1 = 7'd96;
    localparam [6:0] ST_STREAM_V2 = 7'd97;
    localparam [6:0] ST_FLUSH_PARTIAL_COMMIT = 7'd98;
    localparam [6:0] ST_PASS1_DESC_VALIDATE = 7'd99;
    localparam [6:0] ST_PASS1_DESC_COMMIT = 7'd100;
    localparam [6:0] ST_STREAM_DESC_VALIDATE = 7'd101;
    localparam [6:0] ST_STREAM_DESC_COMMIT = 7'd102;
    localparam [6:0] ST_GEOMETRY_TRACE_START = 7'd103;
    localparam [6:0] ST_GEOMETRY_TRACE_WAIT = 7'd104;
    localparam [6:0] ST_STREAM_COMMIT = 7'd105;

    localparam [31:0] ERR_PASS1_PRIM_R = 32'd1;
    localparam [31:0] ERR_PASS1_VERTEX_INDEX = 32'd2;
    localparam [31:0] ERR_PASS1_V0_R = 32'd3;
    localparam [31:0] ERR_PASS1_V1_R = 32'd4;
    localparam [31:0] ERR_PASS1_V2_R = 32'd5;
    localparam [31:0] ERR_SETUP_WRITE_B = 32'd6;
    localparam [31:0] ERR_BIN_LIST_B = 32'd7;
    localparam [31:0] ERR_GEOMETRY_STREAM = 32'd8;
    localparam [31:0] ERR_STATE_DEFAULT = 32'd12;
    localparam [31:0] ERR_TILE_LIST_FLUSH_B = 32'd14;
    localparam [31:0] ERR_FRAMEBUFFER_CLEAR = 32'd15;
    localparam [31:0] ERR_TEXTURE_R = 32'd16;
    localparam [31:0] ERR_TEXTURE_DESCRIPTOR = 32'd17;
    localparam [31:0] ERR_TILE_LIST_LINK_B = 32'd18;
    localparam [31:0] ERR_GEOMETRY_TRACE_B = 32'd19;

    // The binary phase state feeds many local decoders. Constrain synthesis
    // replication so each copy remains local instead of spanning the renderer.
    (* EXTRACT_ENABLE = "NO", max_fanout = 16 *) reg [6:0] state;
    reg m_axi_rready_q;
    wire frontend_axi_rready;
    wire [M_AXI_ID_WIDTH-1:0] frontend_m_axi_rid;
    wire [DATA_WIDTH-1:0] frontend_m_axi_rdata;
    wire [1:0] frontend_m_axi_rresp;
    wire frontend_m_axi_rlast;
    wire frontend_m_axi_rvalid;
    reg [31:0] tri_index;
    reg [ADDR_WIDTH-1:0] setup_last_read_addr;
    reg [31:0] list_alloc_index;
    reg [31:0] page_alloc_index;
    reg [ADDR_WIDTH-1:0] page_write_base_addr;
    reg [31:0] tile_count_read;
    reg [31:0] tile_offset_read;
    reg [31:0] tile_tail_read;
    reg [31:0] tile_cursor_read;
    reg [31:0] committed_page_head_q;
    reg [31:0] committed_page_tail_q;
    reg committed_page_patch_valid_q;
    reg [31:0] committed_page_patch_page_q;
    reg [31:0] committed_page_patch_next_q;
    reg flush_partial_nonempty_q;
    reg flush_partial_write_page_q;
    reg [TILE_INDEX_WIDTH-1:0] flush_partial_queue_waddr_q;
    reg [TILE_INDEX_WIDTH:0] flush_partial_queue_count_next_q;
    reg [31:0] flush_partial_page_alloc_index_q;
    reg [ADDR_WIDTH-1:0] flush_partial_page_base_addr_q;
    reg [TILE_INDEX_WIDTH-1:0] meta_index;
    reg [TILE_INDEX_WIDTH-1:0] tile_index;
    reg [TILE_X_WIDTH-1:0] meta_tile_x;
    reg [TILE_Y_WIDTH-1:0] meta_tile_y;
    reg [TILE_X_WIDTH-1:0] tile_col;
    reg [TILE_Y_WIDTH-1:0] tile_row;
    reg setup_start;
    reg bin_commit_new_beat;
    reg [3:0] setup_write_beat;
    reg [TILE_PAGE_WORD_WIDTH-1:0] pending_word_read;
    reg [1:0] page_write_beat;
    reg wc_valid;
    reg [2:0] wc_count;
    reg [2:0] wc_windex;
    reg [6:0] wc_return_state;
    reg [31:0] wc_error_code;
    reg [ADDR_WIDTH-1:0] wc_base_addr;
    reg [DATA_WIDTH-1:0] wc_data0;
    reg [DATA_WIDTH-1:0] wc_data1;
    reg [DATA_WIDTH-1:0] wc_data2;
    reg [DATA_WIDTH-1:0] wc_data3;
    reg [STRB_WIDTH-1:0] wc_strb0;
    reg [STRB_WIDTH-1:0] wc_strb1;
    reg [STRB_WIDTH-1:0] wc_strb2;
    reg [STRB_WIDTH-1:0] wc_strb3;
    reg [31:0] link_patch_page;
    reg [31:0] link_patch_next;
    reg [6:0] link_return_state;
    reg geometry_stream_mode_q;
    reg geometry_trace_enable_q;
    reg [255:0] geometry_trace_header_q;
    reg [255:0] geometry_trace_vertex0_q;
    reg [255:0] geometry_trace_vertex1_q;
    reg [255:0] geometry_trace_vertex2_q;
    reg [31:0] active_triangle_count_q;
    reg [ADDR_WIDTH-1:0] tile_list_base_addr_q;

    reg fb_clear_start;
    reg fb_clear_done_seen;
    reg fb_clear_error_seen;
    reg frontend_b_event_valid;
    reg [1:0] frontend_b_event_resp;
    reg debug_error_frozen;
    reg error_capture_valid;
    reg [4:0] error_capture_code;
    reg [1:0] error_capture_resp;
    reg error_capture_backend;
    reg [31:0] error_capture_backend_axi_resp;
    reg error_capture_bvalid_q;
    reg error_capture_rvalid_q;
    reg error_pending_q;

    wire [31:0] tile_metadata_count_rdata;
    wire [31:0] tile_metadata_offset_rdata;
    wire [31:0] tile_metadata_tail_rdata;
    wire [31:0] tile_metadata_cursor_rdata;
    reg [1:0] tile_metadata_wait_q;

    reg [15:0] prim_i0;
    reg [15:0] prim_i1;
    reg [15:0] prim_i2;
    reg [DATA_WIDTH-1:0] prim_response_data_q;
    reg [1:0] prim_response_resp_q;
    reg [DATA_WIDTH-1:0] descriptor_response_data_q;
    reg [1:0] descriptor_response_resp_q;
    reg descriptor_response_valid_q;
    reg prim_texture_descriptor_invalid_q;
    reg [31:0] prim_color;
    reg prim_texture_enable;
    reg [22:0] prim_pipeline_state;
    reg [11:0] prim_texture_descriptor_index;
    reg [127:0] prim_texture_descriptor;
    reg prim_texture_descriptor_cache_hit_q;
    reg [127:0] prim_texture_descriptor_cache_data_q;
    reg [11:0] texture_descriptor_lookup_index_q;
    reg signed [15:0] v0_x;
    reg signed [15:0] v0_y;
    reg signed [31:0] v0_z;
    reg [15:0] v0_u;
    reg [15:0] v0_v;
    reg signed [31:0] v0_u_over_w;
    reg [51:0] v0_fraction;
    reg signed [31:0] v0_v_over_w;
    reg signed [31:0] v0_inv_w;
    reg [31:0] v0_color;
    reg signed [15:0] v1_x;
    reg signed [15:0] v1_y;
    reg signed [31:0] v1_z;
    reg [15:0] v1_u;
    reg [15:0] v1_v;
    reg signed [31:0] v1_u_over_w;
    reg [51:0] v1_fraction;
    reg signed [31:0] v1_v_over_w;
    reg signed [31:0] v1_inv_w;
    reg [31:0] v1_color;
    reg signed [15:0] v2_x;
    reg signed [15:0] v2_y;
    reg signed [31:0] v2_z;
    reg [15:0] v2_u;
    reg [15:0] v2_v;
    reg signed [31:0] v2_u_over_w;
    reg [51:0] v2_fraction;
    reg signed [31:0] v2_v_over_w;
    reg signed [31:0] v2_inv_w;
    reg [31:0] v2_color;
    reg [127:0] vertex_read_low;

    reg debug_frontend_vertex_cache_hit_event_q;
    reg debug_frontend_vertex_cache_miss_event_q;

    reg vertex_cache_valid [0:VERTEX_CACHE_ENTRIES-1];
    reg [15:0] vertex_cache_tag [0:VERTEX_CACHE_ENTRIES-1];
    reg [255:0] vertex_cache_data [0:VERTEX_CACHE_ENTRIES-1];
    reg [1:0] vertex_cache_replace;
    reg vertex_cache_fill_valid;
    reg [1:0] vertex_cache_fill_slot;
    reg [15:0] vertex_cache_fill_index;
    reg vertex_cache_fill_extended;
    reg [127:0] vertex_cache_fill_rdata_q;
    reg [127:0] vertex_cache_fill_low_q;
    reg vertex_cache_lookup_valid_q;
    reg [15:0] prim_i0_cache_index_q;
    reg [15:0] prim_i1_cache_index_q;
    reg [15:0] prim_i2_cache_index_q;
    reg prim_i0_cache_hit_q;
    reg prim_i1_cache_hit_q;
    reg prim_i2_cache_hit_q;
    reg [255:0] prim_i0_cache_data_q;
    reg [255:0] prim_i1_cache_data_q;
    reg [255:0] prim_i2_cache_data_q;
    reg prim_vertex_index_error_q;

    reg setup_visible_reg;
    reg [31:0] setup_color_reg;
    reg setup_texture_reg;
    reg [22:0] setup_pipeline_state_reg;
    reg [11:0] setup_texture_index_reg;
    reg [127:0] setup_texture_descriptor_reg;
    reg [15:0] setup_min_x_reg;
    reg [15:0] setup_min_y_reg;
    reg [15:0] setup_max_x_reg;
    reg [15:0] setup_max_y_reg;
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
    reg setup_geom_done_seen;
    reg setup_varying_done_seen;
    reg setup_record_valid;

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

    function [TILE_PAGE_WORD_WIDTH-1:0] insert_list_entry;
        input [TILE_PAGE_WORD_WIDTH-1:0] word;
        input [3:0] slot;
        input [31:0] entry;
        begin
            insert_list_entry = word;
            case (slot)
                4'd0: insert_list_entry[31:0] = entry;
                4'd1: insert_list_entry[63:32] = entry;
                4'd2: insert_list_entry[95:64] = entry;
                4'd3: insert_list_entry[127:96] = entry;
                4'd4: insert_list_entry[159:128] = entry;
                4'd5: insert_list_entry[191:160] = entry;
                4'd6: insert_list_entry[223:192] = entry;
                4'd7: insert_list_entry[255:224] = entry;
                4'd8: insert_list_entry[287:256] = entry;
                4'd9: insert_list_entry[319:288] = entry;
                4'd10: insert_list_entry[351:320] = entry;
                4'd11: insert_list_entry[383:352] = entry;
                4'd12: insert_list_entry[415:384] = entry;
                default: insert_list_entry[447:416] = entry;
            endcase
        end
    endfunction

    function [DATA_WIDTH-1:0] select_page_beat;
        input [TILE_PAGE_WORD_WIDTH-1:0] word;
        input [1:0] beat;
        begin
            case (beat)
                2'd0: select_page_beat = word[127:0];
                2'd1: select_page_beat = word[255:128];
                2'd2: select_page_beat = word[383:256];
                default: select_page_beat = word[511:384];
            endcase
        end
    endfunction

    function [TILE_INDEX_WIDTH-1:0] tile_index_for;
        input [TILE_X_WIDTH-1:0] x;
        input [TILE_Y_WIDTH-1:0] y;
        reg [TILE_INDEX_WIDTH-1:0] y_ext;
        reg [TILE_INDEX_WIDTH-1:0] x_ext;
        begin
            y_ext = {{(TILE_INDEX_WIDTH-TILE_Y_WIDTH){1'b0}}, y};
            x_ext = {{(TILE_INDEX_WIDTH-TILE_X_WIDTH){1'b0}}, x};
            // Metadata RAM uses the physical tile-row pitch, independently of
            // the active framebuffer width. The old y*80 expression survived
            // the 1280-to-640 Fury render-size change and aliased rows whenever
            // the runtime framebuffer was narrower than the maximum.
            if (TILE_COLUMNS == 40)
                tile_index_for = (y_ext << 5) + (y_ext << 3) + x_ext;
            else
                tile_index_for = y_ext * TILE_COLUMNS + x_ext;
        end
    endfunction

    reg [TILE_X_WIDTH-1:0] bbox_min_tile_x;
    reg [TILE_X_WIDTH-1:0] bbox_max_tile_x;
    reg [TILE_Y_WIDTH-1:0] bbox_min_tile_y;
    reg [TILE_Y_WIDTH-1:0] bbox_max_tile_y;
    reg [TILE_X_WIDTH-1:0] iter_tile_x;
    reg [TILE_Y_WIDTH-1:0] iter_tile_y;
    // Keep the linear tile address as state. Recomputing the physical row
    // pitch at every wide BRAM/URAM port made the iterator carry chain part of
    // each memory address path. The state machine already advances one tile at a time,
    // so a registered linear cursor is both simpler and throughput-neutral.
    (* max_fanout = 12 *) reg [TILE_INDEX_WIDTH-1:0] iter_tile_index;

    wire [10:0] bin_tile_min_x =
        {{(7-TILE_X_WIDTH){1'b0}}, iter_tile_x, 4'b0000};
    wire [9:0] bin_tile_min_y =
        {{(6-TILE_Y_WIDTH){1'b0}}, iter_tile_y, 4'b0000};
    wire bin_tile_coverage_valid;
    wire bin_tile_reject;

    // Start coverage alongside the metadata read, then await both results.
    // Full-tile bounds conservatively include clipped and scissored pixels.
    mygpu_tile_coverage bin_tile_coverage (
        .clk(clk), .resetn(resetn),
        .in_valid(state == ST_BIN_CURSOR_READ),
        .min_x(bin_tile_min_x), .max_x(bin_tile_min_x | 11'd15),
        .min_y(bin_tile_min_y), .max_y(bin_tile_min_y | 10'd15),
        .a0(setup_a0_reg), .b0(setup_b0_reg), .c0(setup_c0_reg),
        .a1(setup_a1_reg), .b1(setup_b1_reg), .c1(setup_c1_reg),
        .a2(setup_a2_reg), .b2(setup_b2_reg), .c2(setup_c2_reg),
        .out_valid(bin_tile_coverage_valid), .reject(bin_tile_reject)
    );

    wire setup_done;
    wire setup_visible;
    wire [31:0] setup_color;
    wire [15:0] setup_min_x;
    wire [15:0] setup_min_y;
    wire [15:0] setup_max_x;
    wire [15:0] setup_max_y;
    wire signed [31:0] setup_a0;
    wire signed [31:0] setup_b0;
    wire signed [31:0] setup_c0;
    wire signed [31:0] setup_a1;
    wire signed [31:0] setup_b1;
    wire signed [31:0] setup_c1;
    wire signed [31:0] setup_a2;
    wire signed [31:0] setup_b2;
    wire signed [31:0] setup_c2;
    wire signed [31:0] setup_z_dx;
    wire signed [31:0] setup_z_dy;
    wire signed [31:0] setup_z_c;
    wire setup_varying_done;
    wire setup_varying_saturation_event;
    wire signed [31:0] setup_u_dx;
    wire setup_precision_boost;
    wire setup_color_fractional;
    wire signed [31:0] setup_u_dy;
    wire signed [31:0] setup_u_c;
    wire signed [31:0] setup_v_dx;
    wire signed [31:0] setup_v_dy;
    wire signed [31:0] setup_v_c;
    wire signed [31:0] setup_inv_w_dx;
    wire signed [31:0] setup_inv_w_dy;
    wire signed [31:0] setup_inv_w_c;
    wire signed [31:0] setup_color_a_dx;
    wire signed [31:0] setup_color_a_dy;
    wire signed [31:0] setup_color_a_c;
    wire signed [31:0] setup_color_r_dx;
    wire signed [31:0] setup_color_r_dy;
    wire signed [31:0] setup_color_r_c;
    wire signed [31:0] setup_color_g_dx;
    wire signed [31:0] setup_color_g_dy;
    wire signed [31:0] setup_color_g_c;
    wire signed [31:0] setup_color_b_dx;
    wire signed [31:0] setup_color_b_dy;
    wire signed [31:0] setup_color_b_c;
    wire vertex_index_error = PRETRANSFORMED_FRONTEND_ENABLED &&
        ({16'd0, prim_i0} >= vertex_count ||
         {16'd0, prim_i1} >= vertex_count ||
         {16'd0, prim_i2} >= vertex_count);
    wire prim_i0_cache_hit0 =
        vertex_cache_valid[0] && vertex_cache_tag[0] == prim_i0;
    wire prim_i0_cache_hit1 =
        vertex_cache_valid[1] && vertex_cache_tag[1] == prim_i0;
    wire prim_i0_cache_hit2 =
        vertex_cache_valid[2] && vertex_cache_tag[2] == prim_i0;
    wire prim_i0_cache_hit3 =
        vertex_cache_valid[3] && vertex_cache_tag[3] == prim_i0;
    wire prim_i0_cache_hit_comb =
        prim_i0_cache_hit0 || prim_i0_cache_hit1 ||
        prim_i0_cache_hit2 || prim_i0_cache_hit3;
    wire [255:0] prim_i0_cache_data_comb =
        prim_i0_cache_hit0 ? vertex_cache_data[0] :
        prim_i0_cache_hit1 ? vertex_cache_data[1] :
        prim_i0_cache_hit2 ? vertex_cache_data[2] :
                              vertex_cache_data[3];

    wire prim_i1_cache_hit0 =
        vertex_cache_valid[0] && vertex_cache_tag[0] == prim_i1;
    wire prim_i1_cache_hit1 =
        vertex_cache_valid[1] && vertex_cache_tag[1] == prim_i1;
    wire prim_i1_cache_hit2 =
        vertex_cache_valid[2] && vertex_cache_tag[2] == prim_i1;
    wire prim_i1_cache_hit3 =
        vertex_cache_valid[3] && vertex_cache_tag[3] == prim_i1;
    wire prim_i1_cache_hit_comb =
        prim_i1_cache_hit0 || prim_i1_cache_hit1 ||
        prim_i1_cache_hit2 || prim_i1_cache_hit3;
    wire [255:0] prim_i1_cache_data_comb =
        prim_i1_cache_hit0 ? vertex_cache_data[0] :
        prim_i1_cache_hit1 ? vertex_cache_data[1] :
        prim_i1_cache_hit2 ? vertex_cache_data[2] :
                              vertex_cache_data[3];

    wire prim_i2_cache_hit0 =
        vertex_cache_valid[0] && vertex_cache_tag[0] == prim_i2;
    wire prim_i2_cache_hit1 =
        vertex_cache_valid[1] && vertex_cache_tag[1] == prim_i2;
    wire prim_i2_cache_hit2 =
        vertex_cache_valid[2] && vertex_cache_tag[2] == prim_i2;
    wire prim_i2_cache_hit3 =
        vertex_cache_valid[3] && vertex_cache_tag[3] == prim_i2;
    wire prim_i2_cache_hit_comb =
        prim_i2_cache_hit0 || prim_i2_cache_hit1 ||
        prim_i2_cache_hit2 || prim_i2_cache_hit3;
    wire [255:0] prim_i2_cache_data_comb =
        prim_i2_cache_hit0 ? vertex_cache_data[0] :
        prim_i2_cache_hit1 ? vertex_cache_data[1] :
        prim_i2_cache_hit2 ? vertex_cache_data[2] :
                              vertex_cache_data[3];

    // Frame dimensions are stable well before START. Keep the complete A/M/P
    // pipeline inside the DSP so this auxiliary product does not leave a
    // DPIP-2 input path in the 400 MHz domain.
    mygpu_dsp_mul_chunk #(
        .A_WIDTH(TILE_X_WIDTH),
        .B_WIDTH(TILE_Y_WIDTH)
    ) launch_tile_count_multiply (
        .clk(clk),
        .resetn(resetn),
        .in_valid(1'b1),
        .in_a(launch_tile_columns_q),
        .in_b(launch_tile_rows_q),
        .out_valid(launch_tile_count_valid),
        .out_product(launch_tile_count_product)
    );

    always @(posedge clk) begin
        if (!resetn) begin
            launch_tile_columns_q <= TILE_COLUMNS;
            launch_tile_rows_q <= TILE_ROWS;
            launch_tile_count_q <= TILE_COUNT;
        end else begin
            launch_tile_columns_q <= framebuffer_width >> 4;
            launch_tile_rows_q <= framebuffer_height >> 4;
            if (launch_tile_count_valid)
                launch_tile_count_q <=
                    launch_tile_count_product[TILE_INDEX_WIDTH-1:0];
        end
    end

    // Command dimensions remain constant for a draw. Replicate them once at
    // the renderer boundary instead of routing command-register bits directly
    // into setup, clear and four backend hierarchies at 400 MHz.
    always @(posedge clk) begin
        if (!resetn) begin
            framebuffer_width_q <= FB_WIDTH;
            framebuffer_height_q <= FB_HEIGHT;
            framebuffer_stride_bytes_q <= FB_STRIDE_BYTES;
        end else if (start) begin
            framebuffer_width_q <= framebuffer_width;
            framebuffer_height_q <= framebuffer_height;
            framebuffer_stride_bytes_q <= framebuffer_stride_bytes;
        end
    end

    // Break the asynchronous tag/data lookup out of the renderer control path.
    // Capturing the complete record also keeps a cache replacement from
    // changing data after the hit decision has been made.
    always @(posedge clk) begin
        if (PRETRANSFORMED_FRONTEND_ENABLED) begin
            prim_i0_cache_data_q <= prim_i0_cache_data_comb;
            prim_i1_cache_data_q <= prim_i1_cache_data_comb;
            prim_i2_cache_data_q <= prim_i2_cache_data_comb;
        end else begin
            prim_i0_cache_data_q <= 256'd0;
            prim_i1_cache_data_q <= 256'd0;
            prim_i2_cache_data_q <= 256'd0;
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            vertex_cache_lookup_valid_q <= 1'b0;
            prim_i0_cache_index_q <= 16'd0;
            prim_i1_cache_index_q <= 16'd0;
            prim_i2_cache_index_q <= 16'd0;
            prim_i0_cache_hit_q <= 1'b0;
            prim_i1_cache_hit_q <= 1'b0;
            prim_i2_cache_hit_q <= 1'b0;
            prim_vertex_index_error_q <= 1'b0;
        end else if (PRETRANSFORMED_FRONTEND_ENABLED) begin
            vertex_cache_lookup_valid_q <= 1'b1;
            prim_i0_cache_index_q <= prim_i0;
            prim_i1_cache_index_q <= prim_i1;
            prim_i2_cache_index_q <= prim_i2;
            prim_i0_cache_hit_q <= prim_i0_cache_hit_comb;
            prim_i1_cache_hit_q <= prim_i1_cache_hit_comb;
            prim_i2_cache_hit_q <= prim_i2_cache_hit_comb;
            prim_vertex_index_error_q <= vertex_index_error;
        end else begin
            vertex_cache_lookup_valid_q <= 1'b0;
            prim_i0_cache_index_q <= 16'd0;
            prim_i1_cache_index_q <= 16'd0;
            prim_i2_cache_index_q <= 16'd0;
            prim_i0_cache_hit_q <= 1'b0;
            prim_i1_cache_hit_q <= 1'b0;
            prim_i2_cache_hit_q <= 1'b0;
            prim_vertex_index_error_q <= 1'b0;
        end
    end

    reg [TILE_INDEX_WIDTH-1:0] pending_ram_raddr_q;
    wire [TILE_PAGE_WORD_WIDTH-1:0] pending_ram_rdata;
    wire bin_start_new_list_beat =
        state == ST_BIN_APPEND &&
        tile_metadata_cursor_rdata[3:0] == TILE_PAGE_MAX_ENTRIES;
    wire pending_ram_append =
        state == ST_BIN_DEFERRED_COMMIT;
    wire [TILE_PAGE_WORD_WIDTH-1:0] pending_ram_wdata =
        bin_commit_new_beat ?
            insert_list_entry({TILE_PAGE_WORD_WIDTH{1'b0}}, 4'd0,
                              tri_index) :
            insert_list_entry(pending_word_read, tile_cursor_read[3:0],
                              tri_index);
    reg pending_ram_we_q;
    reg [TILE_INDEX_WIDTH-1:0] pending_ram_waddr_q;
    reg [TILE_PAGE_WORD_WIDTH-1:0] pending_ram_wdata_q;

    // Commit the whole write tuple one cycle later, during NEXT_TILE. The
    // subsequent CURSOR_READ/WAIT sequence still precedes any read consumer.
    always @(posedge clk) begin
        if (!resetn)
            pending_ram_we_q <= 1'b0;
        else
            pending_ram_we_q <= pending_ram_append;
        if (pending_ram_append) begin
            pending_ram_waddr_q <= iter_tile_index;
            pending_ram_wdata_q <= pending_ram_wdata;
        end
    end

    wire tile_metadata_iter_read =
        state == ST_BIN_CURSOR_READ ||
        state == ST_BIN_CURSOR_WAIT ||
        state == ST_BIN_APPEND;
    wire tile_metadata_tile_read =
        state == ST_TILE_META_READ ||
        state == ST_TILE_META_WAIT ||
        state == ST_TILE_META_LOAD ||
        state == ST_TILE_META_DISPATCH;
    wire [TILE_INDEX_WIDTH-1:0] tile_metadata_read_addr =
        tile_metadata_iter_read ? iter_tile_index :
        tile_metadata_tile_read ? tile_index : meta_index;
    // Separate FSM address selection from BRAM addressing/bank enables.
    // This free-running stage plus the store's three output stages requires
    // READ, three WAIT clocks, then consumption of the complete tuple.
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg [TILE_INDEX_WIDTH-1:0] tile_metadata_read_addr_q;
    always @(posedge clk)
        tile_metadata_read_addr_q <= tile_metadata_read_addr;

    wire tile_metadata_iter_write =
        state == ST_BIN_LIST_COMMIT_PAGE ||
        state == ST_BIN_DEFERRED_COMMIT;
    wire [TILE_INDEX_WIDTH-1:0] tile_metadata_write_addr =
        tile_metadata_iter_write ? iter_tile_index : meta_index;
    wire tile_metadata_count_we =
        state == ST_CLEAR_META || state == ST_BIN_DEFERRED_COMMIT;
    wire tile_metadata_offset_we =
        state == ST_CLEAR_META ||
        state == ST_BIN_LIST_COMMIT_PAGE ||
        state == ST_FLUSH_PARTIAL_COMMIT_PAGE;
    wire tile_metadata_cursor_we =
        state == ST_CLEAR_META ||
        state == ST_BIN_DEFERRED_COMMIT ||
        state == ST_FLUSH_PARTIAL_COMMIT_PAGE;
    wire tile_metadata_tail_we =
        state == ST_CLEAR_META ||
        state == ST_BIN_LIST_COMMIT_PAGE ||
        state == ST_FLUSH_PARTIAL_COMMIT_PAGE;
    wire [31:0] tile_metadata_count_wdata =
        state == ST_BIN_DEFERRED_COMMIT ?
            tile_count_read + 32'd1 : 32'd0;
    wire [31:0] tile_metadata_offset_wdata =
        state == ST_BIN_LIST_COMMIT_PAGE ||
        state == ST_FLUSH_PARTIAL_COMMIT_PAGE ?
            committed_page_head_q : TILE_PAGE_NULL;
    wire [31:0] tile_metadata_tail_wdata =
        state == ST_BIN_LIST_COMMIT_PAGE ||
        state == ST_FLUSH_PARTIAL_COMMIT_PAGE ?
            committed_page_tail_q : TILE_PAGE_NULL;
    wire [31:0] tile_metadata_cursor_wdata =
        state == ST_BIN_DEFERRED_COMMIT ?
            tile_cursor_read + 32'd1 : 32'd0;

    // Keep FSM decode and write-data muxing off the metadata BRAM inputs.
    // Retire the complete tuple one clock later: NEXT_TILE/NEXT and the
    // following READ/WAIT states precede every dependent read consumer.
    // Consecutive masked writes and the metadata clear sweep retain order;
    // the last clear retires before geometry processing can consume it.
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg [TILE_INDEX_WIDTH-1:0] tile_metadata_write_addr_q;
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg tile_metadata_count_we_q;
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg tile_metadata_offset_we_q;
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg tile_metadata_tail_we_q;
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg tile_metadata_cursor_we_q;
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg [31:0] tile_metadata_count_wdata_q;
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg [31:0] tile_metadata_offset_wdata_q;
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg [31:0] tile_metadata_tail_wdata_q;
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg [31:0] tile_metadata_cursor_wdata_q;

    always @(posedge clk) begin
        // An already queued tuple may retire on the first reset edge. Every
        // new frame clears all active metadata before issuing dependent reads.
        if (!resetn) begin
            tile_metadata_count_we_q <= 1'b0;
            tile_metadata_offset_we_q <= 1'b0;
            tile_metadata_tail_we_q <= 1'b0;
            tile_metadata_cursor_we_q <= 1'b0;
        end else begin
            tile_metadata_count_we_q <= tile_metadata_count_we;
            tile_metadata_offset_we_q <= tile_metadata_offset_we;
            tile_metadata_tail_we_q <= tile_metadata_tail_we;
            tile_metadata_cursor_we_q <= tile_metadata_cursor_we;
        end
        // Free-running payload avoids a shared write-enable fanout to its FFs.
        tile_metadata_write_addr_q <= tile_metadata_write_addr;
        tile_metadata_count_wdata_q <= tile_metadata_count_wdata;
        tile_metadata_offset_wdata_q <= tile_metadata_offset_wdata;
        tile_metadata_tail_wdata_q <= tile_metadata_tail_wdata;
        tile_metadata_cursor_wdata_q <= tile_metadata_cursor_wdata;
    end

    wire m_axi_ar_hs = m_axi_arvalid && m_axi_arready;
    wire frontend_m_axi_r_hs =
        frontend_m_axi_rvalid && m_axi_rready_q;
    wire m_axi_r_hs = m_axi_rvalid && m_axi_rready;
    wire use_geometry_stream =
        FURY_GEOMETRY_ONLY != 0 || geometry_stream_mode_q;
    wire stream_waiting =
        state == ST_STREAM_HEADER || state == ST_STREAM_V0 ||
        state == ST_STREAM_V1 || state == ST_STREAM_V2;
    reg stream_event_valid_q;
    reg stream_event_error_q;
    reg stream_event_done_q;
    reg [1:0] stream_event_kind_q;
    reg [11:0] stream_descriptor_index_q;
    reg stream_descriptor_invalid_q;
    wire [1:0] stream_expected_kind =
        state == ST_STREAM_V0 ? 2'd1 :
        state == ST_STREAM_V1 ? 2'd2 :
        state == ST_STREAM_V2 ? 2'd3 : 2'd0;
    assign geometry_stream_ready =
        use_geometry_stream && stream_waiting && !stream_event_valid_q;
    reg [7:0] axi_read_outstanding_count;
    reg texture_cache_generation_valid;
    reg [31:0] texture_cache_generation_q;
    reg frame_texture_enable_q;
    reg texture_config_valid_q;
    reg [12:0] texture_descriptor_count_q;
    // Payload registers capture at the handshake below; this local event
    // boundary keeps raw FIFO/error decisions out of the wide FSM next-state
    // cone. Stall further tokens until the captured event has been committed.
    always @(posedge clk) begin
        if (!resetn || state == ST_IDLE) begin
            stream_event_valid_q <= 1'b0;
            stream_event_error_q <= 1'b0;
            stream_event_done_q <= 1'b0;
        end else if (state == ST_STREAM_COMMIT) begin
            stream_event_valid_q <= 1'b0;
        end else if (stream_waiting && !stream_event_valid_q) begin
            if (geometry_stream_error) begin
                stream_event_valid_q <= 1'b1;
                stream_event_error_q <= 1'b1;
                stream_event_done_q <= 1'b0;
            end else if (geometry_stream_valid && geometry_stream_ready) begin
                stream_event_valid_q <= 1'b1;
                stream_event_error_q <=
                    geometry_stream_kind != stream_expected_kind;
                stream_event_done_q <= 1'b0;
                stream_event_kind_q <= geometry_stream_kind;
            end else if (state == ST_STREAM_HEADER && geometry_stream_done) begin
                stream_event_valid_q <= 1'b1;
                stream_event_error_q <= 1'b0;
                stream_event_done_q <= 1'b1;
            end
        end
        if (state == ST_STREAM_HEADER &&
            geometry_stream_valid && geometry_stream_ready) begin
            stream_descriptor_index_q <= geometry_stream_data[67:56];
            stream_descriptor_invalid_q <= geometry_stream_data[55] &&
                (!texture_config_valid_q ||
                 {1'b0, geometry_stream_data[67:56]} >=
                     texture_descriptor_count_q);
        end
    end
    (* DONT_TOUCH = "TRUE" *) reg frame_start_pulse;
    (* DONT_TOUCH = "TRUE" *) reg texture_cache_flush;
    wire texture_config_valid = texture_enable &&
        texture_descriptor_base_addr[3:0] == 4'b0000 &&
        texture_descriptor_count != 32'd0 &&
        texture_descriptor_count <= 32'd4096 &&
        texture_generation != 32'd0;

    function texture_descriptor_valid;
        input [127:0] descriptor;
        begin
            texture_descriptor_valid =
                descriptor[5:0] == 6'b000000 &&
                descriptor[79:64] != 16'd0 &&
                descriptor[95:80] != 16'd0 &&
                descriptor[103:96] != 8'd0 &&
                descriptor[103:96] <= 8'd16 &&
                descriptor[106:104] <= 3'd5 &&
                descriptor[109:108] <= 2'd1 &&
                descriptor[111:110] <= 2'd1 &&
                (!descriptor[127] || descriptor[126:112] != 15'd0);
        end
    endfunction

    wire incoming_texture_descriptor_hit;
    wire [127:0] incoming_texture_descriptor_data;
    wire [11:0] incoming_texture_descriptor_tag;
    wire incoming_texture_descriptor_valid;
    wire descriptor_response_capture =
        ((PRETRANSFORMED_FRONTEND_ENABLED &&
          state == ST_PASS1_DESC_R) || state == ST_STREAM_DESC_R) &&
        frontend_m_axi_r_hs;
    wire descriptor_response_validate =
        (PRETRANSFORMED_FRONTEND_ENABLED &&
         state == ST_PASS1_DESC_VALIDATE) ||
        state == ST_STREAM_DESC_VALIDATE;
    wire descriptor_response_commit =
        (PRETRANSFORMED_FRONTEND_ENABLED &&
         state == ST_PASS1_DESC_COMMIT) ||
        state == ST_STREAM_DESC_COMMIT;
    wire texture_descriptor_cache_write =
        descriptor_response_commit && descriptor_response_valid_q;

    mygpu_texture_descriptor_cache #(
        .ENTRY_COUNT(TEXTURE_DESCRIPTOR_CACHE_ENTRIES),
        .INDEX_WIDTH(4),
        .TAG_WIDTH(12),
        .DATA_WIDTH(128)
    ) texture_descriptor_cache (
        .clk(clk),
        .resetn(resetn),
        .flush(texture_cache_flush),
        .lookup_index(texture_descriptor_lookup_index_q),
        .lookup_hit(incoming_texture_descriptor_hit),
        .lookup_data(incoming_texture_descriptor_data),
        .lookup_tag(incoming_texture_descriptor_tag),
        .lookup_valid(incoming_texture_descriptor_valid),
        .write_valid(texture_descriptor_cache_write),
        .write_index(prim_texture_descriptor_index),
        .write_data(descriptor_response_data_q)
    );

    // AXI/cache response words are payload guarded by resettable response,
    // state, and valid controls.  Keep them out of the monolithic renderer
    // reset/FSM cone so those controls do not fan out across wide data banks.
    always @(posedge clk) begin
        if (descriptor_response_capture)
            descriptor_response_data_q <= frontend_m_axi_rdata;

        if (PRETRANSFORMED_FRONTEND_ENABLED) begin
            vertex_cache_fill_rdata_q <= frontend_m_axi_rdata;
            vertex_cache_fill_low_q <= vertex_read_low;
        end

        if (PRETRANSFORMED_FRONTEND_ENABLED &&
            state == ST_PASS1_PRIM_R && frontend_m_axi_r_hs)
            prim_response_data_q <= frontend_m_axi_rdata;

        if (PRETRANSFORMED_FRONTEND_ENABLED &&
            frontend_m_axi_r_hs &&
            frontend_m_axi_rresp == AXI_RESP_OKAY &&
            vertex_extended_format &&
            (state == ST_PASS1_V0_R ||
             state == ST_PASS1_V1_R ||
             state == ST_PASS1_V2_R)) begin
            vertex_read_low <= frontend_m_axi_rdata;
        end

        if (PRETRANSFORMED_FRONTEND_ENABLED &&
            state == ST_PASS1_PRIM_DECODE &&
            prim_response_resp_q == AXI_RESP_OKAY &&
            !prim_texture_descriptor_invalid_q &&
            prim_response_data_q[96]) begin
            prim_texture_descriptor_cache_data_q <=
                incoming_texture_descriptor_data;
        end

        if (state == ST_STREAM_HEADER_DECODE &&
            !prim_texture_descriptor_invalid_q &&
            prim_texture_enable) begin
            prim_texture_descriptor_cache_data_q <=
                incoming_texture_descriptor_data;
        end

        if (state == ST_BIN_LIST_COMMIT_PAGE)
            pending_word_read <= {TILE_PAGE_WORD_WIDTH{1'b0}};
        else if (state == ST_BIN_APPEND ||
                 state == ST_FLUSH_PARTIAL_CHECK)
            pending_word_read <= pending_ram_rdata;

    end

    wire setup_generated_payload_capture =
        state == ST_SETUP_WAIT &&
        (setup_done || setup_geom_done_seen) &&
        (setup_varying_done || setup_varying_done_seen);
    wire descriptor_observer_begin = state == ST_STREAM_HEADER_DECODE;
    wire descriptor_observer_lookup = descriptor_observer_begin &&
        !prim_texture_descriptor_invalid_q && prim_texture_enable;
    wire descriptor_observer_ar_state = state == ST_STREAM_DESC_AR;
    wire descriptor_observer_r_state = state == ST_STREAM_DESC_R;
    wire descriptor_observer_hit = state == ST_STREAM_DESC_CACHE_CHECK &&
        prim_texture_descriptor_cache_hit_q;
    wire [767:0] descriptor_observation;
    // The direct stream is the only path with job-scoped geometry capture.
    // Normal setup remains ten beats; diagnostic beats use existing padding.
    wire [3:0] setup_write_last_beat = geometry_trace_enable_q ?
        4'd15 : 4'd9;
    generate if (CORRUPTION_DIAGNOSTICS != 0) begin : descriptor_capture
    mygpu_descriptor_observer descriptor_observer (
        .clk(clk), .resetn(resetn), .enable(geometry_trace_enable_q),
        .begin_primitive(descriptor_observer_begin),
        .triangle_index(tri_index), .textured(prim_texture_enable),
        .lookup_event(descriptor_observer_lookup),
        .lookup_index(texture_descriptor_lookup_index_q),
        .lookup_tag(incoming_texture_descriptor_tag),
        .lookup_valid(incoming_texture_descriptor_valid),
        .lookup_hit(incoming_texture_descriptor_hit),
        .lookup_data(incoming_texture_descriptor_data),
        .ar_event(descriptor_observer_ar_state && m_axi_ar_hs),
        .araddr(m_axi_araddr), .arid({{(8-M_AXI_ID_WIDTH){1'b0}}, m_axi_arid}),
        .arlen(m_axi_arlen), .arsize(m_axi_arsize),
        .raw_r_event((descriptor_observer_ar_state || descriptor_observer_r_state) &&
                     m_axi_rvalid && m_axi_rready),
        .raw_rdata(m_axi_rdata),
        .raw_rid({{(8-M_AXI_ID_WIDTH){1'b0}}, m_axi_rid}),
        .raw_rresp(m_axi_rresp), .raw_rlast(m_axi_rlast),
        .response_event(descriptor_response_capture),
        .response_data(frontend_m_axi_rdata),
        .response_id({{(8-M_AXI_ID_WIDTH){1'b0}}, frontend_m_axi_rid}),
        .response_resp(frontend_m_axi_rresp), .response_last(frontend_m_axi_rlast),
        .commit_event(descriptor_observer_hit || texture_descriptor_cache_write),
        .commit_refill(texture_descriptor_cache_write),
        .commit_index(prim_texture_descriptor_index),
        .commit_data(descriptor_observer_hit ? prim_texture_descriptor_cache_data_q :
                     descriptor_response_data_q),
        .setup_event(setup_generated_payload_capture), .record(descriptor_observation)
    );
    end else begin : no_descriptor_capture
        assign descriptor_observation = 768'd0;
    end endgenerate
    // Geometry setup words are payload guarded by the setup state.
    // Keep the wide coefficient bank out of global reset and the central FSM;
    // the resettable state machine still controls every point of consumption.
    always @(posedge clk) begin
        if (setup_generated_payload_capture) begin
            setup_color_reg <= setup_color;
            setup_texture_index_reg <= prim_texture_descriptor_index;
            setup_texture_descriptor_reg <= prim_texture_descriptor;
            setup_a0_reg <= setup_a0;
            setup_b0_reg <= setup_b0;
            setup_c0_reg <= setup_c0;
            setup_a1_reg <= setup_a1;
            setup_b1_reg <= setup_b1;
            setup_c1_reg <= setup_c1;
            setup_a2_reg <= setup_a2;
            setup_b2_reg <= setup_b2;
            setup_c2_reg <= setup_c2;
            setup_z_dx_reg <= setup_z_dx;
            setup_z_dy_reg <= setup_z_dy;
            setup_z_c_reg <= setup_z_c;
        end
    end

    // Varying-plane payload follows the same setup-record token as geometry.
    // It needs no independent reset because the resettable state machine does
    // not expose it before one of these complete capture paths has run.
    always @(posedge clk) begin
        if (setup_generated_payload_capture) begin
            setup_precision_boost_reg <= setup_precision_boost;
            setup_color_fractional_reg <= setup_color_fractional;
            setup_u_dx_reg <= setup_u_dx;
            setup_u_dy_reg <= setup_u_dy;
            setup_u_c_reg <= setup_u_c;
            setup_v_dx_reg <= setup_v_dx;
            setup_v_dy_reg <= setup_v_dy;
            setup_v_c_reg <= setup_v_c;
            setup_inv_w_dx_reg <= setup_inv_w_dx;
            setup_inv_w_dy_reg <= setup_inv_w_dy;
            setup_inv_w_c_reg <= setup_inv_w_c;
            setup_color_a_dx_reg <= setup_color_a_dx[15:0];
            setup_color_a_dy_reg <= setup_color_a_dy[15:0];
            setup_color_a_c_reg <= setup_color_a_c;
            setup_color_r_dx_reg <= setup_color_r_dx[15:0];
            setup_color_r_dy_reg <= setup_color_r_dy[15:0];
            setup_color_r_c_reg <= setup_color_r_c;
            setup_color_g_dx_reg <= setup_color_g_dx[15:0];
            setup_color_g_dy_reg <= setup_color_g_dy[15:0];
            setup_color_g_c_reg <= setup_color_g_c;
            setup_color_b_dx_reg <= setup_color_b_dx[15:0];
            setup_color_b_dy_reg <= setup_color_b_dy[15:0];
            setup_color_b_c_reg <= setup_color_b_c;
        end
    end

    wire active_prim_payload_capture =
        PRETRANSFORMED_FRONTEND_ENABLED &&
        state == ST_PASS1_PRIM_DECODE &&
        prim_response_resp_q == AXI_RESP_OKAY;

    // The active primitive record is qualified by the resettable fetch/setup
    // state. Keep command payload local to the decode stage and
    // leave descriptor errors, cache decisions, and state in control logic.
    always @(posedge clk) begin
        if (active_prim_payload_capture) begin
            prim_i0 <= prim_response_data_q[15:0];
            prim_i1 <= prim_response_data_q[31:16];
            prim_i2 <= prim_response_data_q[47:32];
            prim_color <= prim_response_data_q[95:64];
            prim_texture_enable <= prim_response_data_q[96];
            prim_pipeline_state <= {
                prim_response_data_q[118:112],
                prim_response_data_q[63:48]
            };
            prim_texture_descriptor_index <=
                prim_response_data_q[111:100];
            if (!prim_texture_descriptor_invalid_q &&
                !prim_response_data_q[96]) begin
                prim_texture_descriptor <= 128'd0;
            end
        end else if (state == ST_STREAM_HEADER &&
                     geometry_stream_valid && geometry_stream_ready &&
                     geometry_stream_kind == 2'd0) begin
            geometry_trace_header_q <= geometry_stream_data;
            prim_color <= geometry_stream_data[31:0];
            prim_pipeline_state <= geometry_stream_data[54:32];
            prim_texture_enable <= geometry_stream_data[55];
            prim_texture_descriptor_index <= geometry_stream_data[67:56];
            if (!geometry_stream_data[55])
                prim_texture_descriptor <= 128'd0;
        end else if (((PRETRANSFORMED_FRONTEND_ENABLED &&
                       state == ST_PASS1_DESC_CACHE_CHECK) ||
                      state == ST_STREAM_DESC_CACHE_CHECK) &&
                     prim_texture_descriptor_cache_hit_q) begin
            prim_texture_descriptor <= prim_texture_descriptor_cache_data_q;
        end else if (descriptor_response_commit &&
                     descriptor_response_valid_q) begin
            prim_texture_descriptor <= descriptor_response_data_q;
        end
    end

    wire active_v0_cache_capture =
        PRETRANSFORMED_FRONTEND_ENABLED &&
        state == ST_PASS1_V0_AR &&
        !m_axi_arvalid && !m_axi_rready_q &&
        prim_i0_cache_hit_q;
    wire active_v0_compact_capture =
        PRETRANSFORMED_FRONTEND_ENABLED &&
        state == ST_PASS1_V0_R &&
        frontend_m_axi_r_hs &&
        frontend_m_axi_rresp == AXI_RESP_OKAY &&
        !vertex_extended_format;
    wire active_v0_extended_capture =
        PRETRANSFORMED_FRONTEND_ENABLED &&
        state == ST_PASS1_V0_ATTR_R &&
        frontend_m_axi_r_hs &&
        frontend_m_axi_rresp == AXI_RESP_OKAY;
    wire active_v0_record_capture =
        active_v0_cache_capture ||
        active_v0_compact_capture ||
        active_v0_extended_capture;
    wire [255:0] active_v0_record_data =
        active_v0_cache_capture ? prim_i0_cache_data_q :
        active_v0_extended_capture ?
            {frontend_m_axi_rdata, vertex_read_low} :
            {128'd0, frontend_m_axi_rdata};

    wire active_v1_cache_capture =
        PRETRANSFORMED_FRONTEND_ENABLED &&
        state == ST_PASS1_V1_AR &&
        !m_axi_arvalid && !m_axi_rready_q &&
        prim_i1_cache_hit_q;
    wire active_v1_compact_capture =
        PRETRANSFORMED_FRONTEND_ENABLED &&
        state == ST_PASS1_V1_R &&
        frontend_m_axi_r_hs &&
        frontend_m_axi_rresp == AXI_RESP_OKAY &&
        !vertex_extended_format;
    wire active_v1_extended_capture =
        PRETRANSFORMED_FRONTEND_ENABLED &&
        state == ST_PASS1_V1_ATTR_R &&
        frontend_m_axi_r_hs &&
        frontend_m_axi_rresp == AXI_RESP_OKAY;
    wire active_v1_record_capture =
        active_v1_cache_capture ||
        active_v1_compact_capture ||
        active_v1_extended_capture;
    wire [255:0] active_v1_record_data =
        active_v1_cache_capture ? prim_i1_cache_data_q :
        active_v1_extended_capture ?
            {frontend_m_axi_rdata, vertex_read_low} :
            {128'd0, frontend_m_axi_rdata};

    wire active_v2_cache_capture =
        PRETRANSFORMED_FRONTEND_ENABLED &&
        state == ST_PASS1_V2_AR &&
        !m_axi_arvalid && !m_axi_rready_q &&
        prim_i2_cache_hit_q;
    wire active_v2_compact_capture =
        PRETRANSFORMED_FRONTEND_ENABLED &&
        state == ST_PASS1_V2_R &&
        frontend_m_axi_r_hs &&
        frontend_m_axi_rresp == AXI_RESP_OKAY &&
        !vertex_extended_format;
    wire active_v2_extended_capture =
        PRETRANSFORMED_FRONTEND_ENABLED &&
        state == ST_PASS1_V2_ATTR_R &&
        frontend_m_axi_r_hs &&
        frontend_m_axi_rresp == AXI_RESP_OKAY;
    wire active_v2_record_capture =
        active_v2_cache_capture ||
        active_v2_compact_capture ||
        active_v2_extended_capture;
    wire [255:0] active_v2_record_data =
        active_v2_cache_capture ? prim_i2_cache_data_q :
        active_v2_extended_capture ?
            {frontend_m_axi_rdata, vertex_read_low} :
            {128'd0, frontend_m_axi_rdata};

    wire state_setup_write =
        state == ST_SETUP_WRITE_AW ||
        state == ST_SETUP_WRITE_W ||
        state == ST_SETUP_WRITE_B;
    wire state_bin_list =
        state == ST_BIN_LIST_AW ||
        state == ST_BIN_LIST_W ||
        state == ST_BIN_LIST_B;
    wire state_wc_flush =
        state == ST_WC_FLUSH_AW ||
        state == ST_WC_FLUSH_W ||
        state == ST_WC_FLUSH_B;
    wire state_page_link =
        state == ST_PAGE_LINK_AW ||
        state == ST_PAGE_LINK_W ||
        state == ST_PAGE_LINK_B;
    wire [ADDR_WIDTH-1:0] next_tile_list_base_addr =
        (SETUP_BASE_ADDR +
         ({{(ADDR_WIDTH-32){1'b0}}, triangle_count} <<
          SETUP_RECORD_STRIDE_SHIFT) +
         {{(ADDR_WIDTH-12){1'b0}}, 12'hfff}) &
        {{(ADDR_WIDTH-12){1'b1}}, 12'h000};
    wire state_flush_list =
        state == ST_FLUSH_PARTIAL_AW ||
        state == ST_FLUSH_PARTIAL_W ||
        state == ST_FLUSH_PARTIAL_B;
    wire [STRB_WIDTH-1:0] flush_list_wstrb = {STRB_WIDTH{1'b1}};

    function [DATA_WIDTH-1:0] setup_write_data_for_beat;
        input [3:0] beat;
        begin
            case (beat)
                4'd0: setup_write_data_for_beat = {
                    7'd0,
                    setup_pipeline_state_reg,
                    setup_texture_reg,
                    setup_visible_reg,
                    setup_max_y_reg,
                    setup_max_x_reg,
                    setup_min_y_reg,
                    setup_min_x_reg,
                    setup_color_reg
                };
                4'd1: setup_write_data_for_beat = {
                    setup_a1_reg,
                    setup_c0_reg,
                    setup_b0_reg,
                    setup_a0_reg
                };
                4'd2: setup_write_data_for_beat = {
                    setup_b2_reg,
                    setup_a2_reg,
                    setup_c1_reg,
                    setup_b1_reg
                };
                4'd3: setup_write_data_for_beat = {
                    setup_z_c_reg,
                    setup_z_dy_reg,
                    setup_z_dx_reg,
                    setup_c2_reg
                };
                4'd4: setup_write_data_for_beat = {
                    18'd0, setup_color_fractional_reg,
                    setup_precision_boost_reg, setup_texture_index_reg,
                    setup_u_c_reg, setup_u_dy_reg, setup_u_dx_reg
                };
                4'd5: setup_write_data_for_beat = {
                    32'd0, setup_v_c_reg, setup_v_dy_reg, setup_v_dx_reg
                };
                4'd6: setup_write_data_for_beat = {
                    32'd0, setup_inv_w_c_reg,
                    setup_inv_w_dy_reg, setup_inv_w_dx_reg
                };
                4'd7: setup_write_data_for_beat = {
                    setup_color_r_c_reg, setup_color_r_dy_reg,
                    setup_color_r_dx_reg, setup_color_a_c_reg,
                    setup_color_a_dy_reg, setup_color_a_dx_reg
                };
                4'd8: setup_write_data_for_beat = {
                    setup_color_b_c_reg, setup_color_b_dy_reg,
                    setup_color_b_dx_reg, setup_color_g_c_reg,
                    setup_color_g_dy_reg, setup_color_g_dx_reg
                };
                4'd9: setup_write_data_for_beat = setup_texture_descriptor_reg;
                4'd10: setup_write_data_for_beat = descriptor_observation[127:0];
                4'd11: setup_write_data_for_beat = descriptor_observation[255:128];
                4'd12: setup_write_data_for_beat = descriptor_observation[383:256];
                4'd13: setup_write_data_for_beat = descriptor_observation[511:384];
                4'd14: setup_write_data_for_beat = descriptor_observation[639:512];
                default: setup_write_data_for_beat = descriptor_observation[767:640];
            endcase
        end
    endfunction
    wire [TILE_PAGE_WORD_WIDTH-1:0] list_write_data;
    wire [TILE_PAGE_WORD_WIDTH-1:0] partial_page_write_data;
    mygpu_tile_page_pack #(
        .DATA_WIDTH(DATA_WIDTH),
        .PAGE_BEATS(TILE_PAGE_BEATS),
        .PAGE_ENTRIES(TILE_PAGE_MAX_ENTRIES_INT)
    ) full_page_pack (
        .entries(pending_word_read[TILE_PAGE_ENTRY_BITS-1:0]),
        .entry_count(TILE_PAGE_MAX_ENTRIES),
        .next_page(TILE_PAGE_NULL),
        .page(list_write_data)
    );

    mygpu_tile_page_pack #(
        .DATA_WIDTH(DATA_WIDTH),
        .PAGE_BEATS(TILE_PAGE_BEATS),
        .PAGE_ENTRIES(TILE_PAGE_MAX_ENTRIES_INT)
    ) partial_page_pack (
        .entries(pending_word_read[TILE_PAGE_ENTRY_BITS-1:0]),
        .entry_count(tile_cursor_read[3:0]),
        .next_page(TILE_PAGE_NULL),
        .page(partial_page_write_data)
    );

    wire [TILE_PAGE_WORD_WIDTH-1:0] page_write_data =
        state_flush_list ? partial_page_write_data : list_write_data;
    wire [STRB_WIDTH-1:0] scratch_wstrb =
        state_flush_list ? flush_list_wstrb : {STRB_WIDTH{1'b1}};
    // enqueue_wc_write consumes the address only when the combiner is empty,
    // which is necessarily beat zero.  Later beats are validated by their
    // local sequence number, so rebuilding base + beat*16 here only created a
    // needless 64-bit path into wc_base_addr.
    wire [ADDR_WIDTH-1:0] wc_candidate_addr = page_write_base_addr;
    wire [DATA_WIDTH-1:0] wc_candidate_data =
        select_page_beat(page_write_data, page_write_beat);
    wire [STRB_WIDTH-1:0] wc_candidate_strb =
        state_flush_list ? flush_list_wstrb : {STRB_WIDTH{1'b1}};
    wire [31:0] wc_candidate_error_code =
        state_flush_list ? ERR_TILE_LIST_FLUSH_B : ERR_BIN_LIST_B;
    wire [DATA_WIDTH-1:0] link_patch_wdata = {
        {(DATA_WIDTH-96){1'b0}},
        link_patch_next,
        64'd0
    };
    wire [STRB_WIDTH-1:0] link_patch_wstrb = {
        {(STRB_WIDTH-12){1'b0}},
        4'hf,
        8'h00
    };
    // The combiner is fed only by complete, ordered four-beat tile-list
    // pages.  Validate that local sequence instead of rebuilding and
    // comparing a 64-bit address on every beat.  A full page is flushed
    // before beat zero of the next page is accepted.
    wire wc_can_append =
        (!wc_valid && page_write_beat == 2'd0) ||
        (wc_valid &&
         wc_count < 3'd4 &&
         wc_count[1:0] == page_write_beat);
    wire wc_enqueue_state =
        state == ST_BIN_LIST_AW ||
        state == ST_BIN_LIST_W ||
        state == ST_FLUSH_PARTIAL_AW ||
        state == ST_FLUSH_PARTIAL_W;
    wire [7:0] wc_awlen = {5'd0, wc_count} - 8'd1;
    wire wc_wlast = wc_windex + 3'd1 == wc_count;
    wire page_write_last_beat = page_write_beat == TILE_PAGE_LAST_BEAT;
    wire [DATA_WIDTH-1:0] wc_next_wdata =
        wc_windex[1:0] == 2'd0 ? wc_data1 :
        wc_windex[1:0] == 2'd1 ? wc_data2 : wc_data3;
    // Payload zeroes must travel through the data mux, not through the slice
    // reset pins. Reset extraction made the central FSM drive scattered SR
    // inputs of this 128-bit bank and became the only failing 400 MHz path.
    (* EXTRACT_RESET = "NO" *) reg [DATA_WIDTH-1:0]
        frontend_m_axi_wdata_q;
    wire frontend_awaddr_valid;
    wire frontend_m_axi_aw_hs =
        frontend_awaddr_valid && frontend_m_axi_awready;

    // The WC payload is visible only while resettable wc_valid/wc_count
    // control describes it.  Store data and byte enables in a local process
    // instead of making the central renderer FSM drive all four wide slots.
    always @(posedge clk) begin
        if (wc_enqueue_state && wc_can_append) begin
            if (!wc_valid) begin
                wc_data0 <= wc_candidate_data;
                wc_strb0 <= wc_candidate_strb;
            end else begin
                case (wc_count)
                    3'd1: begin
                        wc_data1 <= wc_candidate_data;
                        wc_strb1 <= wc_candidate_strb;
                    end
                    3'd2: begin
                        wc_data2 <= wc_candidate_data;
                        wc_strb2 <= wc_candidate_strb;
                    end
                    default: begin
                        wc_data3 <= wc_candidate_data;
                        wc_strb3 <= wc_candidate_strb;
                    end
                endcase
            end
        end
    end

    // Write data is qualified by the resettable AXI state/valid controls.
    // Keep the wide payload outside the central renderer FSM and its reset
    // tree while preserving the original accepted-address/beat boundaries.
    always @(posedge clk) begin
        if (state == ST_SETUP_WRITE_AW && frontend_m_axi_aw_hs) begin
            frontend_m_axi_wdata_q <= setup_write_data_for_beat(4'd0);
        end else if (state == ST_SETUP_WRITE_W && m_axi_wready &&
                     setup_write_beat != setup_write_last_beat) begin
            frontend_m_axi_wdata_q <=
                setup_write_data_for_beat(setup_write_beat + 4'd1);
        end else if (state == ST_WC_FLUSH_AW && m_axi_awready) begin
            frontend_m_axi_wdata_q <= wc_data0;
        end else if (state == ST_WC_FLUSH_W && m_axi_wready && !wc_wlast) begin
            frontend_m_axi_wdata_q <= wc_next_wdata;
        end else if (state == ST_PAGE_LINK_AW &&
                     frontend_m_axi_aw_hs) begin
            frontend_m_axi_wdata_q <= link_patch_wdata;
        end
    end

    wire [STRB_WIDTH-1:0] wc_wstrb =
        wc_windex[1:0] == 2'd0 ? wc_strb0 :
        wc_windex[1:0] == 2'd1 ? wc_strb1 :
        wc_windex[1:0] == 2'd2 ? wc_strb2 :
        wc_strb3;
    reg backend_lane0_start;
    reg backend_lane1_start;
    reg backend_lane2_start;
    reg backend_lane3_start;
    reg backend_lane0_reserved;
    reg backend_lane1_reserved;
    reg backend_lane2_reserved;
    reg backend_lane3_reserved;
    reg [TILE_INDEX_WIDTH-1:0] backend_start_tile_index;
    reg [TILE_X_WIDTH-1:0] backend_start_tile_col;
    reg [TILE_Y_WIDTH-1:0] backend_start_tile_row;
    reg [31:0] backend_start_tile_count;
    reg [31:0] backend_start_tile_offset;
    reg [TILE_PAGE_WORD_WIDTH-1:0] backend_start_small_list_data;

    // The lane start pulse is the visibility token for this 512-bit dispatch
    // payload. Keep its local capture outside the renderer reset/FSM process.
    always @(posedge clk) begin
        if (state == ST_TILE_META_LOAD)
            backend_start_small_list_data <= pending_ram_rdata;
    end
    reg [1:0] backend_sched_lane;
    reg [3:0] backend_list_read_active;
    reg [1:0] backend_list_read_beat0;
    reg [1:0] backend_list_read_beat1;
    reg [1:0] backend_list_read_beat2;
    reg [1:0] backend_list_read_beat3;
    reg [3:0] backend_ar_lane;
    reg [7:0] backend_arlen;
    reg [ADDR_WIDTH-1:0] frontend_araddr;
    reg [6:0] frontend_araddr_tag0;
    reg [6:0] frontend_araddr_tag1;
    reg [6:0] frontend_araddr_tag2;
    reg [6:0] frontend_araddr_tag3;
    // One registered admission bit per AR state, paired with frontend_araddr.
    // A skipped cache request cannot admit an address belonging to that state.
    (* DONT_TOUCH = "TRUE" *) reg [8:0] frontend_araddr_ready_q;
    wire [ADDR_WIDTH-1:0] frontend_awaddr;
    reg [6:0] frontend_awaddr_tag0;
    reg [6:0] frontend_awaddr_tag1;
    reg [6:0] frontend_awaddr_tag2;
    reg [6:0] frontend_awaddr_tag3;
    reg [6:0] tile_list_addr_tag0;
    reg [6:0] tile_list_addr_tag1;
    reg [6:0] tile_list_addr_tag2;
    reg [6:0] tile_list_addr_tag3;
    reg [ADDR_WIDTH-1:0] backend_araddr;
    reg [1:0] backend_read_rr;
    reg backend_data_read_rr;
    reg backend_list_request_valid;
    reg [ADDR_WIDTH-1:0] backend_list_request_addr;
    reg [7:0] backend_list_request_len;
    reg [1:0] backend_list_request_lane;
    reg backend_setup_request_valid;
    reg [ADDR_WIDTH-1:0] backend_setup_request_addr;
    reg [1:0] backend_setup_request_id;
    reg backend_l2_request_valid;
    reg backend_l2_request_reserved_q;
    reg [ADDR_WIDTH-1:0] backend_l2_request_addr;
    reg [2:0] backend_l2_request_id;
    reg backend_write_grant_valid;
    reg [1:0] backend_write_grant_lane;
    reg debug_wr_grant_event_q;
    reg [1:0] debug_wr_grant_lane_q;
    reg [1:0] backend_write_rr;
    reg backend_error_pending;
    reg backend_status_valid_q;
    reg backend_lanes_idle_q;
    reg backend_requests_idle_q;
    reg backend_reads_idle_q;
    reg backend_writes_idle_q;
    reg backend_all_idle_q;
    reg backend_any_lane_error_q;
    reg [1:0] backend_error_lane_q;
    reg [TILE_INDEX_WIDTH:0] nonempty_queue_count;
    reg [TILE_INDEX_WIDTH:0] backend_dispatch_remaining;
    reg backend_dispatch_done_q;
    reg [TILE_INDEX_WIDTH:0] backend_queue_index;
    reg nonempty_queue_write;
    reg [TILE_INDEX_WIDTH-1:0] nonempty_queue_waddr;
    reg [TILE_INDEX_WIDTH-1:0] nonempty_queue_raddr;
    wire [TILE_QUEUE_WIDTH-1:0] nonempty_queue_rdata;
    wire [TILE_INDEX_WIDTH-1:0] nonempty_queue_rdata_tile_index =
        nonempty_queue_rdata[TILE_INDEX_WIDTH-1:0];
    wire [TILE_X_WIDTH-1:0] nonempty_queue_rdata_tile_col =
        nonempty_queue_rdata[TILE_INDEX_WIDTH +: TILE_X_WIDTH];
    wire [TILE_Y_WIDTH-1:0] nonempty_queue_rdata_tile_row =
        nonempty_queue_rdata[
            TILE_INDEX_WIDTH + TILE_X_WIDTH +: TILE_Y_WIDTH];
    reg [TILE_INDEX_WIDTH-1:0] nonempty_queue_tile_index_q;
    reg [TILE_X_WIDTH-1:0] nonempty_queue_tile_col_q;
    reg [TILE_Y_WIDTH-1:0] nonempty_queue_tile_row_q;
    reg [31:0] debug_scheduler_empty_tiles;
    reg [31:0] debug_dispatch_pair01_q;
    reg [31:0] debug_dispatch_pair23_q;
    reg [31:0] debug_skipped_pair01_q;
    reg [31:0] debug_skipped_pair23_q;
    reg [31:0] debug_dispatch_total_q;
    reg [31:0] debug_skipped_total_q;
    reg [31:0] debug_empty_total_q;
    reg [2:0] debug_done_drain_count;
    reg debug_tile_dispatch_event_q;
    reg [31:0] debug_tile_dispatch_count_q;

    wire backend_phase_active =
        state == ST_TILE_CLEAR ||
        state == ST_TILE_QUEUE_READ ||
        state == ST_TILE_QUEUE_LOAD ||
        state == ST_TILE_QUEUE_DECODE ||
        state == ST_TILE_META_READ ||
        state == ST_TILE_META_LOAD ||
        state == ST_TILE_META_WAIT ||
        state == ST_TILE_META_DISPATCH;
    wire backend_dispatch_done = backend_dispatch_done_q;

    wire lane0_list_read_req;
    wire [ADDR_WIDTH-1:0] lane0_list_read_addr;
    wire [7:0] lane0_list_read_len;
    wire lane0_list_read_grant =
        backend_status_valid_q && m_axi_ar_hs && backend_ar_lane == 4'd0;
    wire lane0_list_read_rready;
    wire lane1_list_read_req;
    wire [ADDR_WIDTH-1:0] lane1_list_read_addr;
    wire [7:0] lane1_list_read_len;
    wire lane1_list_read_grant =
        backend_status_valid_q && m_axi_ar_hs && backend_ar_lane == 4'd1;
    wire lane1_list_read_rready;
    wire lane2_list_read_req;
    wire [ADDR_WIDTH-1:0] lane2_list_read_addr;
    wire [7:0] lane2_list_read_len;
    wire lane2_list_read_grant =
        backend_status_valid_q && m_axi_ar_hs && backend_ar_lane == 4'd2;
    wire lane2_list_read_rready;
    wire lane3_list_read_req;
    wire [ADDR_WIDTH-1:0] lane3_list_read_addr;
    wire [7:0] lane3_list_read_len;
    wire lane3_list_read_grant =
        backend_status_valid_q && m_axi_ar_hs && backend_ar_lane == 4'd3;
    wire lane3_list_read_rready;

    wire [3:0] lane_setup_req;
    wire [127:0] lane_setup_triangle;
    wire [3:0] lane_setup_grant;
    wire [511:0] lane_setup_rdata;
    wire [7:0] lane_setup_rresp;
    wire [3:0] lane_setup_rlast;
    wire [3:0] lane_setup_rvalid;
    wire setup_cache_mem_read_req;
    wire [ADDR_WIDTH-1:0] setup_cache_mem_read_addr;
    wire [1:0] setup_cache_mem_read_id;
    wire backend_setup_request_capture =
        backend_status_valid_q &&
        !backend_setup_request_valid &&
        !(m_axi_arvalid && backend_ar_lane[3:2] == 2'b01) &&
        setup_cache_mem_read_req;
    wire setup_cache_mem_read_grant = backend_setup_request_capture;
    wire [1:0] setup_cache_mem_read_grant_id =
        setup_cache_mem_read_id;
    wire setup_cache_mem_read_rready;
    wire setup_cache_busy;

    wire [3:0] lane_texture_req_valid;
    wire [3:0] lane_texture_req_ready;
    wire [3:0] lane_texture_rsp_valid;
    wire [3:0] lane_perspective_req_valid;
    wire [3:0] lane_perspective_req_ready;
    wire [3:0] lane_perspective_rsp_valid;

    wire lane0_texture_l2_req;
    wire [ADDR_WIDTH-1:0] lane0_texture_l2_addr;
    wire lane0_texture_l2_grant;
    wire [DATA_WIDTH-1:0] lane0_texture_l2_rdata;
    wire [1:0] lane0_texture_l2_rresp;
    wire lane0_texture_l2_rvalid;
    wire lane0_texture_l2_rready;
    wire lane1_texture_l2_req;
    wire [ADDR_WIDTH-1:0] lane1_texture_l2_addr;
    wire lane1_texture_l2_grant;
    wire [DATA_WIDTH-1:0] lane1_texture_l2_rdata;
    wire [1:0] lane1_texture_l2_rresp;
    wire lane1_texture_l2_rvalid;
    wire lane1_texture_l2_rready;
    wire lane2_texture_l2_req;
    wire [ADDR_WIDTH-1:0] lane2_texture_l2_addr;
    wire lane2_texture_l2_grant;
    wire [DATA_WIDTH-1:0] lane2_texture_l2_rdata;
    wire [1:0] lane2_texture_l2_rresp;
    wire lane2_texture_l2_rvalid;
    wire lane2_texture_l2_rready;
    wire lane3_texture_l2_req;
    wire [ADDR_WIDTH-1:0] lane3_texture_l2_addr;
    wire lane3_texture_l2_grant;
    wire [DATA_WIDTH-1:0] lane3_texture_l2_rdata;
    wire [1:0] lane3_texture_l2_rresp;
    wire lane3_texture_l2_rvalid;
    wire lane3_texture_l2_rready;
    wire texture_l2_mem_read_req;
    wire [ADDR_WIDTH-1:0] texture_l2_mem_read_addr;
    wire [2:0] texture_l2_mem_read_id;
    wire backend_l2_request_capture =
        backend_status_valid_q && !backend_l2_request_reserved_q &&
        texture_l2_mem_read_req;
    wire texture_l2_mem_read_grant = backend_l2_request_capture;
    wire [2:0] texture_l2_mem_read_grant_id =
        texture_l2_mem_read_id;
    wire texture_l2_mem_read_rready;
    wire backend_axi_rready;
    wire [M_AXI_ID_WIDTH-1:0] backend_rsp_rid;
    wire [DATA_WIDTH-1:0] backend_rsp_rdata;
    wire [1:0] backend_rsp_rresp;
    wire backend_rsp_rlast;
    wire backend_rsp_valid;
    wire backend_rsp_is_setup =
        backend_rsp_rid[M_AXI_ID_WIDTH-1:2] ==
        BACKEND_SETUP_READ_ID_BASE[M_AXI_ID_WIDTH-1:2];
    wire backend_rsp_is_list =
        backend_rsp_rid[M_AXI_ID_WIDTH-1:2] ==
        BACKEND_LIST_READ_ID_BASE[M_AXI_ID_WIDTH-1:2];
    wire [1:0] backend_list_rsp_lane = backend_rsp_rid[1:0];
    wire backend_rsp_is_texture_l2 =
        backend_rsp_rid[M_AXI_ID_WIDTH-1:3] ==
        BACKEND_L2_READ_ID_BASE[M_AXI_ID_WIDTH-1:3];
    wire backend_list_rsp_ready =
        backend_list_read_active[backend_list_rsp_lane] &&
        (backend_list_rsp_lane == 2'd0 ? lane0_list_read_rready :
         backend_list_rsp_lane == 2'd1 ? lane1_list_read_rready :
         backend_list_rsp_lane == 2'd2 ? lane2_list_read_rready :
                                         lane3_list_read_rready);
    wire backend_rsp_ready = backend_rsp_is_setup ?
        setup_cache_mem_read_rready :
        backend_rsp_is_list ? backend_list_rsp_ready :
        backend_rsp_is_texture_l2 ? texture_l2_mem_read_rready : 1'b1;
    wire backend_list_rsp_hs = backend_rsp_valid &&
        backend_rsp_is_list && backend_list_rsp_ready;
    wire setup_cache_mem_read_rvalid =
        backend_rsp_valid && backend_rsp_is_setup;
    wire [1:0] setup_cache_mem_read_response_id =
        backend_rsp_rid[1:0];
    wire texture_l2_mem_read_rvalid =
        backend_rsp_valid && backend_rsp_is_texture_l2;
    wire [2:0] texture_l2_mem_read_response_id =
        backend_rsp_rid[2:0];
    wire texture_l2_busy;

    assign m_axi_rready = backend_status_valid_q ?
        backend_axi_rready : frontend_axi_rready;

    // Keep the frontend AXI read-data channel independent from downstream
    // ARREADY.  As soon as an address request is presented, RREADY may be
    // asserted and remain high until the final response beat.  This is legal
    // AXI behavior and removes the former ARREADY -> frontend FSM -> RREADY
    // combinational cone from the 400 MHz GPU clock domain.
    always @(posedge clk) begin
        if (!resetn) begin
            m_axi_rready_q <= 1'b0;
        end else if (backend_status_valid_q || state == ST_IDLE) begin
            m_axi_rready_q <= 1'b0;
        end else if (m_axi_arvalid) begin
            m_axi_rready_q <= 1'b1;
        end else if (frontend_m_axi_r_hs && frontend_m_axi_rlast) begin
            m_axi_rready_q <= 1'b0;
        end
    end

    // Register frontend responses before they reach descriptor validation or
    // the central renderer FSM. The backend already used the same boundary;
    // without it the AXI clock-converter payload crossed a wide decode cone
    // directly into state and cache-control registers at 400 MHz.
    mygpu_axi_r_skid_buffer #(
        .ID_WIDTH(M_AXI_ID_WIDTH),
        .DATA_WIDTH(DATA_WIDTH)
    ) frontend_r_skid (
        .clk(clk),
        .resetn(resetn),
        .enable(!backend_status_valid_q),
        .s_rid(m_axi_rid),
        .s_rdata(m_axi_rdata),
        .s_rresp(m_axi_rresp),
        .s_rlast(m_axi_rlast),
        .s_rvalid(m_axi_rvalid),
        .s_rready(frontend_axi_rready),
        .m_rid(frontend_m_axi_rid),
        .m_rdata(frontend_m_axi_rdata),
        .m_rresp(frontend_m_axi_rresp),
        .m_rlast(frontend_m_axi_rlast),
        .m_rvalid(frontend_m_axi_rvalid),
        .m_rready(m_axi_rready_q)
    );

    mygpu_axi_r_skid_buffer #(
        .ID_WIDTH(M_AXI_ID_WIDTH),
        .DATA_WIDTH(DATA_WIDTH)
    ) backend_r_skid (
        .clk(clk),
        .resetn(resetn),
        .enable(backend_status_valid_q),
        .s_rid(m_axi_rid),
        .s_rdata(m_axi_rdata),
        .s_rresp(m_axi_rresp),
        .s_rlast(m_axi_rlast),
        .s_rvalid(m_axi_rvalid),
        .s_rready(backend_axi_rready),
        .m_rid(backend_rsp_rid),
        .m_rdata(backend_rsp_rdata),
        .m_rresp(backend_rsp_rresp),
        .m_rlast(backend_rsp_rlast),
        .m_rvalid(backend_rsp_valid),
        .m_rready(backend_rsp_ready)
    );

    wire lane0_busy;
    wire lane0_done;
    wire lane0_error;
    wire lane0_write_active;
    wire lane0_tile_fetch_active;
    wire lane0_raster_active;
    wire [31:0] lane0_debug_error_code;
    wire [31:0] lane0_debug_error_tri_index;
    wire [31:0] lane0_debug_error_tile_index;
    wire [31:0] lane0_debug_error_list_pos;
    wire [31:0] lane0_debug_error_tile_list_end;
    wire [31:0] lane0_debug_error_tile_count;
    wire [31:0] lane0_debug_error_tile_offset;
    wire [31:0] lane0_debug_error_axi_resp;
    wire [31:0] lane0_debug_error_list_word;
    wire [31:0] lane0_debug_error_list_read_addr;
    wire [31:0] lane0_debug_error_setup_read_addr;
    wire [31:0] lane0_debug_tiles_done;
    wire [31:0] lane0_debug_nonempty_tiles;
    wire [31:0] lane0_debug_busy_cycles;
    wire [31:0] lane0_debug_raster_cycles;
    wire [31:0] lane0_debug_writer_cycles;
    wire [31:0] lane0_debug_aw_stall_cycles;
    wire [31:0] lane0_debug_w_stall_cycles;
    wire [31:0] lane0_texture_cache_hits;
    wire [31:0] lane0_texture_cache_misses;
    wire [31:0] lane0_texture_cache_fills;
    wire [31:0] lane0_texture_cache_flushes;
    wire [31:0] lane0_texture_mshr_allocations;
    wire [31:0] lane0_texture_mshr_coalesces;
    wire [31:0] lane0_texture_hit_under_miss_cycles;
    wire [31:0] lane0_texture_mshr_max_occupancy;
    wire [2:0] lane0_texture_inflight;
    wire [1:0] lane0_debug_writer_last_bresp;
    wire lane0_skipped_write;
    wire lane0_tile_prefetch_current_hit;
    wire lane0_tile_prefetch_next_hit;
    wire lane0_tile_prefetch_request;
    wire lane0_tile_prefetch_completion;
    wire lane0_tile_prefetch_wait;
    reg [31:0] fragment_probe_sequence;
    always @(posedge clk) begin
        if (!resetn) fragment_probe_sequence <= 0;
        else if (start) fragment_probe_sequence <= fragment_probe_sequence + 1'b1;
    end
    wire lane1_fragment_probe_valid, lane2_fragment_probe_valid, lane3_fragment_probe_valid;
    wire [1215:0] lane1_fragment_probe_data, lane2_fragment_probe_data, lane3_fragment_probe_data;
    wire lane0_fragment_probe_valid;
    wire [1215:0] lane0_fragment_probe_data;

    wire lane1_busy;
    wire lane1_done;
    wire lane1_error;
    wire lane1_write_active;
    wire lane1_tile_fetch_active;
    wire lane1_raster_active;
    wire [31:0] lane1_debug_error_code;
    wire [31:0] lane1_debug_error_tri_index;
    wire [31:0] lane1_debug_error_tile_index;
    wire [31:0] lane1_debug_error_list_pos;
    wire [31:0] lane1_debug_error_tile_list_end;
    wire [31:0] lane1_debug_error_tile_count;
    wire [31:0] lane1_debug_error_tile_offset;
    wire [31:0] lane1_debug_error_axi_resp;
    wire [31:0] lane1_debug_error_list_word;
    wire [31:0] lane1_debug_error_list_read_addr;
    wire [31:0] lane1_debug_error_setup_read_addr;
    wire [31:0] lane1_debug_tiles_done;
    wire [31:0] lane1_debug_nonempty_tiles;
    wire [31:0] lane1_debug_busy_cycles;
    wire [31:0] lane1_debug_raster_cycles;
    wire [31:0] lane1_debug_writer_cycles;
    wire [31:0] lane1_debug_aw_stall_cycles;
    wire [31:0] lane1_debug_w_stall_cycles;
    wire [31:0] lane1_texture_cache_hits;
    wire [31:0] lane1_texture_cache_misses;
    wire [31:0] lane1_texture_cache_fills;
    wire [31:0] lane1_texture_cache_flushes;
    wire [31:0] lane1_texture_mshr_allocations;
    wire [31:0] lane1_texture_mshr_coalesces;
    wire [31:0] lane1_texture_hit_under_miss_cycles;
    wire [31:0] lane1_texture_mshr_max_occupancy;
    wire [2:0] lane1_texture_inflight;
    wire [1:0] lane1_debug_writer_last_bresp;
    wire lane1_skipped_write;
    wire lane1_tile_prefetch_current_hit;
    wire lane1_tile_prefetch_next_hit;
    wire lane1_tile_prefetch_request;
    wire lane1_tile_prefetch_completion;
    wire lane1_tile_prefetch_wait;

    wire lane2_busy;
    wire lane2_done;
    wire lane2_error;
    wire lane2_write_active;
    wire lane2_tile_fetch_active;
    wire lane2_raster_active;
    wire [31:0] lane2_debug_error_code;
    wire [31:0] lane2_debug_error_tri_index;
    wire [31:0] lane2_debug_error_tile_index;
    wire [31:0] lane2_debug_error_list_pos;
    wire [31:0] lane2_debug_error_tile_list_end;
    wire [31:0] lane2_debug_error_tile_count;
    wire [31:0] lane2_debug_error_tile_offset;
    wire [31:0] lane2_debug_error_axi_resp;
    wire [31:0] lane2_debug_error_list_word;
    wire [31:0] lane2_debug_error_list_read_addr;
    wire [31:0] lane2_debug_error_setup_read_addr;
    wire [31:0] lane2_debug_tiles_done;
    wire [31:0] lane2_debug_nonempty_tiles;
    wire [31:0] lane2_debug_busy_cycles;
    wire [31:0] lane2_debug_raster_cycles;
    wire [31:0] lane2_debug_writer_cycles;
    wire [31:0] lane2_debug_aw_stall_cycles;
    wire [31:0] lane2_debug_w_stall_cycles;
    wire [31:0] lane2_texture_cache_hits;
    wire [31:0] lane2_texture_cache_misses;
    wire [31:0] lane2_texture_cache_fills;
    wire [31:0] lane2_texture_cache_flushes;
    wire [31:0] lane2_texture_mshr_allocations;
    wire [31:0] lane2_texture_mshr_coalesces;
    wire [31:0] lane2_texture_hit_under_miss_cycles;
    wire [31:0] lane2_texture_mshr_max_occupancy;
    wire [2:0] lane2_texture_inflight;
    wire [1:0] lane2_debug_writer_last_bresp;
    wire lane2_skipped_write;
    wire lane2_tile_prefetch_current_hit;
    wire lane2_tile_prefetch_next_hit;
    wire lane2_tile_prefetch_request;
    wire lane2_tile_prefetch_completion;
    wire lane2_tile_prefetch_wait;

    wire lane3_busy;
    wire lane3_done;
    wire lane3_error;
    wire lane3_write_active;
    wire lane3_tile_fetch_active;
    wire lane3_raster_active;
    wire [31:0] lane3_debug_error_code;
    wire [31:0] lane3_debug_error_tri_index;
    wire [31:0] lane3_debug_error_tile_index;
    wire [31:0] lane3_debug_error_list_pos;
    wire [31:0] lane3_debug_error_tile_list_end;
    wire [31:0] lane3_debug_error_tile_count;
    wire [31:0] lane3_debug_error_tile_offset;
    wire [31:0] lane3_debug_error_axi_resp;
    wire [31:0] lane3_debug_error_list_word;
    wire [31:0] lane3_debug_error_list_read_addr;
    wire [31:0] lane3_debug_error_setup_read_addr;
    wire [31:0] lane3_debug_tiles_done;
    wire [31:0] lane3_debug_nonempty_tiles;
    wire [31:0] lane3_debug_busy_cycles;
    wire [31:0] lane3_debug_raster_cycles;
    wire [31:0] lane3_debug_writer_cycles;
    wire [31:0] lane3_debug_aw_stall_cycles;
    wire [31:0] lane3_debug_w_stall_cycles;
    wire [31:0] lane3_texture_cache_hits;
    wire [31:0] lane3_texture_cache_misses;
    wire [31:0] lane3_texture_cache_fills;
    wire [31:0] lane3_texture_cache_flushes;
    wire [31:0] lane3_texture_mshr_allocations;
    wire [31:0] lane3_texture_mshr_coalesces;
    wire [31:0] lane3_texture_hit_under_miss_cycles;
    wire [31:0] lane3_texture_mshr_max_occupancy;
    wire [2:0] lane3_texture_inflight;
    wire [1:0] lane3_debug_writer_last_bresp;
    wire lane3_skipped_write;
    wire lane3_tile_prefetch_current_hit;
    wire lane3_tile_prefetch_next_hit;
    wire lane3_tile_prefetch_request;
    wire lane3_tile_prefetch_completion;
    wire lane3_tile_prefetch_wait;

    // Register raw one-bit lane events at the lane boundary.  The central
    // counters retain every event, but no longer route a carry-chain result
    // directly from four distant backends into a 32-bit accumulator at 400 MHz.
    reg [3:0] tile_prefetch_current_hit_event_bits_q;
    reg [3:0] tile_prefetch_next_hit_event_bits_q;
    reg [3:0] tile_prefetch_request_event_bits_q;
    reg [3:0] tile_prefetch_completion_event_bits_q;
    reg [3:0] tile_prefetch_wait_event_bits_q;
    wire [2:0] tile_prefetch_current_hit_events_q =
        {2'd0, tile_prefetch_current_hit_event_bits_q[0]} +
        {2'd0, tile_prefetch_current_hit_event_bits_q[1]} +
        {2'd0, tile_prefetch_current_hit_event_bits_q[2]} +
        {2'd0, tile_prefetch_current_hit_event_bits_q[3]};

    wire [4:0] texture_context_inflight_sum =
        {2'd0, lane0_texture_inflight} +
        {2'd0, lane1_texture_inflight} +
        {2'd0, lane2_texture_inflight} +
        {2'd0, lane3_texture_inflight};
    wire [2:0] texture_context_active_lanes =
        {2'd0, lane0_texture_inflight != 3'd0} +
        {2'd0, lane1_texture_inflight != 3'd0} +
        {2'd0, lane2_texture_inflight != 3'd0} +
        {2'd0, lane3_texture_inflight != 3'd0};
    wire [2:0] texture_context_parallel_lanes =
        {2'd0, lane0_texture_inflight > 3'd1} +
        {2'd0, lane1_texture_inflight > 3'd1} +
        {2'd0, lane2_texture_inflight > 3'd1} +
        {2'd0, lane3_texture_inflight > 3'd1};
    wire [2:0] texture_context_full_lanes =
        {2'd0, lane0_texture_inflight == 3'd4} +
        {2'd0, lane1_texture_inflight == 3'd4} +
        {2'd0, lane2_texture_inflight == 3'd4} +
        {2'd0, lane3_texture_inflight == 3'd4};
    wire [2:0] texture_context_max_lane01 =
        lane0_texture_inflight > lane1_texture_inflight ?
            lane0_texture_inflight : lane1_texture_inflight;
    wire [2:0] texture_context_max_lane23 =
        lane2_texture_inflight > lane3_texture_inflight ?
            lane2_texture_inflight : lane3_texture_inflight;
    wire [2:0] texture_context_max_lane =
        texture_context_max_lane01 > texture_context_max_lane23 ?
            texture_context_max_lane01 : texture_context_max_lane23;
    reg [4:0] texture_context_inflight_sum_q;
    reg [2:0] texture_context_active_lanes_q;
    reg [2:0] texture_context_parallel_lanes_q;
    reg [2:0] texture_context_full_lanes_q;
    reg [2:0] texture_context_max_lane_q;
    wire [2:0] tile_prefetch_next_hit_events_q =
        {2'd0, tile_prefetch_next_hit_event_bits_q[0]} +
        {2'd0, tile_prefetch_next_hit_event_bits_q[1]} +
        {2'd0, tile_prefetch_next_hit_event_bits_q[2]} +
        {2'd0, tile_prefetch_next_hit_event_bits_q[3]};
    wire [2:0] tile_prefetch_request_events_q =
        {2'd0, tile_prefetch_request_event_bits_q[0]} +
        {2'd0, tile_prefetch_request_event_bits_q[1]} +
        {2'd0, tile_prefetch_request_event_bits_q[2]} +
        {2'd0, tile_prefetch_request_event_bits_q[3]};
    wire [2:0] tile_prefetch_completion_events_q =
        {2'd0, tile_prefetch_completion_event_bits_q[0]} +
        {2'd0, tile_prefetch_completion_event_bits_q[1]} +
        {2'd0, tile_prefetch_completion_event_bits_q[2]} +
        {2'd0, tile_prefetch_completion_event_bits_q[3]};
    wire [2:0] tile_prefetch_wait_events_q =
        {2'd0, tile_prefetch_wait_event_bits_q[0]} +
        {2'd0, tile_prefetch_wait_event_bits_q[1]} +
        {2'd0, tile_prefetch_wait_event_bits_q[2]} +
        {2'd0, tile_prefetch_wait_event_bits_q[3]};

    wire [31:0] texture_cache_hits_pair01 =
        lane0_texture_cache_hits + lane1_texture_cache_hits;
    wire [31:0] texture_cache_hits_pair23 =
        lane2_texture_cache_hits + lane3_texture_cache_hits;
    wire [31:0] texture_cache_misses_pair01 =
        lane0_texture_cache_misses + lane1_texture_cache_misses;
    wire [31:0] texture_cache_misses_pair23 =
        lane2_texture_cache_misses + lane3_texture_cache_misses;
    wire [31:0] texture_cache_fills_pair01 =
        lane0_texture_cache_fills + lane1_texture_cache_fills;
    wire [31:0] texture_cache_fills_pair23 =
        lane2_texture_cache_fills + lane3_texture_cache_fills;
    wire [31:0] texture_cache_flushes_pair01 =
        lane0_texture_cache_flushes + lane1_texture_cache_flushes;
    wire [31:0] texture_cache_flushes_pair23 =
        lane2_texture_cache_flushes + lane3_texture_cache_flushes;
    wire [31:0] texture_mshr_allocations_pair01 =
        lane0_texture_mshr_allocations + lane1_texture_mshr_allocations;
    wire [31:0] texture_mshr_allocations_pair23 =
        lane2_texture_mshr_allocations + lane3_texture_mshr_allocations;
    wire [31:0] texture_mshr_coalesces_pair01 =
        lane0_texture_mshr_coalesces + lane1_texture_mshr_coalesces;
    wire [31:0] texture_mshr_coalesces_pair23 =
        lane2_texture_mshr_coalesces + lane3_texture_mshr_coalesces;
    wire [31:0] texture_hit_under_miss_pair01 =
        lane0_texture_hit_under_miss_cycles +
        lane1_texture_hit_under_miss_cycles;
    wire [31:0] texture_hit_under_miss_pair23 =
        lane2_texture_hit_under_miss_cycles +
        lane3_texture_hit_under_miss_cycles;
    reg [31:0] texture_cache_hits_pair01_q;
    reg [31:0] texture_cache_hits_pair23_q;
    reg [31:0] texture_cache_misses_pair01_q;
    reg [31:0] texture_cache_misses_pair23_q;
    reg [31:0] texture_cache_fills_pair01_q;
    reg [31:0] texture_cache_fills_pair23_q;
    reg [31:0] texture_cache_flushes_pair01_q;
    reg [31:0] texture_cache_flushes_pair23_q;
    reg [31:0] texture_mshr_allocations_pair01_q;
    reg [31:0] texture_mshr_allocations_pair23_q;
    reg [31:0] texture_mshr_coalesces_pair01_q;
    reg [31:0] texture_mshr_coalesces_pair23_q;
    reg [31:0] texture_hit_under_miss_pair01_q;
    reg [31:0] texture_hit_under_miss_pair23_q;
    wire [31:0] texture_cache_hits_sum =
        texture_cache_hits_pair01_q + texture_cache_hits_pair23_q;
    wire [31:0] texture_cache_misses_sum =
        texture_cache_misses_pair01_q + texture_cache_misses_pair23_q;
    wire [31:0] texture_cache_fills_sum =
        texture_cache_fills_pair01_q + texture_cache_fills_pair23_q;
    wire [31:0] texture_cache_flushes_sum =
        texture_cache_flushes_pair01_q + texture_cache_flushes_pair23_q;
    wire [31:0] texture_mshr_allocations_sum =
        texture_mshr_allocations_pair01_q +
        texture_mshr_allocations_pair23_q;
    wire [31:0] texture_mshr_coalesces_sum =
        texture_mshr_coalesces_pair01_q +
        texture_mshr_coalesces_pair23_q;
    wire [31:0] texture_hit_under_miss_cycles_sum =
        texture_hit_under_miss_pair01_q +
        texture_hit_under_miss_pair23_q;
    reg [31:0] texture_cache_hits_q;
    reg [31:0] texture_cache_misses_q;
    reg [31:0] texture_cache_fills_q;
    reg [31:0] texture_cache_flushes_q;
    reg [31:0] texture_mshr_allocations_q;
    reg [31:0] texture_mshr_coalesces_q;
    reg [31:0] texture_hit_under_miss_cycles_q;
    wire [2:0] texture_mshr_max_lane01 =
        lane0_texture_mshr_max_occupancy[2:0] >
                lane1_texture_mshr_max_occupancy[2:0] ?
            lane0_texture_mshr_max_occupancy[2:0] :
            lane1_texture_mshr_max_occupancy[2:0];
    wire [2:0] texture_mshr_max_lane23 =
        lane2_texture_mshr_max_occupancy[2:0] >
                lane3_texture_mshr_max_occupancy[2:0] ?
            lane2_texture_mshr_max_occupancy[2:0] :
            lane3_texture_mshr_max_occupancy[2:0];
    reg [2:0] texture_mshr_max_occupancy_q;

    // Keep live lane occupancy out of the carry chains of the lifetime debug
    // counters. These one-cycle samples preserve the counters while making
    // their data path local and bounded to five bits before accumulation.
    always @(posedge clk) begin
        if (!resetn) begin
            texture_context_inflight_sum_q <= 5'd0;
            texture_context_active_lanes_q <= 3'd0;
            texture_context_parallel_lanes_q <= 3'd0;
            texture_context_full_lanes_q <= 3'd0;
            texture_context_max_lane_q <= 3'd0;
        end else begin
            texture_context_inflight_sum_q <= texture_context_inflight_sum;
            texture_context_active_lanes_q <= texture_context_active_lanes;
            texture_context_parallel_lanes_q <=
                texture_context_parallel_lanes;
            texture_context_full_lanes_q <= texture_context_full_lanes;
            texture_context_max_lane_q <= texture_context_max_lane;
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            texture_cache_hits_pair01_q <= 32'd0;
            texture_cache_hits_pair23_q <= 32'd0;
            texture_cache_misses_pair01_q <= 32'd0;
            texture_cache_misses_pair23_q <= 32'd0;
            texture_cache_fills_pair01_q <= 32'd0;
            texture_cache_fills_pair23_q <= 32'd0;
            texture_cache_flushes_pair01_q <= 32'd0;
            texture_cache_flushes_pair23_q <= 32'd0;
            texture_mshr_allocations_pair01_q <= 32'd0;
            texture_mshr_allocations_pair23_q <= 32'd0;
            texture_mshr_coalesces_pair01_q <= 32'd0;
            texture_mshr_coalesces_pair23_q <= 32'd0;
            texture_hit_under_miss_pair01_q <= 32'd0;
            texture_hit_under_miss_pair23_q <= 32'd0;
            texture_cache_hits_q <= 32'd0;
            texture_cache_misses_q <= 32'd0;
            texture_cache_fills_q <= 32'd0;
            texture_cache_flushes_q <= 32'd0;
            texture_mshr_allocations_q <= 32'd0;
            texture_mshr_coalesces_q <= 32'd0;
            texture_hit_under_miss_cycles_q <= 32'd0;
            texture_mshr_max_occupancy_q <= 3'd0;
        end else begin
            texture_cache_hits_pair01_q <= texture_cache_hits_pair01;
            texture_cache_hits_pair23_q <= texture_cache_hits_pair23;
            texture_cache_misses_pair01_q <= texture_cache_misses_pair01;
            texture_cache_misses_pair23_q <= texture_cache_misses_pair23;
            texture_cache_fills_pair01_q <= texture_cache_fills_pair01;
            texture_cache_fills_pair23_q <= texture_cache_fills_pair23;
            texture_cache_flushes_pair01_q <=
                texture_cache_flushes_pair01;
            texture_cache_flushes_pair23_q <=
                texture_cache_flushes_pair23;
            texture_mshr_allocations_pair01_q <=
                texture_mshr_allocations_pair01;
            texture_mshr_allocations_pair23_q <=
                texture_mshr_allocations_pair23;
            texture_mshr_coalesces_pair01_q <=
                texture_mshr_coalesces_pair01;
            texture_mshr_coalesces_pair23_q <=
                texture_mshr_coalesces_pair23;
            texture_hit_under_miss_pair01_q <=
                texture_hit_under_miss_pair01;
            texture_hit_under_miss_pair23_q <=
                texture_hit_under_miss_pair23;
            texture_cache_hits_q <= texture_cache_hits_sum;
            texture_cache_misses_q <= texture_cache_misses_sum;
            texture_cache_fills_q <= texture_cache_fills_sum;
            texture_cache_flushes_q <= texture_cache_flushes_sum;
            texture_mshr_allocations_q <= texture_mshr_allocations_sum;
            texture_mshr_coalesces_q <= texture_mshr_coalesces_sum;
            texture_hit_under_miss_cycles_q <=
                texture_hit_under_miss_cycles_sum;
            texture_mshr_max_occupancy_q <=
                texture_mshr_max_lane01 > texture_mshr_max_lane23 ?
                    texture_mshr_max_lane01 : texture_mshr_max_lane23;
        end
    end

    assign debug_texture_cache_hits = texture_cache_hits_q;
    assign debug_texture_cache_misses = texture_cache_misses_q;
    assign debug_texture_cache_fills = texture_cache_fills_q;
    assign debug_texture_cache_flushes = texture_cache_flushes_q;
    assign debug_texture_mshr_allocations = texture_mshr_allocations_q;
    assign debug_texture_mshr_coalesces = texture_mshr_coalesces_q;
    assign debug_texture_hit_under_miss_cycles =
        texture_hit_under_miss_cycles_q;
    assign debug_texture_mshr_max_occupancy =
        {29'd0, texture_mshr_max_occupancy_q};

    wire [M_AXI_ID_WIDTH-1:0] lane0_m_axi_awid;
    wire [ADDR_WIDTH-1:0] lane0_m_axi_awaddr;
    wire [7:0] lane0_m_axi_awlen;
    wire [2:0] lane0_m_axi_awsize;
    wire [1:0] lane0_m_axi_awburst;
    wire lane0_m_axi_awlock;
    wire [3:0] lane0_m_axi_awcache;
    wire [2:0] lane0_m_axi_awprot;
    wire [3:0] lane0_m_axi_awqos;
    wire lane0_m_axi_awvalid;
    wire lane0_m_axi_awready;
    wire [DATA_WIDTH-1:0] lane0_m_axi_wdata;
    wire [STRB_WIDTH-1:0] lane0_m_axi_wstrb;
    wire lane0_m_axi_wlast;
    wire lane0_m_axi_wvalid;
    wire lane0_m_axi_wready;
    wire [1:0] lane0_m_axi_bresp;
    wire lane0_m_axi_bvalid;
    wire lane0_m_axi_bready;

    wire [M_AXI_ID_WIDTH-1:0] lane1_m_axi_awid;
    wire [ADDR_WIDTH-1:0] lane1_m_axi_awaddr;
    wire [7:0] lane1_m_axi_awlen;
    wire [2:0] lane1_m_axi_awsize;
    wire [1:0] lane1_m_axi_awburst;
    wire lane1_m_axi_awlock;
    wire [3:0] lane1_m_axi_awcache;
    wire [2:0] lane1_m_axi_awprot;
    wire [3:0] lane1_m_axi_awqos;
    wire lane1_m_axi_awvalid;
    wire lane1_m_axi_awready;
    wire [DATA_WIDTH-1:0] lane1_m_axi_wdata;
    wire [STRB_WIDTH-1:0] lane1_m_axi_wstrb;
    wire lane1_m_axi_wlast;
    wire lane1_m_axi_wvalid;
    wire lane1_m_axi_wready;
    wire [1:0] lane1_m_axi_bresp;
    wire lane1_m_axi_bvalid;
    wire lane1_m_axi_bready;

    wire [M_AXI_ID_WIDTH-1:0] lane2_m_axi_awid;
    wire [ADDR_WIDTH-1:0] lane2_m_axi_awaddr;
    wire [7:0] lane2_m_axi_awlen;
    wire [2:0] lane2_m_axi_awsize;
    wire [1:0] lane2_m_axi_awburst;
    wire lane2_m_axi_awlock;
    wire [3:0] lane2_m_axi_awcache;
    wire [2:0] lane2_m_axi_awprot;
    wire [3:0] lane2_m_axi_awqos;
    wire lane2_m_axi_awvalid;
    wire lane2_m_axi_awready;
    wire [DATA_WIDTH-1:0] lane2_m_axi_wdata;
    wire [STRB_WIDTH-1:0] lane2_m_axi_wstrb;
    wire lane2_m_axi_wlast;
    wire lane2_m_axi_wvalid;
    wire lane2_m_axi_wready;
    wire [1:0] lane2_m_axi_bresp;
    wire lane2_m_axi_bvalid;
    wire lane2_m_axi_bready;

    wire [M_AXI_ID_WIDTH-1:0] lane3_m_axi_awid;
    wire [ADDR_WIDTH-1:0] lane3_m_axi_awaddr;
    wire [7:0] lane3_m_axi_awlen;
    wire [2:0] lane3_m_axi_awsize;
    wire [1:0] lane3_m_axi_awburst;
    wire lane3_m_axi_awlock;
    wire [3:0] lane3_m_axi_awcache;
    wire [2:0] lane3_m_axi_awprot;
    wire [3:0] lane3_m_axi_awqos;
    wire lane3_m_axi_awvalid;
    wire lane3_m_axi_awready;
    wire [DATA_WIDTH-1:0] lane3_m_axi_wdata;
    wire [STRB_WIDTH-1:0] lane3_m_axi_wstrb;
    wire lane3_m_axi_wlast;
    wire lane3_m_axi_wvalid;
    wire lane3_m_axi_wready;
    wire [1:0] lane3_m_axi_bresp;
    wire lane3_m_axi_bvalid;
    wire lane3_m_axi_bready;

    wire fb_clear_busy;
    wire fb_clear_done;
    wire fb_clear_error;
    wire [M_AXI_ID_WIDTH-1:0] fb_clear_m_axi_awid;
    wire [ADDR_WIDTH-1:0] fb_clear_m_axi_awaddr;
    wire [7:0] fb_clear_m_axi_awlen;
    wire [2:0] fb_clear_m_axi_awsize;
    wire [1:0] fb_clear_m_axi_awburst;
    wire fb_clear_m_axi_awlock;
    wire [3:0] fb_clear_m_axi_awcache;
    wire [2:0] fb_clear_m_axi_awprot;
    wire [3:0] fb_clear_m_axi_awqos;
    wire fb_clear_m_axi_awvalid;
    wire fb_clear_m_axi_awready;
    wire [DATA_WIDTH-1:0] fb_clear_m_axi_wdata;
    wire [STRB_WIDTH-1:0] fb_clear_m_axi_wstrb;
    wire fb_clear_m_axi_wlast;
    wire fb_clear_m_axi_wvalid;
    wire fb_clear_m_axi_wready;
    wire [1:0] fb_clear_m_axi_bresp;
    wire fb_clear_m_axi_bvalid;
    wire fb_clear_m_axi_bready;
    wire [31:0] fb_clear_debug_bursts;
    wire [31:0] fb_clear_debug_beats;
    wire [31:0] fb_clear_debug_aw_stall_cycles;
    wire [31:0] fb_clear_debug_w_stall_cycles;
    wire [1:0] fb_clear_debug_last_bresp;

    wire fb_clear_axi_active = fb_clear_busy;

    wire geometry_trace_busy;
    wire geometry_trace_done;
    wire geometry_trace_error;
    wire [1:0] geometry_trace_error_resp;
    wire [M_AXI_ID_WIDTH-1:0] geometry_trace_m_axi_awid;
    wire [ADDR_WIDTH-1:0] geometry_trace_m_axi_awaddr;
    wire [7:0] geometry_trace_m_axi_awlen;
    wire [2:0] geometry_trace_m_axi_awsize;
    wire [1:0] geometry_trace_m_axi_awburst;
    wire geometry_trace_m_axi_awlock;
    wire [3:0] geometry_trace_m_axi_awcache;
    wire [2:0] geometry_trace_m_axi_awprot;
    wire [3:0] geometry_trace_m_axi_awqos;
    wire geometry_trace_m_axi_awvalid;
    wire geometry_trace_m_axi_awready;
    wire [DATA_WIDTH-1:0] geometry_trace_m_axi_wdata;
    wire [STRB_WIDTH-1:0] geometry_trace_m_axi_wstrb;
    wire geometry_trace_m_axi_wlast;
    wire geometry_trace_m_axi_wvalid;
    wire geometry_trace_m_axi_wready;
    wire [1:0] geometry_trace_m_axi_bresp;
    wire geometry_trace_m_axi_bvalid;
    wire geometry_trace_m_axi_bready;

    wire backend_lane0_available = !lane0_busy && !backend_lane0_reserved;
    wire backend_lane1_available = !lane1_busy && !backend_lane1_reserved;
    wire backend_lane2_available = !lane2_busy && !backend_lane2_reserved;
    wire backend_lane3_available = !lane3_busy && !backend_lane3_reserved;

    // A registered grant exists only while a backend writer owns AXI.  The
    // renderer does not leave the backend phase until every grant is retired,
    // so qualifying lane handshakes with the broad FSM decode is redundant
    // and puts that decode on every writer's AW/W/B timing path.
    wire backend_write_active = backend_write_grant_valid;
    wire lane0_write_granted =
        backend_write_active && backend_write_grant_lane == 2'd0;
    wire lane1_write_granted =
        backend_write_active && backend_write_grant_lane == 2'd1;
    wire lane2_write_granted =
        backend_write_active && backend_write_grant_lane == 2'd2;
    wire lane3_write_granted =
        backend_write_active && backend_write_grant_lane == 2'd3;
    wire lane0_wait_writeback = lane0_write_active && !lane0_write_granted;
    wire lane1_wait_writeback = lane1_write_active && !lane1_write_granted;
    wire lane2_wait_writeback = lane2_write_active && !lane2_write_granted;
    wire lane3_wait_writeback = lane3_write_active && !lane3_write_granted;
    wire lane0_active_for_scheduler = lane0_busy || backend_lane0_reserved;
    wire lane1_active_for_scheduler = lane1_busy || backend_lane1_reserved;
    wire lane2_active_for_scheduler = lane2_busy || backend_lane2_reserved;
    wire lane3_active_for_scheduler = lane3_busy || backend_lane3_reserved;
    wire [2:0] backend_active_lane_count =
        {2'b00, lane0_active_for_scheduler} +
        {2'b00, lane1_active_for_scheduler} +
        {2'b00, lane2_active_for_scheduler} +
        {2'b00, lane3_active_for_scheduler};
    wire backend_selected_awvalid =
        backend_write_grant_lane == 2'd0 ? lane0_m_axi_awvalid :
        backend_write_grant_lane == 2'd1 ? lane1_m_axi_awvalid :
        backend_write_grant_lane == 2'd2 ? lane2_m_axi_awvalid :
        lane3_m_axi_awvalid;
    wire backend_selected_wvalid =
        backend_write_grant_lane == 2'd0 ? lane0_m_axi_wvalid :
        backend_write_grant_lane == 2'd1 ? lane1_m_axi_wvalid :
        backend_write_grant_lane == 2'd2 ? lane2_m_axi_wvalid :
        lane3_m_axi_wvalid;
    wire backend_selected_bready =
        backend_write_grant_lane == 2'd0 ? lane0_m_axi_bready :
        backend_write_grant_lane == 2'd1 ? lane1_m_axi_bready :
        backend_write_grant_lane == 2'd2 ? lane2_m_axi_bready :
        lane3_m_axi_bready;
    // Writers hold BUSY until the granted transaction has drained, including
    // B. Sample all lanes together so selection and retirement use one epoch.
    (* DONT_TOUCH = "TRUE" *) reg [3:0] backend_writer_active_q;
    wire backend_selected_write_active =
        backend_writer_active_q[backend_write_grant_lane];
    always @(posedge clk) begin
        if (!resetn)
            backend_writer_active_q <= 4'b0000;
        else
            backend_writer_active_q <= {lane3_write_active, lane2_write_active,
                                       lane1_write_active, lane0_write_active};
    end

    wire [M_AXI_ID_WIDTH-1:0] backend_m_axi_awid =
        backend_write_grant_lane == 2'd0 ? lane0_m_axi_awid :
        backend_write_grant_lane == 2'd1 ? lane1_m_axi_awid :
        backend_write_grant_lane == 2'd2 ? lane2_m_axi_awid :
        lane3_m_axi_awid;
    wire [ADDR_WIDTH-1:0] backend_m_axi_awaddr =
        backend_write_grant_lane == 2'd0 ? lane0_m_axi_awaddr :
        backend_write_grant_lane == 2'd1 ? lane1_m_axi_awaddr :
        backend_write_grant_lane == 2'd2 ? lane2_m_axi_awaddr :
        lane3_m_axi_awaddr;
    wire [7:0] backend_m_axi_awlen =
        backend_write_grant_lane == 2'd0 ? lane0_m_axi_awlen :
        backend_write_grant_lane == 2'd1 ? lane1_m_axi_awlen :
        backend_write_grant_lane == 2'd2 ? lane2_m_axi_awlen :
        lane3_m_axi_awlen;
    wire [2:0] backend_m_axi_awsize =
        backend_write_grant_lane == 2'd0 ? lane0_m_axi_awsize :
        backend_write_grant_lane == 2'd1 ? lane1_m_axi_awsize :
        backend_write_grant_lane == 2'd2 ? lane2_m_axi_awsize :
        lane3_m_axi_awsize;
    wire [1:0] backend_m_axi_awburst =
        backend_write_grant_lane == 2'd0 ? lane0_m_axi_awburst :
        backend_write_grant_lane == 2'd1 ? lane1_m_axi_awburst :
        backend_write_grant_lane == 2'd2 ? lane2_m_axi_awburst :
        lane3_m_axi_awburst;
    wire backend_m_axi_awlock =
        backend_write_grant_lane == 2'd0 ? lane0_m_axi_awlock :
        backend_write_grant_lane == 2'd1 ? lane1_m_axi_awlock :
        backend_write_grant_lane == 2'd2 ? lane2_m_axi_awlock :
        lane3_m_axi_awlock;
    wire [3:0] backend_m_axi_awcache =
        backend_write_grant_lane == 2'd0 ? lane0_m_axi_awcache :
        backend_write_grant_lane == 2'd1 ? lane1_m_axi_awcache :
        backend_write_grant_lane == 2'd2 ? lane2_m_axi_awcache :
        lane3_m_axi_awcache;
    wire [2:0] backend_m_axi_awprot =
        backend_write_grant_lane == 2'd0 ? lane0_m_axi_awprot :
        backend_write_grant_lane == 2'd1 ? lane1_m_axi_awprot :
        backend_write_grant_lane == 2'd2 ? lane2_m_axi_awprot :
        lane3_m_axi_awprot;
    wire [3:0] backend_m_axi_awqos =
        backend_write_grant_lane == 2'd0 ? lane0_m_axi_awqos :
        backend_write_grant_lane == 2'd1 ? lane1_m_axi_awqos :
        backend_write_grant_lane == 2'd2 ? lane2_m_axi_awqos :
        lane3_m_axi_awqos;
    wire [DATA_WIDTH-1:0] backend_m_axi_wdata =
        backend_write_grant_lane == 2'd0 ? lane0_m_axi_wdata :
        backend_write_grant_lane == 2'd1 ? lane1_m_axi_wdata :
        backend_write_grant_lane == 2'd2 ? lane2_m_axi_wdata :
        lane3_m_axi_wdata;
    wire [STRB_WIDTH-1:0] backend_m_axi_wstrb =
        backend_write_grant_lane == 2'd0 ? lane0_m_axi_wstrb :
        backend_write_grant_lane == 2'd1 ? lane1_m_axi_wstrb :
        backend_write_grant_lane == 2'd2 ? lane2_m_axi_wstrb :
        lane3_m_axi_wstrb;
    wire backend_m_axi_wlast =
        backend_write_grant_lane == 2'd0 ? lane0_m_axi_wlast :
        backend_write_grant_lane == 2'd1 ? lane1_m_axi_wlast :
        backend_write_grant_lane == 2'd2 ? lane2_m_axi_wlast :
        lane3_m_axi_wlast;
    wire backend_m_axi_bready =
        backend_write_grant_lane == 2'd0 ? lane0_m_axi_bready :
        backend_write_grant_lane == 2'd1 ? lane1_m_axi_bready :
        backend_write_grant_lane == 2'd2 ? lane2_m_axi_bready :
        lane3_m_axi_bready;

    assign lane0_m_axi_awready =
        lane0_write_granted ? m_axi_awready : 1'b0;
    assign lane1_m_axi_awready =
        lane1_write_granted ? m_axi_awready : 1'b0;
    assign lane2_m_axi_awready =
        lane2_write_granted ? m_axi_awready : 1'b0;
    assign lane3_m_axi_awready =
        lane3_write_granted ? m_axi_awready : 1'b0;
    assign lane0_m_axi_wready =
        lane0_write_granted ? m_axi_wready : 1'b0;
    assign lane1_m_axi_wready =
        lane1_write_granted ? m_axi_wready : 1'b0;
    assign lane2_m_axi_wready =
        lane2_write_granted ? m_axi_wready : 1'b0;
    assign lane3_m_axi_wready =
        lane3_write_granted ? m_axi_wready : 1'b0;
    assign lane0_m_axi_bresp = m_axi_bresp;
    assign lane1_m_axi_bresp = m_axi_bresp;
    assign lane2_m_axi_bresp = m_axi_bresp;
    assign lane3_m_axi_bresp = m_axi_bresp;
    assign lane0_m_axi_bvalid =
        lane0_write_granted ? m_axi_bvalid : 1'b0;
    assign lane1_m_axi_bvalid =
        lane1_write_granted ? m_axi_bvalid : 1'b0;
    assign lane2_m_axi_bvalid =
        lane2_write_granted ? m_axi_bvalid : 1'b0;
    assign lane3_m_axi_bvalid =
        lane3_write_granted ? m_axi_bvalid : 1'b0;

    wire backend_lanes_idle =
        !lane0_busy && !lane1_busy && !lane2_busy && !lane3_busy &&
        !backend_lane0_reserved && !backend_lane1_reserved &&
        !backend_lane2_reserved && !backend_lane3_reserved;
    wire backend_requests_idle =
        !lane0_list_read_req && !lane1_list_read_req &&
        !lane2_list_read_req && !lane3_list_read_req &&
        !backend_list_request_valid &&
        !setup_cache_mem_read_req && !setup_cache_busy &&
        !backend_setup_request_valid &&
        !texture_l2_mem_read_req && !texture_l2_busy &&
        !backend_l2_request_valid;
    wire backend_reads_idle =
        backend_list_read_active == 4'b0000 &&
        !backend_rsp_valid && !m_axi_arvalid;
    wire backend_writes_idle = !backend_write_grant_valid;
    wire backend_any_lane_error =
        lane0_error || lane1_error || lane2_error || lane3_error;
    wire [1:0] backend_error_lane =
        lane0_error ? 2'd0 :
        lane1_error ? 2'd1 :
        lane2_error ? 2'd2 : 2'd3;
    wire backend_error_event =
        backend_status_valid_q && backend_any_lane_error_q;
    wire backend_quiescent =
        backend_status_valid_q && backend_all_idle_q;

    wire frontend_araddr_request =
        state == ST_PASS1_PRIM_AR ||
        state == ST_PASS1_DESC_AR ||
        state == ST_STREAM_DESC_AR ||
        state == ST_PASS1_V0_AR ||
        state == ST_PASS1_V0_ATTR_AR ||
        state == ST_PASS1_V1_AR ||
        state == ST_PASS1_V1_ATTR_AR ||
        state == ST_PASS1_V2_AR ||
        state == ST_PASS1_V2_ATTR_AR;
    reg [ADDR_WIDTH-1:0] frontend_araddr_base;
    reg [ADDR_WIDTH-1:0] frontend_araddr_offset;

    // Select base and aligned offset separately.  The exact 64-bit addition
    // crosses four 16-bit carry cuts below, keeping frontend address formation
    // out of the 400 MHz FSM-to-AXI path.
    always @* begin
        frontend_araddr_base = {ADDR_WIDTH{1'b0}};
        frontend_araddr_offset = {ADDR_WIDTH{1'b0}};
        case (state)
            ST_PASS1_PRIM_AR:
                if (PRETRANSFORMED_FRONTEND_ENABLED) begin
                    frontend_araddr_base = primitive_base_addr;
                    frontend_araddr_offset =
                        {{(ADDR_WIDTH-36){1'b0}}, tri_index, 4'd0};
                end
            ST_PASS1_DESC_AR:
                if (PRETRANSFORMED_FRONTEND_ENABLED) begin
                    frontend_araddr_base = texture_descriptor_base_addr;
                    frontend_araddr_offset =
                        {{(ADDR_WIDTH-16){1'b0}},
                         prim_texture_descriptor_index, 4'd0};
                end
            ST_STREAM_DESC_AR: begin
                frontend_araddr_base = texture_descriptor_base_addr;
                frontend_araddr_offset =
                    {{(ADDR_WIDTH-16){1'b0}},
                     prim_texture_descriptor_index, 4'd0};
            end
            ST_PASS1_V0_AR:
                if (PRETRANSFORMED_FRONTEND_ENABLED) begin
                    frontend_araddr_base = vertex_base_addr;
                    frontend_araddr_offset = vertex_extended_format ?
                        {{(ADDR_WIDTH-21){1'b0}}, prim_i0, 5'd0} :
                        {{(ADDR_WIDTH-20){1'b0}}, prim_i0, 4'd0};
                end
            ST_PASS1_V0_ATTR_AR:
                if (PRETRANSFORMED_FRONTEND_ENABLED) begin
                    frontend_araddr_base = vertex_base_addr;
                    frontend_araddr_offset =
                        {{(ADDR_WIDTH-21){1'b0}}, prim_i0, 5'b10000};
                end
            ST_PASS1_V1_AR:
                if (PRETRANSFORMED_FRONTEND_ENABLED) begin
                    frontend_araddr_base = vertex_base_addr;
                    frontend_araddr_offset = vertex_extended_format ?
                        {{(ADDR_WIDTH-21){1'b0}}, prim_i1, 5'd0} :
                        {{(ADDR_WIDTH-20){1'b0}}, prim_i1, 4'd0};
                end
            ST_PASS1_V1_ATTR_AR:
                if (PRETRANSFORMED_FRONTEND_ENABLED) begin
                    frontend_araddr_base = vertex_base_addr;
                    frontend_araddr_offset =
                        {{(ADDR_WIDTH-21){1'b0}}, prim_i1, 5'b10000};
                end
            ST_PASS1_V2_AR:
                if (PRETRANSFORMED_FRONTEND_ENABLED) begin
                    frontend_araddr_base = vertex_base_addr;
                    frontend_araddr_offset = vertex_extended_format ?
                        {{(ADDR_WIDTH-21){1'b0}}, prim_i2, 5'd0} :
                        {{(ADDR_WIDTH-20){1'b0}}, prim_i2, 4'd0};
                end
            ST_PASS1_V2_ATTR_AR:
                if (PRETRANSFORMED_FRONTEND_ENABLED) begin
                    frontend_araddr_base = vertex_base_addr;
                    frontend_araddr_offset =
                        {{(ADDR_WIDTH-21){1'b0}}, prim_i2, 5'b10000};
                end
            default: begin
                frontend_araddr_base = {ADDR_WIDTH{1'b0}};
                frontend_araddr_offset = {ADDR_WIDTH{1'b0}};
            end
        endcase
    end

    wire frontend_araddr_sum_valid;
    wire signed [63:0] frontend_araddr_sum;
    mygpu_s64_add_pipeline frontend_araddr_add (
        .clk(clk),
        .resetn(resetn),
        .in_valid(frontend_araddr_request),
        .in_a(frontend_araddr_base),
        .in_b(frontend_araddr_offset),
        .out_valid(frontend_araddr_sum_valid),
        .out_value(frontend_araddr_sum)
    );

    // The state tag rejects addresses left in the pipeline when a vertex-cache
    // hit skips an AXI request and advances directly to the next AR state.
    always @(posedge clk) begin
        if (frontend_araddr_request)
            frontend_araddr_tag0 <= state;
        frontend_araddr_tag1 <= frontend_araddr_tag0;
        frontend_araddr_tag2 <= frontend_araddr_tag1;
        frontend_araddr_tag3 <= frontend_araddr_tag2;
        if (frontend_araddr_sum_valid && !m_axi_arvalid)
            frontend_araddr <= frontend_araddr_sum;
    end
    always @(posedge clk) begin
        if (!resetn) begin
            frontend_araddr_ready_q <= 9'd0;
        end else if (!m_axi_arvalid) begin
            frontend_araddr_ready_q <= {
                frontend_araddr_sum_valid && frontend_araddr_tag3 == ST_PASS1_V2_ATTR_AR,
                frontend_araddr_sum_valid && frontend_araddr_tag3 == ST_PASS1_V2_AR,
                frontend_araddr_sum_valid && frontend_araddr_tag3 == ST_PASS1_V1_ATTR_AR,
                frontend_araddr_sum_valid && frontend_araddr_tag3 == ST_PASS1_V1_AR,
                frontend_araddr_sum_valid && frontend_araddr_tag3 == ST_PASS1_V0_ATTR_AR,
                frontend_araddr_sum_valid && frontend_araddr_tag3 == ST_PASS1_V0_AR,
                frontend_araddr_sum_valid && frontend_araddr_tag3 == ST_STREAM_DESC_AR,
                frontend_araddr_sum_valid && frontend_araddr_tag3 == ST_PASS1_DESC_AR,
                frontend_araddr_sum_valid && frontend_araddr_tag3 == ST_PASS1_PRIM_AR
            };
        end else if (m_axi_ar_hs) begin
            frontend_araddr_ready_q <= 9'd0;
        end
    end

    wire tile_list_addr_request =
        (state == ST_BIN_APPEND && bin_start_new_list_beat) ||
        (state == ST_FLUSH_PARTIAL_DECODE &&
         flush_partial_write_page_q);
    wire tile_list_addr_sum_valid;
    wire signed [63:0] tile_list_addr_sum;
    mygpu_s64_add_pipeline tile_list_alloc_addr_add (
        .clk(clk),
        .resetn(resetn),
        .in_valid(tile_list_addr_request),
        .in_a(tile_list_base_addr_q),
        .in_b({{(ADDR_WIDTH-35){1'b0}},
               list_alloc_index[28:0], 6'b000000}),
        .out_valid(tile_list_addr_sum_valid),
        .out_value(tile_list_addr_sum)
    );

    wire frontend_awaddr_request_state =
        state == ST_SETUP_WRITE_AW || state == ST_PAGE_LINK_AW;
    wire frontend_awaddr_input_ready;
    wire frontend_awaddr_request =
        frontend_awaddr_request_state && frontend_awaddr_input_ready;
    reg [ADDR_WIDTH-1:0] frontend_awaddr_base;
    reg [ADDR_WIDTH-1:0] frontend_awaddr_offset;

    always @* begin
        frontend_awaddr_base = {ADDR_WIDTH{1'b0}};
        frontend_awaddr_offset = {ADDR_WIDTH{1'b0}};
        case (state)
            ST_SETUP_WRITE_AW: begin
                frontend_awaddr_base = SETUP_BASE_ADDR;
                frontend_awaddr_offset =
                    {{(ADDR_WIDTH-32){1'b0}}, tri_index} <<
                    SETUP_RECORD_STRIDE_SHIFT;
            end
            ST_PAGE_LINK_AW: begin
                frontend_awaddr_base = tile_list_base_addr_q;
                frontend_awaddr_offset =
                    {{(ADDR_WIDTH-35){1'b0}},
                     link_patch_page[28:0], 6'd48};
            end
            default: begin
                frontend_awaddr_base = {ADDR_WIDTH{1'b0}};
                frontend_awaddr_offset = {ADDR_WIDTH{1'b0}};
            end
        endcase
    end

    wire frontend_awaddr_sum_valid;
    wire signed [63:0] frontend_awaddr_sum;
    mygpu_s64_add_pipeline frontend_awaddr_add (
        .clk(clk),
        .resetn(resetn),
        .in_valid(frontend_awaddr_request),
        .in_a(frontend_awaddr_base),
        .in_b(frontend_awaddr_offset),
        .out_valid(frontend_awaddr_sum_valid),
        .out_value(frontend_awaddr_sum)
    );

    always @(posedge clk) begin
        if (tile_list_addr_request)
            tile_list_addr_tag0 <= state;
        tile_list_addr_tag1 <= tile_list_addr_tag0;
        tile_list_addr_tag2 <= tile_list_addr_tag1;
        tile_list_addr_tag3 <= tile_list_addr_tag2;

        if (frontend_awaddr_request)
            frontend_awaddr_tag0 <= state;
        frontend_awaddr_tag1 <= frontend_awaddr_tag0;
        frontend_awaddr_tag2 <= frontend_awaddr_tag1;
        frontend_awaddr_tag3 <= frontend_awaddr_tag2;
    end

    wire tile_list_addr_ready =
        tile_list_addr_sum_valid && tile_list_addr_tag3 == state;
    wire frontend_awaddr_input_valid =
        frontend_awaddr_sum_valid &&
        frontend_awaddr_tag3 == state &&
        frontend_awaddr_request_state;

    mygpu_axi_aw_hold #(
        .ADDR_WIDTH(ADDR_WIDTH)
    ) frontend_awaddr_hold (
        .clk(clk),
        .resetn(resetn),
        .in_valid(frontend_awaddr_input_valid),
        .in_addr(frontend_awaddr_sum),
        .in_ready(frontend_awaddr_input_ready),
        .out_valid(frontend_awaddr_valid),
        .out_addr(frontend_awaddr),
        .out_ready(frontend_m_axi_awready)
    );


    integer vertex_cache_i;
    wire [M_AXI_ID_WIDTH-1:0] backend_l2_arid =
        BACKEND_L2_READ_ID_BASE |
        {{(M_AXI_ID_WIDTH-3){1'b0}}, backend_ar_lane[2:0]};
    wire [M_AXI_ID_WIDTH-1:0] backend_setup_arid =
        BACKEND_SETUP_READ_ID_BASE |
        {{(M_AXI_ID_WIDTH-2){1'b0}}, backend_ar_lane[1:0]};
    wire [M_AXI_ID_WIDTH-1:0] backend_list_arid =
        BACKEND_LIST_READ_ID_BASE |
        {{(M_AXI_ID_WIDTH-2){1'b0}}, backend_ar_lane[1:0]};
    assign m_axi_arid = backend_status_valid_q ?
        (backend_ar_lane[3] ? backend_l2_arid :
         backend_ar_lane[2] ? backend_setup_arid :
                              backend_list_arid) :
        {M_AXI_ID_WIDTH{1'b0}};
    // Frontend fetches and the parallel tile backend never own the AXI read
    // channel at the same time. Keeping their payload registers separate
    // avoids one global write-enable cone spanning both halves of the GPU.
    // backend_status_valid_q can only change after m_axi_arvalid is clear, so
    // the mux remains stable for the full AXI VALID/READY handshake.
    assign m_axi_araddr = backend_status_valid_q ?
        backend_araddr : frontend_araddr;
    assign m_axi_arlen = backend_status_valid_q ? backend_arlen : 8'd0;
    assign m_axi_arsize = 3'd4;
    assign m_axi_arburst = 2'b01;
    assign m_axi_arlock = 1'b0;
    assign m_axi_arcache = 4'b0011;
    assign m_axi_arprot = 3'b000;
    assign m_axi_arqos = 4'b0000;

    assign m_axi_awid = geometry_trace_busy ? geometry_trace_m_axi_awid :
        backend_write_active ? backend_m_axi_awid :
        fb_clear_axi_active ? fb_clear_m_axi_awid :
        {M_AXI_ID_WIDTH{1'b0}};
    assign m_axi_awaddr = geometry_trace_busy ? geometry_trace_m_axi_awaddr :
        backend_write_active ? backend_m_axi_awaddr :
        fb_clear_axi_active ? fb_clear_m_axi_awaddr :
        state_wc_flush ? wc_base_addr :
        frontend_awaddr;
    assign m_axi_awlen = geometry_trace_busy ? geometry_trace_m_axi_awlen :
        backend_write_active ? backend_m_axi_awlen :
        fb_clear_axi_active ? fb_clear_m_axi_awlen :
        state_wc_flush ? wc_awlen :
        state == ST_SETUP_WRITE_AW ? {4'd0, setup_write_last_beat} : 8'd0;
    assign m_axi_awsize = geometry_trace_busy ? geometry_trace_m_axi_awsize :
        backend_write_active ? backend_m_axi_awsize :
        fb_clear_axi_active ? fb_clear_m_axi_awsize : 3'd4;
    assign m_axi_awburst = geometry_trace_busy ?
        geometry_trace_m_axi_awburst :
        backend_write_active ? backend_m_axi_awburst :
        fb_clear_axi_active ? fb_clear_m_axi_awburst : 2'b01;
    assign m_axi_awlock = geometry_trace_busy ? geometry_trace_m_axi_awlock :
        backend_write_active ? backend_m_axi_awlock :
        fb_clear_axi_active ? fb_clear_m_axi_awlock : 1'b0;
    assign m_axi_awcache = geometry_trace_busy ?
        geometry_trace_m_axi_awcache :
        backend_write_active ? backend_m_axi_awcache :
        fb_clear_axi_active ? fb_clear_m_axi_awcache : 4'b0011;
    assign m_axi_awprot = geometry_trace_busy ? geometry_trace_m_axi_awprot :
        backend_write_active ? backend_m_axi_awprot :
        fb_clear_axi_active ? fb_clear_m_axi_awprot : 3'b000;
    assign m_axi_awqos = geometry_trace_busy ? geometry_trace_m_axi_awqos :
        backend_write_active ? backend_m_axi_awqos :
        fb_clear_axi_active ? fb_clear_m_axi_awqos : 4'b0000;
    assign m_axi_awvalid = geometry_trace_busy ?
        geometry_trace_m_axi_awvalid :
        backend_write_active ? backend_selected_awvalid :
        fb_clear_axi_active ? fb_clear_m_axi_awvalid :
        state == ST_WC_FLUSH_AW || frontend_awaddr_valid;
    // Clear and tile-backend phases are disjoint renderer states.  Do not
    // feed the backend arbitration cone back into the clear engine's AXI
    // handshakes; that redundant qualification placed the whole write
    // arbiter on the clear outstanding-response counter timing path.
    assign fb_clear_m_axi_awready =
        fb_clear_axi_active ? m_axi_awready : 1'b0;
    assign geometry_trace_m_axi_awready =
        geometry_trace_busy ? m_axi_awready : 1'b0;

    assign m_axi_wdata = geometry_trace_busy ? geometry_trace_m_axi_wdata :
        backend_write_active ? backend_m_axi_wdata :
        fb_clear_axi_active ? fb_clear_m_axi_wdata :
        frontend_m_axi_wdata_q;
    assign m_axi_wstrb = geometry_trace_busy ? geometry_trace_m_axi_wstrb :
        backend_write_active ? backend_m_axi_wstrb :
        fb_clear_axi_active ? fb_clear_m_axi_wstrb :
        state_page_link ? link_patch_wstrb :
        state_wc_flush ? wc_wstrb :
        scratch_wstrb;
    assign m_axi_wlast = geometry_trace_busy ? geometry_trace_m_axi_wlast :
        backend_write_active ? backend_m_axi_wlast :
        fb_clear_axi_active ? fb_clear_m_axi_wlast :
        state_wc_flush ? wc_wlast :
        state == ST_SETUP_WRITE_W ?
            setup_write_beat == setup_write_last_beat : 1'b1;
    assign m_axi_wvalid = geometry_trace_busy ? geometry_trace_m_axi_wvalid :
        backend_write_active ? backend_selected_wvalid :
        fb_clear_axi_active ? fb_clear_m_axi_wvalid :
        (state == ST_WC_FLUSH_W || state == ST_SETUP_WRITE_W ||
         state == ST_PAGE_LINK_W);
    assign fb_clear_m_axi_wready =
        fb_clear_axi_active ? m_axi_wready : 1'b0;
    assign geometry_trace_m_axi_wready =
        geometry_trace_busy ? m_axi_wready : 1'b0;
    assign fb_clear_m_axi_bresp = m_axi_bresp;
    assign fb_clear_m_axi_bvalid =
        fb_clear_axi_active ? m_axi_bvalid : 1'b0;
    assign geometry_trace_m_axi_bresp = m_axi_bresp;
    assign geometry_trace_m_axi_bvalid =
        geometry_trace_busy ? m_axi_bvalid : 1'b0;
    wire frontend_b_wait_state =
        state == ST_WC_FLUSH_B || state == ST_SETUP_WRITE_B ||
        state == ST_PAGE_LINK_B;
    wire frontend_b_event_consume =
        frontend_b_event_valid && frontend_b_wait_state;
    wire frontend_b_capture_ready =
        frontend_b_wait_state && !frontend_b_event_valid;
    wire frontend_b_capture =
        !geometry_trace_busy && !backend_write_active &&
        !fb_clear_axi_active &&
        m_axi_bvalid && frontend_b_capture_ready;
    assign m_axi_bready = geometry_trace_busy ? geometry_trace_m_axi_bready :
        backend_write_active ? backend_m_axi_bready :
        fb_clear_axi_active ? fb_clear_m_axi_bready :
        frontend_b_capture_ready;

    // Convert the frontend AXI B handshake into a local registered event.
    // The shared owner qualification and BVALID may span the whole raster
    // hierarchy, but only this two-bit response register reaches the phase
    // FSM. Frontend writes have one outstanding response, so a one-entry
    // event slot preserves ordering without reducing write throughput.
    always @(posedge clk) begin
        if (!resetn) begin
            frontend_b_event_valid <= 1'b0;
            frontend_b_event_resp <= AXI_RESP_OKAY;
        end else begin
            if (frontend_b_event_consume)
                frontend_b_event_valid <= 1'b0;
            if (frontend_b_capture) begin
                frontend_b_event_valid <= 1'b1;
                frontend_b_event_resp <= m_axi_bresp;
            end
        end
    end

    wire pretransformed_input_fetch_active =
        PRETRANSFORMED_FRONTEND_ENABLED &&
        (state == ST_PASS1_PRIM_AR ||
         state == ST_PASS1_PRIM_R ||
         state == ST_PASS1_VERTEX_CACHE_WAIT ||
         state == ST_PASS1_DESC_AR ||
         state == ST_PASS1_DESC_R ||
         state == ST_PASS1_V0_AR ||
         state == ST_PASS1_V0_R ||
         state == ST_PASS1_V0_ATTR_AR ||
         state == ST_PASS1_V0_ATTR_R ||
         state == ST_PASS1_V1_AR ||
         state == ST_PASS1_V1_R ||
         state == ST_PASS1_V1_ATTR_AR ||
         state == ST_PASS1_V1_ATTR_R ||
         state == ST_PASS1_V2_AR ||
         state == ST_PASS1_V2_R ||
         state == ST_PASS1_V2_ATTR_AR ||
         state == ST_PASS1_V2_ATTR_R);
    wire phase_input_fetch_active =
        state == ST_CONFIG_VALIDATE ||
        pretransformed_input_fetch_active ||
        state == ST_STREAM_HEADER ||
        state == ST_STREAM_COMMIT ||
        state == ST_STREAM_HEADER_DECODE ||
        state == ST_STREAM_DESC_CACHE_CHECK ||
        state == ST_STREAM_DESC_AR ||
        state == ST_STREAM_DESC_R ||
        state == ST_PASS1_DESC_VALIDATE ||
        state == ST_PASS1_DESC_COMMIT ||
        state == ST_STREAM_DESC_VALIDATE ||
        state == ST_STREAM_DESC_COMMIT ||
        state == ST_STREAM_V0 ||
        state == ST_STREAM_V1 ||
        state == ST_STREAM_V2 ||
        state == ST_GEOMETRY_TRACE_START ||
        state == ST_GEOMETRY_TRACE_WAIT;
    wire phase_setup_active =
        state == ST_SETUP_START ||
        state == ST_SETUP_WAIT ||
        state == ST_SETUP_RECORD_CONSUME ||
        state_setup_write;
    wire phase_bin_active =
        state == ST_BIN_CURSOR_READ ||
        state == ST_BIN_CURSOR_WAIT ||
        state == ST_BIN_APPEND ||
        state_bin_list ||
        state == ST_BIN_LIST_NEXT_TILE ||
        state == ST_NEXT_TRI ||
        state == ST_BIN_FINALIZE ||
        state == ST_FLUSH_PARTIAL_READ ||
        state == ST_FLUSH_PARTIAL_WAIT ||
        state == ST_FLUSH_PARTIAL_CHECK ||
        state == ST_FLUSH_PARTIAL_DECODE ||
        state == ST_FLUSH_PARTIAL_COMMIT ||
        state_flush_list ||
        state_wc_flush ||
        state_page_link ||
        state == ST_FLUSH_PARTIAL_NEXT;
    wire phase_clear_active =
        state == ST_CLEAR_META ||
        state == ST_FB_CLEAR_WAIT ||
        fb_clear_busy;
    wire phase_tile_fetch_active = backend_phase_active;
    wire phase_raster_active =
        (backend_phase_active &&
         (lane0_busy || lane1_busy || lane2_busy || lane3_busy) &&
         !(lane0_write_active || lane1_write_active ||
           lane2_write_active || lane3_write_active));
    wire phase_write_active =
        lane0_write_active || lane1_write_active ||
        lane2_write_active || lane3_write_active || backend_write_active ||
        fb_clear_busy || geometry_trace_busy;
    wire phase_axi_read_stall =
        (m_axi_arvalid && !m_axi_arready) ||
        (axi_read_outstanding_count != 8'd0 &&
         m_axi_rready && !m_axi_rvalid);
    wire phase_axi_write_response_stall =
        backend_write_active ?
            (backend_selected_bready && !m_axi_bvalid &&
             !backend_selected_awvalid && !backend_selected_wvalid) :
            (m_axi_bready && !m_axi_bvalid);
    wire phase_axi_write_stall =
        (m_axi_awvalid && !m_axi_awready) ||
        (m_axi_wvalid && !m_axi_wready) ||
        phase_axi_write_response_stall;

    // Performance telemetry is sampled behind a register boundary.  The
    // counters are not part of rendering control, so they must not place
    // backend lane state or AXI handshakes on global counter-enable paths.
    reg debug_sample_busy_q;
    reg setup_varying_saturation_event_q;
    reg phase_input_fetch_active_q;
    reg phase_setup_active_q;
    reg phase_bin_active_q;
    reg phase_clear_active_q;
    reg phase_tile_fetch_active_q;
    reg phase_raster_active_q;
    reg phase_write_active_q;
    reg phase_axi_read_stall_q;
    reg phase_axi_write_stall_q;
    reg [3:0] lane_busy_q;
    reg [3:0] lane_tile_fetch_active_q;
    reg [3:0] lane_wait_writeback_q;
    reg [3:0] lane_raster_active_q;
    reg [3:0] lane_write_active_q;
    reg [3:0] lane_aw_stall_q;
    reg [3:0] lane_w_stall_q;

    always @(posedge clk) begin
        if (!resetn || start) begin
            debug_sample_busy_q <= 1'b0;
            setup_varying_saturation_event_q <= 1'b0;
            phase_input_fetch_active_q <= 1'b0;
            phase_setup_active_q <= 1'b0;
            phase_bin_active_q <= 1'b0;
            phase_clear_active_q <= 1'b0;
            phase_tile_fetch_active_q <= 1'b0;
            phase_raster_active_q <= 1'b0;
            phase_write_active_q <= 1'b0;
            phase_axi_read_stall_q <= 1'b0;
            phase_axi_write_stall_q <= 1'b0;
            lane_busy_q <= 4'b0000;
            lane_tile_fetch_active_q <= 4'b0000;
            lane_wait_writeback_q <= 4'b0000;
            lane_raster_active_q <= 4'b0000;
            lane_write_active_q <= 4'b0000;
            lane_aw_stall_q <= 4'b0000;
            lane_w_stall_q <= 4'b0000;
        end else begin
            debug_sample_busy_q <= busy;
            setup_varying_saturation_event_q <=
                setup_varying_saturation_event;
            phase_input_fetch_active_q <= phase_input_fetch_active;
            phase_setup_active_q <= phase_setup_active;
            phase_bin_active_q <= phase_bin_active;
            phase_clear_active_q <= phase_clear_active;
            phase_tile_fetch_active_q <= phase_tile_fetch_active;
            phase_raster_active_q <= phase_raster_active;
            phase_write_active_q <= phase_write_active;
            phase_axi_read_stall_q <= phase_axi_read_stall;
            phase_axi_write_stall_q <= phase_axi_write_stall;
            lane_busy_q <= {
                lane3_busy, lane2_busy, lane1_busy, lane0_busy};
            lane_tile_fetch_active_q <= {
                lane3_tile_fetch_active, lane2_tile_fetch_active,
                lane1_tile_fetch_active, lane0_tile_fetch_active};
            lane_wait_writeback_q <= {
                lane3_wait_writeback, lane2_wait_writeback,
                lane1_wait_writeback, lane0_wait_writeback};
            lane_raster_active_q <= {
                lane3_raster_active, lane2_raster_active,
                lane1_raster_active, lane0_raster_active};
            lane_write_active_q <= {
                lane3_write_active, lane2_write_active,
                lane1_write_active, lane0_write_active};
            lane_aw_stall_q <= {
                lane3_m_axi_awvalid && !lane3_m_axi_awready,
                lane2_m_axi_awvalid && !lane2_m_axi_awready,
                lane1_m_axi_awvalid && !lane1_m_axi_awready,
                lane0_m_axi_awvalid && !lane0_m_axi_awready};
            lane_w_stall_q <= {
                lane3_m_axi_wvalid && !lane3_m_axi_wready,
                lane2_m_axi_wvalid && !lane2_m_axi_wready,
                lane1_m_axi_wvalid && !lane1_m_axi_wready,
                lane0_m_axi_wvalid && !lane0_m_axi_wready};
        end
    end

    always @(posedge clk) begin
        if (!resetn || start) begin
            axi_read_outstanding_count <= 8'd0;
        end else begin
            case ({m_axi_ar_hs, m_axi_r_hs && m_axi_rlast})
                2'b10:
                    axi_read_outstanding_count <=
                        axi_read_outstanding_count + 8'd1;
                2'b01:
                    if (axi_read_outstanding_count != 8'd0)
                        axi_read_outstanding_count <=
                            axi_read_outstanding_count - 8'd1;
                default: begin
                end
            endcase
        end
    end

    mygpu_triangle_setup #(
        .FB_WIDTH(FB_WIDTH),
        .FB_HEIGHT(FB_HEIGHT),
        .DEPTH_CLEAR(DEPTH_CLEAR)
    ) triangle_setup (
        .clk(clk),
        .resetn(resetn),
        .start(setup_start),
        .framebuffer_width(framebuffer_width_q),
        .framebuffer_height(framebuffer_height_q),
        .z_setup_mode(1'b1),
        .in_color(prim_color),
        .in_x0(v0_x),
        .in_y0(v0_y),
        .in_z0(v0_z),
        .in_x1(v1_x),
        .in_y1(v1_y),
        .in_z1(v1_z),
        .in_x2(v2_x),
        .in_y2(v2_y),
        .in_z2(v2_z),
        .in_z_dx(32'sd0),
        .in_z_dy(32'sd0),
        .in_z_c(DEPTH_CLEAR),
        .busy(),
        .done(setup_done),
        .visible(setup_visible),
        .out_color(setup_color),
        .out_min_x(setup_min_x),
        .out_min_y(setup_min_y),
        .out_max_x(setup_max_x),
        .out_max_y(setup_max_y),
        .out_a0(setup_a0),
        .out_b0(setup_b0),
        .out_c0(setup_c0),
        .out_a1(setup_a1),
        .out_b1(setup_b1),
        .out_c1(setup_c1),
        .out_a2(setup_a2),
        .out_b2(setup_b2),
        .out_c2(setup_c2),
        .out_z_dx(setup_z_dx),
        .out_z_dy(setup_z_dy),
        .out_z_c(setup_z_c)
    );

    mygpu_varying_setup #(
        .VARYING_FRACTION_BITS(8),
        .EXTRA_PRECISION(FURY_TMU_PROFILE),
        .INPUT_FRACTIONS(1)
    ) varying_setup (
        .clk(clk),
        .resetn(resetn),
        .start(setup_start),
        .texture_enable(prim_texture_enable),
        .in_varying_fraction_valid(v0_fraction[51] && v1_fraction[51] && v2_fraction[51]),
        .in_u_over_w0_fraction(v0_fraction[16:0]),
        .in_v_over_w0_fraction(v0_fraction[33:17]),
        .in_inv_w0_fraction(v0_fraction[50:34]),
        .in_u_over_w1_fraction(v1_fraction[16:0]),
        .in_v_over_w1_fraction(v1_fraction[33:17]),
        .in_inv_w1_fraction(v1_fraction[50:34]),
        .in_u_over_w2_fraction(v2_fraction[16:0]),
        .in_v_over_w2_fraction(v2_fraction[33:17]),
        .in_inv_w2_fraction(v2_fraction[50:34]),
        .in_x0(v0_x), .in_y0(v0_y),
        .in_u_over_w0(v0_u_over_w), .in_v_over_w0(v0_v_over_w),
        .in_inv_w0(v0_inv_w), .in_color0(v0_color),
        .in_x1(v1_x), .in_y1(v1_y),
        .in_u_over_w1(v1_u_over_w), .in_v_over_w1(v1_v_over_w),
        .in_inv_w1(v1_inv_w), .in_color1(v1_color),
        .in_x2(v2_x), .in_y2(v2_y),
        .in_u_over_w2(v2_u_over_w), .in_v_over_w2(v2_v_over_w),
        .in_inv_w2(v2_inv_w), .in_color2(v2_color),
        .busy(), .done(setup_varying_done),
        .out_precision_boost(setup_precision_boost),
        .out_color_fractional(setup_color_fractional),
        .out_u_dx(setup_u_dx), .out_u_dy(setup_u_dy),
        .out_u_c(setup_u_c),
        .out_v_dx(setup_v_dx), .out_v_dy(setup_v_dy),
        .out_v_c(setup_v_c),
        .out_inv_w_dx(setup_inv_w_dx),
        .out_inv_w_dy(setup_inv_w_dy),
        .out_inv_w_c(setup_inv_w_c),
        .out_color_a_dx(setup_color_a_dx),
        .out_color_a_dy(setup_color_a_dy),
        .out_color_a_c(setup_color_a_c),
        .out_color_r_dx(setup_color_r_dx),
        .out_color_r_dy(setup_color_r_dy),
        .out_color_r_c(setup_color_r_c),
        .out_color_g_dx(setup_color_g_dx),
        .out_color_g_dy(setup_color_g_dy),
        .out_color_g_c(setup_color_g_c),
        .out_color_b_dx(setup_color_b_dx),
        .out_color_b_dy(setup_color_b_dy),
        .out_color_b_c(setup_color_b_c),
        .saturation_event(setup_varying_saturation_event)
    );

    generate if (CORRUPTION_DIAGNOSTICS != 0) begin : geometry_capture
    mygpu_geometry_trace_writer #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .M_AXI_ID_WIDTH(M_AXI_ID_WIDTH)
    ) geometry_trace_writer (
        .clk(clk),
        .resetn(resetn),
        .frame_start(start && geometry_trace_enable &&
                     geometry_stream_enable),
        .start(state == ST_GEOMETRY_TRACE_START),
        .header(geometry_trace_header_q),
        .vertex0(geometry_trace_vertex0_q),
        .vertex1(geometry_trace_vertex1_q),
        .vertex2(geometry_trace_vertex2_q),
        .busy(geometry_trace_busy),
        .done(geometry_trace_done),
        .error(geometry_trace_error),
        .error_resp(geometry_trace_error_resp),
        .m_axi_awid(geometry_trace_m_axi_awid),
        .m_axi_awaddr(geometry_trace_m_axi_awaddr),
        .m_axi_awlen(geometry_trace_m_axi_awlen),
        .m_axi_awsize(geometry_trace_m_axi_awsize),
        .m_axi_awburst(geometry_trace_m_axi_awburst),
        .m_axi_awlock(geometry_trace_m_axi_awlock),
        .m_axi_awcache(geometry_trace_m_axi_awcache),
        .m_axi_awprot(geometry_trace_m_axi_awprot),
        .m_axi_awqos(geometry_trace_m_axi_awqos),
        .m_axi_awvalid(geometry_trace_m_axi_awvalid),
        .m_axi_awready(geometry_trace_m_axi_awready),
        .m_axi_wdata(geometry_trace_m_axi_wdata),
        .m_axi_wstrb(geometry_trace_m_axi_wstrb),
        .m_axi_wlast(geometry_trace_m_axi_wlast),
        .m_axi_wvalid(geometry_trace_m_axi_wvalid),
        .m_axi_wready(geometry_trace_m_axi_wready),
        .m_axi_bresp(geometry_trace_m_axi_bresp),
        .m_axi_bvalid(geometry_trace_m_axi_bvalid),
        .m_axi_bready(geometry_trace_m_axi_bready)
    );
    end else begin : no_geometry_capture
        assign geometry_trace_busy = 1'b0;
        assign geometry_trace_done = 1'b0;
        assign geometry_trace_error = 1'b0;
        assign geometry_trace_error_resp = 2'b00;
        assign geometry_trace_m_axi_awid = {M_AXI_ID_WIDTH{1'b0}};
        assign geometry_trace_m_axi_awaddr = {ADDR_WIDTH{1'b0}};
        assign geometry_trace_m_axi_awlen = 8'd0;
        assign geometry_trace_m_axi_awsize = 3'd0;
        assign geometry_trace_m_axi_awburst = 2'd0;
        assign geometry_trace_m_axi_awlock = 1'b0;
        assign geometry_trace_m_axi_awcache = 4'd0;
        assign geometry_trace_m_axi_awprot = 3'd0;
        assign geometry_trace_m_axi_awqos = 4'd0;
        assign geometry_trace_m_axi_awvalid = 1'b0;
        assign geometry_trace_m_axi_wdata = {DATA_WIDTH{1'b0}};
        assign geometry_trace_m_axi_wstrb = {STRB_WIDTH{1'b0}};
        assign geometry_trace_m_axi_wlast = 1'b0;
        assign geometry_trace_m_axi_wvalid = 1'b0;
        assign geometry_trace_m_axi_bready = 1'b0;
    end endgenerate

    mygpu_framebuffer_clear #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .M_AXI_ID_WIDTH(M_AXI_ID_WIDTH),
        .FB_WIDTH(FB_WIDTH),
        .FB_HEIGHT(FB_HEIGHT),
        .AXI_PIXELS_PER_BEAT(AXI_PIXELS_PER_BEAT),
        .FB_STRIDE_BYTES(FB_STRIDE_BYTES),
        .STRB_WIDTH(STRB_WIDTH)
    ) framebuffer_clear (
        .clk(clk),
        .resetn(resetn),
        .start(fb_clear_start),
        .clear_color(clear_color),
        .target_base_addr(target_base_addr),
        .framebuffer_width(framebuffer_width_q),
        .framebuffer_height(framebuffer_height_q),
        .framebuffer_stride_bytes(framebuffer_stride_bytes_q),
        .busy(fb_clear_busy),
        .done(fb_clear_done),
        .error(fb_clear_error),
        .m_axi_awid(fb_clear_m_axi_awid),
        .m_axi_awaddr(fb_clear_m_axi_awaddr),
        .m_axi_awlen(fb_clear_m_axi_awlen),
        .m_axi_awsize(fb_clear_m_axi_awsize),
        .m_axi_awburst(fb_clear_m_axi_awburst),
        .m_axi_awlock(fb_clear_m_axi_awlock),
        .m_axi_awcache(fb_clear_m_axi_awcache),
        .m_axi_awprot(fb_clear_m_axi_awprot),
        .m_axi_awqos(fb_clear_m_axi_awqos),
        .m_axi_awvalid(fb_clear_m_axi_awvalid),
        .m_axi_awready(fb_clear_m_axi_awready),
        .m_axi_wdata(fb_clear_m_axi_wdata),
        .m_axi_wstrb(fb_clear_m_axi_wstrb),
        .m_axi_wlast(fb_clear_m_axi_wlast),
        .m_axi_wvalid(fb_clear_m_axi_wvalid),
        .m_axi_wready(fb_clear_m_axi_wready),
        .m_axi_bresp(fb_clear_m_axi_bresp),
        .m_axi_bvalid(fb_clear_m_axi_bvalid),
        .m_axi_bready(fb_clear_m_axi_bready),
        .debug_bursts(fb_clear_debug_bursts),
        .debug_beats(fb_clear_debug_beats),
        .debug_aw_stall_cycles(fb_clear_debug_aw_stall_cycles),
        .debug_w_stall_cycles(fb_clear_debug_w_stall_cycles),
        .debug_last_bresp(fb_clear_debug_last_bresp)
    );

    mygpu_texture_read_arbiter #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH)
    ) texture_read_arbiter (
        .clk(clk),
        .resetn(resetn),
        .flush(texture_cache_flush),
        .lane0_req(lane0_texture_l2_req),
        .lane0_addr(lane0_texture_l2_addr),
        .lane0_grant(lane0_texture_l2_grant),
        .lane0_rdata(lane0_texture_l2_rdata),
        .lane0_rresp(lane0_texture_l2_rresp),
        .lane0_rvalid(lane0_texture_l2_rvalid),
        .lane0_rready(lane0_texture_l2_rready),
        .lane1_req(lane1_texture_l2_req),
        .lane1_addr(lane1_texture_l2_addr),
        .lane1_grant(lane1_texture_l2_grant),
        .lane1_rdata(lane1_texture_l2_rdata),
        .lane1_rresp(lane1_texture_l2_rresp),
        .lane1_rvalid(lane1_texture_l2_rvalid),
        .lane1_rready(lane1_texture_l2_rready),
        .lane2_req(lane2_texture_l2_req),
        .lane2_addr(lane2_texture_l2_addr),
        .lane2_grant(lane2_texture_l2_grant),
        .lane2_rdata(lane2_texture_l2_rdata),
        .lane2_rresp(lane2_texture_l2_rresp),
        .lane2_rvalid(lane2_texture_l2_rvalid),
        .lane2_rready(lane2_texture_l2_rready),
        .lane3_req(lane3_texture_l2_req),
        .lane3_addr(lane3_texture_l2_addr),
        .lane3_grant(lane3_texture_l2_grant),
        .lane3_rdata(lane3_texture_l2_rdata),
        .lane3_rresp(lane3_texture_l2_rresp),
        .lane3_rvalid(lane3_texture_l2_rvalid),
        .lane3_rready(lane3_texture_l2_rready),
        .mem_read_req(texture_l2_mem_read_req),
        .mem_read_addr(texture_l2_mem_read_addr),
        .mem_read_id(texture_l2_mem_read_id),
        .mem_read_grant(texture_l2_mem_read_grant),
        .mem_read_grant_id(texture_l2_mem_read_grant_id),
        .mem_read_response_id(texture_l2_mem_read_response_id),
        .mem_read_rdata(backend_rsp_rdata),
        .mem_read_rresp(backend_rsp_rresp),
        .mem_read_rlast(backend_rsp_rlast),
        .mem_read_rvalid(texture_l2_mem_read_rvalid),
        .mem_read_rready(texture_l2_mem_read_rready),
        .busy(texture_l2_busy),
        .debug_hits(debug_texture_l2_hits),
        .debug_misses(debug_texture_l2_misses),
        .debug_fills(debug_texture_l2_fills),
        .debug_flushes(debug_texture_l2_flushes),
        .debug_mem_reads(debug_texture_l2_mem_reads),
        .debug_bank_stalls(debug_texture_l2_bank_stalls),
        .debug_max_outstanding(debug_texture_l2_max_outstanding),
        .debug_parallel_cycles(debug_texture_l2_parallel_cycles)
    );

    mygpu_setup_cache #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .SET_INDEX_WIDTH(4)
    ) shared_setup_cache (
        .clk(clk),
        .resetn(resetn),
        .flush(frame_start_pulse),
        .lane0_req(lane_setup_req[0]),
        .lane0_triangle(lane_setup_triangle[31:0]),
        .lane0_grant(lane_setup_grant[0]),
        .lane0_rdata(lane_setup_rdata[127:0]),
        .lane0_rresp(lane_setup_rresp[1:0]),
        .lane0_rlast(lane_setup_rlast[0]),
        .lane0_rvalid(lane_setup_rvalid[0]),
        .lane1_req(lane_setup_req[1]),
        .lane1_triangle(lane_setup_triangle[63:32]),
        .lane1_grant(lane_setup_grant[1]),
        .lane1_rdata(lane_setup_rdata[255:128]),
        .lane1_rresp(lane_setup_rresp[3:2]),
        .lane1_rlast(lane_setup_rlast[1]),
        .lane1_rvalid(lane_setup_rvalid[1]),
        .lane2_req(lane_setup_req[2]),
        .lane2_triangle(lane_setup_triangle[95:64]),
        .lane2_grant(lane_setup_grant[2]),
        .lane2_rdata(lane_setup_rdata[383:256]),
        .lane2_rresp(lane_setup_rresp[5:4]),
        .lane2_rlast(lane_setup_rlast[2]),
        .lane2_rvalid(lane_setup_rvalid[2]),
        .lane3_req(lane_setup_req[3]),
        .lane3_triangle(lane_setup_triangle[127:96]),
        .lane3_grant(lane_setup_grant[3]),
        .lane3_rdata(lane_setup_rdata[511:384]),
        .lane3_rresp(lane_setup_rresp[7:6]),
        .lane3_rlast(lane_setup_rlast[3]),
        .lane3_rvalid(lane_setup_rvalid[3]),
        .mem_read_req(setup_cache_mem_read_req),
        .mem_read_addr(setup_cache_mem_read_addr),
        .mem_read_id(setup_cache_mem_read_id),
        .mem_read_grant(setup_cache_mem_read_grant),
        .mem_read_grant_id(setup_cache_mem_read_grant_id),
        .mem_read_response_id(setup_cache_mem_read_response_id),
        .mem_read_rdata(backend_rsp_rdata),
        .mem_read_rresp(backend_rsp_rresp),
        .mem_read_rlast(backend_rsp_rlast),
        .mem_read_rvalid(setup_cache_mem_read_rvalid),
        .mem_read_rready(setup_cache_mem_read_rready),
        .busy(setup_cache_busy),
        .debug_hits(debug_setup_cache_hits),
        .debug_misses(debug_setup_cache_misses),
        .debug_fills(debug_setup_cache_fills),
        .debug_coalesced(debug_setup_cache_coalesced)
    );

    mygpu_raster_stall_counters stall_counters (
        .clk(clk),
        .resetn(resetn),
        .frame_start(frame_start_pulse),
        .perspective_req_valid(lane_perspective_req_valid),
        .perspective_req_ready(lane_perspective_req_ready),
        .perspective_rsp_valid(lane_perspective_rsp_valid),
        .texture_req_valid(lane_texture_req_valid),
        .texture_req_ready(lane_texture_req_ready),
        .texture_rsp_valid(lane_texture_rsp_valid),
        .setup_req_valid(lane_setup_req),
        .setup_req_grant(lane_setup_grant),
        .setup_rsp_valid(lane_setup_rvalid),
        .setup_rsp_last(lane_setup_rlast),
        .perspective_requests(debug_perspective_requests),
        .perspective_req_stall_cycles(
            debug_perspective_req_stall_cycles),
        .perspective_rsp_wait_cycles(
            debug_perspective_rsp_wait_cycles),
        .texture_requests(debug_texture_requests),
        .texture_req_stall_cycles(debug_texture_req_stall_cycles),
        .texture_rsp_wait_cycles(debug_texture_rsp_wait_cycles),
        .setup_req_stall_cycles(debug_setup_req_stall_cycles),
        .setup_rsp_wait_cycles(debug_setup_rsp_wait_cycles)
    );

    mygpu_streaming_tile_backend_lane #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .M_AXI_ID_WIDTH(M_AXI_ID_WIDTH),
        .TILE_WIDTH(TILE_WIDTH),
        .TILE_HEIGHT(TILE_HEIGHT),
        .AXI_PIXELS_PER_BEAT(AXI_PIXELS_PER_BEAT),
        .FB_STRIDE_BYTES(FB_STRIDE_BYTES),
        .STRB_WIDTH(STRB_WIDTH),
        .TILE_INDEX_WIDTH(TILE_INDEX_WIDTH),
        .TILE_X_WIDTH(TILE_X_WIDTH),
        .TILE_Y_WIDTH(TILE_Y_WIDTH),
        .FURY_TMU_PROFILE(FURY_TMU_PROFILE),
        .DEPTH_CLEAR(DEPTH_CLEAR),
        .ENABLE_FRAGMENT_PROBE(CORRUPTION_DIAGNOSTICS)
    ) backend_lane0 (
        .clk(clk),
        .resetn(resetn),
        .tmu_clk(tmu_clk),
        .tmu_resetn(tmu_resetn),
        .start(backend_lane0_start),
        .fragment_probe_clear(fragment_probe_clear),
        .fragment_probe_sequence(fragment_probe_sequence),
        .clear_color(clear_color),
        .target_base_addr(target_base_addr),
        .framebuffer_stride_bytes(framebuffer_stride_bytes_q),
        .tile_list_base_addr(tile_list_base_addr_q),
        .start_tile_index(backend_start_tile_index),
        .start_tile_col(backend_start_tile_col),
        .start_tile_row(backend_start_tile_row),
        .start_tile_count(backend_start_tile_count),
        .start_tile_offset(backend_start_tile_offset),
        .start_small_list_data(backend_start_small_list_data),
        .triangle_count(active_triangle_count_q),
        .fragment_probe_enable(fragment_probe_enable),
        .fragment_probe_x(fragment_probe_x),
        .fragment_probe_y(fragment_probe_y),
        .texture_cache_flush(texture_cache_flush),
        .texture_req_valid(lane_texture_req_valid[0]),
        .texture_req_ready(lane_texture_req_ready[0]),
        .texture_rsp_valid(lane_texture_rsp_valid[0]),
        .texture_mem_read_req(lane0_texture_l2_req),
        .texture_mem_read_addr(lane0_texture_l2_addr),
        .texture_mem_read_grant(lane0_texture_l2_grant),
        .texture_mem_read_rdata(lane0_texture_l2_rdata),
        .texture_mem_read_rresp(lane0_texture_l2_rresp),
        .texture_mem_read_rvalid(lane0_texture_l2_rvalid),
        .texture_mem_read_rready(lane0_texture_l2_rready),
        .texture_cache_debug_hits(lane0_texture_cache_hits),
        .texture_cache_debug_misses(lane0_texture_cache_misses),
        .texture_cache_debug_fills(lane0_texture_cache_fills),
        .texture_cache_debug_flushes(lane0_texture_cache_flushes),
        .texture_cache_debug_mshr_allocations(
            lane0_texture_mshr_allocations),
        .texture_cache_debug_mshr_coalesces(
            lane0_texture_mshr_coalesces),
        .texture_cache_debug_hit_under_miss_cycles(
            lane0_texture_hit_under_miss_cycles),
        .texture_cache_debug_mshr_max_occupancy(
            lane0_texture_mshr_max_occupancy),
        .texture_inflight_level(lane0_texture_inflight),
        .perspective_req_valid(lane_perspective_req_valid[0]),
        .perspective_req_ready(lane_perspective_req_ready[0]),
        .perspective_rsp_valid(lane_perspective_rsp_valid[0]),
        .list_read_req(lane0_list_read_req),
        .list_read_addr(lane0_list_read_addr),
        .list_read_len(lane0_list_read_len),
        .list_read_grant(lane0_list_read_grant),
        .list_read_rdata(backend_rsp_rdata),
        .list_read_rresp(backend_rsp_rresp),
        .list_read_rvalid(backend_list_read_active[0] &&
            backend_list_rsp_lane == 2'd0 &&
            backend_rsp_is_list && backend_rsp_valid),
        .list_read_rready(lane0_list_read_rready),
        .setup_req(lane_setup_req[0]),
        .setup_req_triangle(lane_setup_triangle[31:0]),
        .setup_grant(lane_setup_grant[0]),
        .setup_rdata(lane_setup_rdata[127:0]),
        .setup_rresp(lane_setup_rresp[1:0]),
        .setup_rlast(lane_setup_rlast[0]),
        .setup_rvalid(lane_setup_rvalid[0]),
        .m_axi_awid(lane0_m_axi_awid),
        .m_axi_awaddr(lane0_m_axi_awaddr),
        .m_axi_awlen(lane0_m_axi_awlen),
        .m_axi_awsize(lane0_m_axi_awsize),
        .m_axi_awburst(lane0_m_axi_awburst),
        .m_axi_awlock(lane0_m_axi_awlock),
        .m_axi_awcache(lane0_m_axi_awcache),
        .m_axi_awprot(lane0_m_axi_awprot),
        .m_axi_awqos(lane0_m_axi_awqos),
        .m_axi_awvalid(lane0_m_axi_awvalid),
        .m_axi_awready(lane0_m_axi_awready),
        .m_axi_wdata(lane0_m_axi_wdata),
        .m_axi_wstrb(lane0_m_axi_wstrb),
        .m_axi_wlast(lane0_m_axi_wlast),
        .m_axi_wvalid(lane0_m_axi_wvalid),
        .m_axi_wready(lane0_m_axi_wready),
        .m_axi_bresp(lane0_m_axi_bresp),
        .m_axi_bvalid(lane0_m_axi_bvalid),
        .m_axi_bready(lane0_m_axi_bready),
        .write_active(lane0_write_active),
        .tile_fetch_active(lane0_tile_fetch_active),
        .raster_active(lane0_raster_active),
        .busy(lane0_busy),
        .done(lane0_done),
        .error(lane0_error),
        .debug_error_code(lane0_debug_error_code),
        .debug_error_tri_index(lane0_debug_error_tri_index),
        .debug_error_tile_index(lane0_debug_error_tile_index),
        .debug_error_list_pos(lane0_debug_error_list_pos),
        .debug_error_tile_list_end(lane0_debug_error_tile_list_end),
        .debug_error_tile_count(lane0_debug_error_tile_count),
        .debug_error_tile_offset(lane0_debug_error_tile_offset),
        .debug_error_axi_resp(lane0_debug_error_axi_resp),
        .debug_error_list_word(lane0_debug_error_list_word),
        .debug_error_list_read_addr(lane0_debug_error_list_read_addr),
        .debug_error_setup_read_addr(lane0_debug_error_setup_read_addr),
        .debug_tiles_done(lane0_debug_tiles_done),
        .debug_nonempty_tiles(lane0_debug_nonempty_tiles),
        .debug_busy_cycles(lane0_debug_busy_cycles),
        .debug_raster_cycles(lane0_debug_raster_cycles),
        .debug_writer_cycles(lane0_debug_writer_cycles),
        .debug_aw_stall_cycles(lane0_debug_aw_stall_cycles),
        .debug_w_stall_cycles(lane0_debug_w_stall_cycles),
        .debug_writer_last_bresp(lane0_debug_writer_last_bresp),
        .skipped_write(lane0_skipped_write),
        .tile_prefetch_current_hit(lane0_tile_prefetch_current_hit),
        .tile_prefetch_next_hit(lane0_tile_prefetch_next_hit),
        .tile_prefetch_request(lane0_tile_prefetch_request),
        .tile_prefetch_completion(lane0_tile_prefetch_completion),
        .tile_prefetch_wait(lane0_tile_prefetch_wait),
        .fragment_probe_result_valid(lane0_fragment_probe_valid),
        .fragment_probe_result_data(lane0_fragment_probe_data)
    );

    mygpu_streaming_tile_backend_lane #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .M_AXI_ID_WIDTH(M_AXI_ID_WIDTH),
        .TILE_WIDTH(TILE_WIDTH),
        .TILE_HEIGHT(TILE_HEIGHT),
        .AXI_PIXELS_PER_BEAT(AXI_PIXELS_PER_BEAT),
        .FB_STRIDE_BYTES(FB_STRIDE_BYTES),
        .STRB_WIDTH(STRB_WIDTH),
        .TILE_INDEX_WIDTH(TILE_INDEX_WIDTH),
        .TILE_X_WIDTH(TILE_X_WIDTH),
        .TILE_Y_WIDTH(TILE_Y_WIDTH),
        .FURY_TMU_PROFILE(FURY_TMU_PROFILE),
        .DEPTH_CLEAR(DEPTH_CLEAR),
        .ENABLE_FRAGMENT_PROBE(CORRUPTION_DIAGNOSTICS)
    ) backend_lane1 (
        .clk(clk),
        .resetn(resetn),
        .tmu_clk(tmu_clk),
        .tmu_resetn(tmu_resetn),
        .start(backend_lane1_start),
        .fragment_probe_clear(fragment_probe_clear),
        .fragment_probe_sequence(fragment_probe_sequence),
        .clear_color(clear_color),
        .target_base_addr(target_base_addr),
        .framebuffer_stride_bytes(framebuffer_stride_bytes_q),
        .tile_list_base_addr(tile_list_base_addr_q),
        .start_tile_index(backend_start_tile_index),
        .start_tile_col(backend_start_tile_col),
        .start_tile_row(backend_start_tile_row),
        .start_tile_count(backend_start_tile_count),
        .start_tile_offset(backend_start_tile_offset),
        .start_small_list_data(backend_start_small_list_data),
        .triangle_count(active_triangle_count_q),
        .fragment_probe_enable(fragment_probe_enable),
        .fragment_probe_x(fragment_probe_x),
        .fragment_probe_y(fragment_probe_y),
        .texture_cache_flush(texture_cache_flush),
        .texture_req_valid(lane_texture_req_valid[1]),
        .texture_req_ready(lane_texture_req_ready[1]),
        .texture_rsp_valid(lane_texture_rsp_valid[1]),
        .texture_mem_read_req(lane1_texture_l2_req),
        .texture_mem_read_addr(lane1_texture_l2_addr),
        .texture_mem_read_grant(lane1_texture_l2_grant),
        .texture_mem_read_rdata(lane1_texture_l2_rdata),
        .texture_mem_read_rresp(lane1_texture_l2_rresp),
        .texture_mem_read_rvalid(lane1_texture_l2_rvalid),
        .texture_mem_read_rready(lane1_texture_l2_rready),
        .texture_cache_debug_hits(lane1_texture_cache_hits),
        .texture_cache_debug_misses(lane1_texture_cache_misses),
        .texture_cache_debug_fills(lane1_texture_cache_fills),
        .texture_cache_debug_flushes(lane1_texture_cache_flushes),
        .texture_cache_debug_mshr_allocations(
            lane1_texture_mshr_allocations),
        .texture_cache_debug_mshr_coalesces(
            lane1_texture_mshr_coalesces),
        .texture_cache_debug_hit_under_miss_cycles(
            lane1_texture_hit_under_miss_cycles),
        .texture_cache_debug_mshr_max_occupancy(
            lane1_texture_mshr_max_occupancy),
        .texture_inflight_level(lane1_texture_inflight),
        .perspective_req_valid(lane_perspective_req_valid[1]),
        .perspective_req_ready(lane_perspective_req_ready[1]),
        .perspective_rsp_valid(lane_perspective_rsp_valid[1]),
        .list_read_req(lane1_list_read_req),
        .list_read_addr(lane1_list_read_addr),
        .list_read_len(lane1_list_read_len),
        .list_read_grant(lane1_list_read_grant),
        .list_read_rdata(backend_rsp_rdata),
        .list_read_rresp(backend_rsp_rresp),
        .list_read_rvalid(backend_list_read_active[1] &&
            backend_list_rsp_lane == 2'd1 &&
            backend_rsp_is_list && backend_rsp_valid),
        .list_read_rready(lane1_list_read_rready),
        .setup_req(lane_setup_req[1]),
        .setup_req_triangle(lane_setup_triangle[63:32]),
        .setup_grant(lane_setup_grant[1]),
        .setup_rdata(lane_setup_rdata[255:128]),
        .setup_rresp(lane_setup_rresp[3:2]),
        .setup_rlast(lane_setup_rlast[1]),
        .setup_rvalid(lane_setup_rvalid[1]),
        .m_axi_awid(lane1_m_axi_awid),
        .m_axi_awaddr(lane1_m_axi_awaddr),
        .m_axi_awlen(lane1_m_axi_awlen),
        .m_axi_awsize(lane1_m_axi_awsize),
        .m_axi_awburst(lane1_m_axi_awburst),
        .m_axi_awlock(lane1_m_axi_awlock),
        .m_axi_awcache(lane1_m_axi_awcache),
        .m_axi_awprot(lane1_m_axi_awprot),
        .m_axi_awqos(lane1_m_axi_awqos),
        .m_axi_awvalid(lane1_m_axi_awvalid),
        .m_axi_awready(lane1_m_axi_awready),
        .m_axi_wdata(lane1_m_axi_wdata),
        .m_axi_wstrb(lane1_m_axi_wstrb),
        .m_axi_wlast(lane1_m_axi_wlast),
        .m_axi_wvalid(lane1_m_axi_wvalid),
        .m_axi_wready(lane1_m_axi_wready),
        .m_axi_bresp(lane1_m_axi_bresp),
        .m_axi_bvalid(lane1_m_axi_bvalid),
        .m_axi_bready(lane1_m_axi_bready),
        .write_active(lane1_write_active),
        .tile_fetch_active(lane1_tile_fetch_active),
        .raster_active(lane1_raster_active),
        .busy(lane1_busy),
        .done(lane1_done),
        .error(lane1_error),
        .debug_error_code(lane1_debug_error_code),
        .debug_error_tri_index(lane1_debug_error_tri_index),
        .debug_error_tile_index(lane1_debug_error_tile_index),
        .debug_error_list_pos(lane1_debug_error_list_pos),
        .debug_error_tile_list_end(lane1_debug_error_tile_list_end),
        .debug_error_tile_count(lane1_debug_error_tile_count),
        .debug_error_tile_offset(lane1_debug_error_tile_offset),
        .debug_error_axi_resp(lane1_debug_error_axi_resp),
        .debug_error_list_word(lane1_debug_error_list_word),
        .debug_error_list_read_addr(lane1_debug_error_list_read_addr),
        .debug_error_setup_read_addr(lane1_debug_error_setup_read_addr),
        .debug_tiles_done(lane1_debug_tiles_done),
        .debug_nonempty_tiles(lane1_debug_nonempty_tiles),
        .debug_busy_cycles(lane1_debug_busy_cycles),
        .debug_raster_cycles(lane1_debug_raster_cycles),
        .debug_writer_cycles(lane1_debug_writer_cycles),
        .debug_aw_stall_cycles(lane1_debug_aw_stall_cycles),
        .debug_w_stall_cycles(lane1_debug_w_stall_cycles),
        .debug_writer_last_bresp(lane1_debug_writer_last_bresp),
        .skipped_write(lane1_skipped_write),
        .tile_prefetch_current_hit(lane1_tile_prefetch_current_hit),
        .tile_prefetch_next_hit(lane1_tile_prefetch_next_hit),
        .tile_prefetch_request(lane1_tile_prefetch_request),
        .tile_prefetch_completion(lane1_tile_prefetch_completion),
        .tile_prefetch_wait(lane1_tile_prefetch_wait),
        .fragment_probe_result_valid(lane1_fragment_probe_valid),
        .fragment_probe_result_data(lane1_fragment_probe_data)
    );

    mygpu_streaming_tile_backend_lane #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .M_AXI_ID_WIDTH(M_AXI_ID_WIDTH),
        .TILE_WIDTH(TILE_WIDTH),
        .TILE_HEIGHT(TILE_HEIGHT),
        .AXI_PIXELS_PER_BEAT(AXI_PIXELS_PER_BEAT),
        .FB_STRIDE_BYTES(FB_STRIDE_BYTES),
        .STRB_WIDTH(STRB_WIDTH),
        .TILE_INDEX_WIDTH(TILE_INDEX_WIDTH),
        .TILE_X_WIDTH(TILE_X_WIDTH),
        .TILE_Y_WIDTH(TILE_Y_WIDTH),
        .FURY_TMU_PROFILE(FURY_TMU_PROFILE),
        .DEPTH_CLEAR(DEPTH_CLEAR),
        .ENABLE_FRAGMENT_PROBE(CORRUPTION_DIAGNOSTICS)
    ) backend_lane2 (
        .clk(clk),
        .resetn(resetn),
        .tmu_clk(tmu_clk),
        .tmu_resetn(tmu_resetn),
        .start(backend_lane2_start),
        .fragment_probe_clear(fragment_probe_clear),
        .fragment_probe_sequence(fragment_probe_sequence),
        .clear_color(clear_color),
        .target_base_addr(target_base_addr),
        .framebuffer_stride_bytes(framebuffer_stride_bytes_q),
        .tile_list_base_addr(tile_list_base_addr_q),
        .start_tile_index(backend_start_tile_index),
        .start_tile_col(backend_start_tile_col),
        .start_tile_row(backend_start_tile_row),
        .start_tile_count(backend_start_tile_count),
        .start_tile_offset(backend_start_tile_offset),
        .start_small_list_data(backend_start_small_list_data),
        .triangle_count(active_triangle_count_q),
        .fragment_probe_enable(fragment_probe_enable),
        .fragment_probe_x(fragment_probe_x),
        .fragment_probe_y(fragment_probe_y),
        .texture_cache_flush(texture_cache_flush),
        .texture_req_valid(lane_texture_req_valid[2]),
        .texture_req_ready(lane_texture_req_ready[2]),
        .texture_rsp_valid(lane_texture_rsp_valid[2]),
        .texture_mem_read_req(lane2_texture_l2_req),
        .texture_mem_read_addr(lane2_texture_l2_addr),
        .texture_mem_read_grant(lane2_texture_l2_grant),
        .texture_mem_read_rdata(lane2_texture_l2_rdata),
        .texture_mem_read_rresp(lane2_texture_l2_rresp),
        .texture_mem_read_rvalid(lane2_texture_l2_rvalid),
        .texture_mem_read_rready(lane2_texture_l2_rready),
        .texture_cache_debug_hits(lane2_texture_cache_hits),
        .texture_cache_debug_misses(lane2_texture_cache_misses),
        .texture_cache_debug_fills(lane2_texture_cache_fills),
        .texture_cache_debug_flushes(lane2_texture_cache_flushes),
        .texture_cache_debug_mshr_allocations(
            lane2_texture_mshr_allocations),
        .texture_cache_debug_mshr_coalesces(
            lane2_texture_mshr_coalesces),
        .texture_cache_debug_hit_under_miss_cycles(
            lane2_texture_hit_under_miss_cycles),
        .texture_cache_debug_mshr_max_occupancy(
            lane2_texture_mshr_max_occupancy),
        .texture_inflight_level(lane2_texture_inflight),
        .perspective_req_valid(lane_perspective_req_valid[2]),
        .perspective_req_ready(lane_perspective_req_ready[2]),
        .perspective_rsp_valid(lane_perspective_rsp_valid[2]),
        .list_read_req(lane2_list_read_req),
        .list_read_addr(lane2_list_read_addr),
        .list_read_len(lane2_list_read_len),
        .list_read_grant(lane2_list_read_grant),
        .list_read_rdata(backend_rsp_rdata),
        .list_read_rresp(backend_rsp_rresp),
        .list_read_rvalid(backend_list_read_active[2] &&
            backend_list_rsp_lane == 2'd2 &&
            backend_rsp_is_list && backend_rsp_valid),
        .list_read_rready(lane2_list_read_rready),
        .setup_req(lane_setup_req[2]),
        .setup_req_triangle(lane_setup_triangle[95:64]),
        .setup_grant(lane_setup_grant[2]),
        .setup_rdata(lane_setup_rdata[383:256]),
        .setup_rresp(lane_setup_rresp[5:4]),
        .setup_rlast(lane_setup_rlast[2]),
        .setup_rvalid(lane_setup_rvalid[2]),
        .m_axi_awid(lane2_m_axi_awid),
        .m_axi_awaddr(lane2_m_axi_awaddr),
        .m_axi_awlen(lane2_m_axi_awlen),
        .m_axi_awsize(lane2_m_axi_awsize),
        .m_axi_awburst(lane2_m_axi_awburst),
        .m_axi_awlock(lane2_m_axi_awlock),
        .m_axi_awcache(lane2_m_axi_awcache),
        .m_axi_awprot(lane2_m_axi_awprot),
        .m_axi_awqos(lane2_m_axi_awqos),
        .m_axi_awvalid(lane2_m_axi_awvalid),
        .m_axi_awready(lane2_m_axi_awready),
        .m_axi_wdata(lane2_m_axi_wdata),
        .m_axi_wstrb(lane2_m_axi_wstrb),
        .m_axi_wlast(lane2_m_axi_wlast),
        .m_axi_wvalid(lane2_m_axi_wvalid),
        .m_axi_wready(lane2_m_axi_wready),
        .m_axi_bresp(lane2_m_axi_bresp),
        .m_axi_bvalid(lane2_m_axi_bvalid),
        .m_axi_bready(lane2_m_axi_bready),
        .write_active(lane2_write_active),
        .tile_fetch_active(lane2_tile_fetch_active),
        .raster_active(lane2_raster_active),
        .busy(lane2_busy),
        .done(lane2_done),
        .error(lane2_error),
        .debug_error_code(lane2_debug_error_code),
        .debug_error_tri_index(lane2_debug_error_tri_index),
        .debug_error_tile_index(lane2_debug_error_tile_index),
        .debug_error_list_pos(lane2_debug_error_list_pos),
        .debug_error_tile_list_end(lane2_debug_error_tile_list_end),
        .debug_error_tile_count(lane2_debug_error_tile_count),
        .debug_error_tile_offset(lane2_debug_error_tile_offset),
        .debug_error_axi_resp(lane2_debug_error_axi_resp),
        .debug_error_list_word(lane2_debug_error_list_word),
        .debug_error_list_read_addr(lane2_debug_error_list_read_addr),
        .debug_error_setup_read_addr(lane2_debug_error_setup_read_addr),
        .debug_tiles_done(lane2_debug_tiles_done),
        .debug_nonempty_tiles(lane2_debug_nonempty_tiles),
        .debug_busy_cycles(lane2_debug_busy_cycles),
        .debug_raster_cycles(lane2_debug_raster_cycles),
        .debug_writer_cycles(lane2_debug_writer_cycles),
        .debug_aw_stall_cycles(lane2_debug_aw_stall_cycles),
        .debug_w_stall_cycles(lane2_debug_w_stall_cycles),
        .debug_writer_last_bresp(lane2_debug_writer_last_bresp),
        .skipped_write(lane2_skipped_write),
        .tile_prefetch_current_hit(lane2_tile_prefetch_current_hit),
        .tile_prefetch_next_hit(lane2_tile_prefetch_next_hit),
        .tile_prefetch_request(lane2_tile_prefetch_request),
        .tile_prefetch_completion(lane2_tile_prefetch_completion),
        .tile_prefetch_wait(lane2_tile_prefetch_wait),
        .fragment_probe_result_valid(lane2_fragment_probe_valid),
        .fragment_probe_result_data(lane2_fragment_probe_data)
    );

    mygpu_streaming_tile_backend_lane #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .M_AXI_ID_WIDTH(M_AXI_ID_WIDTH),
        .TILE_WIDTH(TILE_WIDTH),
        .TILE_HEIGHT(TILE_HEIGHT),
        .AXI_PIXELS_PER_BEAT(AXI_PIXELS_PER_BEAT),
        .FB_STRIDE_BYTES(FB_STRIDE_BYTES),
        .STRB_WIDTH(STRB_WIDTH),
        .TILE_INDEX_WIDTH(TILE_INDEX_WIDTH),
        .TILE_X_WIDTH(TILE_X_WIDTH),
        .TILE_Y_WIDTH(TILE_Y_WIDTH),
        .FURY_TMU_PROFILE(FURY_TMU_PROFILE),
        .DEPTH_CLEAR(DEPTH_CLEAR),
        .ENABLE_FRAGMENT_PROBE(CORRUPTION_DIAGNOSTICS)
    ) backend_lane3 (
        .clk(clk),
        .resetn(resetn),
        .tmu_clk(tmu_clk),
        .tmu_resetn(tmu_resetn),
        .start(backend_lane3_start),
        .fragment_probe_clear(fragment_probe_clear),
        .fragment_probe_sequence(fragment_probe_sequence),
        .clear_color(clear_color),
        .target_base_addr(target_base_addr),
        .framebuffer_stride_bytes(framebuffer_stride_bytes_q),
        .tile_list_base_addr(tile_list_base_addr_q),
        .start_tile_index(backend_start_tile_index),
        .start_tile_col(backend_start_tile_col),
        .start_tile_row(backend_start_tile_row),
        .start_tile_count(backend_start_tile_count),
        .start_tile_offset(backend_start_tile_offset),
        .start_small_list_data(backend_start_small_list_data),
        .triangle_count(active_triangle_count_q),
        .fragment_probe_enable(fragment_probe_enable),
        .fragment_probe_x(fragment_probe_x),
        .fragment_probe_y(fragment_probe_y),
        .texture_cache_flush(texture_cache_flush),
        .texture_req_valid(lane_texture_req_valid[3]),
        .texture_req_ready(lane_texture_req_ready[3]),
        .texture_rsp_valid(lane_texture_rsp_valid[3]),
        .texture_mem_read_req(lane3_texture_l2_req),
        .texture_mem_read_addr(lane3_texture_l2_addr),
        .texture_mem_read_grant(lane3_texture_l2_grant),
        .texture_mem_read_rdata(lane3_texture_l2_rdata),
        .texture_mem_read_rresp(lane3_texture_l2_rresp),
        .texture_mem_read_rvalid(lane3_texture_l2_rvalid),
        .texture_mem_read_rready(lane3_texture_l2_rready),
        .texture_cache_debug_hits(lane3_texture_cache_hits),
        .texture_cache_debug_misses(lane3_texture_cache_misses),
        .texture_cache_debug_fills(lane3_texture_cache_fills),
        .texture_cache_debug_flushes(lane3_texture_cache_flushes),
        .texture_cache_debug_mshr_allocations(
            lane3_texture_mshr_allocations),
        .texture_cache_debug_mshr_coalesces(
            lane3_texture_mshr_coalesces),
        .texture_cache_debug_hit_under_miss_cycles(
            lane3_texture_hit_under_miss_cycles),
        .texture_cache_debug_mshr_max_occupancy(
            lane3_texture_mshr_max_occupancy),
        .texture_inflight_level(lane3_texture_inflight),
        .perspective_req_valid(lane_perspective_req_valid[3]),
        .perspective_req_ready(lane_perspective_req_ready[3]),
        .perspective_rsp_valid(lane_perspective_rsp_valid[3]),
        .list_read_req(lane3_list_read_req),
        .list_read_addr(lane3_list_read_addr),
        .list_read_len(lane3_list_read_len),
        .list_read_grant(lane3_list_read_grant),
        .list_read_rdata(backend_rsp_rdata),
        .list_read_rresp(backend_rsp_rresp),
        .list_read_rvalid(backend_list_read_active[3] &&
            backend_list_rsp_lane == 2'd3 &&
            backend_rsp_is_list && backend_rsp_valid),
        .list_read_rready(lane3_list_read_rready),
        .setup_req(lane_setup_req[3]),
        .setup_req_triangle(lane_setup_triangle[127:96]),
        .setup_grant(lane_setup_grant[3]),
        .setup_rdata(lane_setup_rdata[511:384]),
        .setup_rresp(lane_setup_rresp[7:6]),
        .setup_rlast(lane_setup_rlast[3]),
        .setup_rvalid(lane_setup_rvalid[3]),
        .m_axi_awid(lane3_m_axi_awid),
        .m_axi_awaddr(lane3_m_axi_awaddr),
        .m_axi_awlen(lane3_m_axi_awlen),
        .m_axi_awsize(lane3_m_axi_awsize),
        .m_axi_awburst(lane3_m_axi_awburst),
        .m_axi_awlock(lane3_m_axi_awlock),
        .m_axi_awcache(lane3_m_axi_awcache),
        .m_axi_awprot(lane3_m_axi_awprot),
        .m_axi_awqos(lane3_m_axi_awqos),
        .m_axi_awvalid(lane3_m_axi_awvalid),
        .m_axi_awready(lane3_m_axi_awready),
        .m_axi_wdata(lane3_m_axi_wdata),
        .m_axi_wstrb(lane3_m_axi_wstrb),
        .m_axi_wlast(lane3_m_axi_wlast),
        .m_axi_wvalid(lane3_m_axi_wvalid),
        .m_axi_wready(lane3_m_axi_wready),
        .m_axi_bresp(lane3_m_axi_bresp),
        .m_axi_bvalid(lane3_m_axi_bvalid),
        .m_axi_bready(lane3_m_axi_bready),
        .write_active(lane3_write_active),
        .tile_fetch_active(lane3_tile_fetch_active),
        .raster_active(lane3_raster_active),
        .busy(lane3_busy),
        .done(lane3_done),
        .error(lane3_error),
        .debug_error_code(lane3_debug_error_code),
        .debug_error_tri_index(lane3_debug_error_tri_index),
        .debug_error_tile_index(lane3_debug_error_tile_index),
        .debug_error_list_pos(lane3_debug_error_list_pos),
        .debug_error_tile_list_end(lane3_debug_error_tile_list_end),
        .debug_error_tile_count(lane3_debug_error_tile_count),
        .debug_error_tile_offset(lane3_debug_error_tile_offset),
        .debug_error_axi_resp(lane3_debug_error_axi_resp),
        .debug_error_list_word(lane3_debug_error_list_word),
        .debug_error_list_read_addr(lane3_debug_error_list_read_addr),
        .debug_error_setup_read_addr(lane3_debug_error_setup_read_addr),
        .debug_tiles_done(lane3_debug_tiles_done),
        .debug_nonempty_tiles(lane3_debug_nonempty_tiles),
        .debug_busy_cycles(lane3_debug_busy_cycles),
        .debug_raster_cycles(lane3_debug_raster_cycles),
        .debug_writer_cycles(lane3_debug_writer_cycles),
        .debug_aw_stall_cycles(lane3_debug_aw_stall_cycles),
        .debug_w_stall_cycles(lane3_debug_w_stall_cycles),
        .debug_writer_last_bresp(lane3_debug_writer_last_bresp),
        .skipped_write(lane3_skipped_write),
        .tile_prefetch_current_hit(lane3_tile_prefetch_current_hit),
        .tile_prefetch_next_hit(lane3_tile_prefetch_next_hit),
        .tile_prefetch_request(lane3_tile_prefetch_request),
        .tile_prefetch_completion(lane3_tile_prefetch_completion),
        .tile_prefetch_wait(lane3_tile_prefetch_wait),
        .fragment_probe_result_valid(lane3_fragment_probe_valid),
        .fragment_probe_result_data(lane3_fragment_probe_data)
    );

    generate if (CORRUPTION_DIAGNOSTICS != 0) begin : pixel_capture
    // Pair selection and the MMIO snapshot form the two registered stages.
    // Do not duplicate the full record in an extra event register: that adds
    // clock load and a short FF->FF hold path without isolating another mux.
    // Only one lane owns the watched tile in a frame.
    reg [1:0] probe_pair_valid;
    reg [1215:0] probe_pair0, probe_pair1;
    wire fragment_probe_event_valid = |probe_pair_valid;
    wire [1215:0] fragment_probe_event_data = probe_pair_valid[0] ?
        probe_pair0 : probe_pair1;
    always @(posedge clk) begin
        if (!resetn || fragment_probe_clear) begin
            probe_pair_valid <= 0;
        end else begin
            probe_pair_valid <= {
                lane2_fragment_probe_valid || lane3_fragment_probe_valid,
                lane0_fragment_probe_valid || lane1_fragment_probe_valid};
            if (lane0_fragment_probe_valid || lane1_fragment_probe_valid)
                probe_pair0 <= lane0_fragment_probe_valid ?
                    lane0_fragment_probe_data :
                    (lane1_fragment_probe_data | 1216'h1000);
            if (lane2_fragment_probe_valid || lane3_fragment_probe_valid)
                probe_pair1 <= lane2_fragment_probe_valid ?
                    (lane2_fragment_probe_data | 1216'h2000) :
                    (lane3_fragment_probe_data | 1216'h3000);
        end
    end

    always @(posedge clk) begin
        if (!resetn || fragment_probe_clear) begin
            fragment_probe_status <= 32'h8000_0000;
            fragment_probe_details <= 512'd0;
            fragment_probe_triangle <= 32'd0;
            fragment_probe_u_over_w <= 32'sd0;
            fragment_probe_v_over_w <= 32'sd0;
            fragment_probe_inv_w <= 32'sd0;
            fragment_probe_u <= 32'sd0;
            fragment_probe_v <= 32'sd0;
            fragment_probe_texel <= 32'd0;
            fragment_probe_primary <= 32'd0;
            fragment_probe_destination <= 32'd0;
            fragment_probe_final <= 32'd0;
            fragment_probe_depth <= 32'sd0;
            fragment_probe_texture_debug <= 32'd0;
            fragment_probe_pipeline_state <= 32'd0;
            fragment_probe_texture_index <= 32'h5058_5031;
            fragment_probe_u_dx <= 32'sd0;
            fragment_probe_u_dy <= 32'sd0;
            fragment_probe_u_c <= 32'sd0;
            fragment_probe_v_dx <= 32'sd0;
            fragment_probe_v_dy <= 32'sd0;
            fragment_probe_v_c <= 32'sd0;
            fragment_probe_reject_status <= 32'd0;
            fragment_probe_reject_triangle <= 32'd0;
            fragment_probe_reject_pipeline_state <= 32'd0;
            fragment_probe_reject_incoming_depth <= 32'sd0;
            fragment_probe_reject_stored_depth <= 32'sd0;
        end else if (fragment_probe_event_valid) begin
            fragment_probe_details <= fragment_probe_event_data[1215:704];
            fragment_probe_status <= fragment_probe_event_data[31:0];
            begin
                fragment_probe_triangle <= fragment_probe_event_data[63:32];
                fragment_probe_u_over_w <=
                    fragment_probe_event_data[95:64];
                fragment_probe_v_over_w <=
                    fragment_probe_event_data[127:96];
                fragment_probe_inv_w <=
                    fragment_probe_event_data[159:128];
                fragment_probe_u <= fragment_probe_event_data[191:160];
                fragment_probe_v <= fragment_probe_event_data[223:192];
                fragment_probe_texel <= fragment_probe_event_data[255:224];
                fragment_probe_primary <=
                    fragment_probe_event_data[287:256];
                fragment_probe_destination <=
                    fragment_probe_event_data[319:288];
                fragment_probe_final <= fragment_probe_event_data[351:320];
                fragment_probe_depth <= fragment_probe_event_data[383:352];
                fragment_probe_texture_debug <=
                    fragment_probe_event_data[415:384];
                fragment_probe_pipeline_state <=
                    fragment_probe_event_data[447:416];
                fragment_probe_texture_index <=
                    fragment_probe_event_data[511:480];
                fragment_probe_u_dx <=
                    fragment_probe_event_data[543:512];
                fragment_probe_u_dy <=
                    fragment_probe_event_data[575:544];
                fragment_probe_u_c <=
                    fragment_probe_event_data[607:576];
                fragment_probe_v_dx <=
                    fragment_probe_event_data[639:608];
                fragment_probe_v_dy <=
                    fragment_probe_event_data[671:640];
                fragment_probe_v_c <=
                    fragment_probe_event_data[703:672];
            end
        end
    end

    end else begin : no_pixel_capture
        always @(posedge clk) begin
            fragment_probe_status <= 32'd0;
            fragment_probe_details <= 512'd0;
            fragment_probe_triangle <= 32'd0;
            fragment_probe_u_over_w <= 32'd0;
            fragment_probe_v_over_w <= 32'd0;
            fragment_probe_inv_w <= 32'd0;
            fragment_probe_u <= 32'd0;
            fragment_probe_v <= 32'd0;
            fragment_probe_texel <= 32'd0;
            fragment_probe_primary <= 32'd0;
            fragment_probe_destination <= 32'd0;
            fragment_probe_final <= 32'd0;
            fragment_probe_depth <= 32'd0;
            fragment_probe_texture_debug <= 32'd0;
            fragment_probe_pipeline_state <= 32'd0;
            fragment_probe_texture_index <= 32'd0;
            fragment_probe_u_dx <= 32'd0;
            fragment_probe_u_dy <= 32'd0;
            fragment_probe_u_c <= 32'd0;
            fragment_probe_v_dx <= 32'd0;
            fragment_probe_v_dy <= 32'd0;
            fragment_probe_v_c <= 32'd0;
            fragment_probe_reject_status <= 32'd0;
            fragment_probe_reject_triangle <= 32'd0;
            fragment_probe_reject_pipeline_state <= 32'd0;
            fragment_probe_reject_incoming_depth <= 32'd0;
            fragment_probe_reject_stored_depth <= 32'd0;
        end
    end endgenerate

    mygpu_tile_metadata_store #(
        .ADDR_WIDTH(TILE_INDEX_WIDTH),
        .STORAGE_ADDR_WIDTH(TILE_INDEX_WIDTH > 12 ? TILE_INDEX_WIDTH : 12)
    ) tile_metadata_store (
        .clk(clk),
        .read_addr(tile_metadata_read_addr_q),
        .count_rdata(tile_metadata_count_rdata),
        .offset_rdata(tile_metadata_offset_rdata),
        .tail_rdata(tile_metadata_tail_rdata),
        .cursor_rdata(tile_metadata_cursor_rdata),
        .write_addr(tile_metadata_write_addr_q),
        .count_we(tile_metadata_count_we_q),
        .count_wdata(tile_metadata_count_wdata_q),
        .offset_we(tile_metadata_offset_we_q),
        .offset_wdata(tile_metadata_offset_wdata_q),
        .tail_we(tile_metadata_tail_we_q),
        .tail_wdata(tile_metadata_tail_wdata_q),
        .cursor_we(tile_metadata_cursor_we_q),
        .cursor_wdata(tile_metadata_cursor_wdata_q)
    );

    mygpu_sync_ram #(
        .ADDR_WIDTH(TILE_INDEX_WIDTH),
        .DATA_WIDTH(TILE_PAGE_WORD_WIDTH),
        .DEPTH(TILE_COUNT)
    ) pending_tile_list_ram (
        .clk(clk),
        .we(pending_ram_we_q),
        .waddr(pending_ram_waddr_q),
        .wdata(pending_ram_wdata_q),
        .raddr(pending_ram_raddr_q),
        .rdata(pending_ram_rdata)
    );

    mygpu_sync_ram #(
        .ADDR_WIDTH(TILE_INDEX_WIDTH),
        .DATA_WIDTH(TILE_QUEUE_WIDTH),
        .DEPTH(TILE_COUNT)
    ) nonempty_tile_queue_ram (
        .clk(clk),
        .we(nonempty_queue_write),
        .waddr(nonempty_queue_waddr),
        .wdata({meta_tile_y, meta_tile_x, meta_index}),
        .raddr(nonempty_queue_raddr),
        .rdata(nonempty_queue_rdata)
    );

    task enqueue_wc_write;
        input [ADDR_WIDTH-1:0] addr;
        input [6:0] next_state;
        input [6:0] retry_state;
        input [31:0] error_code;
        begin
            if (wc_can_append) begin
                if (!wc_valid) begin
                    wc_valid <= 1'b1;
                    wc_base_addr <= addr;
                    wc_count <= 3'd1;
                end else begin
                    wc_count <= wc_count + 3'd1;
                end
                state <= next_state;
            end else begin
                wc_return_state <= retry_state;
                wc_error_code <= error_code;
                wc_windex <= 3'd0;
                state <= ST_WC_FLUSH_AW;
            end
        end
    endtask

    task latch_error;
        input [31:0] code;
        input [1:0] axi_resp;
        begin
            error_capture_valid <= 1'b1;
            error_capture_code <= code[4:0];
            error_capture_resp <= axi_resp;
            error_capture_backend <= 1'b0;
        end
    endtask

    task grant_backend_write_lane;
        input [1:0] lane_sel;
        begin
            backend_write_grant_valid <= 1'b1;
            backend_write_grant_lane <= lane_sel;
            debug_wr_grant_event_q <= 1'b1;
            debug_wr_grant_lane_q <= lane_sel;
        end
    endtask

    task select_backend_write_request;
        begin
            case (backend_write_rr)
                2'd0: begin
                    if (backend_writer_active_q[0]) begin
                        grant_backend_write_lane(2'd0);
                    end else if (backend_writer_active_q[1]) begin
                        grant_backend_write_lane(2'd1);
                    end else if (backend_writer_active_q[2]) begin
                        grant_backend_write_lane(2'd2);
                    end else if (backend_writer_active_q[3]) begin
                        grant_backend_write_lane(2'd3);
                    end
                end
                2'd1: begin
                    if (backend_writer_active_q[1]) begin
                        grant_backend_write_lane(2'd1);
                    end else if (backend_writer_active_q[2]) begin
                        grant_backend_write_lane(2'd2);
                    end else if (backend_writer_active_q[3]) begin
                        grant_backend_write_lane(2'd3);
                    end else if (backend_writer_active_q[0]) begin
                        grant_backend_write_lane(2'd0);
                    end
                end
                2'd2: begin
                    if (backend_writer_active_q[2]) begin
                        grant_backend_write_lane(2'd2);
                    end else if (backend_writer_active_q[3]) begin
                        grant_backend_write_lane(2'd3);
                    end else if (backend_writer_active_q[0]) begin
                        grant_backend_write_lane(2'd0);
                    end else if (backend_writer_active_q[1]) begin
                        grant_backend_write_lane(2'd1);
                    end
                end
                default: begin
                    if (backend_writer_active_q[3]) begin
                        grant_backend_write_lane(2'd3);
                    end else if (backend_writer_active_q[0]) begin
                        grant_backend_write_lane(2'd0);
                    end else if (backend_writer_active_q[1]) begin
                        grant_backend_write_lane(2'd1);
                    end else if (backend_writer_active_q[2]) begin
                        grant_backend_write_lane(2'd2);
                    end
                end
            endcase
        end
    endtask

    task issue_backend_read_lane;
        input [1:0] lane_sel;
        input [ADDR_WIDTH-1:0] read_addr;
        input [7:0] read_len;
        begin
            backend_araddr <= read_addr;
            m_axi_arvalid <= 1'b1;
            backend_ar_lane <= {2'b00, lane_sel};
            backend_arlen <= read_len;
            backend_read_rr <= lane_sel + 2'd1;
        end
    endtask

    task issue_backend_read_l2;
        begin
            backend_araddr <= backend_l2_request_addr;
            m_axi_arvalid <= 1'b1;
            backend_ar_lane <= {1'b1, backend_l2_request_id};
            backend_arlen <= 8'd0;
            backend_l2_request_valid <= 1'b0;
        end
    endtask

    task issue_backend_read_setup;
        begin
            backend_araddr <= backend_setup_request_addr;
            m_axi_arvalid <= 1'b1;
            backend_ar_lane <= {2'b01, backend_setup_request_id};
            backend_arlen <= SETUP_RECORD_BEATS - 1;
            backend_setup_request_valid <= 1'b0;
        end
    endtask

    task capture_backend_list_request;
        input [1:0] lane_sel;
        input [ADDR_WIDTH-1:0] read_addr;
        input [7:0] read_len;
        begin
            backend_list_request_valid <= 1'b1;
            backend_list_request_addr <= read_addr;
            backend_list_request_len <= read_len;
            backend_list_request_lane <= lane_sel;
        end
    endtask

    task select_backend_list_request;
        begin
            case (backend_read_rr)
                2'd0: begin
                    if (lane0_list_read_req)
                        capture_backend_list_request(2'd0,
                            lane0_list_read_addr, lane0_list_read_len);
                    else if (lane1_list_read_req)
                        capture_backend_list_request(2'd1,
                            lane1_list_read_addr, lane1_list_read_len);
                    else if (lane2_list_read_req)
                        capture_backend_list_request(2'd2,
                            lane2_list_read_addr, lane2_list_read_len);
                    else if (lane3_list_read_req)
                        capture_backend_list_request(2'd3,
                            lane3_list_read_addr, lane3_list_read_len);
                end
                2'd1: begin
                    if (lane1_list_read_req)
                        capture_backend_list_request(2'd1,
                            lane1_list_read_addr, lane1_list_read_len);
                    else if (lane2_list_read_req)
                        capture_backend_list_request(2'd2,
                            lane2_list_read_addr, lane2_list_read_len);
                    else if (lane3_list_read_req)
                        capture_backend_list_request(2'd3,
                            lane3_list_read_addr, lane3_list_read_len);
                    else if (lane0_list_read_req)
                        capture_backend_list_request(2'd0,
                            lane0_list_read_addr, lane0_list_read_len);
                end
                2'd2: begin
                    if (lane2_list_read_req)
                        capture_backend_list_request(2'd2,
                            lane2_list_read_addr, lane2_list_read_len);
                    else if (lane3_list_read_req)
                        capture_backend_list_request(2'd3,
                            lane3_list_read_addr, lane3_list_read_len);
                    else if (lane0_list_read_req)
                        capture_backend_list_request(2'd0,
                            lane0_list_read_addr, lane0_list_read_len);
                    else if (lane1_list_read_req)
                        capture_backend_list_request(2'd1,
                            lane1_list_read_addr, lane1_list_read_len);
                end
                default: begin
                    if (lane3_list_read_req)
                        capture_backend_list_request(2'd3,
                            lane3_list_read_addr, lane3_list_read_len);
                    else if (lane0_list_read_req)
                        capture_backend_list_request(2'd0,
                            lane0_list_read_addr, lane0_list_read_len);
                    else if (lane1_list_read_req)
                        capture_backend_list_request(2'd1,
                            lane1_list_read_addr, lane1_list_read_len);
                    else if (lane2_list_read_req)
                        capture_backend_list_request(2'd2,
                            lane2_list_read_addr, lane2_list_read_len);
                end
            endcase
        end
    endtask

    task select_backend_read_request;
        begin
            // Tile-list traffic is sparse and feeds lane scheduling, so let one
            // list burst through before selecting another texture miss.  L2
            // can still keep four previously issued bank misses outstanding.
            if (backend_list_request_valid) begin
                issue_backend_read_lane(backend_list_request_lane,
                                        backend_list_request_addr,
                                        backend_list_request_len);
                backend_list_request_valid <= 1'b0;
            end else if (backend_setup_request_valid &&
                         backend_l2_request_valid) begin
                if (backend_data_read_rr)
                    issue_backend_read_l2();
                else
                    issue_backend_read_setup();
            end else if (backend_setup_request_valid) begin
                issue_backend_read_setup();
            end else if (backend_l2_request_valid) begin
                issue_backend_read_l2();
            end
        end
    endtask

    task release_backend_lane;
        input [1:0] lane_sel;
        begin
            case (lane_sel)
                2'd0: backend_lane0_reserved <= 1'b0;
                2'd1: backend_lane1_reserved <= 1'b0;
                2'd2: backend_lane2_reserved <= 1'b0;
                default: backend_lane3_reserved <= 1'b0;
            endcase
        end
    endtask

    task clear_backend_reservations;
        begin
            backend_lane0_reserved <= 1'b0;
            backend_lane1_reserved <= 1'b0;
            backend_lane2_reserved <= 1'b0;
            backend_lane3_reserved <= 1'b0;
        end
    endtask

    task reserve_backend_lane;
        input [1:0] lane_sel;
        begin
            backend_sched_lane <= lane_sel;
            case (lane_sel)
                2'd0: backend_lane0_reserved <= 1'b1;
                2'd1: backend_lane1_reserved <= 1'b1;
                2'd2: backend_lane2_reserved <= 1'b1;
                default: backend_lane3_reserved <= 1'b1;
            endcase
            nonempty_queue_raddr <=
                backend_queue_index[TILE_INDEX_WIDTH-1:0];
            backend_dispatch_remaining <=
                backend_dispatch_remaining -
                {{TILE_INDEX_WIDTH{1'b0}}, 1'b1};
            if (backend_dispatch_remaining ==
                    {{TILE_INDEX_WIDTH{1'b0}}, 1'b1})
                backend_dispatch_done_q <= 1'b1;
            state <= ST_TILE_QUEUE_READ;
        end
    endtask

    task select_backend_lane_for_tile;
        begin
            case (backend_sched_lane)
                2'd0: begin
                    if (backend_lane0_available) begin
                        reserve_backend_lane(2'd0);
                    end else if (backend_lane1_available) begin
                        reserve_backend_lane(2'd1);
                    end else if (backend_lane2_available) begin
                        reserve_backend_lane(2'd2);
                    end else if (backend_lane3_available) begin
                        reserve_backend_lane(2'd3);
                    end
                end
                2'd1: begin
                    if (backend_lane1_available) begin
                        reserve_backend_lane(2'd1);
                    end else if (backend_lane2_available) begin
                        reserve_backend_lane(2'd2);
                    end else if (backend_lane3_available) begin
                        reserve_backend_lane(2'd3);
                    end else if (backend_lane0_available) begin
                        reserve_backend_lane(2'd0);
                    end
                end
                2'd2: begin
                    if (backend_lane2_available) begin
                        reserve_backend_lane(2'd2);
                    end else if (backend_lane3_available) begin
                        reserve_backend_lane(2'd3);
                    end else if (backend_lane0_available) begin
                        reserve_backend_lane(2'd0);
                    end else if (backend_lane1_available) begin
                        reserve_backend_lane(2'd1);
                    end
                end
                default: begin
                    if (backend_lane3_available) begin
                        reserve_backend_lane(2'd3);
                    end else if (backend_lane0_available) begin
                        reserve_backend_lane(2'd0);
                    end else if (backend_lane1_available) begin
                        reserve_backend_lane(2'd1);
                    end else if (backend_lane2_available) begin
                        reserve_backend_lane(2'd2);
                    end
                end
            endcase
        end
    endtask

    task mark_empty_backend_lane;
        input [1:0] lane_sel;
        begin
            release_backend_lane(lane_sel);
            case (lane_sel)
                2'd0: debug_lane0_skipped_write_tiles <=
                    debug_lane0_skipped_write_tiles + 32'd1;
                2'd1: debug_lane1_skipped_write_tiles <=
                    debug_lane1_skipped_write_tiles + 32'd1;
                2'd2: debug_lane2_skipped_write_tiles <=
                    debug_lane2_skipped_write_tiles + 32'd1;
                default: debug_lane3_skipped_write_tiles <=
                    debug_lane3_skipped_write_tiles + 32'd1;
            endcase
        end
    endtask

    task start_backend_lane;
        input [1:0] lane_sel;
        begin
            case (lane_sel)
                2'd0: begin
                    backend_lane0_start <= 1'b1;
                    debug_lane0_tiles_dispatched <=
                        debug_lane0_tiles_dispatched + 32'd1;
                end
                2'd1: begin
                    backend_lane1_start <= 1'b1;
                    debug_lane1_tiles_dispatched <=
                        debug_lane1_tiles_dispatched + 32'd1;
                end
                2'd2: begin
                    backend_lane2_start <= 1'b1;
                    debug_lane2_tiles_dispatched <=
                        debug_lane2_tiles_dispatched + 32'd1;
                end
                default: begin
                    backend_lane3_start <= 1'b1;
                    debug_lane3_tiles_dispatched <=
                        debug_lane3_tiles_dispatched + 32'd1;
                end
            endcase
        end
    endtask


    task service_backend_write_arbiter;
        begin
            if (backend_write_grant_valid) begin
                if (!backend_selected_write_active) begin
                    backend_write_grant_valid <= 1'b0;
                    backend_write_rr <= backend_write_grant_lane + 2'd1;
                end
            end else if (backend_status_valid_q) begin
                select_backend_write_request();
            end
        end
    endtask

    task service_backend_arbiters;
        begin
            // Register the selected tile-list command before the global AXI
            // source mux. The originating lane keeps req/address stable until
            // the later AR handshake, so this stage preserves grant semantics.
            if (!backend_list_request_valid &&
                !(m_axi_arvalid && backend_ar_lane[3:2] == 2'b00) &&
                (lane0_list_read_req || lane1_list_read_req ||
                 lane2_list_read_req || lane3_list_read_req)) begin
                select_backend_list_request();
            end

            // Accept cache misses into local command slots.  The slot owns the
            // request from this edge onward, so cache-bank progress no longer
            // depends combinationally on the external AXI ARREADY path.
            if (backend_setup_request_capture) begin
                backend_setup_request_valid <= 1'b1;
            end

            if (backend_l2_request_capture) begin
                backend_l2_request_valid <= 1'b1;
            end

            if (backend_list_rsp_hs &&
                backend_list_read_active[backend_list_rsp_lane]) begin
                case (backend_list_rsp_lane)
                    2'd0: begin
                        if (backend_rsp_rlast ||
                            backend_list_read_beat0 ==
                                TILE_PAGE_LAST_BEAT) begin
                            backend_list_read_active[0] <= 1'b0;
                            backend_list_read_beat0 <= 2'd0;
                        end else begin
                            backend_list_read_beat0 <=
                                backend_list_read_beat0 + 2'd1;
                        end
                    end
                    2'd1: begin
                        if (backend_rsp_rlast ||
                            backend_list_read_beat1 ==
                                TILE_PAGE_LAST_BEAT) begin
                            backend_list_read_active[1] <= 1'b0;
                            backend_list_read_beat1 <= 2'd0;
                        end else begin
                            backend_list_read_beat1 <=
                                backend_list_read_beat1 + 2'd1;
                        end
                    end
                    2'd2: begin
                        if (backend_rsp_rlast ||
                            backend_list_read_beat2 ==
                                TILE_PAGE_LAST_BEAT) begin
                            backend_list_read_active[2] <= 1'b0;
                            backend_list_read_beat2 <= 2'd0;
                        end else begin
                            backend_list_read_beat2 <=
                                backend_list_read_beat2 + 2'd1;
                        end
                    end
                    default: begin
                        if (backend_rsp_rlast ||
                            backend_list_read_beat3 ==
                                TILE_PAGE_LAST_BEAT) begin
                            backend_list_read_active[3] <= 1'b0;
                            backend_list_read_beat3 <= 2'd0;
                        end else begin
                            backend_list_read_beat3 <=
                                backend_list_read_beat3 + 2'd1;
                        end
                    end
                endcase
            end

            if (m_axi_arvalid) begin
                if (m_axi_ar_hs) begin
                    m_axi_arvalid <= 1'b0;
                    debug_ddr_tile_fetch_count <=
                        debug_ddr_tile_fetch_count + 32'd1;
                    if (backend_ar_lane[3:2] == 2'b00) begin
                        case (backend_ar_lane[1:0])
                            2'd0: begin
                                backend_list_read_active[0] <= 1'b1;
                                backend_list_read_beat0 <= 2'd0;
                                debug_rd_arb_lane0_grants <=
                                    debug_rd_arb_lane0_grants + 32'd1;
                            end
                            2'd1: begin
                                backend_list_read_active[1] <= 1'b1;
                                backend_list_read_beat1 <= 2'd0;
                                debug_rd_arb_lane1_grants <=
                                    debug_rd_arb_lane1_grants + 32'd1;
                            end
                            2'd2: begin
                                backend_list_read_active[2] <= 1'b1;
                                backend_list_read_beat2 <= 2'd0;
                                debug_rd_arb_lane2_grants <=
                                    debug_rd_arb_lane2_grants + 32'd1;
                            end
                            default: begin
                                backend_list_read_active[3] <= 1'b1;
                                backend_list_read_beat3 <= 2'd0;
                                debug_rd_arb_lane3_grants <=
                                    debug_rd_arb_lane3_grants + 32'd1;
                            end
                        endcase
                    end else if (backend_ar_lane[3:2] == 2'b01) begin
                        backend_data_read_rr <= 1'b1;
                    end else begin
                        backend_data_read_rr <= 1'b0;
                    end
                end
            end else begin
                select_backend_read_request();
            end
        end
    endtask

    // One texture command owns admission from capture through its AXI AR
    // handshake, including cycles spent waiting in the local request slot.
    // Keep the live AR type and VALID off the four lane FIFO grant paths.
    always @(posedge clk) begin
        if (!resetn || !backend_status_valid_q)
            backend_l2_request_reserved_q <= 1'b0;
        else if (m_axi_ar_hs && backend_ar_lane[3])
            backend_l2_request_reserved_q <= 1'b0;
        else if (texture_l2_mem_read_req)
            backend_l2_request_reserved_q <= 1'b1;
    end

    // Request valid bits carry reset/frame lifetime. Payload is meaningful
    // only while its valid bit is set, so keep these wide commands out of the
    // global renderer FSM and its meta-index-dependent clear branches.
    always @(posedge clk) begin
        if (backend_setup_request_capture) begin
            backend_setup_request_addr <= setup_cache_mem_read_addr;
            backend_setup_request_id <= setup_cache_mem_read_id;
        end
        if (backend_l2_request_capture) begin
            backend_l2_request_addr <= texture_l2_mem_read_addr;
            backend_l2_request_id <= texture_l2_mem_read_id;
        end
    end

    task latch_backend_error;
        input [1:0] lane_sel;
        begin
            error_capture_valid <= 1'b1;
            error_capture_backend <= 1'b1;
            case (lane_sel)
                2'd0: begin
                    error_capture_code <= lane0_debug_error_code[4:0];
                    error_capture_backend_axi_resp <=
                        lane0_debug_error_axi_resp;
                end
                2'd1: begin
                    error_capture_code <= lane1_debug_error_code[4:0];
                    error_capture_backend_axi_resp <=
                        lane1_debug_error_axi_resp;
                end
                2'd2: begin
                    error_capture_code <= lane2_debug_error_code[4:0];
                    error_capture_backend_axi_resp <=
                        lane2_debug_error_axi_resp;
                end
                default: begin
                    error_capture_code <= lane3_debug_error_code[4:0];
                    error_capture_backend_axi_resp <=
                        lane3_debug_error_axi_resp;
                end
            endcase
        end
    endtask

    task request_vertex_cache_fill;
        input [15:0] vertex_index;
        input vertex_extended;
        begin
            if (PRETRANSFORMED_FRONTEND_ENABLED) begin
                vertex_cache_fill_valid <= 1'b1;
                vertex_cache_fill_slot <= vertex_cache_replace;
                vertex_cache_fill_index <= vertex_index;
                vertex_cache_fill_extended <= vertex_extended;
                vertex_cache_replace <= vertex_cache_replace + 2'd1;
            end
        end
    endtask

    task latch_vertex0;
        input [255:0] data;
        begin
            v0_fraction <= use_geometry_stream && data[255:244] == 12'hf81 ?
                data[243:192] : 52'd0;
            v0_z <= data[63:32];
            if (use_geometry_stream || vertex_extended_format) begin
                v0_x <= data[15:0];
                v0_y <= data[31:16];
                v0_u_over_w <= data[95:64];
                v0_v_over_w <= data[127:96];
                v0_inv_w <= data[159:128];
                v0_color <= data[191:160];
                v0_u <= 16'd0;
                v0_v <= 16'd0;
            end else begin
                v0_x <= $signed(data[15:0]) <<< 4;
                v0_y <= $signed(data[31:16]) <<< 4;
                v0_u <= data[79:64];
                v0_v <= data[95:80];
                v0_u_over_w <= $signed({1'b0, data[79:65]});
                v0_v_over_w <= $signed({1'b0, data[95:81]});
                v0_inv_w <= 32'sd65536;
                v0_color <= prim_color;
            end
        end
    endtask

    task latch_vertex1;
        input [255:0] data;
        begin
            v1_fraction <= use_geometry_stream && data[255:244] == 12'hf81 ?
                data[243:192] : 52'd0;
            v1_z <= data[63:32];
            if (use_geometry_stream || vertex_extended_format) begin
                v1_x <= data[15:0];
                v1_y <= data[31:16];
                v1_u_over_w <= data[95:64];
                v1_v_over_w <= data[127:96];
                v1_inv_w <= data[159:128];
                v1_color <= data[191:160];
                v1_u <= 16'd0;
                v1_v <= 16'd0;
            end else begin
                v1_x <= $signed(data[15:0]) <<< 4;
                v1_y <= $signed(data[31:16]) <<< 4;
                v1_u <= data[79:64];
                v1_v <= data[95:80];
                v1_u_over_w <= $signed({1'b0, data[79:65]});
                v1_v_over_w <= $signed({1'b0, data[95:81]});
                v1_inv_w <= 32'sd65536;
                v1_color <= prim_color;
            end
        end
    endtask

    task latch_vertex2;
        input [255:0] data;
        begin
            v2_fraction <= use_geometry_stream && data[255:244] == 12'hf81 ?
                data[243:192] : 52'd0;
            v2_z <= data[63:32];
            if (use_geometry_stream || vertex_extended_format) begin
                v2_x <= data[15:0];
                v2_y <= data[31:16];
                v2_u_over_w <= data[95:64];
                v2_v_over_w <= data[127:96];
                v2_inv_w <= data[159:128];
                v2_color <= data[191:160];
                v2_u <= 16'd0;
                v2_v <= 16'd0;
            end else begin
                v2_x <= $signed(data[15:0]) <<< 4;
                v2_y <= $signed(data[31:16]) <<< 4;
                v2_u <= data[79:64];
                v2_v <= data[95:80];
                v2_u_over_w <= $signed({1'b0, data[79:65]});
                v2_v_over_w <= $signed({1'b0, data[95:81]});
                v2_inv_w <= 32'sd65536;
                v2_color <= prim_color;
            end
        end
    endtask

    // The active vertex payload is consumed only after the resettable fetch
    // state has completed a cache hit or a successful AXI response. Keep the
    // wide records local while the main FSM owns validity, errors, and cache
    // replacement control.
    always @(posedge clk) begin
        if (active_v0_record_capture) begin
            latch_vertex0(active_v0_record_data);
        end else if (state == ST_STREAM_V0 &&
                     geometry_stream_valid && geometry_stream_ready &&
                     geometry_stream_kind == 2'd1) begin
            geometry_trace_vertex0_q <= geometry_stream_data;
            latch_vertex0(geometry_stream_data);
        end

        if (active_v1_record_capture) begin
            latch_vertex1(active_v1_record_data);
        end else if (state == ST_STREAM_V1 &&
                     geometry_stream_valid && geometry_stream_ready &&
                     geometry_stream_kind == 2'd2) begin
            geometry_trace_vertex1_q <= geometry_stream_data;
            latch_vertex1(geometry_stream_data);
        end

        if (active_v2_record_capture) begin
            latch_vertex2(active_v2_record_data);
        end else if (state == ST_STREAM_V2 &&
                     geometry_stream_valid && geometry_stream_ready &&
                     geometry_stream_kind == 2'd3) begin
            geometry_trace_vertex2_q <= geometry_stream_data;
            latch_vertex2(geometry_stream_data);
        end
    end



    always @(posedge clk) begin
        if (!resetn) begin
            state <= ST_IDLE;
            texture_cache_generation_valid <= 1'b0;
            texture_cache_generation_q <= 32'd0;
            frame_texture_enable_q <= 1'b0;
            texture_config_valid_q <= 1'b0;
            texture_descriptor_count_q <= 13'd0;
            frame_start_pulse <= 1'b0;
            texture_cache_flush <= 1'b0;
            tri_index <= 32'd0;
            setup_last_read_addr <= {ADDR_WIDTH{1'b0}};
            list_alloc_index <= 32'd0;
            page_alloc_index <= 32'd0;
            page_write_base_addr <= {ADDR_WIDTH{1'b0}};
            tile_count_read <= 32'd0;
            tile_offset_read <= TILE_PAGE_NULL;
            tile_tail_read <= TILE_PAGE_NULL;
            tile_cursor_read <= 32'd0;
            tile_metadata_wait_q <= 2'd0;
            committed_page_head_q <= TILE_PAGE_NULL;
            committed_page_tail_q <= TILE_PAGE_NULL;
            committed_page_patch_valid_q <= 1'b0;
            committed_page_patch_page_q <= TILE_PAGE_NULL;
            committed_page_patch_next_q <= TILE_PAGE_NULL;
            flush_partial_nonempty_q <= 1'b0;
            flush_partial_write_page_q <= 1'b0;
            flush_partial_queue_waddr_q <=
                {TILE_INDEX_WIDTH{1'b0}};
            flush_partial_queue_count_next_q <=
                {(TILE_INDEX_WIDTH+1){1'b0}};
            flush_partial_page_alloc_index_q <= 32'd0;
            flush_partial_page_base_addr_q <= {ADDR_WIDTH{1'b0}};
            meta_index <= {TILE_INDEX_WIDTH{1'b0}};
            tile_index <= {TILE_INDEX_WIDTH{1'b0}};
            meta_tile_x <= {TILE_X_WIDTH{1'b0}};
            meta_tile_y <= {TILE_Y_WIDTH{1'b0}};
            tile_col <= {TILE_X_WIDTH{1'b0}};
            tile_row <= {TILE_Y_WIDTH{1'b0}};
            active_tile_columns <= TILE_COLUMNS;
            active_tile_last <= TILE_LAST;
            setup_start <= 1'b0;
            backend_lane0_start <= 1'b0;
            backend_lane1_start <= 1'b0;
            backend_lane2_start <= 1'b0;
            backend_lane3_start <= 1'b0;
            backend_lane0_reserved <= 1'b0;
            backend_lane1_reserved <= 1'b0;
            backend_lane2_reserved <= 1'b0;
            backend_lane3_reserved <= 1'b0;
            backend_start_tile_index <= {TILE_INDEX_WIDTH{1'b0}};
            backend_start_tile_col <= {TILE_X_WIDTH{1'b0}};
            backend_start_tile_row <= {TILE_Y_WIDTH{1'b0}};
            backend_start_tile_count <= 32'd0;
            backend_start_tile_offset <= 32'd0;
            backend_sched_lane <= 2'd0;
            backend_list_read_active <= 4'b0000;
            backend_list_read_beat0 <= 2'd0;
            backend_list_read_beat1 <= 2'd0;
            backend_list_read_beat2 <= 2'd0;
            backend_list_read_beat3 <= 2'd0;
            backend_ar_lane <= 4'd0;
            backend_arlen <= 8'd0;
            backend_read_rr <= 2'd0;
            backend_data_read_rr <= 1'b0;
            backend_list_request_valid <= 1'b0;
            backend_list_request_addr <= {ADDR_WIDTH{1'b0}};
            backend_list_request_len <= 8'd0;
            backend_list_request_lane <= 2'd0;
            backend_setup_request_valid <= 1'b0;
            backend_l2_request_valid <= 1'b0;
            backend_write_grant_valid <= 1'b0;
            backend_write_grant_lane <= 2'd0;
            debug_wr_grant_event_q <= 1'b0;
            debug_wr_grant_lane_q <= 2'd0;
            backend_write_rr <= 2'd0;
            backend_error_pending <= 1'b0;
            backend_status_valid_q <= 1'b0;
            backend_lanes_idle_q <= 1'b0;
            backend_requests_idle_q <= 1'b0;
            backend_reads_idle_q <= 1'b0;
            backend_writes_idle_q <= 1'b0;
            backend_all_idle_q <= 1'b0;
            backend_any_lane_error_q <= 1'b0;
            backend_error_lane_q <= 2'd0;
            nonempty_queue_count <= {(TILE_INDEX_WIDTH+1){1'b0}};
            backend_dispatch_remaining <=
                {(TILE_INDEX_WIDTH+1){1'b0}};
            backend_dispatch_done_q <= 1'b1;
            backend_queue_index <= {(TILE_INDEX_WIDTH+1){1'b0}};
            nonempty_queue_write <= 1'b0;
            nonempty_queue_waddr <= {TILE_INDEX_WIDTH{1'b0}};
            nonempty_queue_raddr <= {TILE_INDEX_WIDTH{1'b0}};
            nonempty_queue_tile_index_q <= {TILE_INDEX_WIDTH{1'b0}};
            nonempty_queue_tile_col_q <= {TILE_X_WIDTH{1'b0}};
            nonempty_queue_tile_row_q <= {TILE_Y_WIDTH{1'b0}};
            debug_scheduler_empty_tiles <= 32'd0;
            debug_dispatch_pair01_q <= 32'd0;
            debug_dispatch_pair23_q <= 32'd0;
            debug_skipped_pair01_q <= 32'd0;
            debug_skipped_pair23_q <= 32'd0;
            debug_dispatch_total_q <= 32'd0;
            debug_skipped_total_q <= 32'd0;
            debug_empty_total_q <= 32'd0;
            debug_done_drain_count <= 3'd0;
            debug_tile_dispatch_event_q <= 1'b0;
            debug_tile_dispatch_count_q <= 32'd0;
            bin_commit_new_beat <= 1'b0;
            setup_write_beat <= 4'd0;
            page_write_beat <= 2'd0;
            wc_valid <= 1'b0;
            wc_count <= 3'd0;
            wc_windex <= 3'd0;
            wc_return_state <= ST_IDLE;
            wc_error_code <= 32'd0;
            wc_base_addr <= {ADDR_WIDTH{1'b0}};
            link_patch_page <= TILE_PAGE_NULL;
            link_patch_next <= TILE_PAGE_NULL;
            link_return_state <= ST_IDLE;
            geometry_stream_mode_q <= 1'b0;
            geometry_trace_enable_q <= 1'b0;
            active_triangle_count_q <= 32'd0;
            tile_list_base_addr_q <= {ADDR_WIDTH{1'b0}};
            fb_clear_start <= 1'b0;
            fb_clear_done_seen <= 1'b0;
            fb_clear_error_seen <= 1'b0;
            debug_error_frozen <= 1'b0;
            error_capture_valid <= 1'b0;
            error_capture_code <= 5'd0;
            error_capture_resp <= AXI_RESP_OKAY;
            error_capture_backend <= 1'b0;
            error_capture_backend_axi_resp <= 32'd0;
            error_capture_bvalid_q <= 1'b0;
            error_capture_rvalid_q <= 1'b0;
            error_pending_q <= 1'b0;
            busy <= 1'b0;
            done <= 1'b0;
            error <= 1'b0;
            backend_araddr <= {ADDR_WIDTH{1'b0}};
            m_axi_arvalid <= 1'b0;
            debug_phase_input_fetch_cycles <= 32'd0;
            debug_phase_setup_cycles <= 32'd0;
            debug_phase_bin_cycles <= 32'd0;
            debug_phase_clear_cycles <= 32'd0;
            debug_phase_tile_fetch_cycles <= 32'd0;
            debug_phase_raster_cycles <= 32'd0;
            debug_phase_write_cycles <= 32'd0;
            debug_phase_axi_read_stall_cycles <= 32'd0;
            debug_phase_axi_write_stall_cycles <= 32'd0;
            debug_varying_saturations <= 32'd0;
            debug_error_code <= 32'd0;
            debug_error_state <= 32'd0;
            debug_error_tri_index <= 32'd0;
            debug_error_tile_index <= 32'd0;
            debug_error_iter_tile_index <= 32'd0;
            debug_error_list_pos <= 32'd0;
            debug_error_tile_list_end <= 32'd0;
            debug_error_tile_count <= 32'd0;
            debug_error_tile_offset <= 32'd0;
            debug_error_tile_cursor <= 32'd0;
            debug_error_prefix_sum <= 32'd0;
            debug_error_axi_resp <= 32'd0;
            debug_error_list_word <= 32'd0;
            debug_error_list_read_addr <= 32'd0;
            debug_error_setup_read_addr <= 32'd0;
            debug_error_triangle_count <= 32'd0;
            debug_tile_list_write_count <= 32'd0;
            debug_error_tile_list_write_count <= 32'd0;
            debug_last_tile_list_write_addr <= 32'd0;
            debug_last_tile_list_write_word <= 32'd0;
            debug_small_tile_count <= 32'd0;
            debug_small_tile_entries <= 32'd0;
            debug_ddr_tile_flush_count <= 32'd0;
            debug_ddr_tile_fetch_count <= 32'd0;
            debug_tile_hist_le4 <= 32'd0;
            debug_tile_hist_5_8 <= 32'd0;
            debug_tile_hist_9_16 <= 32'd0;
            debug_tile_hist_17_32 <= 32'd0;
            debug_tile_hist_gt32 <= 32'd0;
            debug_nonempty_tile_count <= 32'd0;
            debug_tile_entry_total <= 32'd0;
            debug_page_write_count <= 32'd0;
            debug_page_alloc_count <= 32'd0;
            debug_page_full_count <= 32'd0;
            debug_page_partial_count <= 32'd0;
            debug_lane0_tiles_dispatched <= 32'd0;
            debug_lane1_tiles_dispatched <= 32'd0;
            debug_lane2_tiles_dispatched <= 32'd0;
            debug_lane3_tiles_dispatched <= 32'd0;
            debug_lane0_tiles_done <= 32'd0;
            debug_lane1_tiles_done <= 32'd0;
            debug_lane2_tiles_done <= 32'd0;
            debug_lane3_tiles_done <= 32'd0;
            debug_lane0_busy_cycles <= 32'd0;
            debug_lane1_busy_cycles <= 32'd0;
            debug_lane2_busy_cycles <= 32'd0;
            debug_lane3_busy_cycles <= 32'd0;
            debug_lane0_wait_tile_fetch_cycles <= 32'd0;
            debug_lane1_wait_tile_fetch_cycles <= 32'd0;
            debug_lane2_wait_tile_fetch_cycles <= 32'd0;
            debug_lane3_wait_tile_fetch_cycles <= 32'd0;
            debug_lane0_wait_writeback_cycles <= 32'd0;
            debug_lane1_wait_writeback_cycles <= 32'd0;
            debug_lane2_wait_writeback_cycles <= 32'd0;
            debug_lane3_wait_writeback_cycles <= 32'd0;
            debug_lane0_raster_cycles <= 32'd0;
            debug_lane1_raster_cycles <= 32'd0;
            debug_lane2_raster_cycles <= 32'd0;
            debug_lane3_raster_cycles <= 32'd0;
            debug_lane0_writer_cycles <= 32'd0;
            debug_lane1_writer_cycles <= 32'd0;
            debug_lane2_writer_cycles <= 32'd0;
            debug_lane3_writer_cycles <= 32'd0;
            debug_lane0_aw_stall_cycles <= 32'd0;
            debug_lane1_aw_stall_cycles <= 32'd0;
            debug_lane2_aw_stall_cycles <= 32'd0;
            debug_lane3_aw_stall_cycles <= 32'd0;
            debug_lane0_w_stall_cycles <= 32'd0;
            debug_lane1_w_stall_cycles <= 32'd0;
            debug_lane2_w_stall_cycles <= 32'd0;
            debug_lane3_w_stall_cycles <= 32'd0;
            debug_rd_arb_lane0_grants <= 32'd0;
            debug_rd_arb_lane1_grants <= 32'd0;
            debug_rd_arb_lane2_grants <= 32'd0;
            debug_rd_arb_lane3_grants <= 32'd0;
            debug_wr_arb_lane0_grants <= 32'd0;
            debug_wr_arb_lane1_grants <= 32'd0;
            debug_wr_arb_lane2_grants <= 32'd0;
            debug_wr_arb_lane3_grants <= 32'd0;
            debug_arb_wait_cycles <= 32'd0;
            debug_scheduler_max_outstanding <= 32'd0;
            debug_tiles_processed <= 32'd0;
            debug_empty_tiles <= 32'd0;
            debug_nonempty_tiles <= 32'd0;
            debug_lane0_skipped_write_tiles <= 32'd0;
            debug_lane1_skipped_write_tiles <= 32'd0;
            debug_lane2_skipped_write_tiles <= 32'd0;
            debug_lane3_skipped_write_tiles <= 32'd0;
            debug_fb_clear_bursts <= 32'd0;
            debug_fb_clear_beats <= 32'd0;
            debug_frontend_vertex_cache_hit_event_q <= 1'b0;
            debug_frontend_vertex_cache_miss_event_q <= 1'b0;
            debug_frontend_vertex_cache_hits <= 32'd0;
            debug_frontend_vertex_cache_misses <= 32'd0;
            debug_tile_prefetch_current_hits <= 32'd0;
            debug_tile_prefetch_next_hits <= 32'd0;
            debug_tile_prefetch_requests <= 32'd0;
            debug_tile_prefetch_completions <= 32'd0;
            debug_tile_prefetch_wait_cycles <= 32'd0;
            tile_prefetch_current_hit_event_bits_q <= 4'd0;
            tile_prefetch_next_hit_event_bits_q <= 4'd0;
            tile_prefetch_request_event_bits_q <= 4'd0;
            tile_prefetch_completion_event_bits_q <= 4'd0;
            tile_prefetch_wait_event_bits_q <= 4'd0;
            debug_texture_context_sum_cycles <= 32'd0;
            debug_texture_context_active_cycles <= 32'd0;
            debug_texture_context_parallel_cycles <= 32'd0;
            debug_texture_context_full_cycles <= 32'd0;
            debug_texture_context_max_inflight <= 32'd0;
            prim_response_resp_q <= AXI_RESP_OKAY;
            descriptor_response_resp_q <= AXI_RESP_OKAY;
            descriptor_response_valid_q <= 1'b0;
            prim_texture_descriptor_invalid_q <= 1'b0;
            prim_texture_descriptor_cache_hit_q <= 1'b0;
            texture_descriptor_lookup_index_q <= 12'd0;
            vertex_cache_replace <= 2'd0;
            vertex_cache_fill_valid <= 1'b0;
            vertex_cache_fill_slot <= 2'd0;
            vertex_cache_fill_index <= 16'd0;
            vertex_cache_fill_extended <= 1'b0;
            setup_visible_reg <= 1'b0;
            setup_texture_reg <= 1'b0;
            setup_pipeline_state_reg <= 23'd0;
            setup_min_x_reg <= 16'hffff;
            setup_min_y_reg <= 16'd0;
            setup_max_x_reg <= 16'd0;
            setup_max_y_reg <= 16'd0;
            setup_geom_done_seen <= 1'b0;
            setup_varying_done_seen <= 1'b0;
            setup_record_valid <= 1'b0;
            bbox_min_tile_x <= {TILE_X_WIDTH{1'b0}};
            bbox_max_tile_x <= {TILE_X_WIDTH{1'b0}};
            bbox_min_tile_y <= {TILE_Y_WIDTH{1'b0}};
            bbox_max_tile_y <= {TILE_Y_WIDTH{1'b0}};
            iter_tile_x <= {TILE_X_WIDTH{1'b0}};
            iter_tile_y <= {TILE_Y_WIDTH{1'b0}};
            iter_tile_index <= {TILE_INDEX_WIDTH{1'b0}};
            if (PRETRANSFORMED_FRONTEND_ENABLED) begin
                for (vertex_cache_i = 0;
                     vertex_cache_i < VERTEX_CACHE_ENTRIES;
                     vertex_cache_i = vertex_cache_i + 1) begin
                    vertex_cache_valid[vertex_cache_i] <= 1'b0;
                end
            end
        end else begin
            // Keep the wide AXI payload off the frontend state-enable cone.
            // Delayed fill metadata selects the packed record on the next
            // cycle, after both halves have crossed this local register cut.
            if (m_axi_ar_hs && !backend_status_valid_q)
                setup_last_read_addr <= frontend_araddr;
            done <= 1'b0;
            debug_tile_dispatch_event_q <= 1'b0;
            debug_wr_grant_event_q <= 1'b0;
            if (debug_wr_grant_event_q) begin
                case (debug_wr_grant_lane_q)
                    2'd0: debug_wr_arb_lane0_grants <=
                        debug_wr_arb_lane0_grants + 32'd1;
                    2'd1: debug_wr_arb_lane1_grants <=
                        debug_wr_arb_lane1_grants + 32'd1;
                    2'd2: debug_wr_arb_lane2_grants <=
                        debug_wr_arb_lane2_grants + 32'd1;
                    default: debug_wr_arb_lane3_grants <=
                        debug_wr_arb_lane3_grants + 32'd1;
                endcase
            end
            if (state != ST_DONE)
                debug_done_drain_count <= 3'd0;
            frame_start_pulse <= 1'b0;
            texture_cache_flush <= 1'b0;
            setup_start <= 1'b0;
            fb_clear_start <= 1'b0;
            backend_lane0_start <= 1'b0;
            backend_lane1_start <= 1'b0;
            backend_lane2_start <= 1'b0;
            backend_lane3_start <= 1'b0;
            nonempty_queue_write <= 1'b0;
            tile_prefetch_current_hit_event_bits_q <= {
                lane3_tile_prefetch_current_hit,
                lane2_tile_prefetch_current_hit,
                lane1_tile_prefetch_current_hit,
                lane0_tile_prefetch_current_hit
            };
            tile_prefetch_next_hit_event_bits_q <= {
                lane3_tile_prefetch_next_hit,
                lane2_tile_prefetch_next_hit,
                lane1_tile_prefetch_next_hit,
                lane0_tile_prefetch_next_hit
            };
            tile_prefetch_request_event_bits_q <= {
                lane3_tile_prefetch_request,
                lane2_tile_prefetch_request,
                lane1_tile_prefetch_request,
                lane0_tile_prefetch_request
            };
            tile_prefetch_completion_event_bits_q <= {
                lane3_tile_prefetch_completion,
                lane2_tile_prefetch_completion,
                lane1_tile_prefetch_completion,
                lane0_tile_prefetch_completion
            };
            tile_prefetch_wait_event_bits_q <= {
                lane3_tile_prefetch_wait,
                lane2_tile_prefetch_wait,
                lane1_tile_prefetch_wait,
                lane0_tile_prefetch_wait
            };
            if (debug_frontend_vertex_cache_hit_event_q) begin
                debug_frontend_vertex_cache_hits <=
                    debug_frontend_vertex_cache_hits + 32'd1;
            end
            if (debug_frontend_vertex_cache_miss_event_q) begin
                debug_frontend_vertex_cache_misses <=
                    debug_frontend_vertex_cache_misses + 32'd1;
            end
            debug_frontend_vertex_cache_hit_event_q <= 1'b0;
            debug_frontend_vertex_cache_miss_event_q <= 1'b0;
            if (debug_tile_dispatch_event_q) begin
                if (debug_tile_dispatch_count_q <= 32'd14) begin
                    debug_small_tile_count <=
                        debug_small_tile_count + 32'd1;
                    debug_small_tile_entries <=
                        debug_small_tile_entries +
                        debug_tile_dispatch_count_q;
                end
                debug_nonempty_tile_count <=
                    debug_nonempty_tile_count + 32'd1;
                debug_tile_entry_total <=
                    debug_tile_entry_total +
                    debug_tile_dispatch_count_q;
                if (debug_tile_dispatch_count_q <= 32'd4) begin
                    debug_tile_hist_le4 <=
                        debug_tile_hist_le4 + 32'd1;
                end else if (debug_tile_dispatch_count_q <= 32'd8) begin
                    debug_tile_hist_5_8 <=
                        debug_tile_hist_5_8 + 32'd1;
                end else if (debug_tile_dispatch_count_q <= 32'd16) begin
                    debug_tile_hist_9_16 <=
                        debug_tile_hist_9_16 + 32'd1;
                end else if (debug_tile_dispatch_count_q <= 32'd32) begin
                    debug_tile_hist_17_32 <=
                        debug_tile_hist_17_32 + 32'd1;
                end else begin
                    debug_tile_hist_gt32 <=
                        debug_tile_hist_gt32 + 32'd1;
                end
            end
            error <= error_pending_q || error_capture_valid;
            if (error_capture_valid)
                error_pending_q <= 1'b1;
            error_capture_valid <= 1'b0;
            error_capture_code <= 5'd0;
            error_capture_resp <= AXI_RESP_OKAY;
            error_capture_backend <= 1'b0;
            error_capture_backend_axi_resp <= 32'd0;
            error_capture_bvalid_q <= m_axi_bvalid;
            error_capture_rvalid_q <= m_axi_rvalid;
            // Register backend AXI ownership together with the broad
            // ready/busy/error snapshot. Requests are first issued on the
            // following edge, while exit waits for backend_quiescent, so this
            // boundary removes state decode from beat-level handshakes
            // without dropping the first or final response.
            backend_status_valid_q <= backend_phase_active;
            backend_lanes_idle_q <= backend_lanes_idle;
            backend_requests_idle_q <= backend_requests_idle;
            backend_reads_idle_q <= backend_reads_idle;
            backend_writes_idle_q <= backend_writes_idle;
            backend_all_idle_q <= backend_phase_active &&
                backend_lanes_idle_q && backend_requests_idle_q &&
                backend_reads_idle_q && backend_writes_idle_q;
            backend_any_lane_error_q <=
                backend_phase_active && backend_any_lane_error;
            if (backend_phase_active && backend_any_lane_error)
                backend_error_lane_q <= backend_error_lane;
            if (setup_done) begin
                setup_geom_done_seen <= 1'b1;
            end
            if (setup_varying_done)
                setup_varying_done_seen <= 1'b1;
            if (PRETRANSFORMED_FRONTEND_ENABLED &&
                vertex_cache_fill_valid) begin
                case (vertex_cache_fill_slot)
                    2'd0: begin
                        vertex_cache_valid[0] <= 1'b1;
                        vertex_cache_tag[0] <= vertex_cache_fill_index;
                        vertex_cache_data[0] <= vertex_cache_fill_extended ?
                            {vertex_cache_fill_rdata_q,
                             vertex_cache_fill_low_q} :
                            {128'd0, vertex_cache_fill_rdata_q};
                    end
                    2'd1: begin
                        vertex_cache_valid[1] <= 1'b1;
                        vertex_cache_tag[1] <= vertex_cache_fill_index;
                        vertex_cache_data[1] <= vertex_cache_fill_extended ?
                            {vertex_cache_fill_rdata_q,
                             vertex_cache_fill_low_q} :
                            {128'd0, vertex_cache_fill_rdata_q};
                    end
                    2'd2: begin
                        vertex_cache_valid[2] <= 1'b1;
                        vertex_cache_tag[2] <= vertex_cache_fill_index;
                        vertex_cache_data[2] <= vertex_cache_fill_extended ?
                            {vertex_cache_fill_rdata_q,
                             vertex_cache_fill_low_q} :
                            {128'd0, vertex_cache_fill_rdata_q};
                    end
                    default: begin
                        vertex_cache_valid[3] <= 1'b1;
                        vertex_cache_tag[3] <= vertex_cache_fill_index;
                        vertex_cache_data[3] <= vertex_cache_fill_extended ?
                            {vertex_cache_fill_rdata_q,
                             vertex_cache_fill_low_q} :
                            {128'd0, vertex_cache_fill_rdata_q};
                    end
                endcase
            end
            vertex_cache_fill_valid <= 1'b0;
            // Error producers register a compact event first. While that
            // event crosses this one-cycle boundary, retain the context
            // sampled on the producer cycle instead of replacing it with
            // the following ST_DONE state.
            if (!debug_error_frozen && !error_capture_valid) begin
                debug_error_state <= {25'd0, state};
                debug_error_tri_index <= tri_index;
                debug_error_tile_index <=
                    {{(32-TILE_INDEX_WIDTH){1'b0}}, tile_index};
                debug_error_iter_tile_index <=
                    {{(32-TILE_INDEX_WIDTH){1'b0}}, iter_tile_index};
                debug_error_list_pos <= 32'd0;
                debug_error_tile_list_end <= 32'd0;
                debug_error_tile_count <= tile_count_read;
                debug_error_tile_offset <= tile_offset_read;
                debug_error_tile_cursor <= tile_cursor_read;
                // The paged tile FIFO does not use the legacy contiguous-list
                // prefix sum. Keep the diagnostic ABI stable and report zero.
                debug_error_prefix_sum <= 32'd0;
                debug_error_list_word <= 32'd0;
                debug_error_list_read_addr <= 32'd0;
                debug_error_setup_read_addr <= setup_last_read_addr[31:0];
                debug_error_triangle_count <= active_triangle_count_q;
                debug_error_tile_list_write_count <=
                    debug_tile_list_write_count;
            end
            if (error_capture_valid) begin
                debug_error_frozen <= 1'b1;
                debug_error_code <= {27'd0, error_capture_code};
                debug_error_axi_resp <= error_capture_backend ?
                    error_capture_backend_axi_resp : {
                        28'd0,
                        error_capture_bvalid_q,
                        error_capture_rvalid_q,
                        error_capture_resp
                    };
            end

            if (fb_clear_done) begin
                fb_clear_done_seen <= 1'b1;
            end
            if (fb_clear_error) begin
                fb_clear_error_seen <= 1'b1;
            end
            debug_fb_clear_bursts <= fb_clear_debug_bursts;
            debug_fb_clear_beats <= fb_clear_debug_beats;
            if (lane0_skipped_write) begin
                debug_lane0_skipped_write_tiles <=
                    debug_lane0_skipped_write_tiles + 32'd1;
            end
            if (lane1_skipped_write) begin
                debug_lane1_skipped_write_tiles <=
                    debug_lane1_skipped_write_tiles + 32'd1;
            end
            if (lane2_skipped_write) begin
                debug_lane2_skipped_write_tiles <=
                    debug_lane2_skipped_write_tiles + 32'd1;
            end
            if (lane3_skipped_write) begin
                debug_lane3_skipped_write_tiles <=
                    debug_lane3_skipped_write_tiles + 32'd1;
            end
            if (lane0_done) begin
                debug_lane0_tiles_done <= debug_lane0_tiles_done + 32'd1;
            end
            if (lane1_done) begin
                debug_lane1_tiles_done <= debug_lane1_tiles_done + 32'd1;
            end
            if (lane2_done) begin
                debug_lane2_tiles_done <= debug_lane2_tiles_done + 32'd1;
            end
            if (lane3_done) begin
                debug_lane3_tiles_done <= debug_lane3_tiles_done + 32'd1;
            end
            // Debug stays fully enabled in the Fury build, but its aggregate
            // counters use a registered adder tree. The former nine-input
            // expressions became long cross-lane routes at 400 MHz.
            debug_dispatch_pair01_q <=
                debug_lane0_tiles_dispatched +
                debug_lane1_tiles_dispatched;
            debug_dispatch_pair23_q <=
                debug_lane2_tiles_dispatched +
                debug_lane3_tiles_dispatched;
            debug_skipped_pair01_q <=
                debug_lane0_skipped_write_tiles +
                debug_lane1_skipped_write_tiles;
            debug_skipped_pair23_q <=
                debug_lane2_skipped_write_tiles +
                debug_lane3_skipped_write_tiles;
            debug_dispatch_total_q <=
                debug_dispatch_pair01_q + debug_dispatch_pair23_q;
            debug_skipped_total_q <=
                debug_skipped_pair01_q + debug_skipped_pair23_q;
            debug_empty_total_q <=
                debug_skipped_total_q + debug_scheduler_empty_tiles;
            debug_nonempty_tiles <= debug_dispatch_total_q;
            debug_empty_tiles <= debug_empty_total_q;
            debug_tiles_processed <=
                debug_dispatch_total_q + debug_empty_total_q;
            if (tile_prefetch_current_hit_events_q != 3'd0) begin
                debug_tile_prefetch_current_hits <=
                    debug_tile_prefetch_current_hits +
                    tile_prefetch_current_hit_events_q;
            end
            if (tile_prefetch_next_hit_events_q != 3'd0) begin
                debug_tile_prefetch_next_hits <=
                    debug_tile_prefetch_next_hits +
                    tile_prefetch_next_hit_events_q;
            end
            if (tile_prefetch_request_events_q != 3'd0) begin
                debug_tile_prefetch_requests <=
                    debug_tile_prefetch_requests +
                    tile_prefetch_request_events_q;
            end
            if (tile_prefetch_completion_events_q != 3'd0) begin
                debug_tile_prefetch_completions <=
                    debug_tile_prefetch_completions +
                    tile_prefetch_completion_events_q;
            end
            if (tile_prefetch_wait_events_q != 3'd0) begin
                debug_tile_prefetch_wait_cycles <=
                    debug_tile_prefetch_wait_cycles +
                    tile_prefetch_wait_events_q;
            end

            if (debug_sample_busy_q) begin
                if (setup_varying_saturation_event_q) begin
                    debug_varying_saturations <=
                        debug_varying_saturations + 32'd1;
                end
                if (phase_input_fetch_active_q) begin
                    debug_phase_input_fetch_cycles <=
                        debug_phase_input_fetch_cycles + 32'd1;
                end
                if (phase_setup_active_q) begin
                    debug_phase_setup_cycles <=
                        debug_phase_setup_cycles + 32'd1;
                end
                if (phase_bin_active_q) begin
                    debug_phase_bin_cycles <=
                        debug_phase_bin_cycles + 32'd1;
                end
                if (phase_clear_active_q) begin
                    debug_phase_clear_cycles <=
                        debug_phase_clear_cycles + 32'd1;
                end
                if (phase_tile_fetch_active_q) begin
                    debug_phase_tile_fetch_cycles <=
                        debug_phase_tile_fetch_cycles + 32'd1;
                end
                if (phase_raster_active_q) begin
                    debug_phase_raster_cycles <=
                        debug_phase_raster_cycles + 32'd1;
                end
                if (phase_write_active_q) begin
                    debug_phase_write_cycles <=
                        debug_phase_write_cycles + 32'd1;
                end
                if (phase_axi_read_stall_q) begin
                    debug_phase_axi_read_stall_cycles <=
                        debug_phase_axi_read_stall_cycles + 32'd1;
                end
                if (phase_axi_write_stall_q) begin
                    debug_phase_axi_write_stall_cycles <=
                        debug_phase_axi_write_stall_cycles + 32'd1;
                end
                if (lane_busy_q[0]) begin
                    debug_lane0_busy_cycles <=
                        debug_lane0_busy_cycles + 32'd1;
                end
                if (lane_busy_q[1]) begin
                    debug_lane1_busy_cycles <=
                        debug_lane1_busy_cycles + 32'd1;
                end
                if (lane_busy_q[2]) begin
                    debug_lane2_busy_cycles <=
                        debug_lane2_busy_cycles + 32'd1;
                end
                if (lane_busy_q[3]) begin
                    debug_lane3_busy_cycles <=
                        debug_lane3_busy_cycles + 32'd1;
                end
                if (lane_tile_fetch_active_q[0]) begin
                    debug_lane0_wait_tile_fetch_cycles <=
                        debug_lane0_wait_tile_fetch_cycles + 32'd1;
                end
                if (lane_tile_fetch_active_q[1]) begin
                    debug_lane1_wait_tile_fetch_cycles <=
                        debug_lane1_wait_tile_fetch_cycles + 32'd1;
                end
                if (lane_tile_fetch_active_q[2]) begin
                    debug_lane2_wait_tile_fetch_cycles <=
                        debug_lane2_wait_tile_fetch_cycles + 32'd1;
                end
                if (lane_tile_fetch_active_q[3]) begin
                    debug_lane3_wait_tile_fetch_cycles <=
                        debug_lane3_wait_tile_fetch_cycles + 32'd1;
                end
                if (lane_wait_writeback_q[0]) begin
                    debug_lane0_wait_writeback_cycles <=
                        debug_lane0_wait_writeback_cycles + 32'd1;
                end
                if (lane_wait_writeback_q[1]) begin
                    debug_lane1_wait_writeback_cycles <=
                        debug_lane1_wait_writeback_cycles + 32'd1;
                end
                if (lane_wait_writeback_q[2]) begin
                    debug_lane2_wait_writeback_cycles <=
                        debug_lane2_wait_writeback_cycles + 32'd1;
                end
                if (lane_wait_writeback_q[3]) begin
                    debug_lane3_wait_writeback_cycles <=
                        debug_lane3_wait_writeback_cycles + 32'd1;
                end
                if (|lane_wait_writeback_q) begin
                    debug_arb_wait_cycles <=
                        debug_arb_wait_cycles + 32'd1;
                end
                if (lane_raster_active_q[0]) begin
                    debug_lane0_raster_cycles <=
                        debug_lane0_raster_cycles + 32'd1;
                end
                if (lane_raster_active_q[1]) begin
                    debug_lane1_raster_cycles <=
                        debug_lane1_raster_cycles + 32'd1;
                end
                if (lane_raster_active_q[2]) begin
                    debug_lane2_raster_cycles <=
                        debug_lane2_raster_cycles + 32'd1;
                end
                if (lane_raster_active_q[3]) begin
                    debug_lane3_raster_cycles <=
                        debug_lane3_raster_cycles + 32'd1;
                end
                if (lane_write_active_q[0]) begin
                    debug_lane0_writer_cycles <=
                        debug_lane0_writer_cycles + 32'd1;
                end
                if (lane_write_active_q[1]) begin
                    debug_lane1_writer_cycles <=
                        debug_lane1_writer_cycles + 32'd1;
                end
                if (lane_write_active_q[2]) begin
                    debug_lane2_writer_cycles <=
                        debug_lane2_writer_cycles + 32'd1;
                end
                if (lane_write_active_q[3]) begin
                    debug_lane3_writer_cycles <=
                        debug_lane3_writer_cycles + 32'd1;
                end
                if (lane_aw_stall_q[0]) begin
                    debug_lane0_aw_stall_cycles <=
                        debug_lane0_aw_stall_cycles + 32'd1;
                end
                if (lane_aw_stall_q[1]) begin
                    debug_lane1_aw_stall_cycles <=
                        debug_lane1_aw_stall_cycles + 32'd1;
                end
                if (lane_aw_stall_q[2]) begin
                    debug_lane2_aw_stall_cycles <=
                        debug_lane2_aw_stall_cycles + 32'd1;
                end
                if (lane_aw_stall_q[3]) begin
                    debug_lane3_aw_stall_cycles <=
                        debug_lane3_aw_stall_cycles + 32'd1;
                end
                if (lane_w_stall_q[0]) begin
                    debug_lane0_w_stall_cycles <=
                        debug_lane0_w_stall_cycles + 32'd1;
                end
                if (lane_w_stall_q[1]) begin
                    debug_lane1_w_stall_cycles <=
                        debug_lane1_w_stall_cycles + 32'd1;
                end
                if (lane_w_stall_q[2]) begin
                    debug_lane2_w_stall_cycles <=
                        debug_lane2_w_stall_cycles + 32'd1;
                end
                if (lane_w_stall_q[3]) begin
                    debug_lane3_w_stall_cycles <=
                        debug_lane3_w_stall_cycles + 32'd1;
                end
                if ({29'd0, backend_active_lane_count} >
                    debug_scheduler_max_outstanding) begin
                    debug_scheduler_max_outstanding <=
                        {29'd0, backend_active_lane_count};
                end
                debug_texture_context_sum_cycles <=
                    debug_texture_context_sum_cycles +
                    {27'd0, texture_context_inflight_sum_q};
                debug_texture_context_active_cycles <=
                    debug_texture_context_active_cycles +
                    {29'd0, texture_context_active_lanes_q};
                debug_texture_context_parallel_cycles <=
                    debug_texture_context_parallel_cycles +
                    {29'd0, texture_context_parallel_lanes_q};
                debug_texture_context_full_cycles <=
                    debug_texture_context_full_cycles +
                    {29'd0, texture_context_full_lanes_q};
                if ({29'd0, texture_context_max_lane_q} >
                    debug_texture_context_max_inflight) begin
                    debug_texture_context_max_inflight <=
                        {29'd0, texture_context_max_lane_q};
                end
            end

            // Service lane write ownership from a registered backend-phase
            // flag instead of from each backend FSM case.  This keeps the
            // broad state decoder off the write-grant clock-enable path.
            service_backend_write_arbiter();

            case (state)
                ST_IDLE: begin
                    busy <= 1'b0;
                    m_axi_arvalid <= 1'b0;
                    bin_commit_new_beat <= 1'b0;
                    if (start) begin
                        busy <= 1'b1;
                        error <= 1'b0;
                        frame_start_pulse <= 1'b1;
                        texture_cache_flush <= texture_enable &&
                            (!texture_cache_generation_valid ||
                             texture_cache_generation_q !=
                                texture_generation);
                        if (texture_enable) begin
                            texture_cache_generation_valid <= 1'b1;
                            texture_cache_generation_q <= texture_generation;
                        end
                        frame_texture_enable_q <= texture_enable;
                        texture_config_valid_q <= texture_config_valid;
                        texture_descriptor_count_q <=
                            texture_descriptor_count[12:0];
                        geometry_stream_mode_q <= geometry_stream_enable;
                        geometry_trace_enable_q <=
                            CORRUPTION_DIAGNOSTICS != 0 &&
                            geometry_trace_enable && geometry_stream_enable;
                        active_triangle_count_q <=
                            (FURY_GEOMETRY_ONLY != 0 ||
                             geometry_stream_enable) ? 32'd0 : triangle_count;
                        tri_index <= 32'd0;
                        meta_index <= {TILE_INDEX_WIDTH{1'b0}};
                        meta_tile_x <= {TILE_X_WIDTH{1'b0}};
                        meta_tile_y <= {TILE_Y_WIDTH{1'b0}};
                        tile_index <= {TILE_INDEX_WIDTH{1'b0}};
                        tile_col <= {TILE_X_WIDTH{1'b0}};
                        tile_row <= {TILE_Y_WIDTH{1'b0}};
                        // Walk the complete physical metadata address space.
                        // Binning is already clipped to the active framebuffer;
                        // using a packed runtime pitch here would disagree with
                        // tile_index_for() and reinterpret row addresses.
                        active_tile_columns <= TILE_COLUMNS;
                        active_tile_last <= TILE_LAST;
                        list_alloc_index <= 32'd0;
                        setup_last_read_addr <= {ADDR_WIDTH{1'b0}};
                        page_alloc_index <= 32'd0;
                        page_write_base_addr <= {ADDR_WIDTH{1'b0}};
                        tile_count_read <= 32'd0;
                        tile_offset_read <= TILE_PAGE_NULL;
                        tile_tail_read <= TILE_PAGE_NULL;
                        tile_cursor_read <= 32'd0;
                        committed_page_head_q <= TILE_PAGE_NULL;
                        committed_page_tail_q <= TILE_PAGE_NULL;
                        committed_page_patch_valid_q <= 1'b0;
                        committed_page_patch_page_q <= TILE_PAGE_NULL;
                        committed_page_patch_next_q <= TILE_PAGE_NULL;
                        flush_partial_nonempty_q <= 1'b0;
                        flush_partial_write_page_q <= 1'b0;
                        flush_partial_queue_waddr_q <=
                            {TILE_INDEX_WIDTH{1'b0}};
                        flush_partial_queue_count_next_q <=
                            {(TILE_INDEX_WIDTH+1){1'b0}};
                        flush_partial_page_alloc_index_q <= 32'd0;
                        flush_partial_page_base_addr_q <=
                            {ADDR_WIDTH{1'b0}};
                        page_write_beat <= 2'd0;
                        wc_valid <= 1'b0;
                        wc_count <= 3'd0;
                        wc_windex <= 3'd0;
                        wc_return_state <= ST_IDLE;
                        wc_error_code <= 32'd0;
                        wc_base_addr <= {ADDR_WIDTH{1'b0}};
                        link_patch_page <= TILE_PAGE_NULL;
                        link_patch_next <= TILE_PAGE_NULL;
                        link_return_state <= ST_IDLE;
                        tile_list_base_addr_q <=
                            (FURY_GEOMETRY_ONLY != 0 ||
                             geometry_stream_enable) ?
                                STREAM_TILE_LIST_BASE_ADDR :
                                next_tile_list_base_addr;
                        debug_error_frozen <= 1'b0;
                        error_capture_valid <= 1'b0;
                        error_capture_code <= 5'd0;
                        error_capture_resp <= AXI_RESP_OKAY;
                        error_capture_backend <= 1'b0;
                        error_capture_backend_axi_resp <= 32'd0;
                        error_pending_q <= 1'b0;
                        descriptor_response_resp_q <= AXI_RESP_OKAY;
                        descriptor_response_valid_q <= 1'b0;
                        prim_texture_descriptor_invalid_q <= 1'b0;
                        setup_record_valid <= 1'b0;
                        debug_frontend_vertex_cache_hit_event_q <= 1'b0;
                        debug_frontend_vertex_cache_miss_event_q <= 1'b0;
                        backend_lane0_reserved <= 1'b0;
                        backend_lane1_reserved <= 1'b0;
                        backend_lane2_reserved <= 1'b0;
                        backend_lane3_reserved <= 1'b0;
                        backend_start_tile_index <=
                            {TILE_INDEX_WIDTH{1'b0}};
                        backend_start_tile_col <=
                            {TILE_X_WIDTH{1'b0}};
                        backend_start_tile_row <=
                            {TILE_Y_WIDTH{1'b0}};
                        backend_sched_lane <= 2'd0;
                        backend_list_read_active <= 4'b0000;
                        backend_list_read_beat0 <= 2'd0;
                        backend_list_read_beat1 <= 2'd0;
                        backend_list_read_beat2 <= 2'd0;
                        backend_list_read_beat3 <= 2'd0;
                        backend_ar_lane <= 4'd0;
                        backend_arlen <= 8'd0;
                        backend_read_rr <= 2'd0;
                        backend_data_read_rr <= 1'b0;
                        backend_list_request_valid <= 1'b0;
                        backend_list_request_addr <= {ADDR_WIDTH{1'b0}};
                        backend_list_request_len <= 8'd0;
                        backend_list_request_lane <= 2'd0;
                        backend_l2_request_valid <= 1'b0;
                        backend_write_grant_valid <= 1'b0;
                        backend_write_grant_lane <= 2'd0;
                        backend_write_rr <= 2'd0;
                        backend_error_pending <= 1'b0;
                        nonempty_queue_count <=
                            {(TILE_INDEX_WIDTH+1){1'b0}};
                        backend_dispatch_remaining <=
                            {(TILE_INDEX_WIDTH+1){1'b0}};
                        backend_dispatch_done_q <= 1'b1;
                        backend_queue_index <=
                            {(TILE_INDEX_WIDTH+1){1'b0}};
                        nonempty_queue_write <= 1'b0;
                        nonempty_queue_waddr <= {TILE_INDEX_WIDTH{1'b0}};
                        nonempty_queue_raddr <= {TILE_INDEX_WIDTH{1'b0}};
                        debug_phase_input_fetch_cycles <= 32'd0;
                        debug_phase_setup_cycles <= 32'd0;
                        debug_phase_bin_cycles <= 32'd0;
                        debug_phase_clear_cycles <= 32'd0;
                        debug_phase_tile_fetch_cycles <= 32'd0;
                        debug_phase_raster_cycles <= 32'd0;
                        debug_phase_write_cycles <= 32'd0;
                        debug_phase_axi_read_stall_cycles <= 32'd0;
                        debug_phase_axi_write_stall_cycles <= 32'd0;
                        debug_varying_saturations <= 32'd0;
                        debug_error_code <= 32'd0;
                        debug_error_state <= 32'd0;
                        debug_error_tri_index <= 32'd0;
                        debug_error_tile_index <= 32'd0;
                        debug_error_iter_tile_index <= 32'd0;
                        debug_error_list_pos <= 32'd0;
                        debug_error_tile_list_end <= 32'd0;
                        debug_error_tile_count <= 32'd0;
                        debug_error_tile_offset <= 32'd0;
                        debug_error_tile_cursor <= 32'd0;
                        debug_error_prefix_sum <= 32'd0;
                        debug_error_axi_resp <= 32'd0;
                        debug_error_list_word <= 32'd0;
                        debug_error_list_read_addr <= 32'd0;
                        debug_error_setup_read_addr <= 32'd0;
                        debug_error_triangle_count <= 32'd0;
                        debug_tile_list_write_count <= 32'd0;
                        debug_error_tile_list_write_count <= 32'd0;
                        debug_last_tile_list_write_addr <= 32'd0;
                        debug_last_tile_list_write_word <= 32'd0;
                        debug_small_tile_count <= 32'd0;
                        debug_small_tile_entries <= 32'd0;
                        debug_ddr_tile_flush_count <= 32'd0;
                        debug_ddr_tile_fetch_count <= 32'd0;
                        debug_tile_hist_le4 <= 32'd0;
                        debug_tile_hist_5_8 <= 32'd0;
                        debug_tile_hist_9_16 <= 32'd0;
                        debug_tile_hist_17_32 <= 32'd0;
                        debug_tile_hist_gt32 <= 32'd0;
                        debug_nonempty_tile_count <= 32'd0;
                        debug_tile_entry_total <= 32'd0;
                        debug_tile_dispatch_event_q <= 1'b0;
                        debug_tile_dispatch_count_q <= 32'd0;
                        debug_page_write_count <= 32'd0;
                        debug_page_alloc_count <= 32'd0;
                        debug_page_full_count <= 32'd0;
                        debug_page_partial_count <= 32'd0;
                        debug_scheduler_max_outstanding <= 32'd0;
                        debug_fb_clear_bursts <= 32'd0;
                        debug_fb_clear_beats <= 32'd0;
                        debug_frontend_vertex_cache_hits <= 32'd0;
                        debug_frontend_vertex_cache_misses <= 32'd0;
                        debug_tile_prefetch_current_hits <= 32'd0;
                        debug_tile_prefetch_next_hits <= 32'd0;
                        debug_tile_prefetch_requests <= 32'd0;
                        debug_tile_prefetch_completions <= 32'd0;
                        debug_tile_prefetch_wait_cycles <= 32'd0;
                        tile_prefetch_current_hit_event_bits_q <= 4'd0;
                        tile_prefetch_next_hit_event_bits_q <= 4'd0;
                        tile_prefetch_request_event_bits_q <= 4'd0;
                        tile_prefetch_completion_event_bits_q <= 4'd0;
                        tile_prefetch_wait_event_bits_q <= 4'd0;
                        debug_texture_context_sum_cycles <= 32'd0;
                        debug_texture_context_active_cycles <= 32'd0;
                        debug_texture_context_parallel_cycles <= 32'd0;
                        debug_texture_context_full_cycles <= 32'd0;
                        debug_texture_context_max_inflight <= 32'd0;
                        vertex_cache_replace <= 2'd0;
                        vertex_cache_fill_valid <= 1'b0;
                        if (PRETRANSFORMED_FRONTEND_ENABLED) begin
                            for (vertex_cache_i = 0;
                                 vertex_cache_i < VERTEX_CACHE_ENTRIES;
                                 vertex_cache_i = vertex_cache_i + 1) begin
                                vertex_cache_valid[vertex_cache_i] <= 1'b0;
                            end
                        end
                        fb_clear_done_seen <= 1'b0;
                        fb_clear_error_seen <= 1'b0;
                        state <= ST_CONFIG_VALIDATE;
                    end
                end

                ST_CONFIG_VALIDATE: begin
                        if (FURY_GEOMETRY_ONLY != 0 &&
                            !geometry_stream_mode_q) begin
                            latch_error(ERR_GEOMETRY_STREAM,
                                        AXI_RESP_OKAY);
                            state <= ST_DONE;
                        end else if (frame_texture_enable_q &&
                            !texture_config_valid_q) begin
                            latch_error(ERR_TEXTURE_R, AXI_RESP_OKAY);
                            state <= ST_DONE;
                        end else begin
                            fb_clear_start <= 1'b1;
                            state <= ST_CLEAR_META;
                        end
                end

                ST_CLEAR_META: begin
                    if (meta_index == active_tile_last) begin
                        tri_index <= 32'd0;
                        if (fb_clear_error_seen) begin
                            if (fb_clear_done_seen) begin
                                latch_error(ERR_FRAMEBUFFER_CLEAR,
                                            fb_clear_debug_last_bresp);
                                state <= ST_DONE;
                            end else begin
                                state <= ST_FB_CLEAR_WAIT;
                            end
                        end else if (fb_clear_done_seen) begin
                            state <= use_geometry_stream ?
                                ST_STREAM_HEADER : ST_PASS1_PRIM_AR;
                        end else begin
                            state <= ST_FB_CLEAR_WAIT;
                        end
                    end else begin
                        meta_index <= meta_index +
                            {{(TILE_INDEX_WIDTH-1){1'b0}}, 1'b1};
                    end
                end

                ST_FB_CLEAR_WAIT: begin
                    if (fb_clear_error_seen) begin
                        if (fb_clear_done_seen) begin
                            latch_error(ERR_FRAMEBUFFER_CLEAR,
                                        fb_clear_debug_last_bresp);
                            state <= ST_DONE;
                        end
                    end else if (fb_clear_done_seen) begin
                        tri_index <= 32'd0;
                        state <= use_geometry_stream ?
                            ST_STREAM_HEADER : ST_PASS1_PRIM_AR;
                    end
                end

                ST_PASS1_PRIM_AR: begin
                    // Fury accepts only the direct geometry stream.  Give its
                    // unreachable legacy state a constant recovery edge so
                    // the 32-bit primitive-count comparator is absent from
                    // the 400 MHz Fury netlist.
                    if (!PRETRANSFORMED_FRONTEND_ENABLED) begin
                        m_axi_arvalid <= 1'b0;
                        state <= ST_DONE;
                    end else if (tri_index >= triangle_count) begin
                        state <= ST_BIN_FINALIZE;
                    end else if (!m_axi_arvalid &&
                                 frontend_araddr_ready_q[0]) begin
                        m_axi_arvalid <= 1'b1;
                    end else if (m_axi_ar_hs) begin
                        m_axi_arvalid <= 1'b0;
                        state <= ST_PASS1_PRIM_R;
                    end
                end

                ST_PASS1_PRIM_R: begin
                    if (frontend_m_axi_r_hs) begin
                        prim_response_resp_q <= frontend_m_axi_rresp;
                        prim_texture_descriptor_invalid_q <=
                            frontend_m_axi_rdata[96] &&
                            (!texture_config_valid_q ||
                             {1'b0, frontend_m_axi_rdata[111:100]} >=
                                 texture_descriptor_count_q);
                        texture_descriptor_lookup_index_q <=
                            frontend_m_axi_rdata[111:100];
                        state <= ST_PASS1_PRIM_DECODE;
                    end
                end

                ST_PASS1_PRIM_DECODE: begin
                        if (prim_response_resp_q != AXI_RESP_OKAY) begin
                            latch_error(ERR_PASS1_PRIM_R,
                                        prim_response_resp_q);
                            state <= ST_DONE;
                        end else begin
                            if (prim_texture_descriptor_invalid_q) begin
                                latch_error(ERR_TEXTURE_DESCRIPTOR,
                                            AXI_RESP_OKAY);
                                state <= ST_DONE;
                            end else if (prim_response_data_q[96]) begin
                                prim_texture_descriptor_cache_hit_q <=
                                    incoming_texture_descriptor_hit;
                                state <= ST_PASS1_DESC_CACHE_CHECK;
                            end else begin
                                state <= ST_PASS1_VERTEX_CACHE_WAIT;
                            end
                        end
                end

                ST_PASS1_DESC_CACHE_CHECK: begin
                    if (prim_texture_descriptor_cache_hit_q) begin
                        state <= ST_PASS1_VERTEX_CACHE_WAIT;
                    end else begin
                        state <= ST_PASS1_DESC_AR;
                    end
                end

                ST_PASS1_DESC_AR: begin
                    if (!m_axi_arvalid && !m_axi_rready_q &&
                        frontend_araddr_ready_q[1]) begin
                        m_axi_arvalid <= 1'b1;
                    end else if (m_axi_ar_hs) begin
                        m_axi_arvalid <= 1'b0;
                        state <= ST_PASS1_DESC_R;
                    end
                end

                ST_PASS1_DESC_R: begin
                    if (frontend_m_axi_r_hs) begin
                        descriptor_response_resp_q <= frontend_m_axi_rresp;
                        state <= ST_PASS1_DESC_VALIDATE;
                    end
                end

                ST_PASS1_DESC_VALIDATE: begin
                    descriptor_response_valid_q <=
                        descriptor_response_resp_q == AXI_RESP_OKAY &&
                        texture_descriptor_valid(descriptor_response_data_q);
                    state <= ST_PASS1_DESC_COMMIT;
                end

                ST_PASS1_DESC_COMMIT: begin
                    if (!descriptor_response_valid_q) begin
                        latch_error(ERR_TEXTURE_DESCRIPTOR,
                                    descriptor_response_resp_q);
                        state <= ST_DONE;
                    end else begin
                        state <= ST_PASS1_VERTEX_CACHE_WAIT;
                    end
                end

                ST_STREAM_HEADER, ST_STREAM_V0, ST_STREAM_V1, ST_STREAM_V2: begin
                    if (stream_event_valid_q)
                        state <= ST_STREAM_COMMIT;
                end

                ST_STREAM_COMMIT: begin
                    if (stream_event_error_q) begin
                        latch_error(ERR_GEOMETRY_STREAM, AXI_RESP_OKAY);
                        state <= ST_DONE;
                    end else if (stream_event_done_q) begin
                        active_triangle_count_q <= tri_index;
                        state <= ST_BIN_FINALIZE;
                    end else begin
                        case (stream_event_kind_q)
                            2'd0: begin
                                texture_descriptor_lookup_index_q <=
                                    stream_descriptor_index_q;
                                prim_texture_descriptor_invalid_q <=
                                    stream_descriptor_invalid_q;
                                state <= ST_STREAM_HEADER_DECODE;
                            end
                            2'd1: state <= ST_STREAM_V1;
                            2'd2: state <= ST_STREAM_V2;
                            2'd3: state <= geometry_trace_enable_q ?
                                ST_GEOMETRY_TRACE_START : ST_SETUP_START;
                        endcase
                    end
                end

                ST_STREAM_HEADER_DECODE: begin
                    if (prim_texture_descriptor_invalid_q) begin
                        latch_error(ERR_TEXTURE_DESCRIPTOR, AXI_RESP_OKAY);
                        state <= ST_DONE;
                    end else if (prim_texture_enable) begin
                        prim_texture_descriptor_cache_hit_q <=
                            incoming_texture_descriptor_hit;
                        state <= ST_STREAM_DESC_CACHE_CHECK;
                    end else begin
                        state <= ST_STREAM_V0;
                    end
                end

                ST_STREAM_DESC_CACHE_CHECK: begin
                    if (prim_texture_descriptor_cache_hit_q)
                        state <= ST_STREAM_V0;
                    else
                        state <= ST_STREAM_DESC_AR;
                end

                ST_STREAM_DESC_AR: begin
                    if (!m_axi_arvalid && !m_axi_rready_q &&
                        frontend_araddr_ready_q[2]) begin
                        m_axi_arvalid <= 1'b1;
                    end else if (m_axi_ar_hs) begin
                        m_axi_arvalid <= 1'b0;
                        state <= ST_STREAM_DESC_R;
                    end
                end

                ST_STREAM_DESC_R: begin
                    if (frontend_m_axi_r_hs) begin
                        descriptor_response_resp_q <= frontend_m_axi_rresp;
                        state <= ST_STREAM_DESC_VALIDATE;
                    end
                end

                ST_STREAM_DESC_VALIDATE: begin
                    descriptor_response_valid_q <=
                        descriptor_response_resp_q == AXI_RESP_OKAY &&
                        texture_descriptor_valid(descriptor_response_data_q);
                    state <= ST_STREAM_DESC_COMMIT;
                end

                ST_STREAM_DESC_COMMIT: begin
                    if (!descriptor_response_valid_q) begin
                        latch_error(ERR_TEXTURE_DESCRIPTOR,
                                    descriptor_response_resp_q);
                        state <= ST_DONE;
                    end else begin
                        state <= ST_STREAM_V0;
                    end
                end

                ST_GEOMETRY_TRACE_START: begin
                    state <= ST_GEOMETRY_TRACE_WAIT;
                end

                ST_GEOMETRY_TRACE_WAIT: begin
                    if (geometry_trace_error) begin
                        latch_error(ERR_GEOMETRY_TRACE_B,
                                    geometry_trace_error_resp);
                        state <= ST_DONE;
                    end else if (geometry_trace_done) begin
                        state <= ST_SETUP_START;
                    end
                end

                ST_PASS1_VERTEX_CACHE_WAIT: begin
                    // prim_i0/i1/i2 were captured before entering this state.
                    // One explicit cycle lets the synchronous tag/data lookup
                    // register all three results before the fetch FSM consumes
                    // hit_q/data_q, avoiding an index comparator in next-state
                    // logic for every vertex stage.
                    state <= ST_PASS1_VERTEX_VALIDATE;
                end

                ST_PASS1_VERTEX_VALIDATE: begin
                    if (prim_vertex_index_error_q) begin
                        latch_error(ERR_PASS1_VERTEX_INDEX, AXI_RESP_OKAY);
                        state <= ST_DONE;
                    end else begin
                        state <= ST_PASS1_V0_AR;
                    end
                end

                ST_PASS1_V0_AR: begin
                    if (!m_axi_arvalid && !m_axi_rready_q &&
                                 prim_i0_cache_hit_q) begin
                        debug_frontend_vertex_cache_hit_event_q <= 1'b1;
                        state <= ST_PASS1_V1_AR;
                    end else if (!m_axi_arvalid &&
                                 frontend_araddr_ready_q[3]) begin
                        m_axi_arvalid <= 1'b1;
                        debug_frontend_vertex_cache_miss_event_q <= 1'b1;
                    end else if (m_axi_ar_hs) begin
                        m_axi_arvalid <= 1'b0;
                        state <= ST_PASS1_V0_R;
                    end
                end

                ST_PASS1_V0_R: begin
                    if (frontend_m_axi_r_hs) begin
                        if (frontend_m_axi_rresp != AXI_RESP_OKAY) begin
                            latch_error(ERR_PASS1_V0_R,
                                frontend_m_axi_rresp);
                            state <= ST_DONE;
                        end else begin
                            if (vertex_extended_format) begin
                                state <= ST_PASS1_V0_ATTR_AR;
                            end else begin
                                request_vertex_cache_fill(
                                    prim_i0, 1'b0);
                                state <= ST_PASS1_V1_AR;
                            end
                        end
                    end
                end

                ST_PASS1_V0_ATTR_AR: begin
                    if (!m_axi_arvalid && !m_axi_rready_q &&
                        frontend_araddr_ready_q[4]) begin
                        m_axi_arvalid <= 1'b1;
                    end else if (m_axi_ar_hs) begin
                        m_axi_arvalid <= 1'b0;
                        state <= ST_PASS1_V0_ATTR_R;
                    end
                end

                ST_PASS1_V0_ATTR_R: begin
                    if (frontend_m_axi_r_hs) begin
                        if (frontend_m_axi_rresp != AXI_RESP_OKAY) begin
                            latch_error(ERR_PASS1_V0_R,
                                frontend_m_axi_rresp);
                            state <= ST_DONE;
                        end else begin
                            request_vertex_cache_fill(
                                prim_i0, 1'b1);
                            state <= ST_PASS1_V1_AR;
                        end
                    end
                end

                ST_PASS1_V1_AR: begin
                    if (!m_axi_arvalid && !m_axi_rready_q &&
                        prim_i1_cache_hit_q) begin
                        debug_frontend_vertex_cache_hit_event_q <= 1'b1;
                        state <= ST_PASS1_V2_AR;
                    end else if (!m_axi_arvalid &&
                                 frontend_araddr_ready_q[5]) begin
                        m_axi_arvalid <= 1'b1;
                        debug_frontend_vertex_cache_miss_event_q <= 1'b1;
                    end else if (m_axi_ar_hs) begin
                        m_axi_arvalid <= 1'b0;
                        state <= ST_PASS1_V1_R;
                    end
                end

                ST_PASS1_V1_R: begin
                    if (frontend_m_axi_r_hs) begin
                        if (frontend_m_axi_rresp != AXI_RESP_OKAY) begin
                            latch_error(ERR_PASS1_V1_R,
                                frontend_m_axi_rresp);
                            state <= ST_DONE;
                        end else begin
                            if (vertex_extended_format) begin
                                state <= ST_PASS1_V1_ATTR_AR;
                            end else begin
                                request_vertex_cache_fill(
                                    prim_i1, 1'b0);
                                state <= ST_PASS1_V2_AR;
                            end
                        end
                    end
                end

                ST_PASS1_V1_ATTR_AR: begin
                    if (!m_axi_arvalid && !m_axi_rready_q &&
                        frontend_araddr_ready_q[6]) begin
                        m_axi_arvalid <= 1'b1;
                    end else if (m_axi_ar_hs) begin
                        m_axi_arvalid <= 1'b0;
                        state <= ST_PASS1_V1_ATTR_R;
                    end
                end

                ST_PASS1_V1_ATTR_R: begin
                    if (frontend_m_axi_r_hs) begin
                        if (frontend_m_axi_rresp != AXI_RESP_OKAY) begin
                            latch_error(ERR_PASS1_V1_R,
                                frontend_m_axi_rresp);
                            state <= ST_DONE;
                        end else begin
                            request_vertex_cache_fill(
                                prim_i1, 1'b1);
                            state <= ST_PASS1_V2_AR;
                        end
                    end
                end

                ST_PASS1_V2_AR: begin
                    if (!m_axi_arvalid && !m_axi_rready_q &&
                        prim_i2_cache_hit_q) begin
                        debug_frontend_vertex_cache_hit_event_q <= 1'b1;
                        state <= ST_SETUP_START;
                    end else if (!m_axi_arvalid &&
                                 frontend_araddr_ready_q[7]) begin
                        m_axi_arvalid <= 1'b1;
                        debug_frontend_vertex_cache_miss_event_q <= 1'b1;
                    end else if (m_axi_ar_hs) begin
                        m_axi_arvalid <= 1'b0;
                        state <= ST_PASS1_V2_R;
                    end
                end

                ST_PASS1_V2_R: begin
                    if (frontend_m_axi_r_hs) begin
                        if (frontend_m_axi_rresp != AXI_RESP_OKAY) begin
                            latch_error(ERR_PASS1_V2_R,
                                frontend_m_axi_rresp);
                            state <= ST_DONE;
                        end else begin
                            if (vertex_extended_format) begin
                                state <= ST_PASS1_V2_ATTR_AR;
                            end else begin
                                request_vertex_cache_fill(
                                    prim_i2, 1'b0);
                                state <= ST_SETUP_START;
                            end
                        end
                    end
                end

                ST_PASS1_V2_ATTR_AR: begin
                    if (!m_axi_arvalid && !m_axi_rready_q &&
                        frontend_araddr_ready_q[8]) begin
                        m_axi_arvalid <= 1'b1;
                    end else if (m_axi_ar_hs) begin
                        m_axi_arvalid <= 1'b0;
                        state <= ST_PASS1_V2_ATTR_R;
                    end
                end

                ST_PASS1_V2_ATTR_R: begin
                    if (frontend_m_axi_r_hs) begin
                        if (frontend_m_axi_rresp != AXI_RESP_OKAY) begin
                            latch_error(ERR_PASS1_V2_R,
                                frontend_m_axi_rresp);
                            state <= ST_DONE;
                        end else begin
                            request_vertex_cache_fill(
                                prim_i2, 1'b1);
                            state <= ST_SETUP_START;
                        end
                    end
                end

                ST_SETUP_START: begin
                    setup_geom_done_seen <= 1'b0;
                    setup_varying_done_seen <= 1'b0;
                    setup_start <= 1'b1;
                    state <= ST_SETUP_WAIT;
                end

                ST_SETUP_WAIT: begin
                    if ((setup_done || setup_geom_done_seen) &&
                        (setup_varying_done ||
                         setup_varying_done_seen)) begin
                        setup_visible_reg <= setup_visible;
                        setup_texture_reg <= prim_texture_enable;
                        setup_pipeline_state_reg <= prim_pipeline_state;
                        setup_min_x_reg <= setup_visible ? setup_min_x : 16'hffff;
                        setup_min_y_reg <= setup_visible ? setup_min_y : 16'd0;
                        setup_max_x_reg <= setup_visible ? setup_max_x : 16'd0;
                        setup_max_y_reg <= setup_visible ? setup_max_y : 16'd0;
                        setup_record_valid <= 1'b1;
                        state <= ST_SETUP_RECORD_CONSUME;
                    end
                end

                ST_SETUP_RECORD_CONSUME: begin
                    if (setup_record_valid) begin
                        bbox_min_tile_x <= setup_min_x_reg[10:4];
                        bbox_max_tile_x <= setup_max_x_reg[10:4];
                        bbox_min_tile_y <= setup_min_y_reg[9:4];
                        bbox_max_tile_y <= setup_max_y_reg[9:4];
                        iter_tile_x <= setup_min_x_reg[10:4];
                        iter_tile_y <= setup_min_y_reg[9:4];
                        iter_tile_index <= tile_index_for(
                            setup_min_x_reg[10:4], setup_min_y_reg[9:4]);
                        setup_write_beat <= 4'd0;
                        setup_record_valid <= 1'b0;
                        state <= ST_SETUP_WRITE_AW;
                    end
                end

                ST_SETUP_WRITE_AW: begin
                    if (frontend_m_axi_aw_hs) begin
                        setup_last_read_addr <= frontend_awaddr;
                        setup_write_beat <= 4'd0;
                        state <= ST_SETUP_WRITE_W;
                    end
                end

                ST_SETUP_WRITE_W: begin
                    if (m_axi_wready) begin
                        if (setup_write_beat == setup_write_last_beat) begin
                            setup_write_beat <= 4'd0;
                            state <= ST_SETUP_WRITE_B;
                        end else begin
                            setup_write_beat <= setup_write_beat + 4'd1;
                        end
                    end
                end

                ST_SETUP_WRITE_B: begin
                    if (frontend_b_event_valid) begin
                        if (frontend_b_event_resp != AXI_RESP_OKAY) begin
                            latch_error(ERR_SETUP_WRITE_B,
                                        frontend_b_event_resp);
                            state <= ST_DONE;
                        end else begin
                            if (setup_visible_reg)
                                state <= ST_BIN_CURSOR_READ;
                            else
                                state <= ST_NEXT_TRI;
                        end
                    end
                end

                ST_BIN_LIST_AW: begin
                    enqueue_wc_write(
                        wc_candidate_addr,
                        ST_BIN_LIST_W,
                        ST_BIN_LIST_AW,
                        wc_candidate_error_code
                    );
                    if (wc_can_append) begin
                        page_write_beat <= 2'd1;
                    end
                end

                ST_BIN_LIST_W: begin
                    enqueue_wc_write(
                        wc_candidate_addr,
                        page_write_last_beat ?
                            ST_BIN_LIST_COMMIT_PAGE : ST_BIN_LIST_W,
                        ST_BIN_LIST_W,
                        wc_candidate_error_code
                    );
                    if (wc_can_append && page_write_last_beat) begin
                        page_write_beat <= 2'd0;
                    end else if (wc_can_append) begin
                        page_write_beat <= page_write_beat + 2'd1;
                    end
                end

                ST_BIN_LIST_COMMIT_PAGE: begin
                    list_alloc_index <= page_alloc_index + 32'd1;
                    tile_cursor_read <= 32'd0;
                    bin_commit_new_beat <= 1'b1;
                    debug_page_write_count <=
                        debug_page_write_count + 32'd1;
                    debug_page_alloc_count <= page_alloc_index + 32'd1;
                    debug_page_full_count <=
                        debug_page_full_count + 32'd1;
                    debug_last_tile_list_write_addr <=
                        page_write_base_addr[31:0];
                    if (committed_page_patch_valid_q) begin
                        link_patch_page <= committed_page_patch_page_q;
                        link_patch_next <= committed_page_patch_next_q;
                        link_return_state <= ST_BIN_DEFERRED_COMMIT;
                        state <= ST_PAGE_LINK_AW;
                    end else begin
                        state <= ST_BIN_DEFERRED_COMMIT;
                    end
                end

                ST_BIN_LIST_B: begin
                    state <= ST_BIN_LIST_AW;
                end

                ST_BIN_CURSOR_READ: begin
                    pending_ram_raddr_q <= iter_tile_index;
                    tile_metadata_wait_q <= 2'd0;
                    state <= ST_BIN_CURSOR_WAIT;
                end

                ST_BIN_CURSOR_WAIT: begin
                    if (tile_metadata_wait_q != 2'd2)
                        tile_metadata_wait_q <= tile_metadata_wait_q + 2'd1;
                    if (tile_metadata_wait_q == 2'd2 &&
                        bin_tile_coverage_valid) begin
                        if (bin_tile_reject)
                            state <= ST_BIN_LIST_NEXT_TILE;
                        else
                            state <= ST_BIN_APPEND;
                    end
                end

                ST_BIN_APPEND: begin
                    tile_count_read <= tile_metadata_count_rdata;
                    tile_cursor_read <= tile_metadata_cursor_rdata;
                    tile_offset_read <= tile_metadata_offset_rdata;
                    tile_tail_read <= tile_metadata_tail_rdata;
                    if (bin_start_new_list_beat) begin
                        if (tile_list_addr_ready) begin
                            bin_commit_new_beat <= 1'b1;
                            page_alloc_index <= list_alloc_index;
                            committed_page_head_q <=
                                tile_metadata_offset_rdata == TILE_PAGE_NULL ?
                                    list_alloc_index :
                                    tile_metadata_offset_rdata;
                            committed_page_tail_q <= list_alloc_index;
                            committed_page_patch_valid_q <=
                                tile_metadata_tail_rdata != TILE_PAGE_NULL;
                            committed_page_patch_page_q <=
                                tile_metadata_tail_rdata;
                            committed_page_patch_next_q <= list_alloc_index;
                            page_write_base_addr <= tile_list_addr_sum;
                            page_write_beat <= 2'd0;
                            state <= ST_BIN_LIST_AW;
                        end
                    end else begin
                        bin_commit_new_beat <= 1'b0;
                        state <= ST_BIN_DEFERRED_COMMIT;
                    end
                end

                ST_BIN_DEFERRED_COMMIT: begin
                    bin_commit_new_beat <= 1'b0;
                    debug_tile_list_write_count <=
                        debug_tile_list_write_count + 32'd1;
                    debug_last_tile_list_write_word <= tri_index;
                    state <= ST_BIN_LIST_NEXT_TILE;
                end

                ST_BIN_LIST_NEXT_TILE: begin
                    if (iter_tile_x == bbox_max_tile_x) begin
                        iter_tile_x <= bbox_min_tile_x;
                        if (iter_tile_y == bbox_max_tile_y) begin
                            state <= ST_NEXT_TRI;
                        end else begin
                            iter_tile_y <= iter_tile_y +
                                {{(TILE_Y_WIDTH-1){1'b0}}, 1'b1};
                            iter_tile_index <= tile_index_for(
                                bbox_min_tile_x,
                                iter_tile_y +
                                {{(TILE_Y_WIDTH-1){1'b0}}, 1'b1});
                            state <= ST_BIN_CURSOR_READ;
                        end
                    end else begin
                        iter_tile_x <= iter_tile_x +
                            {{(TILE_X_WIDTH-1){1'b0}}, 1'b1};
                        iter_tile_index <= iter_tile_index +
                            {{(TILE_INDEX_WIDTH-1){1'b0}}, 1'b1};
                        state <= ST_BIN_CURSOR_READ;
                    end
                end

                ST_NEXT_TRI: begin
                    tri_index <= tri_index + 32'd1;
                    state <= use_geometry_stream ?
                        ST_STREAM_HEADER : ST_PASS1_PRIM_AR;
                end

                ST_BIN_FINALIZE: begin
                    if (wc_valid) begin
                        wc_return_state <= ST_BIN_FINALIZE;
                        wc_error_code <= ERR_BIN_LIST_B;
                        wc_windex <= 3'd0;
                        state <= ST_WC_FLUSH_AW;
                    end else if (!m_axi_arvalid) begin
                        meta_index <= {TILE_INDEX_WIDTH{1'b0}};
                        meta_tile_x <= {TILE_X_WIDTH{1'b0}};
                        meta_tile_y <= {TILE_Y_WIDTH{1'b0}};
                        state <= ST_FLUSH_PARTIAL_READ;
                    end
                end

                ST_FLUSH_PARTIAL_READ: begin
                    pending_ram_raddr_q <= meta_index;
                    tile_metadata_wait_q <= 2'd0;
                    state <= ST_FLUSH_PARTIAL_WAIT;
                end

                ST_FLUSH_PARTIAL_WAIT: begin
                    tile_metadata_wait_q <= tile_metadata_wait_q + 2'd1;
                    if (tile_metadata_wait_q == 2'd2)
                        state <= ST_FLUSH_PARTIAL_CHECK;
                end

                ST_FLUSH_PARTIAL_CHECK: begin
                    tile_count_read <= tile_metadata_count_rdata;
                    tile_offset_read <= tile_metadata_offset_rdata;
                    tile_tail_read <= tile_metadata_tail_rdata;
                    tile_cursor_read <= tile_metadata_cursor_rdata;
                    // Classify this BRAM tuple once, before the page-address
                    // request and its tagged result can affect the FSM.
                    flush_partial_nonempty_q <= tile_metadata_count_rdata != 32'd0;
                    flush_partial_write_page_q <= tile_metadata_count_rdata > 32'd14 &&
                                                  tile_metadata_cursor_rdata != 32'd0;
                    state <= ST_FLUSH_PARTIAL_DECODE;
                end

                ST_FLUSH_PARTIAL_DECODE: begin
                    flush_partial_queue_waddr_q <=
                        nonempty_queue_count[TILE_INDEX_WIDTH-1:0];
                    flush_partial_queue_count_next_q <=
                        nonempty_queue_count +
                        {{TILE_INDEX_WIDTH{1'b0}}, 1'b1};
                    flush_partial_page_alloc_index_q <= list_alloc_index;
                    if (!flush_partial_write_page_q) begin
                        state <= ST_FLUSH_PARTIAL_COMMIT;
                    end else if (tile_list_addr_ready) begin
                        flush_partial_page_base_addr_q <= tile_list_addr_sum;
                        state <= ST_FLUSH_PARTIAL_COMMIT;
                    end
                end

                ST_FLUSH_PARTIAL_COMMIT: begin
                    if (!flush_partial_nonempty_q) begin
                        debug_scheduler_empty_tiles <=
                            debug_scheduler_empty_tiles + 32'd1;
                        state <= ST_FLUSH_PARTIAL_NEXT;
                    end else begin
                        nonempty_queue_write <= 1'b1;
                        nonempty_queue_waddr <=
                            flush_partial_queue_waddr_q;
                        nonempty_queue_count <=
                            flush_partial_queue_count_next_q;
                        if (flush_partial_write_page_q) begin
                            page_alloc_index <=
                                flush_partial_page_alloc_index_q;
                            committed_page_head_q <=
                                tile_offset_read == TILE_PAGE_NULL ?
                                    flush_partial_page_alloc_index_q :
                                    tile_offset_read;
                            committed_page_tail_q <=
                                flush_partial_page_alloc_index_q;
                            committed_page_patch_valid_q <=
                                tile_tail_read != TILE_PAGE_NULL;
                            committed_page_patch_page_q <= tile_tail_read;
                            committed_page_patch_next_q <=
                                flush_partial_page_alloc_index_q;
                            page_write_base_addr <=
                                flush_partial_page_base_addr_q;
                            page_write_beat <= 2'd0;
                            state <= ST_FLUSH_PARTIAL_AW;
                        end else begin
                            state <= ST_FLUSH_PARTIAL_NEXT;
                        end
                    end
                end

                ST_FLUSH_PARTIAL_AW: begin
                    enqueue_wc_write(
                        wc_candidate_addr,
                        ST_FLUSH_PARTIAL_W,
                        ST_FLUSH_PARTIAL_AW,
                        wc_candidate_error_code
                    );
                    if (wc_can_append) begin
                        page_write_beat <= 2'd1;
                    end
                end

                ST_FLUSH_PARTIAL_W: begin
                    enqueue_wc_write(
                        wc_candidate_addr,
                        page_write_last_beat ?
                            ST_FLUSH_PARTIAL_COMMIT_PAGE :
                            ST_FLUSH_PARTIAL_W,
                        ST_FLUSH_PARTIAL_W,
                        wc_candidate_error_code
                    );
                    if (wc_can_append && page_write_last_beat) begin
                        page_write_beat <= 2'd0;
                    end else if (wc_can_append) begin
                        page_write_beat <= page_write_beat + 2'd1;
                    end
                end

                ST_FLUSH_PARTIAL_COMMIT_PAGE: begin
                    list_alloc_index <= page_alloc_index + 32'd1;
                    debug_page_write_count <=
                        debug_page_write_count + 32'd1;
                    debug_page_alloc_count <= page_alloc_index + 32'd1;
                    debug_page_partial_count <=
                        debug_page_partial_count + 32'd1;
                    debug_last_tile_list_write_addr <=
                        page_write_base_addr[31:0];
                    if (committed_page_patch_valid_q) begin
                        link_patch_page <= committed_page_patch_page_q;
                        link_patch_next <= committed_page_patch_next_q;
                        link_return_state <= ST_FLUSH_PARTIAL_NEXT;
                        state <= ST_PAGE_LINK_AW;
                    end else begin
                        state <= ST_FLUSH_PARTIAL_NEXT;
                    end
                end

                ST_FLUSH_PARTIAL_B: begin
                    state <= ST_FLUSH_PARTIAL_AW;
                end

                ST_FLUSH_PARTIAL_NEXT: begin
                    if (meta_index == active_tile_last) begin
                        if (wc_valid) begin
                            wc_return_state <= ST_FLUSH_PARTIAL_NEXT;
                            wc_error_code <= ERR_TILE_LIST_FLUSH_B;
                            wc_windex <= 3'd0;
                            state <= ST_WC_FLUSH_AW;
                        end else begin
                            tile_index <= {TILE_INDEX_WIDTH{1'b0}};
                            tile_col <= {TILE_X_WIDTH{1'b0}};
                            tile_row <= {TILE_Y_WIDTH{1'b0}};
                            backend_queue_index <=
                                {(TILE_INDEX_WIDTH+1){1'b0}};
                            backend_dispatch_remaining <=
                                nonempty_queue_count;
                            backend_dispatch_done_q <=
                                nonempty_queue_count ==
                                    {(TILE_INDEX_WIDTH+1){1'b0}};
                            nonempty_queue_raddr <= {TILE_INDEX_WIDTH{1'b0}};
                            backend_lane0_reserved <= 1'b0;
                            backend_lane1_reserved <= 1'b0;
                            backend_lane2_reserved <= 1'b0;
                            backend_lane3_reserved <= 1'b0;
                            backend_sched_lane <= 2'd0;
                            backend_list_read_active <= 4'b0000;
                            backend_list_read_beat0 <= 2'd0;
                            backend_list_read_beat1 <= 2'd0;
                            backend_list_read_beat2 <= 2'd0;
                            backend_list_read_beat3 <= 2'd0;
                            backend_ar_lane <= 4'd0;
                            backend_arlen <= 8'd0;
                            backend_read_rr <= 2'd0;
                            backend_data_read_rr <= 1'b0;
                            backend_list_request_valid <= 1'b0;
                            backend_list_request_addr <=
                                {ADDR_WIDTH{1'b0}};
                            backend_list_request_len <= 8'd0;
                            backend_list_request_lane <= 2'd0;
                            backend_setup_request_valid <= 1'b0;
                            backend_l2_request_valid <= 1'b0;
                            backend_write_grant_valid <= 1'b0;
                            backend_write_grant_lane <= 2'd0;
                            backend_write_rr <= 2'd0;
                            backend_error_pending <= 1'b0;
                            m_axi_arvalid <= 1'b0;
                            state <= ST_TILE_CLEAR;
                        end
                    end else begin
                        meta_index <= meta_index +
                            {{(TILE_INDEX_WIDTH-1){1'b0}}, 1'b1};
                        if (meta_tile_x == active_tile_columns - 1'b1) begin
                            meta_tile_x <= {TILE_X_WIDTH{1'b0}};
                            meta_tile_y <= meta_tile_y +
                                {{(TILE_Y_WIDTH-1){1'b0}}, 1'b1};
                        end else begin
                            meta_tile_x <= meta_tile_x +
                                {{(TILE_X_WIDTH-1){1'b0}}, 1'b1};
                        end
                        state <= ST_FLUSH_PARTIAL_READ;
                    end
                end

                ST_WC_FLUSH_AW: begin
                    if (m_axi_awready) begin
                        wc_windex <= 3'd0;
                        state <= ST_WC_FLUSH_W;
                    end
                end

                ST_WC_FLUSH_W: begin
                    if (m_axi_wready) begin
                        if (wc_wlast) begin
                            state <= ST_WC_FLUSH_B;
                        end else begin
                            wc_windex <= wc_windex + 3'd1;
                        end
                    end
                end

                ST_WC_FLUSH_B: begin
                    if (frontend_b_event_valid) begin
                        if (frontend_b_event_resp != AXI_RESP_OKAY) begin
                            latch_error(wc_error_code,
                                        frontend_b_event_resp);
                            state <= ST_DONE;
                        end else begin
                            debug_ddr_tile_flush_count <=
                                debug_ddr_tile_flush_count + 32'd1;
                            wc_valid <= 1'b0;
                            wc_count <= 3'd0;
                            state <= wc_return_state;
                        end
                    end
                end

                ST_PAGE_LINK_AW: begin
                    if (frontend_m_axi_aw_hs) begin
                        state <= ST_PAGE_LINK_W;
                    end
                end

                ST_PAGE_LINK_W: begin
                    if (m_axi_wready) begin
                        state <= ST_PAGE_LINK_B;
                    end
                end

                ST_PAGE_LINK_B: begin
                    if (frontend_b_event_valid) begin
                        if (frontend_b_event_resp != AXI_RESP_OKAY) begin
                            latch_error(ERR_TILE_LIST_LINK_B,
                                        frontend_b_event_resp);
                            state <= ST_DONE;
                        end else begin
                            state <= link_return_state;
                        end
                    end
                end

                ST_TILE_CLEAR: begin
                    service_backend_arbiters();
                    if (backend_error_event && !backend_error_pending) begin
                        latch_backend_error(backend_error_lane_q);
                        backend_error_pending <= 1'b1;
                        clear_backend_reservations();
                    end
                    if (lane0_busy) begin
                        backend_lane0_reserved <= 1'b0;
                    end
                    if (lane1_busy) begin
                        backend_lane1_reserved <= 1'b0;
                    end
                    if (lane2_busy) begin
                        backend_lane2_reserved <= 1'b0;
                    end
                    if (lane3_busy) begin
                        backend_lane3_reserved <= 1'b0;
                    end
                    if (backend_error_pending || backend_error_event) begin
                        if (backend_quiescent)
                            state <= ST_DONE;
                    end else if (backend_dispatch_done &&
                                 backend_quiescent) begin
                        state <= ST_DONE;
                    end else if (!backend_dispatch_done) begin
                        select_backend_lane_for_tile();
                    end
                end

                ST_TILE_QUEUE_READ: begin
                    service_backend_arbiters();
                    if (backend_error_event || backend_error_pending) begin
                        if (backend_error_event && !backend_error_pending) begin
                            latch_backend_error(backend_error_lane_q);
                            backend_error_pending <= 1'b1;
                        end
                        clear_backend_reservations();
                        state <= ST_TILE_CLEAR;
                    end else begin
                        state <= ST_TILE_QUEUE_LOAD;
                    end
                end

                ST_TILE_QUEUE_LOAD: begin
                    service_backend_arbiters();
                    if (backend_error_event || backend_error_pending) begin
                        if (backend_error_event && !backend_error_pending) begin
                            latch_backend_error(backend_error_lane_q);
                            backend_error_pending <= 1'b1;
                        end
                        clear_backend_reservations();
                        state <= ST_TILE_CLEAR;
                    end else begin
                        nonempty_queue_tile_index_q <=
                            nonempty_queue_rdata_tile_index;
                        nonempty_queue_tile_col_q <=
                            nonempty_queue_rdata_tile_col;
                        nonempty_queue_tile_row_q <=
                            nonempty_queue_rdata_tile_row;
                        state <= ST_TILE_QUEUE_DECODE;
                    end
                end

                ST_TILE_QUEUE_DECODE: begin
                    service_backend_arbiters();
                    if (backend_error_event || backend_error_pending) begin
                        if (backend_error_event && !backend_error_pending) begin
                            latch_backend_error(backend_error_lane_q);
                            backend_error_pending <= 1'b1;
                        end
                        clear_backend_reservations();
                        state <= ST_TILE_CLEAR;
                    end else begin
                        tile_index <= nonempty_queue_tile_index_q;
                        tile_col <= nonempty_queue_tile_col_q;
                        tile_row <= nonempty_queue_tile_row_q;
                        backend_queue_index <= backend_queue_index +
                            {{TILE_INDEX_WIDTH{1'b0}}, 1'b1};
                        state <= ST_TILE_META_READ;
                    end
                end

                ST_TILE_META_READ: begin
                    pending_ram_raddr_q <= tile_index;
                    tile_metadata_wait_q <= 2'd0;
                    service_backend_arbiters();
                    if (backend_error_event || backend_error_pending) begin
                        if (backend_error_event && !backend_error_pending) begin
                            latch_backend_error(backend_error_lane_q);
                            backend_error_pending <= 1'b1;
                        end
                        clear_backend_reservations();
                        state <= ST_TILE_CLEAR;
                    end else begin
                        state <= ST_TILE_META_WAIT;
                    end
                end

                ST_TILE_META_WAIT: begin
                    tile_metadata_wait_q <= tile_metadata_wait_q + 2'd1;
                    service_backend_arbiters();
                    if (backend_error_event || backend_error_pending) begin
                        if (backend_error_event && !backend_error_pending) begin
                            latch_backend_error(backend_error_lane_q);
                            backend_error_pending <= 1'b1;
                        end
                        clear_backend_reservations();
                        state <= ST_TILE_CLEAR;
                    end else if (tile_metadata_wait_q == 2'd2) begin
                        state <= ST_TILE_META_LOAD;
                    end
                end

                ST_TILE_META_LOAD: begin
                    service_backend_arbiters();
                    if (backend_error_event || backend_error_pending) begin
                        if (backend_error_event && !backend_error_pending) begin
                            latch_backend_error(backend_error_lane_q);
                            backend_error_pending <= 1'b1;
                        end
                        clear_backend_reservations();
                        state <= ST_TILE_CLEAR;
                    end else begin
                        tile_count_read <= tile_metadata_count_rdata;
                        tile_offset_read <= tile_metadata_offset_rdata;
                        tile_tail_read <= tile_metadata_tail_rdata;
                        tile_cursor_read <= tile_metadata_cursor_rdata;
                        backend_start_tile_index <= tile_index;
                        backend_start_tile_col <= tile_col;
                        backend_start_tile_row <= tile_row;
                        backend_start_tile_count <= tile_metadata_count_rdata;
                        backend_start_tile_offset <= tile_metadata_offset_rdata;
                        state <= ST_TILE_META_DISPATCH;
                    end
                end

                ST_TILE_META_DISPATCH: begin
                    service_backend_arbiters();
                    if (backend_error_event || backend_error_pending) begin
                        if (backend_error_event && !backend_error_pending) begin
                            latch_backend_error(backend_error_lane_q);
                            backend_error_pending <= 1'b1;
                        end
                        clear_backend_reservations();
                        state <= ST_TILE_CLEAR;
                    end else if (tile_count_read == 32'd0) begin
                        // The full-frame clear already installed the background,
                        // so truly empty tiles do not need to consume a lane or
                        // issue a framebuffer write.  Release the reservation
                        // made by the scheduler and advance to the next tile.
                        mark_empty_backend_lane(backend_sched_lane);
                        backend_sched_lane <= backend_sched_lane + 2'd1;
                        state <= ST_TILE_CLEAR;
                    end else begin
                        start_backend_lane(backend_sched_lane);
                        backend_sched_lane <= backend_sched_lane + 2'd1;
                        debug_tile_dispatch_event_q <= 1'b1;
                        debug_tile_dispatch_count_q <= tile_count_read;
                        state <= ST_TILE_CLEAR;
                    end
                end


                ST_DONE: begin
                    // Drain the registered debug adder tree before software
                    // observes the final frame snapshot. This is diagnostic
                    // latency only and does not alter rendering or AXI data.
                    if (debug_done_drain_count == 3'd4) begin
                        busy <= 1'b0;
                        done <= 1'b1;
                        debug_done_drain_count <= 3'd0;
                        state <= ST_IDLE;
                    end else begin
                        debug_done_drain_count <=
                            debug_done_drain_count + 3'd1;
                    end
                end

                default: begin
                    busy <= 1'b0;
                    latch_error(ERR_STATE_DEFAULT, AXI_RESP_OKAY);
                    state <= ST_IDLE;
                end
            endcase
        end
    end
endmodule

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


module mygpu_framebuffer_clear #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer M_AXI_ID_WIDTH = 4,
    parameter integer FB_WIDTH = 1280,
    parameter integer FB_HEIGHT = 720,
    parameter integer AXI_PIXELS_PER_BEAT = 4,
    parameter integer FB_STRIDE_BYTES = 5120,
    parameter integer STRB_WIDTH = DATA_WIDTH / 8
) (
    input wire clk,
    input wire resetn,

    input wire start,
    input wire [31:0] clear_color,
    input wire [63:0] target_base_addr,
    input wire [15:0] framebuffer_width,
    input wire [15:0] framebuffer_height,
    input wire [31:0] framebuffer_stride_bytes,

    output reg busy,
    output reg done,
    output reg error,

    output wire [M_AXI_ID_WIDTH-1:0] m_axi_awid,
    output reg [ADDR_WIDTH-1:0] m_axi_awaddr,
    output wire [7:0] m_axi_awlen,
    output wire [2:0] m_axi_awsize,
    output wire [1:0] m_axi_awburst,
    output wire m_axi_awlock,
    output wire [3:0] m_axi_awcache,
    output wire [2:0] m_axi_awprot,
    output wire [3:0] m_axi_awqos,
    output reg m_axi_awvalid,
    input wire m_axi_awready,

    output wire [DATA_WIDTH-1:0] m_axi_wdata,
    output wire [STRB_WIDTH-1:0] m_axi_wstrb,
    output reg m_axi_wlast,
    output reg m_axi_wvalid,
    input wire m_axi_wready,

    input wire [1:0] m_axi_bresp,
    input wire m_axi_bvalid,
    output wire m_axi_bready,

    output reg [31:0] debug_bursts,
    output reg [31:0] debug_beats,
    output reg [31:0] debug_aw_stall_cycles,
    output reg [31:0] debug_w_stall_cycles,
    output reg [1:0] debug_last_bresp
);

    localparam [1:0] AXI_RESP_OKAY = 2'b00;
    localparam [2:0] C_IDLE = 3'd0;
    localparam [2:0] C_CONFIG = 3'd1;
    localparam [2:0] C_AW = 3'd2;
    localparam [2:0] C_W = 3'd3;
    localparam [2:0] C_WAIT_B = 3'd4;
    localparam [2:0] C_PREP_AW = 3'd5;
    localparam [2:0] C_ADDR_WAIT = 3'd6;
    reg [2:0] state;
    reg [9:0] row_index;
    reg [8:0] beat_index;
    reg [9:0] outstanding_b;
    reg [8:0] row_beats_q;
    reg [8:0] row_beats_remaining;
    reg [8:0] burst_beats_q;
    reg [9:0] framebuffer_last_row_q;
    reg [31:0] clear_color_q;
    reg [63:0] target_base_addr_q;
    reg [15:0] framebuffer_width_q;
    reg [15:0] framebuffer_height_q;
    reg [31:0] framebuffer_stride_q;
    reg [ADDR_WIDTH-1:0] row_base_addr_q;
    reg config_dimensions_invalid_q;
    reg config_stride_invalid_q;
    reg config_target_invalid_q;
    reg clear_addr_issue;
    reg clear_addr_row_advance_q;
    reg [ADDR_WIDTH-1:0] clear_addr_base;
    reg [ADDR_WIDTH-1:0] clear_addr_offset;
    wire clear_addr_valid;
    wire signed [63:0] clear_addr_result;

    wire m_axi_aw_hs = m_axi_awvalid && m_axi_awready;
    wire m_axi_w_hs = m_axi_wvalid && m_axi_wready;
    wire m_axi_b_hs = m_axi_bvalid && m_axi_bready;
    wire burst_last_beat = beat_index + 9'd1 == burst_beats_q;
    wire row_last_burst = row_beats_remaining == burst_beats_q;
    wire row_last = row_index == framebuffer_last_row_q;

    assign m_axi_awid = {M_AXI_ID_WIDTH{1'b0}};
    assign m_axi_awlen = burst_beats_q[7:0] - 8'd1;
    assign m_axi_awsize = 3'd4;
    assign m_axi_awburst = 2'b01;
    assign m_axi_awlock = 1'b0;
    assign m_axi_awcache = 4'b0011;
    assign m_axi_awprot = 3'b000;
    assign m_axi_awqos = 4'b0000;
    assign m_axi_wdata = {AXI_PIXELS_PER_BEAT{clear_color_q}};
    assign m_axi_wstrb = {STRB_WIDTH{1'b1}};
    assign m_axi_bready = busy && outstanding_b != 10'd0;

    mygpu_s64_add_pipeline clear_awaddr_add (
        .clk(clk),
        .resetn(resetn),
        .in_valid(clear_addr_issue),
        .in_a(clear_addr_base),
        .in_b(clear_addr_offset),
        .out_valid(clear_addr_valid),
        .out_value(clear_addr_result)
    );

    function [8:0] choose_clear_burst_beats;
        input [ADDR_WIDTH-1:0] address;
        input [8:0] beats_remaining;
        reg [8:0] boundary_beats;
        begin
            boundary_beats =
                (13'd4096 - {1'b0, address[11:0]}) >> 4;
            if (beats_remaining < boundary_beats) begin
                choose_clear_burst_beats = beats_remaining;
            end else begin
                choose_clear_burst_beats = boundary_beats;
            end
        end
    endfunction

    // Busy and AXI valid state guard this configuration/address payload. Keep
    // it independent of reset and of the clear FSM's large sequential mux.
    always @(posedge clk) begin
        if (!resetn) begin
            clear_addr_issue <= 1'b0;
            clear_addr_row_advance_q <= 1'b0;
        end else begin
            clear_addr_issue <= 1'b0;
            if (state == C_IDLE && start) begin
                clear_color_q <= clear_color;
                target_base_addr_q <= target_base_addr;
                framebuffer_width_q <= framebuffer_width;
                framebuffer_height_q <= framebuffer_height;
                framebuffer_stride_q <= framebuffer_stride_bytes;
            end

            if (state == C_CONFIG &&
                !config_dimensions_invalid_q &&
                !config_stride_invalid_q &&
                !config_target_invalid_q) begin
                row_base_addr_q <= target_base_addr_q;
                m_axi_awaddr <= target_base_addr_q;
            end else if (state == C_W && m_axi_w_hs && burst_last_beat) begin
                if (row_last_burst && !row_last) begin
                    clear_addr_base <= row_base_addr_q;
                    clear_addr_offset <= framebuffer_stride_q;
                    clear_addr_row_advance_q <= 1'b1;
                    clear_addr_issue <= 1'b1;
                end else if (!row_last_burst) begin
                    clear_addr_base <= m_axi_awaddr;
                    clear_addr_offset <=
                        {{(ADDR_WIDTH-13){1'b0}},
                         burst_beats_q, 4'b0000};
                    clear_addr_row_advance_q <= 1'b0;
                    clear_addr_issue <= 1'b1;
                end
            end else if (state == C_ADDR_WAIT && clear_addr_valid) begin
                m_axi_awaddr <= clear_addr_result;
                if (clear_addr_row_advance_q)
                    row_base_addr_q <= clear_addr_result;
            end
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            state <= C_IDLE;
            busy <= 1'b0;
            done <= 1'b0;
            error <= 1'b0;
            row_index <= 10'd0;
            beat_index <= 9'd0;
            outstanding_b <= 10'd0;
            row_beats_q <= 9'd0;
            row_beats_remaining <= 9'd0;
            burst_beats_q <= 9'd0;
            framebuffer_last_row_q <= 10'd0;
            config_dimensions_invalid_q <= 1'b0;
            config_stride_invalid_q <= 1'b0;
            config_target_invalid_q <= 1'b0;
            m_axi_awvalid <= 1'b0;
            m_axi_wvalid <= 1'b0;
            m_axi_wlast <= 1'b0;
            debug_bursts <= 32'd0;
            debug_beats <= 32'd0;
            debug_aw_stall_cycles <= 32'd0;
            debug_w_stall_cycles <= 32'd0;
            debug_last_bresp <= AXI_RESP_OKAY;
        end else begin
            done <= 1'b0;
            case ({m_axi_aw_hs, m_axi_b_hs})
                2'b10: outstanding_b <= outstanding_b + 10'd1;
                2'b01: outstanding_b <= outstanding_b - 10'd1;
                default: outstanding_b <= outstanding_b;
            endcase

            if (m_axi_awvalid && !m_axi_awready) begin
                debug_aw_stall_cycles <= debug_aw_stall_cycles + 32'd1;
            end
            if (m_axi_wvalid && !m_axi_wready) begin
                debug_w_stall_cycles <= debug_w_stall_cycles + 32'd1;
            end
            if (m_axi_b_hs) begin
                debug_last_bresp <= m_axi_bresp;
                if (m_axi_bresp != AXI_RESP_OKAY) begin
                    error <= 1'b1;
                end
            end

            case (state)
                C_IDLE: begin
                    busy <= 1'b0;
                    outstanding_b <= 10'd0;
                    m_axi_awvalid <= 1'b0;
                    m_axi_wvalid <= 1'b0;
                    m_axi_wlast <= 1'b0;
                    if (start) begin
                        error <= 1'b0;
                        busy <= 1'b1;
                        // Collapse the wide parameter checks into registered
                        // one-bit results. C_CONFIG then drives the clear FSM
                        // from local flags instead of a wide compare/shift
                        // cone at 400 MHz.
                        config_dimensions_invalid_q <=
                            framebuffer_width == 16'd0 ||
                            framebuffer_width > FB_WIDTH ||
                            framebuffer_height == 16'd0 ||
                            framebuffer_height > FB_HEIGHT ||
                            framebuffer_width[3:0] != 4'd0 ||
                            framebuffer_height[3:0] != 4'd0;
                        config_stride_invalid_q <=
                            framebuffer_stride_bytes <
                                {14'd0, framebuffer_width, 2'b00} ||
                            framebuffer_stride_bytes > FB_STRIDE_BYTES ||
                            framebuffer_stride_bytes[5:0] != 6'd0;
                        config_target_invalid_q <=
                            target_base_addr[3:0] != 4'd0;
                        state <= C_CONFIG;
                    end
                end

                C_CONFIG: begin
                    if (config_dimensions_invalid_q ||
                        config_stride_invalid_q ||
                        config_target_invalid_q) begin
                        busy <= 1'b0;
                        error <= 1'b1;
                        done <= 1'b1;
                        state <= C_IDLE;
                    end else begin
                        row_index <= 10'd0;
                        beat_index <= 9'd0;
                        row_beats_q <= framebuffer_width_q >> 2;
                        row_beats_remaining <= framebuffer_width_q >> 2;
                        framebuffer_last_row_q <=
                            framebuffer_height_q - 16'd1;
                        debug_bursts <= 32'd0;
                        debug_beats <= 32'd0;
                        debug_aw_stall_cycles <= 32'd0;
                        debug_w_stall_cycles <= 32'd0;
                        debug_last_bresp <= AXI_RESP_OKAY;
                        m_axi_awvalid <= 1'b0;
                        state <= C_PREP_AW;
                    end
                end

                C_PREP_AW: begin
                    // Address and remaining length were registered in the
                    // preceding cycle.  Keeping the 4 KiB-boundary chooser
                    // here prevents the previous burst counter, two
                    // subtractors and the chooser from forming one 400 MHz
                    // feedback path.
                    // Native high-resolution clears contain more bursts than
                    // the response counter can hold. Reserve capacity before
                    // asserting AWVALID; once asserted, C_AW keeps it stable
                    // until acceptance regardless of later B backpressure.
                    if (outstanding_b != 10'h3ff) begin
                        burst_beats_q <= choose_clear_burst_beats(
                            m_axi_awaddr, row_beats_remaining);
                        m_axi_awvalid <= 1'b1;
                        state <= C_AW;
                    end
                end

                C_AW: begin
                    if (m_axi_aw_hs) begin
                        m_axi_awvalid <= 1'b0;
                        m_axi_wvalid <= 1'b1;
                        m_axi_wlast <= burst_beats_q == 9'd1;
                        beat_index <= 9'd0;
                        debug_bursts <= debug_bursts + 32'd1;
                        state <= C_W;
                    end
                end

                C_W: begin
                    if (m_axi_w_hs) begin
                        debug_beats <= debug_beats + 32'd1;
                        if (burst_last_beat) begin
                            m_axi_wvalid <= 1'b0;
                            m_axi_wlast <= 1'b0;
                            if (row_last_burst) begin
                                if (row_last) begin
                                    state <= C_WAIT_B;
                                end else begin
                                    row_index <= row_index + 10'd1;
                                    beat_index <= 9'd0;
                                    row_beats_remaining <= row_beats_q;
                                    state <= C_ADDR_WAIT;
                                end
                            end else begin
                                row_beats_remaining <=
                                    row_beats_remaining - burst_beats_q;
                                beat_index <= 9'd0;
                                state <= C_ADDR_WAIT;
                            end
                        end else begin
                            beat_index <= beat_index + 9'd1;
                            m_axi_wlast <= (beat_index + 9'd1) ==
                                (burst_beats_q - 9'd1);
                        end
                    end
                end

                C_WAIT_B: begin
                    // Retire from the registered response count.  Testing
                    // outstanding_b_next here put BVALID, the carry chain and
                    // the clear FSM transition on one 400 MHz path.
                    if (outstanding_b == 10'd0) begin
                        busy <= 1'b0;
                        done <= 1'b1;
                        state <= C_IDLE;
                    end
                end

                C_ADDR_WAIT: begin
                    if (clear_addr_valid)
                        state <= C_PREP_AW;
                end

                default: begin
                    state <= C_IDLE;
                    busy <= 1'b0;
                    done <= 1'b0;
                    outstanding_b <= 10'd0;
                    m_axi_awvalid <= 1'b0;
                    m_axi_wvalid <= 1'b0;
                    m_axi_wlast <= 1'b0;
                end
            endcase
        end
    end
endmodule

module mygpu_sync_uram #(
    parameter integer ADDR_WIDTH = 12,
    parameter integer DATA_WIDTH = 128,
    parameter integer DEPTH = 4096
) (
    input wire clk,
    input wire we,
    input wire [ADDR_WIDTH-1:0] waddr,
    input wire [DATA_WIDTH-1:0] wdata,
    input wire [ADDR_WIDTH-1:0] raddr,
    output reg [DATA_WIDTH-1:0] rdata
);
    (* ram_style = "ultra" *)
    reg [DATA_WIDTH-1:0] ram [0:DEPTH-1];

    always @(posedge clk) begin
        if (we) begin
            ram[waddr] <= wdata;
        end
        rdata <= ram[raddr];
    end
endmodule


module mygpu_sync_ram #(
    parameter integer ADDR_WIDTH = 11,
    parameter integer DATA_WIDTH = 128,
    parameter integer DEPTH = 2048
) (
    input wire clk,
    input wire we,
    input wire [ADDR_WIDTH-1:0] waddr,
    input wire [DATA_WIDTH-1:0] wdata,
    input wire [ADDR_WIDTH-1:0] raddr,
    output reg [DATA_WIDTH-1:0] rdata
);
    (* ram_style = "block", cascade_height = 1 *)
    reg [DATA_WIDTH-1:0] ram [0:DEPTH-1];

    always @(posedge clk) begin
        if (we) begin
            ram[waddr] <= wdata;
        end
        rdata <= ram[raddr];
    end
endmodule
