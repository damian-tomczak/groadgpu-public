`timescale 1ns / 1ps

module mygpu_tile_raster_lane #(
    parameter integer ENABLE_WRITE_DETAILS = 0,
    parameter signed [31:0] DEPTH_CLEAR = 32'sh7fff_ffff,
    parameter integer TILE_READ_LATENCY = 0,
    parameter integer VARYING_FRACTION_BITS = 0,
    parameter integer EXTRA_PRECISION = 0,
    parameter integer EXTERNAL_PERSPECTIVE = 0,
    parameter integer PIPELINED_TEXTURE_QUEUE_READ = 0
) (
    input wire clk,
    input wire resetn,

    input wire start,
    input wire [31:0] setup_color,
    input wire setup_texture_enable,
    input wire [22:0] setup_pipeline_state,
    input wire [31:0] setup_clear_color,
    input wire [10:0] clip_min_x_abs,
    input wire [10:0] clip_max_x_abs,
    input wire [9:0] clip_min_y_abs,
    input wire [9:0] clip_max_y_abs,
    input wire signed [31:0] setup_a0,
    input wire signed [31:0] setup_b0,
    input wire signed [31:0] setup_c0,
    input wire signed [31:0] setup_a1,
    input wire signed [31:0] setup_b1,
    input wire signed [31:0] setup_c1,
    input wire signed [31:0] setup_a2,
    input wire signed [31:0] setup_b2,
    input wire signed [31:0] setup_c2,
    input wire signed [31:0] setup_z_dx,
    input wire signed [31:0] setup_z_dy,
    input wire signed [31:0] setup_z_c,
    input wire setup_precision_boost,
    input wire setup_color_fractional,
    input wire signed [31:0] setup_u_dx,
    input wire signed [31:0] setup_u_dy,
    input wire signed [31:0] setup_u_c,
    input wire signed [31:0] setup_v_dx,
    input wire signed [31:0] setup_v_dy,
    input wire signed [31:0] setup_v_c,
    input wire signed [31:0] setup_inv_w_dx,
    input wire signed [31:0] setup_inv_w_dy,
    input wire signed [31:0] setup_inv_w_c,
    input wire signed [15:0] setup_color_a_dx,
    input wire signed [15:0] setup_color_a_dy,
    input wire signed [31:0] setup_color_a_c,
    input wire signed [15:0] setup_color_r_dx,
    input wire signed [15:0] setup_color_r_dy,
    input wire signed [31:0] setup_color_r_c,
    input wire signed [15:0] setup_color_g_dx,
    input wire signed [15:0] setup_color_g_dy,
    input wire signed [31:0] setup_color_g_c,
    input wire signed [15:0] setup_color_b_dx,
    input wire signed [15:0] setup_color_b_dy,
    input wire signed [31:0] setup_color_b_c,
    input wire probe_enable,
    input wire [10:0] probe_x,
    input wire [9:0] probe_y,
    input wire [31:0] setup_triangle_index,
    input wire write_watch_enable,
    input wire [1:0] write_watch_bank,
    input wire [5:0] write_watch_addr,
    output reg write_watch_valid,
    output reg [31:0] write_watch_triangle,
    output reg [31:0] write_watch_color,
    output reg [31:0] write_watch_depth,
    output wire [511:0] write_watch_details,
    output reg [31:0] tile_write_triangle,
    input wire [11:0] setup_texture_index,

    output wire texture_req_valid,
    input wire texture_req_ready,
    output wire signed [31:0] texture_req_u0,
    output wire signed [31:0] texture_req_v0,
    output wire signed [31:0] texture_req_u1,
    output wire signed [31:0] texture_req_v1,
    output wire signed [31:0] texture_req_u2,
    output wire signed [31:0] texture_req_v2,
    output wire signed [31:0] texture_req_u3,
    output wire signed [31:0] texture_req_v3,
    output wire [3:0] texture_req_mask,
    input wire texture_rsp_valid,
    input wire texture_rsp_error,
    input wire [31:0] texture_rsp_texel0,
    input wire [31:0] texture_rsp_texel1,
    input wire [31:0] texture_rsp_texel2,
    input wire [31:0] texture_rsp_texel3,
    input wire [31:0] texture_rsp_debug,

    output wire perspective_req_valid,
    input wire perspective_req_ready,
    output wire signed [31:0] perspective_req_u_over_w0,
    output wire signed [31:0] perspective_req_v_over_w0,
    output wire signed [31:0] perspective_req_inv_w0,
    output wire signed [31:0] perspective_req_u_over_w1,
    output wire signed [31:0] perspective_req_v_over_w1,
    output wire signed [31:0] perspective_req_inv_w1,
    output wire signed [31:0] perspective_req_u_over_w2,
    output wire signed [31:0] perspective_req_v_over_w2,
    output wire signed [31:0] perspective_req_inv_w2,
    output wire signed [31:0] perspective_req_u_over_w3,
    output wire signed [31:0] perspective_req_v_over_w3,
    output wire signed [31:0] perspective_req_inv_w3,
    input wire perspective_rsp_valid,
    input wire perspective_rsp_error,
    input wire signed [31:0] perspective_rsp_u0,
    input wire signed [31:0] perspective_rsp_v0,
    input wire signed [31:0] perspective_rsp_u1,
    input wire signed [31:0] perspective_rsp_v1,
    input wire signed [31:0] perspective_rsp_u2,
    input wire signed [31:0] perspective_rsp_v2,
    input wire signed [31:0] perspective_rsp_u3,
    input wire signed [31:0] perspective_rsp_v3,

    output wire [5:0] tile_read_addr0,
    input wire tile_read_valid0,
    input wire signed [31:0] tile_read_depth0,
    input wire [31:0] tile_read_color0,
    output wire [5:0] tile_read_addr1,
    input wire tile_read_valid1,
    input wire signed [31:0] tile_read_depth1,
    input wire [31:0] tile_read_color1,
    output wire [5:0] tile_read_addr2,
    input wire tile_read_valid2,
    input wire signed [31:0] tile_read_depth2,
    input wire [31:0] tile_read_color2,
    output wire [5:0] tile_read_addr3,
    input wire tile_read_valid3,
    input wire signed [31:0] tile_read_depth3,
    input wire [31:0] tile_read_color3,

    output reg tile_write_en0,
    output reg tile_write_depth_en0,
    output reg [5:0] tile_write_addr0,
    output reg signed [31:0] tile_write_depth0,
    output reg [31:0] tile_write_color0,
    output reg tile_write_en1,
    output reg tile_write_depth_en1,
    output reg [5:0] tile_write_addr1,
    output reg signed [31:0] tile_write_depth1,
    output reg [31:0] tile_write_color1,
    output reg tile_write_en2,
    output reg tile_write_depth_en2,
    output reg [5:0] tile_write_addr2,
    output reg signed [31:0] tile_write_depth2,
    output reg [31:0] tile_write_color2,
    output reg tile_write_en3,
    output reg tile_write_depth_en3,
    output reg [5:0] tile_write_addr3,
    output reg signed [31:0] tile_write_depth3,
    output reg [31:0] tile_write_color3,

    output reg probe_result_valid,
    output reg [31:0] probe_result_status,
    output reg probe_result_output_enabled,
    output reg probe_result_textured,
    output reg [1:0] probe_result_pixel,
    output reg [31:0] probe_result_triangle,
    output reg signed [31:0] probe_result_u_over_w,
    output reg signed [31:0] probe_result_v_over_w,
    output reg signed [31:0] probe_result_inv_w,
    output reg signed [31:0] probe_result_u,
    output reg signed [31:0] probe_result_v,
    output reg [31:0] probe_result_texel,
    output reg [31:0] probe_result_primary,
    output reg [31:0] probe_result_destination,
    output reg [31:0] probe_result_final,
    output reg signed [31:0] probe_result_depth,
    output reg [31:0] probe_result_texture_debug,
    output reg [31:0] probe_result_pipeline_state,
    output reg signed [31:0] probe_result_stored_depth,
    output reg [31:0] probe_result_texture_index,
    output reg signed [31:0] probe_result_u_dx,
    output reg signed [31:0] probe_result_u_dy,
    output reg signed [31:0] probe_result_u_c,
    output reg signed [31:0] probe_result_v_dx,
    output reg signed [31:0] probe_result_v_dy,
    output reg signed [31:0] probe_result_v_c,

    output wire [2:0] debug_texture_inflight,
    output reg busy,
    output reg done,
    output reg error
);

    // One-hot control keeps each fixed-function phase local. Binary state
    // bits previously fed several unrelated recurrence-update decoders; the
    // routed 400 MHz design then used those shared decodes as enables for
    // hundreds of payload flops spread across a lane.
    localparam [12:0] ST_IDLE = 13'h0001;
    localparam [12:0] ST_EVAL_MUL = 13'h0002;
    localparam [12:0] ST_EVAL_SUM = 13'h0004;
    localparam [12:0] ST_RUN = 13'h0008;
    // Depth relation is evaluated one clock after quad capture. This keeps
    // the tile-store response and the depth comparison in separate stages.
    localparam [12:0] ST_DEPTH_COMPARE = 13'h0010;
    localparam [12:0] ST_TEX_WAIT = 13'h0020;
    localparam [12:0] ST_FLUSH = 13'h0040;
    localparam [12:0] ST_EVAL_PIPE = 13'h0080;
    localparam [12:0] ST_PERSPECTIVE_START = 13'h0100;
    localparam [12:0] ST_PERSPECTIVE_WAIT = 13'h0200;
    localparam [12:0] ST_QUAD_DISPATCH = 13'h0400;
    localparam [12:0] ST_ROW_INIT = 13'h0800;
    localparam [12:0] ST_PROBE_CONVERT = 13'h1000;
    localparam integer QUAD_QUEUE_DEPTH = 8;
    localparam integer QUAD_QUEUE_PTR_WIDTH = 3;
    localparam integer QUAD_QUEUE_COUNT_WIDTH = 4;
    localparam integer TEXTURE_CONTEXT_COUNT = 4;
    localparam integer TEXTURE_CONTEXT_PTR_WIDTH = 2;
    localparam integer QUAD_META_WIDTH = 395;
    localparam integer QUAD_PROBE_META_WIDTH = 131;
    localparam integer QUAD_PERSPECTIVE_WIDTH = 384;
    // The immutable fragment metadata remains in quad_meta_fifo until TMU
    // issue.  The perspective stage only writes its newly produced UV quad;
    // copying the metadata into a second 651-bit BRAM created a broad,
    // redundant memory network in every lane.
    localparam integer QUAD_TEXTURE_STAGE_WIDTH = 256;

    localparam [31:0] PROBE_STATUS_VALID = 32'h0000_0001;
    localparam [31:0] PROBE_STATUS_OUTPUT_ENABLED = 32'h0000_0002;
    localparam [31:0] PROBE_STATUS_TEXTURED = 32'h0000_0004;
    localparam [31:0] PROBE_STATUS_TILE_DISPATCH = 32'h0002_0000;
    localparam [31:0] PROBE_STATUS_COORDINATE = 32'h0004_0000;
    localparam [31:0] PROBE_STATUS_BOUNDS_PASS = 32'h0008_0000;
    localparam [31:0] PROBE_STATUS_INV_W_PASS = 32'h0010_0000;
    localparam [31:0] PROBE_STATUS_COVERAGE_PASS = 32'h0020_0000;
    localparam [31:0] PROBE_STATUS_DEPTH_PASS = 32'h0040_0000;
    localparam [31:0] PROBE_STATUS_PERSPECTIVE = 32'h0080_0000;
    localparam [31:0] PROBE_STATUS_TEXTURE_RSP = 32'h0100_0000;
    localparam [31:0] PROBE_STATUS_FRAGMENT_OUT = 32'h0200_0000;
    localparam [31:0] PROBE_STATUS_TILE_WRITE = 32'h0400_0000;

    (* fsm_encoding = "one_hot", max_fanout = 64 *) reg [12:0] state;
    // Give each quad bank a local capture-enable cone. A shared capture/reset
    // enable otherwise fans out to more than five hundred payload flops and
    // dominates routing in the placed four-lane design.
    wire overlap_quad_capture;
    wire capture_quad = state == ST_RUN || overlap_quad_capture;
    (* keep = "true", max_fanout = 64 *) wire capture_pending0 =
        capture_quad;
    (* keep = "true", max_fanout = 64 *) wire capture_pending1 =
        capture_quad;
    (* keep = "true", max_fanout = 64 *) wire capture_pending2 =
        capture_quad;
    (* keep = "true", max_fanout = 64 *) wire capture_pending3 =
        capture_quad;
    (* keep = "true", max_fanout = 16 *) wire capture_depth_relation0 =
        state == ST_DEPTH_COMPARE;
    (* keep = "true", max_fanout = 16 *) wire capture_depth_relation1 =
        state == ST_DEPTH_COMPARE;
    (* keep = "true", max_fanout = 16 *) wire capture_depth_relation2 =
        state == ST_DEPTH_COMPARE;
    (* keep = "true", max_fanout = 16 *) wire capture_depth_relation3 =
        state == ST_DEPTH_COMPARE;

    reg [31:0] color_q;
    reg texture_enable_q;
    reg [22:0] pipeline_state_q;
    reg [31:0] clear_color_q;
    reg [10:0] clip_min_x_abs_q;
    reg [10:0] clip_max_x_abs_q;
    reg [9:0] clip_min_y_abs_q;
    reg [9:0] clip_max_y_abs_q;
    reg [6:0] tile_x_upper_q;
    reg [5:0] tile_y_upper_q;
    reg [3:0] clip_min_x_rel_q;
    reg [3:0] clip_min_x_bound_q;
    reg [3:0] clip_max_x_bound_q;
    reg [3:0] clip_min_y_bound_q;
    reg [3:0] clip_max_y_bound_q;

    reg [3:0] scan_x_rel;
    reg [3:0] scan_y_rel;
    wire [10:0] scan_x_abs = {tile_x_upper_q, scan_x_rel};
    wire [9:0] scan_y_abs = {tile_y_upper_q, scan_y_rel};
    // Capture scan progression with the quad payload.  ST_QUAD_DISPATCH can
    // stall behind the downstream queues, so deriving this decision there
    // made the scan counters drive the clock enables of every interpolant.
    (* max_fanout = 32 *) reg quad_advance_x_q;
    (* max_fanout = 32 *) reg quad_advance_y_q;
    // One-cycle action tokens are prepared before the wide recurrence bank
    // consumes them. This keeps FSM decode and queue-capacity comparisons out
    // of the clock enables for the edge, depth, varying, and color registers.
    (* max_fanout = 32 *) reg recurrence_eval_q;
    (* max_fanout = 32 *) reg recurrence_row_init_q;
    (* max_fanout = 32 *) reg recurrence_scan_q;
    (* max_fanout = 32 *) reg recurrence_dispatch_q;

    reg signed [31:0] a0_q;
    reg signed [31:0] b0_q;
    reg signed [31:0] c0_q;
    reg signed [31:0] a1_q;
    reg signed [31:0] b1_q;
    reg signed [31:0] c1_q;
    reg signed [31:0] a2_q;
    reg signed [31:0] b2_q;
    reg signed [31:0] c2_q;
    reg signed [31:0] z_dx_q;
    reg signed [31:0] z_dy_q;
    reg signed [31:0] z_c_q;
    reg signed [31:0] u_dx_q;
    reg precision_boost_q;
    reg color_fractional_q;
    reg signed [31:0] u_dy_q;
    reg signed [31:0] u_c_q;
    reg signed [31:0] v_dx_q;
    reg signed [31:0] v_dy_q;
    reg signed [31:0] v_c_q;
    reg signed [31:0] inv_w_dx_q;
    reg signed [31:0] inv_w_dy_q;
    reg signed [31:0] inv_w_c_q;
    reg signed [15:0] color_a_dx_q;
    reg signed [15:0] color_a_dy_q;
    reg signed [31:0] color_a_c_q;
    reg signed [15:0] color_r_dx_q;
    reg signed [15:0] color_r_dy_q;
    reg signed [31:0] color_r_c_q;
    reg signed [15:0] color_g_dx_q;
    reg signed [15:0] color_g_dy_q;
    reg signed [31:0] color_g_c_q;
    reg signed [15:0] color_b_dx_q;
    reg signed [15:0] color_b_dy_q;
    reg signed [31:0] color_b_c_q;
    reg [31:0] triangle_index_q;
    reg [11:0] texture_index_q;

    wire plane_eval_start = state == ST_EVAL_MUL;
    wire plane_eval_done;
    wire signed [31:0] eval_edge0_start;
    wire signed [31:0] eval_edge1_start;
    wire signed [31:0] eval_edge2_start;
    wire signed [31:0] eval_depth_start;
    wire signed [31:0] eval_u_start;
    wire signed [31:0] eval_v_start;
    wire signed [31:0] eval_inv_w_start;
    wire signed [31:0] eval_color_a_start;
    wire signed [31:0] eval_color_r_start;
    wire signed [31:0] eval_color_g_start;
    wire signed [31:0] eval_color_b_start;

    reg signed [31:0] row_edge0;
    reg signed [31:0] row_edge1;
    reg signed [31:0] row_edge2;
    reg signed [31:0] row_right_edge0;
    reg signed [31:0] row_right_edge1;
    reg signed [31:0] row_right_edge2;
    reg signed [31:0] row_bottom_edge0;
    reg signed [31:0] row_bottom_edge1;
    reg signed [31:0] row_bottom_edge2;
    reg signed [31:0] row_bottom_right_edge0;
    reg signed [31:0] row_bottom_right_edge1;
    reg signed [31:0] row_bottom_right_edge2;
    reg signed [31:0] row_depth;
    reg signed [31:0] row_bottom_depth;
    reg signed [31:0] row_u;
    reg signed [31:0] row_v;
    reg signed [31:0] row_inv_w;
    reg signed [31:0] row_right_inv_w;
    reg signed [31:0] row_bottom_u;
    reg signed [31:0] row_bottom_v;
    reg signed [31:0] row_bottom_inv_w;
    reg signed [31:0] row_bottom_right_inv_w;
    reg signed [31:0] row_color_a;
    reg signed [31:0] row_color_r;
    reg signed [31:0] row_color_g;
    reg signed [31:0] row_color_b;
    reg signed [31:0] row_bottom_color_a;
    reg signed [31:0] row_bottom_color_r;
    reg signed [31:0] row_bottom_color_g;
    reg signed [31:0] row_bottom_color_b;
    reg signed [31:0] cur_edge0;
    reg signed [31:0] cur_edge1;
    reg signed [31:0] cur_edge2;
    reg signed [31:0] cur_right_edge0;
    reg signed [31:0] cur_right_edge1;
    reg signed [31:0] cur_right_edge2;
    reg signed [31:0] cur_bottom_edge0;
    reg signed [31:0] cur_bottom_edge1;
    reg signed [31:0] cur_bottom_edge2;
    reg signed [31:0] cur_bottom_right_edge0;
    reg signed [31:0] cur_bottom_right_edge1;
    reg signed [31:0] cur_bottom_right_edge2;
    reg signed [31:0] cur_depth;
    reg signed [31:0] cur_bottom_depth;
    reg signed [31:0] cur_u;
    reg signed [31:0] cur_v;
    reg signed [31:0] cur_inv_w;
    reg signed [31:0] cur_right_inv_w;
    reg signed [31:0] cur_bottom_u;
    reg signed [31:0] cur_bottom_v;
    reg signed [31:0] cur_bottom_inv_w;
    reg signed [31:0] cur_bottom_right_inv_w;
    reg signed [31:0] cur_color_a;
    reg signed [31:0] cur_color_r;
    reg signed [31:0] cur_color_g;
    reg signed [31:0] cur_color_b;
    reg signed [31:0] cur_bottom_color_a;
    reg signed [31:0] cur_bottom_color_r;
    reg signed [31:0] cur_bottom_color_g;
    reg signed [31:0] cur_bottom_color_b;

    // Raster recurrence payload is initialized by ST_EVAL_SUM/ST_ROW_INIT
    // before ST_RUN can observe it. Its reset-independent process appears
    // below the pending depth-capture registers.

    reg pending_write_en0;
    reg pending_inv_w_pass0;
    reg pending_write_depth_en0;
    reg [5:0] pending_write_addr0;
    reg signed [31:0] pending_write_depth0;
    reg pending_write_en1;
    reg pending_inv_w_pass1;
    reg pending_write_depth_en1;
    reg [5:0] pending_write_addr1;
    reg signed [31:0] pending_write_depth1;
    reg pending_write_en2;
    reg pending_inv_w_pass2;
    reg pending_write_depth_en2;
    reg [5:0] pending_write_addr2;
    reg signed [31:0] pending_write_depth2;
    reg pending_write_en3;
    reg pending_inv_w_pass3;
    reg pending_write_depth_en3;
    reg [5:0] pending_write_addr3;
    reg signed [31:0] pending_write_depth3;
    // Coverage is stable after quad capture. Capture its aggregate in the
    // depth-compare cycle so pixel coverage never drives the wide recurrence
    // bank clock enables during ST_QUAD_DISPATCH.
    (* keep = "true", max_fanout = 32 *)
    reg pending_quad_coverage_nonempty_q;
    reg [31:0] pending_destination_color0;
    reg [31:0] pending_destination_color1;
    reg [31:0] pending_destination_color2;
    reg [31:0] pending_destination_color3;
    reg signed [31:0] pending_destination_depth0;
    reg signed [31:0] pending_destination_depth1;
    reg signed [31:0] pending_destination_depth2;
    reg signed [31:0] pending_destination_depth3;
    reg [3:0] pending_depth_high_less;
    reg [3:0] pending_depth_high_equal;
    reg [3:0] pending_depth_low_less;
    reg [3:0] pending_depth_low_equal;
    reg [31:0] pending_primary_color0;
    reg [31:0] pending_primary_color2;
    wire [31:0] pending_primary_color1;
    wire [31:0] pending_primary_color3;
    reg signed [31:0] pending_right_color_a;
    reg signed [31:0] pending_right_color_r;
    reg signed [31:0] pending_right_color_g;
    reg signed [31:0] pending_right_color_b;
    reg signed [31:0] pending_bottom_right_color_a;
    reg signed [31:0] pending_bottom_right_color_r;
    reg signed [31:0] pending_bottom_right_color_g;
    reg signed [31:0] pending_bottom_right_color_b;
    reg pending_probe_valid;
    reg [1:0] pending_probe_pixel;
    reg signed [31:0] pending_probe_u_over_w;
    reg signed [31:0] pending_probe_v_over_w;
    reg signed [31:0] pending_probe_inv_w;
    reg signed [31:0] pending_probe_u_over_w_raw;
    reg signed [31:0] pending_probe_v_over_w_raw;
    reg signed [31:0] pending_probe_inv_w_raw;
    reg [31:0] pending_probe_triangle;
    // Only pending_coordinate_probe_valid makes this diagnostic payload
    // visible, so the payload itself does not need reset routing.
    reg pending_coordinate_probe_valid;
    reg [31:0] pending_coordinate_probe_status;
    reg [1:0] pending_coordinate_probe_pixel;
    reg pending_coordinate_probe_bounds_pass;
    reg pending_coordinate_probe_depth_pass_q;

    // The early-Z result and all queue payloads cross a register boundary
    // before driving the wide quad FIFOs. The commit overlaps the next
    // ST_RUN cycle, so this cuts the high-fanout FIFO WE path without reducing
    // the one-quad-per-two-GPU-clocks issue rate.
    (* max_fanout = 32 *) reg quad_commit_valid;
    reg [QUAD_PERSPECTIVE_WIDTH-1:0] quad_commit_perspective;
    reg [QUAD_META_WIDTH-1:0] quad_commit_meta;
    reg [QUAD_PROBE_META_WIDTH-1:0] quad_commit_probe;

    // The three widest quad queues use BRAM to keep the four-lane design below
    // the CLB packing limit.  Narrow probe/context queues remain local LUTRAM.
    (* ram_style = "block" *)
    reg [QUAD_PERSPECTIVE_WIDTH-1:0]
        quad_perspective_fifo [0:QUAD_QUEUE_DEPTH-1];
    (* ram_style = "block" *)
    reg [QUAD_META_WIDTH-1:0]
        quad_meta_fifo [0:QUAD_QUEUE_DEPTH-1];
    (* ram_style = "distributed" *)
    reg [QUAD_PROBE_META_WIDTH-1:0]
        quad_probe_fifo [0:QUAD_QUEUE_DEPTH-1];
    (* ram_style = "block" *)
    reg [QUAD_TEXTURE_STAGE_WIDTH-1:0]
        quad_texture_stage_fifo [0:QUAD_QUEUE_DEPTH-1];
    reg [QUAD_PERSPECTIVE_WIDTH-1:0] perspective_issue_data;
    reg [QUAD_QUEUE_PTR_WIDTH-1:0] perspective_issue_data_ptr;
    reg perspective_issue_data_valid;
    // Keep the response metadata capture as a real FF boundary.  Without this
    // attribute Vivado merges it with the two diagnostic payload stages into
    // an SRL, exposing the distributed-RAM address path to the report bank.
    (* shreg_extract = "no", max_fanout = 32 *)
    reg [QUAD_PROBE_META_WIDTH-1:0] perspective_rsp_probe;
    reg [QUAD_TEXTURE_STAGE_WIDTH-1:0] perspective_commit_data;
    reg [QUAD_QUEUE_PTR_WIDTH-1:0] perspective_commit_ptr;
    (* max_fanout = 16 *) reg perspective_commit_valid;
    reg [QUAD_TEXTURE_STAGE_WIDTH-1:0] texture_issue_data;
    reg [QUAD_META_WIDTH-1:0] texture_issue_meta_data;
    reg [QUAD_PROBE_META_WIDTH-1:0] texture_issue_probe_data;
    reg [QUAD_QUEUE_PTR_WIDTH-1:0] texture_issue_data_ptr;
    reg texture_issue_data_valid;
    reg [QUAD_QUEUE_PTR_WIDTH-1:0] quad_alloc_ptr;
    reg [QUAD_QUEUE_PTR_WIDTH-1:0] perspective_issue_ptr;
    reg [QUAD_QUEUE_PTR_WIDTH-1:0] perspective_rsp_ptr;
    reg [QUAD_QUEUE_PTR_WIDTH-1:0] texture_issue_ptr;
    (* ram_style = "distributed" *)
    reg [QUAD_META_WIDTH-1:0]
        texture_meta_fifo [0:TEXTURE_CONTEXT_COUNT-1];
    (* ram_style = "distributed" *)
    reg [QUAD_PROBE_META_WIDTH-1:0]
        texture_probe_meta_fifo [0:TEXTURE_CONTEXT_COUNT-1];
    reg signed [31:0]
        texture_probe_u_fifo [0:TEXTURE_CONTEXT_COUNT-1];
    reg signed [31:0]
        texture_probe_v_fifo [0:TEXTURE_CONTEXT_COUNT-1];
    // Register the accepted TMU request before it drives the wide metadata
    // memories.  Capturing the payload unconditionally keeps the acceptance
    // handshake off the payload-register clock enables; only this one-bit
    // pipeline token fans out to the metadata FIFO write enables.
    (* max_fanout = 32 *) reg texture_meta_commit_valid;
    reg [QUAD_META_WIDTH-1:0] texture_meta_commit_data;
    reg [QUAD_PROBE_META_WIDTH-1:0] texture_probe_meta_commit_data;
    reg signed [31:0] texture_probe_u_commit_data;
    reg signed [31:0] texture_probe_v_commit_data;
    reg [TEXTURE_CONTEXT_PTR_WIDTH-1:0] texture_meta_write_ptr;
    reg [TEXTURE_CONTEXT_PTR_WIDTH-1:0] texture_meta_read_ptr;
    reg [TEXTURE_CONTEXT_PTR_WIDTH:0] texture_meta_committed_count;
    reg [QUAD_QUEUE_COUNT_WIDTH-1:0] quad_total_count;
    reg [QUAD_QUEUE_COUNT_WIDTH-1:0] perspective_wait_count;
    reg [QUAD_QUEUE_COUNT_WIDTH-1:0] perspective_inflight_count;
    reg [QUAD_QUEUE_COUNT_WIDTH-1:0] texture_ready_count;
    reg [QUAD_QUEUE_COUNT_WIDTH-1:0] texture_inflight_count;
    reg [4:0] fragment_inflight_count;
    reg dispatch_probe_eval_pending;
    reg dispatch_probe_pending;
    reg probe_pending_textured;
    reg [1:0] probe_pending_pixel;
    reg [31:0] probe_pending_triangle;
    reg signed [31:0] probe_pending_u_over_w;
    reg signed [31:0] probe_pending_v_over_w;
    reg signed [31:0] probe_pending_inv_w;
    reg signed [31:0] probe_pending_u;
    reg signed [31:0] probe_pending_v;
    reg [31:0] probe_pending_texel;
    reg [31:0] probe_pending_primary;
    reg [31:0] probe_pending_destination;
    reg signed [31:0] probe_pending_depth;
    reg [31:0] probe_pending_texture_debug;
    reg perspective_probe_report_pending;
    reg [1:0] perspective_probe_report_pixel;
    reg [31:0] perspective_probe_report_triangle;
    reg signed [31:0] perspective_probe_report_u_over_w;
    reg signed [31:0] perspective_probe_report_v_over_w;
    reg signed [31:0] perspective_probe_report_inv_w;
    reg signed [31:0] perspective_probe_report_u;
    reg signed [31:0] perspective_probe_report_v;
    reg texture_probe_report_pending;
    reg probe_event_perspective;
    reg probe_event_coordinate;
    reg [1:0] perspective_probe_event_pixel;
    reg [31:0] perspective_probe_event_triangle;
    reg signed [31:0] perspective_probe_event_u_over_w;
    reg signed [31:0] perspective_probe_event_v_over_w;
    reg signed [31:0] perspective_probe_event_inv_w;
    reg signed [31:0] perspective_probe_event_u;
    reg signed [31:0] perspective_probe_event_v;
    reg probe_capture_valid;
    reg probe_capture_textured;
    reg [1:0] probe_capture_pixel;
    reg [31:0] probe_capture_triangle;
    reg signed [31:0] probe_capture_u_over_w;
    reg signed [31:0] probe_capture_v_over_w;
    reg signed [31:0] probe_capture_inv_w;
    reg signed [31:0] probe_capture_u;
    reg signed [31:0] probe_capture_v;
    reg [31:0] probe_capture_texel0;
    reg [31:0] probe_capture_texel1;
    reg [31:0] probe_capture_texel2;
    reg [31:0] probe_capture_texel3;
    reg [31:0] probe_capture_primary0;
    reg [31:0] probe_capture_primary1;
    reg [31:0] probe_capture_primary2;
    reg [31:0] probe_capture_primary3;
    reg [31:0] probe_capture_destination0;
    reg [31:0] probe_capture_destination1;
    reg [31:0] probe_capture_destination2;
    reg [31:0] probe_capture_destination3;
    reg signed [31:0] probe_capture_depth0;
    reg signed [31:0] probe_capture_depth1;
    reg signed [31:0] probe_capture_depth2;
    reg signed [31:0] probe_capture_depth3;
    reg [31:0] probe_capture_texture_debug;

    function compare_depth_relation;
        input [2:0] compare_code;
        input high_less;
        input high_equal;
        input low_less;
        input low_equal;
        reg incoming_less;
        reg incoming_equal;
        begin
            incoming_less = high_less || (high_equal && low_less);
            incoming_equal = high_equal && low_equal;
            case (compare_code)
                3'd0: compare_depth_relation = 1'b0;
                3'd1: compare_depth_relation = incoming_less;
                3'd2: compare_depth_relation = incoming_equal;
                3'd3: compare_depth_relation =
                    incoming_less || incoming_equal;
                3'd4: compare_depth_relation =
                    !incoming_less && !incoming_equal;
                3'd5: compare_depth_relation = !incoming_equal;
                3'd6: compare_depth_relation = !incoming_less;
                default: compare_depth_relation = 1'b1;
            endcase
        end
    endfunction

    // Capture the tile-store response before the four parallel depth relations.
    // Dispatch selects the configured relation while the next quad may enter
    // the pending bank on the same edge.
    wire pending_coverage_en0 =
        pending_write_en0 && pending_inv_w_pass0;
    wire pending_coverage_en1 =
        pending_write_en1 && pending_inv_w_pass1;
    wire pending_coverage_en2 =
        pending_write_en2 && pending_inv_w_pass2;
    wire pending_coverage_en3 =
        pending_write_en3 && pending_inv_w_pass3;
    wire pending_fragment_en0 = pending_coverage_en0 &&
        (!pipeline_state_q[0] ||
         compare_depth_relation(
             pipeline_state_q[6:4],
             pending_depth_high_less[0], pending_depth_high_equal[0],
             pending_depth_low_less[0], pending_depth_low_equal[0]));
    wire pending_fragment_en1 = pending_coverage_en1 &&
        (!pipeline_state_q[0] ||
         compare_depth_relation(
             pipeline_state_q[6:4],
             pending_depth_high_less[1], pending_depth_high_equal[1],
             pending_depth_low_less[1], pending_depth_low_equal[1]));
    wire pending_fragment_en2 = pending_coverage_en2 &&
        (!pipeline_state_q[0] ||
         compare_depth_relation(
             pipeline_state_q[6:4],
             pending_depth_high_less[2], pending_depth_high_equal[2],
             pending_depth_low_less[2], pending_depth_low_equal[2]));
    wire pending_fragment_en3 = pending_coverage_en3 &&
        (!pipeline_state_q[0] ||
         compare_depth_relation(
             pipeline_state_q[6:4],
             pending_depth_high_less[3], pending_depth_high_equal[3],
             pending_depth_low_less[3], pending_depth_low_equal[3]));

    wire [QUAD_META_WIDTH-1:0] pending_quad_meta = {
        pending_primary_color3,
        pending_primary_color2,
        pending_primary_color1,
        pending_primary_color0,
        pending_destination_color3,
        pending_destination_color2,
        pending_destination_color1,
        pending_destination_color0,
        pending_write_depth3,
        pending_write_depth2,
        pending_write_depth1,
        pending_write_depth0,
        pending_write_addr0,
        pending_write_depth_en0,
        pending_fragment_en3,
        pending_fragment_en2,
        pending_fragment_en1,
        pending_fragment_en0
    };
    wire [QUAD_PROBE_META_WIDTH-1:0] pending_quad_probe = {
        pending_probe_triangle,
        pending_probe_inv_w,
        pending_probe_v_over_w,
        pending_probe_u_over_w,
        pending_probe_pixel,
        pending_probe_valid
    };
    wire [QUAD_META_WIDTH-1:0] texture_issue_meta =
        texture_issue_meta_data;
    wire texture_meta_bypass =
        texture_meta_committed_count == 0 && texture_meta_commit_valid;
    wire [QUAD_META_WIDTH-1:0] texture_rsp_meta =
        texture_meta_bypass ? texture_meta_commit_data :
                              texture_meta_fifo[texture_meta_read_ptr];
    wire [QUAD_PROBE_META_WIDTH-1:0] texture_rsp_probe =
        texture_meta_bypass ? texture_probe_meta_commit_data :
                              texture_probe_meta_fifo[texture_meta_read_ptr];
    wire signed [31:0] texture_issue_u0 =
        texture_issue_data[31:0];
    wire signed [31:0] texture_issue_v0 =
        texture_issue_data[63:32];
    wire signed [31:0] texture_issue_u1 =
        texture_issue_data[95:64];
    wire signed [31:0] texture_issue_v1 =
        texture_issue_data[127:96];
    wire signed [31:0] texture_issue_u2 =
        texture_issue_data[159:128];
    wire signed [31:0] texture_issue_v2 =
        texture_issue_data[191:160];
    wire signed [31:0] texture_issue_u3 =
        texture_issue_data[223:192];
    wire signed [31:0] texture_issue_v3 =
        texture_issue_data[255:224];

    wire [3:0] texture_meta_enable = texture_rsp_meta[3:0];
    wire texture_meta_depth_enable = texture_rsp_meta[4];
    wire [5:0] texture_meta_addr = texture_rsp_meta[10:5];
    wire signed [31:0] texture_meta_depth0 = texture_rsp_meta[42:11];
    wire signed [31:0] texture_meta_depth1 = texture_rsp_meta[74:43];
    wire signed [31:0] texture_meta_depth2 = texture_rsp_meta[106:75];
    wire signed [31:0] texture_meta_depth3 = texture_rsp_meta[138:107];
    wire [31:0] texture_meta_destination0 = texture_rsp_meta[170:139];
    wire [31:0] texture_meta_destination1 = texture_rsp_meta[202:171];
    wire [31:0] texture_meta_destination2 = texture_rsp_meta[234:203];
    wire [31:0] texture_meta_destination3 = texture_rsp_meta[266:235];
    wire [31:0] texture_meta_primary0 = texture_rsp_meta[298:267];
    wire [31:0] texture_meta_primary1 = texture_rsp_meta[330:299];
    wire [31:0] texture_meta_primary2 = texture_rsp_meta[362:331];
    wire [31:0] texture_meta_primary3 = texture_rsp_meta[394:363];
    wire texture_meta_probe_valid = texture_rsp_probe[0];
    wire [1:0] texture_meta_probe_pixel = texture_rsp_probe[2:1];
    wire signed [31:0] texture_meta_probe_u_over_w =
        texture_rsp_probe[34:3];
    wire signed [31:0] texture_meta_probe_v_over_w =
        texture_rsp_probe[66:35];
    wire signed [31:0] texture_meta_probe_inv_w =
        texture_rsp_probe[98:67];
    wire [31:0] texture_meta_probe_triangle =
        texture_rsp_probe[130:99];
    wire [1:0] texture_issue_probe_pixel =
        texture_issue_probe_data[2:1];
    wire signed [31:0] texture_issue_probe_u =
        texture_issue_probe_pixel == 2'd0 ?
            texture_issue_u0 :
        texture_issue_probe_pixel == 2'd1 ?
            texture_issue_u1 :
        texture_issue_probe_pixel == 2'd2 ?
            texture_issue_u2 :
            texture_issue_u3;
    wire signed [31:0] texture_issue_probe_v =
        texture_issue_probe_pixel == 2'd0 ?
            texture_issue_v0 :
        texture_issue_probe_pixel == 2'd1 ?
            texture_issue_v1 :
        texture_issue_probe_pixel == 2'd2 ?
            texture_issue_v2 :
            texture_issue_v3;

    wire perspective_meta_probe_valid = perspective_rsp_probe[0];
    wire [1:0] perspective_meta_probe_pixel =
        perspective_rsp_probe[2:1];
    wire signed [31:0] perspective_meta_probe_u_over_w =
        perspective_rsp_probe[34:3];
    wire signed [31:0] perspective_meta_probe_v_over_w =
        perspective_rsp_probe[66:35];
    wire signed [31:0] perspective_meta_probe_inv_w =
        perspective_rsp_probe[98:67];
    wire [31:0] perspective_meta_probe_triangle =
        perspective_rsp_probe[130:99];

    mygpu_plane_start_evaluator plane_start_evaluator (
        .clk(clk),
        .resetn(resetn),
        .start(plane_eval_start),
        .x(scan_x_abs),
        .y(scan_y_abs),
        .edge0_dx(a0_q), .edge0_dy(b0_q), .edge0_c(c0_q),
        .edge1_dx(a1_q), .edge1_dy(b1_q), .edge1_c(c1_q),
        .edge2_dx(a2_q), .edge2_dy(b2_q), .edge2_c(c2_q),
        .depth_dx(z_dx_q), .depth_dy(z_dy_q), .depth_c(z_c_q),
        .u_dx(u_dx_q), .u_dy(u_dy_q), .u_c(u_c_q),
        .v_dx(v_dx_q), .v_dy(v_dy_q), .v_c(v_c_q),
        .inv_w_dx(inv_w_dx_q), .inv_w_dy(inv_w_dy_q),
        .inv_w_c(inv_w_c_q),
        .color_a_dx({{16{color_a_dx_q[15]}}, color_a_dx_q}),
        .color_a_dy({{16{color_a_dy_q[15]}}, color_a_dy_q}),
        .color_a_c(color_a_c_q),
        .color_r_dx({{16{color_r_dx_q[15]}}, color_r_dx_q}),
        .color_r_dy({{16{color_r_dy_q[15]}}, color_r_dy_q}),
        .color_r_c(color_r_c_q),
        .color_g_dx({{16{color_g_dx_q[15]}}, color_g_dx_q}),
        .color_g_dy({{16{color_g_dy_q[15]}}, color_g_dy_q}),
        .color_g_c(color_g_c_q),
        .color_b_dx({{16{color_b_dx_q[15]}}, color_b_dx_q}),
        .color_b_dy({{16{color_b_dy_q[15]}}, color_b_dy_q}),
        .color_b_c(color_b_c_q),
        .edge0_start(eval_edge0_start),
        .edge1_start(eval_edge1_start),
        .edge2_start(eval_edge2_start),
        .depth_start(eval_depth_start),
        .u_start(eval_u_start),
        .v_start(eval_v_start),
        .inv_w_start(eval_inv_w_start),
        .color_a_start(eval_color_a_start),
        .color_r_start(eval_color_r_start),
        .color_g_start(eval_color_g_start),
        .color_b_start(eval_color_b_start),
        .busy(),
        .done(plane_eval_done)
    );

    // Raster traversal is tile-local. The tile is 16x16 and aligned to 16,
    // so absolute coordinates are reconstructed by concatenation only where
    // plane setup or diagnostics need them. This keeps the hot scan feedback
    // path four bits wide instead of routing 11-bit absolute counters.
    wire [4:0] scan_x_rel_plus2 = {1'b0, scan_x_rel} + 5'd2;
    wire [4:0] scan_y_rel_plus2 = {1'b0, scan_y_rel} + 5'd2;
    wire quad_has_next_x =
        scan_x_rel_plus2 <= {1'b0, clip_max_x_bound_q};
    wire quad_has_next_y =
        scan_y_rel_plus2 <= {1'b0, clip_max_y_bound_q};
    wire [3:0] clip_min_x_rel_even = {clip_min_x_abs[3:1], 1'b0};
    wire [3:0] clip_min_y_rel_even = {clip_min_y_abs[3:1], 1'b0};
    wire [3:0] scan_x_rel_next = scan_x_rel + 4'd1;
    wire [3:0] scan_y_rel_next = scan_y_rel + 4'd1;
    wire [4:0] pixel_x0_rel = {1'b0, scan_x_rel};
    wire [4:0] pixel_x1_rel = {1'b0, scan_x_rel_next};
    wire [4:0] pixel_y0_rel = {1'b0, scan_y_rel};
    wire [4:0] pixel_y1_rel = {1'b0, scan_y_rel_next};
    wire [11:0] pixel_x0_abs = {1'b0, tile_x_upper_q, scan_x_rel};
    wire [11:0] pixel_x1_abs =
        {1'b0, tile_x_upper_q, scan_x_rel_next};
    wire [10:0] pixel_y0_abs = {1'b0, tile_y_upper_q, scan_y_rel};
    wire [10:0] pixel_y1_abs =
        {1'b0, tile_y_upper_q, scan_y_rel_next};
    wire [5:0] quad_bank_addr = {scan_y_rel[3:1], scan_x_rel[3:1]};
    wire prefetch_advance_x = quad_has_next_x;
    wire prefetch_advance_y = quad_has_next_y;
    wire [3:0] next_quad_x_rel = prefetch_advance_x ?
        scan_x_rel + 4'd2 : clip_min_x_rel_q;
    wire [3:0] next_quad_y_rel = prefetch_advance_x ?
        scan_y_rel : scan_y_rel + 4'd2;
    wire [5:0] next_quad_bank_addr = {
        next_quad_y_rel[3:1], next_quad_x_rel[3:1]
    };
    wire prefetch_next_quad =
        TILE_READ_LATENCY != 0 &&
        // Scan moves ahead in DEPTH_COMPARE. During a stalled dispatch or
        // probe conversion, hold that current lookahead address. Fetch its
        // successor only when capture/dispatch can make progress, leaving
        // two clocks for the registered address and synchronous BRAM read.
        (state == ST_RUN || state == ST_DEPTH_COMPARE ||
         (state == ST_QUAD_DISPATCH && recurrence_dispatch_q)) &&
        (prefetch_advance_x || prefetch_advance_y);
    wire [5:0] tile_read_addr_next =
        prefetch_next_quad ? next_quad_bank_addr : quad_bank_addr;
    wire pixel0_valid =
        pixel_x0_rel >= {1'b0, clip_min_x_bound_q} &&
        pixel_x0_rel <= {1'b0, clip_max_x_bound_q} &&
        pixel_y0_rel >= {1'b0, clip_min_y_bound_q} &&
        pixel_y0_rel <= {1'b0, clip_max_y_bound_q};
    wire pixel1_valid =
        pixel_x1_rel >= {1'b0, clip_min_x_bound_q} &&
        pixel_x1_rel <= {1'b0, clip_max_x_bound_q} &&
        pixel_y0_rel >= {1'b0, clip_min_y_bound_q} &&
        pixel_y0_rel <= {1'b0, clip_max_y_bound_q};
    wire pixel2_valid =
        pixel_x0_rel >= {1'b0, clip_min_x_bound_q} &&
        pixel_x0_rel <= {1'b0, clip_max_x_bound_q} &&
        pixel_y1_rel >= {1'b0, clip_min_y_bound_q} &&
        pixel_y1_rel <= {1'b0, clip_max_y_bound_q};
    wire pixel3_valid =
        pixel_x1_rel >= {1'b0, clip_min_x_bound_q} &&
        pixel_x1_rel <= {1'b0, clip_max_x_bound_q} &&
        pixel_y1_rel >= {1'b0, clip_min_y_bound_q} &&
        pixel_y1_rel <= {1'b0, clip_max_y_bound_q};
    wire signed [31:0] cur_edge0_next = cur_right_edge0;
    wire signed [31:0] cur_edge1_next = cur_right_edge1;
    wire signed [31:0] cur_edge2_next = cur_right_edge2;
    wire signed [31:0] cur_depth_next = cur_depth + z_dx_q;
    wire signed [31:0] color_a_dx_ext =
        {{16{color_a_dx_q[15]}}, color_a_dx_q};
    wire signed [31:0] color_a_dy_ext =
        {{16{color_a_dy_q[15]}}, color_a_dy_q};
    wire signed [31:0] color_r_dx_ext =
        {{16{color_r_dx_q[15]}}, color_r_dx_q};
    wire signed [31:0] color_r_dy_ext =
        {{16{color_r_dy_q[15]}}, color_r_dy_q};
    wire signed [31:0] color_g_dx_ext =
        {{16{color_g_dx_q[15]}}, color_g_dx_q};
    wire signed [31:0] color_g_dy_ext =
        {{16{color_g_dy_q[15]}}, color_g_dy_q};
    wire signed [31:0] color_b_dx_ext =
        {{16{color_b_dx_q[15]}}, color_b_dx_q};
    wire signed [31:0] color_b_dy_ext =
        {{16{color_b_dy_q[15]}}, color_b_dy_q};
    wire signed [31:0] a0_step2 = {a0_q[30:0], 1'b0};
    wire signed [31:0] a1_step2 = {a1_q[30:0], 1'b0};
    wire signed [31:0] a2_step2 = {a2_q[30:0], 1'b0};
    wire signed [31:0] b0_step2 = {b0_q[30:0], 1'b0};
    wire signed [31:0] b1_step2 = {b1_q[30:0], 1'b0};
    wire signed [31:0] b2_step2 = {b2_q[30:0], 1'b0};
    wire signed [31:0] z_dx_step2 = {z_dx_q[30:0], 1'b0};
    wire signed [31:0] z_dy_step2 = {z_dy_q[30:0], 1'b0};
    wire signed [31:0] u_dx_step2 = {u_dx_q[30:0], 1'b0};
    wire signed [31:0] u_dy_step2 = {u_dy_q[30:0], 1'b0};
    wire signed [31:0] v_dx_step2 = {v_dx_q[30:0], 1'b0};
    wire signed [31:0] v_dy_step2 = {v_dy_q[30:0], 1'b0};
    wire signed [31:0] inv_w_dx_step2 = {inv_w_dx_q[30:0], 1'b0};
    wire signed [31:0] inv_w_dy_step2 = {inv_w_dy_q[30:0], 1'b0};
    wire signed [31:0] color_a_dx_step2 =
        {color_a_dx_ext[30:0], 1'b0};
    wire signed [31:0] color_a_dy_step2 =
        {color_a_dy_ext[30:0], 1'b0};
    wire signed [31:0] color_r_dx_step2 =
        {color_r_dx_ext[30:0], 1'b0};
    wire signed [31:0] color_r_dy_step2 =
        {color_r_dy_ext[30:0], 1'b0};
    wire signed [31:0] color_g_dx_step2 =
        {color_g_dx_ext[30:0], 1'b0};
    wire signed [31:0] color_g_dy_step2 =
        {color_g_dy_ext[30:0], 1'b0};
    wire signed [31:0] color_b_dx_step2 =
        {color_b_dx_ext[30:0], 1'b0};
    wire signed [31:0] color_b_dy_step2 =
        {color_b_dy_ext[30:0], 1'b0};
    wire signed [31:0] cur_u_next = cur_u + u_dx_q;
    wire signed [31:0] cur_v_next = cur_v + v_dx_q;
    // Keep the right-column reciprocal W as recurrence state. This removes
    // a carry chain from the 400 MHz coverage-to-perspective boundary.
    wire signed [31:0] cur_inv_w_next = cur_right_inv_w;
    wire signed [31:0] cur_color_a_next =
        cur_color_a + color_a_dx_ext;
    wire signed [31:0] cur_color_r_next =
        cur_color_r + color_r_dx_ext;
    wire signed [31:0] cur_color_g_next =
        cur_color_g + color_g_dx_ext;
    wire signed [31:0] cur_color_b_next =
        cur_color_b + color_b_dx_ext;
    // Keep the second scanline's edge values as recurrence registers.  A 2x2
    // quad then needs at most one edge add before its coverage comparators;
    // recomputing cur_edge + b + a formed the dominant 400 MHz carry chain.
    wire signed [31:0] bottom_edge0 = cur_bottom_edge0;
    wire signed [31:0] bottom_edge1 = cur_bottom_edge1;
    wire signed [31:0] bottom_edge2 = cur_bottom_edge2;
    wire signed [31:0] bottom_depth = cur_bottom_depth;
    wire signed [31:0] bottom_u = cur_bottom_u;
    wire signed [31:0] bottom_v = cur_bottom_v;
    wire signed [31:0] bottom_inv_w = cur_bottom_inv_w;
    wire signed [31:0] bottom_color_a = cur_bottom_color_a;
    wire signed [31:0] bottom_color_r = cur_bottom_color_r;
    wire signed [31:0] bottom_color_g = cur_bottom_color_g;
    wire signed [31:0] bottom_color_b = cur_bottom_color_b;
    wire signed [31:0] bottom_edge0_next = cur_bottom_right_edge0;
    wire signed [31:0] bottom_edge1_next = cur_bottom_right_edge1;
    wire signed [31:0] bottom_edge2_next = cur_bottom_right_edge2;
    wire signed [31:0] bottom_depth_next = bottom_depth + z_dx_q;
    wire signed [31:0] bottom_u_next = bottom_u + u_dx_q;
    wire signed [31:0] bottom_v_next = bottom_v + v_dx_q;
    wire signed [31:0] bottom_inv_w_next = cur_bottom_right_inv_w;
    wire signed [31:0] bottom_color_a_next =
        bottom_color_a + color_a_dx_ext;
    wire signed [31:0] bottom_color_r_next =
        bottom_color_r + color_r_dx_ext;
    wire signed [31:0] bottom_color_g_next =
        bottom_color_g + color_g_dx_ext;
    wire signed [31:0] bottom_color_b_next =
        bottom_color_b + color_b_dx_ext;

    localparam signed [32:0] VARYING_ROUND_BIAS =
        (33'sd1 << VARYING_FRACTION_BITS) >>> 1;
    localparam signed [32:0] VARYING_NEGATIVE_BIAS =
        VARYING_ROUND_BIAS - 33'sd1;
    localparam signed [32:0] BOOSTED_ROUND_BIAS =
        (33'sd1 << (VARYING_FRACTION_BITS + 8)) >>> 1;

    function signed [31:0] varying_to_native;
        input signed [31:0] value;
        reg signed [32:0] biased_value;
        begin
            if (EXTRA_PRECISION != 0 && precision_boost_q) begin
                biased_value = $signed({value[31], value}) +
                    (value[31] ? BOOSTED_ROUND_BIAS - 33'sd1 :
                                BOOSTED_ROUND_BIAS);
                varying_to_native =
                    biased_value >>> (VARYING_FRACTION_BITS + 8);
            end else if (VARYING_FRACTION_BITS == 0) begin
                varying_to_native = value;
            end else begin
                // Round to nearest with ties away from zero.  The old
                // abs/add/negate form required three serial carry chains;
                // the sign-dependent bias plus arithmetic shift is exactly
                // equivalent and needs only one adder.
                biased_value = $signed({value[31], value}) +
                    (value[31] ? VARYING_NEGATIVE_BIAS :
                                 VARYING_ROUND_BIAS);
                varying_to_native =
                    biased_value >>> VARYING_FRACTION_BITS;
            end
        end
    endfunction

    function [7:0] clamp_color_channel;
        input signed [31:0] value;
        input fractional;
        reg signed [31:0] integer_value;
        begin
            // Q8 setup already includes the half-unit rounding bias in C.
            // Retain all fractional bits during interpolation and convert
            // only here, after the current pixel's complete plane evaluation.
            integer_value = fractional ? (value >>> 8) : value;
            if (integer_value < 32'sd0)
                clamp_color_channel = 8'd0;
            else if (integer_value > 32'sd255)
                clamp_color_channel = 8'd255;
            else
                clamp_color_channel = integer_value[7:0];
        end
    endfunction

    // The right-hand pixels need an X interpolant add before color clamping.
    // Register that add at quad capture and clamp while the quad is
    // already in ST_QUAD_DISPATCH. This splits the carry chains without adding
    // another raster state or reducing quad issue throughput.
    assign pending_primary_color1 = {
        clamp_color_channel(pending_right_color_a, color_fractional_q),
        clamp_color_channel(pending_right_color_r, color_fractional_q),
        clamp_color_channel(pending_right_color_g, color_fractional_q),
        clamp_color_channel(pending_right_color_b, color_fractional_q)
    };
    assign pending_primary_color3 = {
        clamp_color_channel(pending_bottom_right_color_a, color_fractional_q),
        clamp_color_channel(pending_bottom_right_color_r, color_fractional_q),
        clamp_color_channel(pending_bottom_right_color_g, color_fractional_q),
        clamp_color_channel(pending_bottom_right_color_b, color_fractional_q)
    };

    wire depth_test_enable_q = pipeline_state_q[0];
    wire depth_write_enable_q = pipeline_state_q[1];
    wire alpha_test_enable_q = pipeline_state_q[2];
    wire blend_enable_q = pipeline_state_q[3];
    wire [2:0] alpha_func_q = pipeline_state_q[9:7];
    wire [1:0] texture_env_q = pipeline_state_q[11:10];
    wire [2:0] blend_mode_q = pipeline_state_q[14:12];
    wire [7:0] alpha_ref_q = pipeline_state_q[22:15];
    wire fragment_depth_write_enable =
        depth_test_enable_q && depth_write_enable_q;
    wire [31:0] tile_destination_color0 =
        tile_read_valid0 ? tile_read_color0 : clear_color_q;
    wire [31:0] tile_destination_color1 =
        tile_read_valid1 ? tile_read_color1 : clear_color_q;
    wire [31:0] tile_destination_color2 =
        tile_read_valid2 ? tile_read_color2 : clear_color_q;
    wire [31:0] tile_destination_color3 =
        tile_read_valid3 ? tile_read_color3 : clear_color_q;
    wire signed [31:0] tile_destination_depth0 =
        tile_read_valid0 ? tile_read_depth0 : DEPTH_CLEAR;
    wire signed [31:0] tile_destination_depth1 =
        tile_read_valid1 ? tile_read_depth1 : DEPTH_CLEAR;
    wire signed [31:0] tile_destination_depth2 =
        tile_read_valid2 ? tile_read_depth2 : DEPTH_CLEAR;
    wire signed [31:0] tile_destination_depth3 =
        tile_read_valid3 ? tile_read_depth3 : DEPTH_CLEAR;
    wire pixel0_bounds_pass = pixel0_valid;
    wire pixel1_bounds_pass = pixel1_valid;
    wire pixel2_bounds_pass = pixel2_valid;
    wire pixel3_bounds_pass = pixel3_valid;
    // Keep the perspective-divisor test separate from edge coverage.  The
    // two one-bit results meet at the following register boundary instead of
    // forming one carry/coverage cone in the 400 MHz raster stage.
    wire pixel0_inv_w_positive = !texture_enable_q ||
        (!cur_inv_w[31] && |cur_inv_w[30:0]);
    wire pixel1_inv_w_positive = !texture_enable_q ||
        (!cur_inv_w_next[31] && |cur_inv_w_next[30:0]);
    wire pixel2_inv_w_positive = !texture_enable_q ||
        (!bottom_inv_w[31] && |bottom_inv_w[30:0]);
    wire pixel3_inv_w_positive = !texture_enable_q ||
        (!bottom_inv_w_next[31] && |bottom_inv_w_next[30:0]);
    // Edge equations are signed two's-complement values, so edge >= 0 is
    // exactly a sign-bit test. Spell that out explicitly: Vivado 2020.1 kept
    // the generic signed compares as two CARRY8 levels on the placed 400 MHz
    // pixel-1 path even though no magnitude comparison is required.
    wire pixel0_edge_coverage_pass = pixel0_bounds_pass &&
        !cur_edge0[31] && !cur_edge1[31] && !cur_edge2[31];
    wire pixel1_edge_coverage_pass = pixel1_bounds_pass &&
        !cur_edge0_next[31] && !cur_edge1_next[31] &&
        !cur_edge2_next[31];
    wire pixel2_edge_coverage_pass = pixel2_bounds_pass &&
        !bottom_edge0[31] && !bottom_edge1[31] && !bottom_edge2[31];
    wire pixel3_edge_coverage_pass = pixel3_bounds_pass &&
        !bottom_edge0_next[31] && !bottom_edge1_next[31] &&
        !bottom_edge2_next[31];
    wire probe_metadata_enable = probe_enable ||
        (ENABLE_WRITE_DETAILS != 0 && write_watch_enable);
    wire probe_coordinate0 = probe_metadata_enable &&
        pixel_x0_abs == {1'b0, probe_x} &&
        pixel_y0_abs == {1'b0, probe_y};
    wire probe_coordinate1 = probe_metadata_enable &&
        pixel_x1_abs == {1'b0, probe_x} &&
        pixel_y0_abs == {1'b0, probe_y};
    wire probe_coordinate2 = probe_metadata_enable &&
        pixel_x0_abs == {1'b0, probe_x} &&
        pixel_y1_abs == {1'b0, probe_y};
    wire probe_coordinate3 = probe_metadata_enable &&
        pixel_x1_abs == {1'b0, probe_x} &&
        pixel_y1_abs == {1'b0, probe_y};
    wire probe_coordinate_any = probe_coordinate0 || probe_coordinate1 ||
        probe_coordinate2 || probe_coordinate3;
    wire [1:0] probe_coordinate_pixel = probe_coordinate0 ? 2'd0 :
        probe_coordinate1 ? 2'd1 : probe_coordinate2 ? 2'd2 : 2'd3;
    wire probe_coordinate_bounds_pass =
        probe_coordinate_pixel == 2'd0 ? pixel0_bounds_pass :
        probe_coordinate_pixel == 2'd1 ? pixel1_bounds_pass :
        probe_coordinate_pixel == 2'd2 ? pixel2_bounds_pass :
                                         pixel3_bounds_pass;
    wire [31:0] interpolated_color0 = {
        clamp_color_channel(cur_color_a, color_fractional_q),
        clamp_color_channel(cur_color_r, color_fractional_q),
        clamp_color_channel(cur_color_g, color_fractional_q),
        clamp_color_channel(cur_color_b, color_fractional_q)
    };
    wire [31:0] interpolated_color2 = {
        clamp_color_channel(bottom_color_a, color_fractional_q),
        clamp_color_channel(bottom_color_r, color_fractional_q),
        clamp_color_channel(bottom_color_g, color_fractional_q),
        clamp_color_channel(bottom_color_b, color_fractional_q)
    };

    generate
        if (TILE_READ_LATENCY != 0) begin : registered_tile_read_address
            reg [5:0] tile_read_addr_q;

            always @(posedge clk) begin
                if (!resetn)
                    tile_read_addr_q <= 6'd0;
                else
                    tile_read_addr_q <= tile_read_addr_next;
            end

            assign tile_read_addr0 = tile_read_addr_q;
            assign tile_read_addr1 = tile_read_addr_q;
            assign tile_read_addr2 = tile_read_addr_q;
            assign tile_read_addr3 = tile_read_addr_q;
        end else begin : combinational_tile_read_address
            assign tile_read_addr0 = tile_read_addr_next;
            assign tile_read_addr1 = tile_read_addr_next;
            assign tile_read_addr2 = tile_read_addr_next;
            assign tile_read_addr3 = tile_read_addr_next;
        end
    endgenerate

    reg quad_pipeline_fault;
    wire perspective_request_state =
        !quad_pipeline_fault && perspective_wait_count != 0 &&
        perspective_issue_data_valid &&
        perspective_issue_data_ptr == perspective_issue_ptr;
    wire perspective_pipeline_valid;
    wire perspective_pipeline_error;
    wire signed [31:0] perspective_pipeline_u0;
    wire signed [31:0] perspective_pipeline_v0;
    wire signed [31:0] perspective_pipeline_u1;
    wire signed [31:0] perspective_pipeline_v1;
    wire signed [31:0] perspective_pipeline_u2;
    wire signed [31:0] perspective_pipeline_v2;
    wire signed [31:0] perspective_pipeline_u3;
    wire signed [31:0] perspective_pipeline_v3;
    wire perspective_local_ready;
    wire [QUAD_QUEUE_PTR_WIDTH-1:0] perspective_local_tag_unused;

    assign perspective_req_valid =
        EXTERNAL_PERSPECTIVE != 0 && perspective_request_state;
    assign perspective_req_u_over_w0 =
        perspective_issue_data[31:0];
    assign perspective_req_v_over_w0 =
        perspective_issue_data[63:32];
    assign perspective_req_inv_w0 =
        perspective_issue_data[95:64];
    assign perspective_req_u_over_w1 =
        perspective_issue_data[127:96];
    assign perspective_req_v_over_w1 =
        perspective_issue_data[159:128];
    assign perspective_req_inv_w1 =
        perspective_issue_data[191:160];
    assign perspective_req_u_over_w2 =
        perspective_issue_data[223:192];
    assign perspective_req_v_over_w2 =
        perspective_issue_data[255:224];
    assign perspective_req_inv_w2 =
        perspective_issue_data[287:256];
    assign perspective_req_u_over_w3 =
        perspective_issue_data[319:288];
    assign perspective_req_v_over_w3 =
        perspective_issue_data[351:320];
    assign perspective_req_inv_w3 =
        perspective_issue_data[383:352];

    wire perspective_request_ready =
        EXTERNAL_PERSPECTIVE != 0 ?
            perspective_req_ready : perspective_local_ready;
    wire perspective_request_accepted =
        perspective_request_state && perspective_request_ready;

    generate
        if (EXTERNAL_PERSPECTIVE != 0) begin : external_perspective
            assign perspective_local_ready = 1'b0;
            assign perspective_local_tag_unused =
                {QUAD_QUEUE_PTR_WIDTH{1'b0}};
            assign perspective_pipeline_valid = perspective_rsp_valid;
            assign perspective_pipeline_error = perspective_rsp_error;
            assign perspective_pipeline_u0 = perspective_rsp_u0;
            assign perspective_pipeline_v0 = perspective_rsp_v0;
            assign perspective_pipeline_u1 = perspective_rsp_u1;
            assign perspective_pipeline_v1 = perspective_rsp_v1;
            assign perspective_pipeline_u2 = perspective_rsp_u2;
            assign perspective_pipeline_v2 = perspective_rsp_v2;
            assign perspective_pipeline_u3 = perspective_rsp_u3;
            assign perspective_pipeline_v3 = perspective_rsp_v3;
        end else begin : local_perspective
            mygpu_perspective_quad_stream #(
                .TAG_WIDTH(QUAD_QUEUE_PTR_WIDTH),
                .FIFO_DEPTH(QUAD_QUEUE_DEPTH)
            ) perspective_pipeline (
                .clk(clk),
                .resetn(resetn),
                .in_valid(perspective_request_state),
                .in_ready(perspective_local_ready),
                .in_tag(perspective_issue_ptr),
                .in_u_over_w0(perspective_issue_data[31:0]),
                .in_v_over_w0(perspective_issue_data[63:32]),
                .in_inv_w0(perspective_issue_data[95:64]),
                .in_u_over_w1(perspective_issue_data[127:96]),
                .in_v_over_w1(perspective_issue_data[159:128]),
                .in_inv_w1(perspective_issue_data[191:160]),
                .in_u_over_w2(perspective_issue_data[223:192]),
                .in_v_over_w2(perspective_issue_data[255:224]),
                .in_inv_w2(perspective_issue_data[287:256]),
                .in_u_over_w3(perspective_issue_data[319:288]),
                .in_v_over_w3(perspective_issue_data[351:320]),
                .in_inv_w3(perspective_issue_data[383:352]),
                .out_valid(perspective_pipeline_valid),
                .out_tag(perspective_local_tag_unused),
                .out_error(perspective_pipeline_error),
                .out_u0(perspective_pipeline_u0),
                .out_v0(perspective_pipeline_v0),
                .out_u1(perspective_pipeline_u1),
                .out_v1(perspective_pipeline_v1),
                .out_u2(perspective_pipeline_u2),
                .out_v2(perspective_pipeline_v2),
                .out_u3(perspective_pipeline_u3),
                .out_v3(perspective_pipeline_v3)
            );
        end
    endgenerate

    assign debug_texture_inflight = texture_inflight_count[2:0];

    assign texture_req_valid =
        !quad_pipeline_fault && texture_ready_count != 0 &&
        texture_inflight_count < TEXTURE_CONTEXT_COUNT &&
        texture_issue_data_valid &&
        texture_issue_data_ptr == texture_issue_ptr;
    assign texture_req_u0 = texture_issue_u0;
    assign texture_req_v0 = texture_issue_v0;
    assign texture_req_u1 = texture_issue_u1;
    assign texture_req_v1 = texture_issue_v1;
    assign texture_req_u2 = texture_issue_u2;
    assign texture_req_v2 = texture_issue_v2;
    assign texture_req_u3 = texture_issue_u3;
    assign texture_req_v3 = texture_issue_v3;
    assign texture_req_mask = texture_issue_meta[3:0];

    wire texture_request_accepted =
        texture_req_valid && texture_req_ready;
    wire perspective_response =
        perspective_pipeline_valid && perspective_inflight_count != 0;
    wire texture_metadata_available =
        texture_meta_committed_count != 0 || texture_meta_commit_valid;
    wire texture_response =
        texture_rsp_valid && texture_inflight_count != 0;
    wire unexpected_perspective_response =
        busy && perspective_pipeline_valid &&
        perspective_inflight_count == 0;
    wire unexpected_texture_response =
        busy && texture_rsp_valid &&
        texture_inflight_count == 0;
    wire quad_pipeline_fault_event =
        (perspective_response && perspective_pipeline_error) ||
        (texture_response && texture_rsp_error) ||
        unexpected_perspective_response ||
        unexpected_texture_response;

`ifndef SYNTHESIS
    // Before a fault, every in-flight TMU request has committed metadata or
    // the one-cycle bypass token. A fault cancels metadata while already
    // accepted responses drain. This is a protocol invariant, not a runtime
    // fault-control input: feeding the redundant check into the flush tree
    // creates a route-dominated 400 MHz cone across the whole lane.
    always @(posedge clk) begin
        if (resetn && !quad_pipeline_fault && texture_rsp_valid &&
            texture_inflight_count != 0 &&
            !texture_metadata_available)
            $error("TMU response arrived without committed metadata");
    end
`endif
    wire pending_quad_coverage_nonempty =
        pending_coverage_en0 || pending_coverage_en1 ||
        pending_coverage_en2 || pending_coverage_en3;
    wire pending_quad_nonempty =
        pending_fragment_en0 || pending_fragment_en1 ||
        pending_fragment_en2 || pending_fragment_en3;
    // Reserve controls lane progress using only registered coverage and queue
    // capacity. Allocate additionally applies early Z, but its result only
    // writes queue state and never fans into the coordinate/interpolant CEs.
    wire quad_capacity_available =
        !quad_pipeline_fault && quad_total_count < QUAD_QUEUE_DEPTH &&
        (!quad_commit_valid || quad_total_count != QUAD_QUEUE_DEPTH - 1);
    wire dispatch_can_advance_pending =
        !texture_enable_q || !pending_quad_coverage_nonempty ||
        quad_capacity_available;
    wire dispatch_can_advance_q =
        !texture_enable_q || !pending_quad_coverage_nonempty_q ||
        quad_capacity_available;
    wire quad_slot_reserve =
        state == ST_QUAD_DISPATCH && recurrence_dispatch_q &&
        texture_enable_q && pending_quad_coverage_nonempty_q &&
        !quad_pipeline_fault;
    wire quad_slot_allocate = quad_commit_valid;
    // The current pending quad is consumed before these registers take the
    // next scan's payload. Probe reporting retains its extra capture cycle.
    assign overlap_quad_capture =
        state == ST_QUAD_DISPATCH && recurrence_dispatch_q &&
        !quad_pipeline_fault && (quad_advance_x_q || quad_advance_y_q) &&
        ENABLE_WRITE_DETAILS == 0 && !probe_enable &&
        !pending_coordinate_probe_valid;
    // Dedicated recurrence controls form a local fanout tree. Keep them
    // separate from the scheduler's state/scan controls so physical synthesis
    // can replicate their drivers next to the wide recurrence banks.
    (* keep = "true", max_fanout = 32 *) wire recurrence_eval_event =
        recurrence_eval_q;
    (* keep = "true", max_fanout = 32 *) wire recurrence_row_init_event =
        recurrence_row_init_q;
    (* keep = "true", max_fanout = 32 *) wire recurrence_advance_x_event =
        recurrence_scan_q && !quad_pipeline_fault && quad_advance_x_q;
    (* keep = "true", max_fanout = 32 *) wire recurrence_advance_y_event =
        recurrence_scan_q && !quad_pipeline_fault &&
        !quad_advance_x_q && quad_advance_y_q;
    wire [QUAD_PERSPECTIVE_WIDTH-1:0] pending_quad_perspective = {
        pending_inv_w_pass3 ? bottom_inv_w_next : 32'sd1,
        bottom_v_next,
        bottom_u_next,
        pending_inv_w_pass2 ? bottom_inv_w : 32'sd1,
        bottom_v,
        bottom_u,
        pending_inv_w_pass1 ? cur_inv_w_next : 32'sd1,
        cur_v_next,
        cur_u_next,
        pending_inv_w_pass0 ? cur_inv_w : 32'sd1,
        cur_v,
        cur_u
    };
    wire [QUAD_TEXTURE_STAGE_WIDTH-1:0]
        perspective_texture_stage_data = {
            perspective_pipeline_v3,
            perspective_pipeline_u3,
            perspective_pipeline_v2,
            perspective_pipeline_u2,
            perspective_pipeline_v1,
            perspective_pipeline_u1,
            perspective_pipeline_v0,
            perspective_pipeline_u0
        };
    wire [QUAD_QUEUE_PTR_WIDTH-1:0] perspective_issue_read_addr =
        perspective_request_accepted ?
            perspective_issue_ptr + 1'b1 : perspective_issue_ptr;
    wire perspective_issue_read_has_data =
        perspective_request_accepted ?
            perspective_wait_count > 1 : perspective_wait_count != 0;
    wire [QUAD_QUEUE_PTR_WIDTH-1:0] texture_issue_read_addr =
        PIPELINED_TEXTURE_QUEUE_READ != 0 ? texture_issue_ptr :
            (texture_request_accepted ?
                texture_issue_ptr + 1'b1 : texture_issue_ptr);
    wire texture_issue_read_has_data =
        PIPELINED_TEXTURE_QUEUE_READ != 0 ?
            texture_ready_count != 0 :
            (texture_request_accepted ?
                texture_ready_count > 1 : texture_ready_count != 0);

    // Capture perspective before the scan recurrence advances on this edge.
    // This existing register owns the current quad through any dispatch stall.
    // Its next replacement occurs with allocation of the previous quad, so
    // the FIFO consumes the previous value under nonblocking assignment.
    always @(posedge clk) begin
        if (capture_depth_relation0)
            quad_commit_perspective[95:0] <= pending_quad_perspective[95:0];
        if (capture_depth_relation1)
            quad_commit_perspective[191:96] <= pending_quad_perspective[191:96];
        if (capture_depth_relation2)
            quad_commit_perspective[287:192] <= pending_quad_perspective[287:192];
        if (capture_depth_relation3)
            quad_commit_perspective[383:288] <= pending_quad_perspective[383:288];
    end

    // Metadata is valid only behind quad_commit_valid. Its free-running
    // capture consumes the old pending bank on an overlapped dispatch edge.
    always @(posedge clk) begin
        quad_commit_meta <= pending_quad_meta;
        quad_commit_probe <= pending_quad_probe;
    end

    // Keep payload RAM accesses outside the reset-controlled process. Queue
    // pointers and valid bits make stale payloads unreachable after reset;
    // gating every BRAM port with the global reset only creates a huge reset
    // to WEBWE/ENARDEN timing cone at 400 MHz.
    always @(posedge clk) begin
        if (quad_slot_allocate) begin
            quad_perspective_fifo[quad_alloc_ptr] <=
                quad_commit_perspective;
            quad_meta_fifo[quad_alloc_ptr] <= quad_commit_meta;
            quad_probe_fifo[quad_alloc_ptr] <= quad_commit_probe;
        end
        if (perspective_response) begin
            perspective_commit_data <= perspective_texture_stage_data;
            perspective_commit_ptr <= perspective_rsp_ptr;
        end
        if (perspective_commit_valid)
            quad_texture_stage_fifo[perspective_commit_ptr] <=
                perspective_commit_data;

        perspective_issue_data <=
            quad_perspective_fifo[perspective_issue_read_addr];
        perspective_issue_data_ptr <= perspective_issue_read_addr;
        // Read metadata for the response that actually retired.  The
        // registered perspective result and commit token below provide the
        // following-cycle association, so this port no longer predicts the
        // next response through rsp_ptr + 1 on the RAM address path.
        if (perspective_response)
            perspective_rsp_probe <=
                quad_probe_fifo[perspective_rsp_ptr];
        texture_issue_data <=
            quad_texture_stage_fifo[texture_issue_read_addr];
        texture_issue_meta_data <=
            quad_meta_fifo[texture_issue_read_addr];
        texture_issue_probe_data <=
            quad_probe_fifo[texture_issue_read_addr];
        texture_issue_data_ptr <= texture_issue_read_addr;
    end

    always @(posedge clk) begin
        if (!resetn) begin
            perspective_issue_data_valid <= 1'b0;
            perspective_commit_valid <= 1'b0;
            texture_issue_data_valid <= 1'b0;
        end else begin
            perspective_issue_data_valid <=
                perspective_issue_read_has_data;
            perspective_commit_valid <= perspective_response &&
                !perspective_pipeline_error && !quad_pipeline_fault;
            texture_issue_data_valid <= texture_issue_read_has_data;
            if (state == ST_IDLE || quad_pipeline_fault_event) begin
                perspective_issue_data_valid <= 1'b0;
                perspective_commit_valid <= 1'b0;
                texture_issue_data_valid <= 1'b0;
            end
        end
    end

    wire fragment_input_untextured =
        state == ST_QUAD_DISPATCH && recurrence_dispatch_q &&
        !texture_enable_q;
    wire fragment_input_textured =
        texture_response && !texture_rsp_error && !quad_pipeline_fault;
    wire fragment_input_valid =
        fragment_input_untextured || fragment_input_textured;
    wire fragment_pipeline_flush =
        (state == ST_IDLE && start) ||
        quad_pipeline_fault_event;
    wire fragment_input_texture_enable = fragment_input_textured;
    wire [31:0] fragment_input_primary0 = fragment_input_textured ?
        texture_meta_primary0 : pending_primary_color0;
    wire [31:0] fragment_input_primary1 = fragment_input_textured ?
        texture_meta_primary1 : pending_primary_color1;
    wire [31:0] fragment_input_primary2 = fragment_input_textured ?
        texture_meta_primary2 : pending_primary_color2;
    wire [31:0] fragment_input_primary3 = fragment_input_textured ?
        texture_meta_primary3 : pending_primary_color3;
    wire [31:0] fragment_input_destination0 = fragment_input_textured ?
        texture_meta_destination0 : pending_destination_color0;
    wire [31:0] fragment_input_destination1 = fragment_input_textured ?
        texture_meta_destination1 : pending_destination_color1;
    wire [31:0] fragment_input_destination2 = fragment_input_textured ?
        texture_meta_destination2 : pending_destination_color2;
    wire [31:0] fragment_input_destination3 = fragment_input_textured ?
        texture_meta_destination3 : pending_destination_color3;
    wire fragment_input_enable0 = fragment_input_textured ?
        texture_meta_enable[0] : pending_fragment_en0;
    wire fragment_input_enable1 = fragment_input_textured ?
        texture_meta_enable[1] : pending_fragment_en1;
    wire fragment_input_enable2 = fragment_input_textured ?
        texture_meta_enable[2] : pending_fragment_en2;
    wire fragment_input_enable3 = fragment_input_textured ?
        texture_meta_enable[3] : pending_fragment_en3;
    wire fragment_input_depth_write0 = fragment_input_textured ?
        texture_meta_depth_enable : fragment_depth_write_enable;
    wire fragment_input_depth_write1 = fragment_input_textured ?
        texture_meta_depth_enable : fragment_depth_write_enable;
    wire fragment_input_depth_write2 = fragment_input_textured ?
        texture_meta_depth_enable : fragment_depth_write_enable;
    wire fragment_input_depth_write3 = fragment_input_textured ?
        texture_meta_depth_enable : fragment_depth_write_enable;
    wire [5:0] fragment_input_addr0 = fragment_input_textured ?
        texture_meta_addr : pending_write_addr0;
    wire [5:0] fragment_input_addr1 = fragment_input_textured ?
        texture_meta_addr : pending_write_addr1;
    wire [5:0] fragment_input_addr2 = fragment_input_textured ?
        texture_meta_addr : pending_write_addr2;
    wire [5:0] fragment_input_addr3 = fragment_input_textured ?
        texture_meta_addr : pending_write_addr3;
    wire signed [31:0] fragment_input_depth0 = fragment_input_textured ?
        texture_meta_depth0 : pending_write_depth0;
    wire signed [31:0] fragment_input_depth1 = fragment_input_textured ?
        texture_meta_depth1 : pending_write_depth1;
    wire signed [31:0] fragment_input_depth2 = fragment_input_textured ?
        texture_meta_depth2 : pending_write_depth2;
    wire signed [31:0] fragment_input_depth3 = fragment_input_textured ?
        texture_meta_depth3 : pending_write_depth3;
    wire texture_probe_valid = texture_meta_probe_valid;
    wire [1:0] texture_probe_pixel = texture_meta_probe_pixel;
    wire fragment_input_probe0 = fragment_input_textured ?
        texture_probe_valid && texture_probe_pixel == 2'd0 :
        fragment_input_untextured && pending_probe_valid &&
            pending_probe_pixel == 2'd0;
    wire fragment_input_probe1 = fragment_input_textured ?
        texture_probe_valid && texture_probe_pixel == 2'd1 :
        fragment_input_untextured && pending_probe_valid &&
            pending_probe_pixel == 2'd1;
    wire fragment_input_probe2 = fragment_input_textured ?
        texture_probe_valid && texture_probe_pixel == 2'd2 :
        fragment_input_untextured && pending_probe_valid &&
            pending_probe_pixel == 2'd2;
    wire fragment_input_probe3 = fragment_input_textured ?
        texture_probe_valid && texture_probe_pixel == 2'd3 :
        fragment_input_untextured && pending_probe_valid &&
            pending_probe_pixel == 2'd3;
    wire fragment_input_probe = fragment_input_probe0 ||
        fragment_input_probe1 || fragment_input_probe2 ||
        fragment_input_probe3;
    wire [1:0] fragment_input_probe_pixel = fragment_input_probe0 ? 2'd0 :
        fragment_input_probe1 ? 2'd1 : fragment_input_probe2 ? 2'd2 : 2'd3;
    wire signed [31:0] current_probe_u_over_w_raw =
        probe_coordinate_pixel == 2'd0 ? cur_u :
        probe_coordinate_pixel == 2'd1 ? cur_u_next :
        probe_coordinate_pixel == 2'd2 ? bottom_u : bottom_u_next;
    wire signed [31:0] current_probe_v_over_w_raw =
        probe_coordinate_pixel == 2'd0 ? cur_v :
        probe_coordinate_pixel == 2'd1 ? cur_v_next :
        probe_coordinate_pixel == 2'd2 ? bottom_v : bottom_v_next;
    wire signed [31:0] current_probe_inv_w_raw =
        probe_coordinate_pixel == 2'd0 ? cur_inv_w :
        probe_coordinate_pixel == 2'd1 ? cur_inv_w_next :
        probe_coordinate_pixel == 2'd2 ? bottom_inv_w :
                                         bottom_inv_w_next;
    wire signed [31:0] perspective_commit_probe_u =
        perspective_meta_probe_pixel == 2'd0 ?
            perspective_commit_data[31:0] :
        perspective_meta_probe_pixel == 2'd1 ?
            perspective_commit_data[95:64] :
        perspective_meta_probe_pixel == 2'd2 ?
            perspective_commit_data[159:128] :
            perspective_commit_data[223:192];
    wire signed [31:0] perspective_commit_probe_v =
        perspective_meta_probe_pixel == 2'd0 ?
            perspective_commit_data[63:32] :
        perspective_meta_probe_pixel == 2'd1 ?
            perspective_commit_data[127:96] :
        perspective_meta_probe_pixel == 2'd2 ?
            perspective_commit_data[191:160] :
            perspective_commit_data[255:224];
    wire signed [31:0] texture_response_probe_u =
        texture_meta_bypass ? texture_probe_u_commit_data :
                              texture_probe_u_fifo[texture_meta_read_ptr];
    wire signed [31:0] texture_response_probe_v =
        texture_meta_bypass ? texture_probe_v_commit_data :
                              texture_probe_v_fifo[texture_meta_read_ptr];
    wire pending_coordinate_probe_depth_pass =
        pending_coordinate_probe_pixel == 2'd0 ? pending_fragment_en0 :
        pending_coordinate_probe_pixel == 2'd1 ? pending_fragment_en1 :
        pending_coordinate_probe_pixel == 2'd2 ? pending_fragment_en2 :
                                                 pending_fragment_en3;
    wire pending_coordinate_probe_edge_pass =
        pending_coordinate_probe_pixel == 2'd0 ? pending_write_en0 :
        pending_coordinate_probe_pixel == 2'd1 ? pending_write_en1 :
        pending_coordinate_probe_pixel == 2'd2 ? pending_write_en2 :
                                                 pending_write_en3;
    wire pending_coordinate_probe_inv_w_positive =
        pending_coordinate_probe_pixel == 2'd0 ? pending_inv_w_pass0 :
        pending_coordinate_probe_pixel == 2'd1 ? pending_inv_w_pass1 :
        pending_coordinate_probe_pixel == 2'd2 ? pending_inv_w_pass2 :
                                                 pending_inv_w_pass3;
    wire [31:0] pending_coordinate_probe_final_status =
        pending_coordinate_probe_status |
        (pending_coordinate_probe_depth_pass_q ?
            PROBE_STATUS_DEPTH_PASS : 32'd0);
    wire [31:0] pending_coordinate_probe_primary =
        pending_coordinate_probe_pixel == 2'd0 ? pending_primary_color0 :
        pending_coordinate_probe_pixel == 2'd1 ? pending_primary_color1 :
        pending_coordinate_probe_pixel == 2'd2 ? pending_primary_color2 :
                                                 pending_primary_color3;
    wire [31:0] pending_coordinate_probe_destination =
        pending_coordinate_probe_pixel == 2'd0 ? pending_destination_color0 :
        pending_coordinate_probe_pixel == 2'd1 ? pending_destination_color1 :
        pending_coordinate_probe_pixel == 2'd2 ? pending_destination_color2 :
                                                 pending_destination_color3;
    wire signed [31:0] pending_coordinate_probe_depth =
        pending_coordinate_probe_pixel == 2'd0 ? pending_write_depth0 :
        pending_coordinate_probe_pixel == 2'd1 ? pending_write_depth1 :
        pending_coordinate_probe_pixel == 2'd2 ? pending_write_depth2 :
                                                 pending_write_depth3;
    wire signed [31:0] pending_coordinate_probe_stored_depth =
        pending_coordinate_probe_pixel == 2'd0 ? pending_destination_depth0 :
        pending_coordinate_probe_pixel == 2'd1 ? pending_destination_depth1 :
        pending_coordinate_probe_pixel == 2'd2 ? pending_destination_depth2 :
                                                 pending_destination_depth3;
    wire signed [31:0] fragment_probe_u_over_w = fragment_input_textured ?
        texture_meta_probe_u_over_w :
        pending_probe_u_over_w;
    wire signed [31:0] fragment_probe_v_over_w = fragment_input_textured ?
        texture_meta_probe_v_over_w :
        pending_probe_v_over_w;
    wire signed [31:0] fragment_probe_inv_w = fragment_input_textured ?
        texture_meta_probe_inv_w :
        pending_probe_inv_w;
    wire signed [31:0] fragment_probe_u = fragment_input_textured ?
        texture_response_probe_u : 32'sd0;
    wire signed [31:0] fragment_probe_v = fragment_input_textured ?
        texture_response_probe_v : 32'sd0;
    wire [31:0] fragment_probe_triangle = fragment_input_textured ?
        texture_meta_probe_triangle :
        pending_probe_triangle;

    // Register the complete fragment payload before it enters the four ROP
    // pipelines.  In the textured path the metadata FIFO occupancy/bypass
    // decision otherwise shared a 400 MHz cycle with texture-env operand
    // selection and the DSP A/B input muxes.  This boundary is fully elastic
    // at one quad per clock and only adds one cycle of latency.
    reg fragment_stage_valid;
    reg fragment_stage_textured;
    reg [3:0] fragment_stage_enable;
    reg [3:0] fragment_stage_probe;
    reg [3:0] fragment_stage_depth_write;
    reg [31:0] fragment_stage_primary0;
    reg [31:0] fragment_stage_primary1;
    reg [31:0] fragment_stage_primary2;
    reg [31:0] fragment_stage_primary3;
    reg [31:0] fragment_stage_texel0;
    reg [31:0] fragment_stage_texel1;
    reg [31:0] fragment_stage_texel2;
    reg [31:0] fragment_stage_texel3;
    reg [31:0] fragment_stage_destination0;
    reg [31:0] fragment_stage_destination1;
    reg [31:0] fragment_stage_destination2;
    reg [31:0] fragment_stage_destination3;
    reg [5:0] fragment_stage_addr0;
    reg [5:0] fragment_stage_addr1;
    reg [5:0] fragment_stage_addr2;
    reg [5:0] fragment_stage_addr3;
    reg signed [31:0] fragment_stage_depth0;
    reg signed [31:0] fragment_stage_depth1;
    reg signed [31:0] fragment_stage_depth2;
    reg signed [31:0] fragment_stage_depth3;
    reg [1:0] fragment_stage_probe_pixel;
    reg signed [31:0] fragment_stage_probe_u_over_w;
    reg signed [31:0] fragment_stage_probe_v_over_w;
    reg signed [31:0] fragment_stage_probe_inv_w;
    reg signed [31:0] fragment_stage_probe_u;
    reg signed [31:0] fragment_stage_probe_v;
    reg [31:0] fragment_stage_probe_triangle;
    reg [31:0] fragment_stage_texture_debug;

    always @(posedge clk) begin
        if (!resetn || fragment_pipeline_flush) begin
            fragment_stage_valid <= 1'b0;
        end else begin
            fragment_stage_valid <= fragment_input_valid;
        end
    end

    // Payload validity is carried solely by fragment_stage_valid. Capturing
    // payload every cycle avoids turning reset/fault detection into a 700+
    // endpoint clock-enable net across all four fragment lanes.
    always @(posedge clk) begin
        fragment_stage_textured <= fragment_input_textured;
        fragment_stage_enable <= {
            fragment_input_enable3,
            fragment_input_enable2,
            fragment_input_enable1,
            fragment_input_enable0
        };
        fragment_stage_probe <= {
            fragment_input_probe3,
            fragment_input_probe2,
            fragment_input_probe1,
            fragment_input_probe0
        };
        fragment_stage_depth_write <= {
            fragment_input_depth_write3,
            fragment_input_depth_write2,
            fragment_input_depth_write1,
            fragment_input_depth_write0
        };
        fragment_stage_primary0 <= fragment_input_primary0;
        fragment_stage_primary1 <= fragment_input_primary1;
        fragment_stage_primary2 <= fragment_input_primary2;
        fragment_stage_primary3 <= fragment_input_primary3;
        fragment_stage_texel0 <= texture_rsp_texel0;
        fragment_stage_texel1 <= texture_rsp_texel1;
        fragment_stage_texel2 <= texture_rsp_texel2;
        fragment_stage_texel3 <= texture_rsp_texel3;
        fragment_stage_destination0 <= fragment_input_destination0;
        fragment_stage_destination1 <= fragment_input_destination1;
        fragment_stage_destination2 <= fragment_input_destination2;
        fragment_stage_destination3 <= fragment_input_destination3;
        fragment_stage_addr0 <= fragment_input_addr0;
        fragment_stage_addr1 <= fragment_input_addr1;
        fragment_stage_addr2 <= fragment_input_addr2;
        fragment_stage_addr3 <= fragment_input_addr3;
        fragment_stage_depth0 <= fragment_input_depth0;
        fragment_stage_depth1 <= fragment_input_depth1;
        fragment_stage_depth2 <= fragment_input_depth2;
        fragment_stage_depth3 <= fragment_input_depth3;
        fragment_stage_probe_pixel <= fragment_input_probe_pixel;
        fragment_stage_probe_u_over_w <= fragment_probe_u_over_w;
        fragment_stage_probe_v_over_w <= fragment_probe_v_over_w;
        fragment_stage_probe_inv_w <= fragment_probe_inv_w;
        fragment_stage_probe_u <= fragment_probe_u;
        fragment_stage_probe_v <= fragment_probe_v;
        fragment_stage_probe_triangle <= fragment_probe_triangle;
        fragment_stage_texture_debug <= fragment_input_textured ?
            texture_rsp_debug : 32'd0;
    end

    wire fragment_output_valid0;
    wire fragment_output_enable0;
    wire fragment_output_probe0;
    wire fragment_output_depth_write0;
    wire [5:0] fragment_output_addr0;
    wire signed [31:0] fragment_output_depth0;
    wire [31:0] fragment_output_color0;
    wire fragment_output_valid1;
    wire fragment_output_enable1;
    wire fragment_output_probe1;
    wire fragment_output_depth_write1;
    wire [5:0] fragment_output_addr1;
    wire signed [31:0] fragment_output_depth1;
    wire [31:0] fragment_output_color1;
    wire fragment_output_valid2;
    wire fragment_output_enable2;
    wire fragment_output_probe2;
    wire fragment_output_depth_write2;
    wire [5:0] fragment_output_addr2;
    wire signed [31:0] fragment_output_depth2;
    wire [31:0] fragment_output_color2;
    wire fragment_output_valid3;
    wire fragment_output_enable3;
    wire fragment_output_probe3;
    wire fragment_output_depth_write3;
    wire [5:0] fragment_output_addr3;
    wire signed [31:0] fragment_output_depth3;
    wire [31:0] fragment_output_color3;
    wire fragment_output_valid = fragment_output_valid0;
    // Passive metadata follows every ROP token, including alpha rejects. It
    // never supplies ready, enable or state to the rendering datapath.
    generate if (ENABLE_WRITE_DETAILS != 0) begin : write_details
        wire [31:0] selected_texel = write_watch_bank == 0 ? fragment_stage_texel0 :
            write_watch_bank == 1 ? fragment_stage_texel1 :
            write_watch_bank == 2 ? fragment_stage_texel2 : fragment_stage_texel3;
        wire [31:0] selected_primary = write_watch_bank == 0 ? fragment_stage_primary0 :
            write_watch_bank == 1 ? fragment_stage_primary1 :
            write_watch_bank == 2 ? fragment_stage_primary2 : fragment_stage_primary3;
        wire [31:0] selected_destination = write_watch_bank == 0 ? fragment_stage_destination0 :
            write_watch_bank == 1 ? fragment_stage_destination1 :
            write_watch_bank == 2 ? fragment_stage_destination2 : fragment_stage_destination3;
        wire [31:0] selected_depth = write_watch_bank == 0 ? fragment_stage_depth0 :
            write_watch_bank == 1 ? fragment_stage_depth1 :
            write_watch_bank == 2 ? fragment_stage_depth2 : fragment_stage_depth3;
        wire [511:0] input_details = {
            6'd0, probe_y, 5'd0, probe_x, selected_depth,
            (fragment_stage_textured ? {20'd0, texture_index_q} : 32'hffffffff),
            fragment_stage_texture_debug, selected_destination, selected_primary,
            (fragment_stage_textured ? selected_texel : 32'd0),
            fragment_stage_probe_v, fragment_stage_probe_u,
            fragment_stage_probe_inv_w, fragment_stage_probe_v_over_w,
            fragment_stage_probe_u_over_w, 9'd0, pipeline_state_q,
            triangle_index_q, 30'd0, fragment_stage_textured,
            (write_watch_enable && fragment_stage_probe[write_watch_bank]),
            32'h50494e31
        };
        mygpu_rop_input_observer observer (
            .clk(clk), .resetn(resetn), .flush(fragment_pipeline_flush),
            .in_valid(fragment_stage_valid), .in_data(input_details),
            .out_valid(fragment_output_valid), .out_data(write_watch_details)
        );
    end else begin : no_write_details
        assign write_watch_details = 512'd0;
    end endgenerate
    // The primitive tag remains owned by this lane until its fragment queue
    // drains. Register it at the same boundary as the four tile-write ports.
    always @(posedge clk) begin
        if (fragment_output_valid)
            tile_write_triangle <= triangle_index_q;
        write_watch_valid <= 1'b0;
        if (resetn && write_watch_enable && fragment_output_valid) begin
            case (write_watch_bank)
                2'd0: if (fragment_output_enable0 && fragment_output_addr0 == write_watch_addr) begin
                    write_watch_valid <= 1'b1;
                    write_watch_triangle <= triangle_index_q;
                    write_watch_color <= fragment_output_color0;
                    write_watch_depth <= fragment_output_depth0;
                end
                2'd1: if (fragment_output_enable1 && fragment_output_addr1 == write_watch_addr) begin
                    write_watch_valid <= 1'b1;
                    write_watch_triangle <= triangle_index_q;
                    write_watch_color <= fragment_output_color1;
                    write_watch_depth <= fragment_output_depth1;
                end
                2'd2: if (fragment_output_enable2 && fragment_output_addr2 == write_watch_addr) begin
                    write_watch_valid <= 1'b1;
                    write_watch_triangle <= triangle_index_q;
                    write_watch_color <= fragment_output_color2;
                    write_watch_depth <= fragment_output_depth2;
                end
                2'd3: if (fragment_output_enable3 && fragment_output_addr3 == write_watch_addr) begin
                    write_watch_valid <= 1'b1;
                    write_watch_triangle <= triangle_index_q;
                    write_watch_color <= fragment_output_color3;
                    write_watch_depth <= fragment_output_depth3;
                end
            endcase
        end
    end
    wire fragment_probe_output_valid = fragment_output_valid &&
        (fragment_output_probe0 || fragment_output_probe1 ||
         fragment_output_probe2 || fragment_output_probe3);
    wire [1:0] fragment_probe_output_pixel = fragment_output_probe0 ? 2'd0 :
        fragment_output_probe1 ? 2'd1 : fragment_output_probe2 ? 2'd2 : 2'd3;
    wire fragment_probe_output_enable = fragment_output_probe0 ?
        fragment_output_enable0 : fragment_output_probe1 ?
        fragment_output_enable1 : fragment_output_probe2 ?
        fragment_output_enable2 : fragment_output_enable3;
    wire [31:0] fragment_probe_output_color = fragment_output_probe0 ?
        fragment_output_color0 : fragment_output_probe1 ?
        fragment_output_color1 : fragment_output_probe2 ?
        fragment_output_color2 : fragment_output_color3;
    wire probe_texture_event = texture_probe_report_pending &&
        !fragment_probe_output_valid;
    wire probe_dispatch_event = dispatch_probe_pending;
    wire probe_coordinate_event_raw = state == ST_QUAD_DISPATCH &&
        pending_coordinate_probe_valid && !fragment_probe_output_valid;
    wire probe_event_any = probe_event_perspective || probe_texture_event ||
        probe_dispatch_event || probe_event_coordinate;
    wire fragment_pipeline_drained = !fragment_stage_valid &&
        (fragment_inflight_count == 0 ||
         (fragment_inflight_count == 1 && fragment_output_valid));

    mygpu_fragment_pipeline fragment_pipeline0 (
        .clk(clk), .resetn(resetn), .flush(fragment_pipeline_flush),
        .in_valid(fragment_stage_valid), .in_enable(fragment_stage_enable[0]),
        .in_probe(fragment_stage_probe[0]),
        .in_texture_enable(fragment_stage_textured),
        .in_primary(fragment_stage_primary0), .in_texel(fragment_stage_texel0),
        .in_destination(fragment_stage_destination0),
        .in_texture_env(texture_env_q),
        .in_alpha_test_enable(alpha_test_enable_q),
        .in_alpha_func(alpha_func_q), .in_alpha_ref(alpha_ref_q),
        .in_blend_enable(blend_enable_q), .in_blend_mode(blend_mode_q),
        .in_depth_write_enable(fragment_stage_depth_write[0]),
        .in_addr(fragment_stage_addr0), .in_depth(fragment_stage_depth0),
        .out_valid(fragment_output_valid0),
        .out_enable(fragment_output_enable0),
        .out_probe(fragment_output_probe0),
        .out_depth_write_enable(fragment_output_depth_write0),
        .out_addr(fragment_output_addr0),
        .out_depth(fragment_output_depth0),
        .out_color(fragment_output_color0)
    );

    mygpu_fragment_pipeline fragment_pipeline1 (
        .clk(clk), .resetn(resetn), .flush(fragment_pipeline_flush),
        .in_valid(fragment_stage_valid), .in_enable(fragment_stage_enable[1]),
        .in_probe(fragment_stage_probe[1]),
        .in_texture_enable(fragment_stage_textured),
        .in_primary(fragment_stage_primary1), .in_texel(fragment_stage_texel1),
        .in_destination(fragment_stage_destination1),
        .in_texture_env(texture_env_q),
        .in_alpha_test_enable(alpha_test_enable_q),
        .in_alpha_func(alpha_func_q), .in_alpha_ref(alpha_ref_q),
        .in_blend_enable(blend_enable_q), .in_blend_mode(blend_mode_q),
        .in_depth_write_enable(fragment_stage_depth_write[1]),
        .in_addr(fragment_stage_addr1), .in_depth(fragment_stage_depth1),
        .out_valid(fragment_output_valid1),
        .out_enable(fragment_output_enable1),
        .out_probe(fragment_output_probe1),
        .out_depth_write_enable(fragment_output_depth_write1),
        .out_addr(fragment_output_addr1),
        .out_depth(fragment_output_depth1),
        .out_color(fragment_output_color1)
    );

    mygpu_fragment_pipeline fragment_pipeline2 (
        .clk(clk), .resetn(resetn), .flush(fragment_pipeline_flush),
        .in_valid(fragment_stage_valid), .in_enable(fragment_stage_enable[2]),
        .in_probe(fragment_stage_probe[2]),
        .in_texture_enable(fragment_stage_textured),
        .in_primary(fragment_stage_primary2), .in_texel(fragment_stage_texel2),
        .in_destination(fragment_stage_destination2),
        .in_texture_env(texture_env_q),
        .in_alpha_test_enable(alpha_test_enable_q),
        .in_alpha_func(alpha_func_q), .in_alpha_ref(alpha_ref_q),
        .in_blend_enable(blend_enable_q), .in_blend_mode(blend_mode_q),
        .in_depth_write_enable(fragment_stage_depth_write[2]),
        .in_addr(fragment_stage_addr2), .in_depth(fragment_stage_depth2),
        .out_valid(fragment_output_valid2),
        .out_enable(fragment_output_enable2),
        .out_probe(fragment_output_probe2),
        .out_depth_write_enable(fragment_output_depth_write2),
        .out_addr(fragment_output_addr2),
        .out_depth(fragment_output_depth2),
        .out_color(fragment_output_color2)
    );

    mygpu_fragment_pipeline fragment_pipeline3 (
        .clk(clk), .resetn(resetn), .flush(fragment_pipeline_flush),
        .in_valid(fragment_stage_valid), .in_enable(fragment_stage_enable[3]),
        .in_probe(fragment_stage_probe[3]),
        .in_texture_enable(fragment_stage_textured),
        .in_primary(fragment_stage_primary3), .in_texel(fragment_stage_texel3),
        .in_destination(fragment_stage_destination3),
        .in_texture_env(texture_env_q),
        .in_alpha_test_enable(alpha_test_enable_q),
        .in_alpha_func(alpha_func_q), .in_alpha_ref(alpha_ref_q),
        .in_blend_enable(blend_enable_q), .in_blend_mode(blend_mode_q),
        .in_depth_write_enable(fragment_stage_depth_write[3]),
        .in_addr(fragment_stage_addr3), .in_depth(fragment_stage_depth3),
        .out_valid(fragment_output_valid3),
        .out_enable(fragment_output_enable3),
        .out_probe(fragment_output_probe3),
        .out_depth_write_enable(fragment_output_depth_write3),
        .out_addr(fragment_output_addr3),
        .out_depth(fragment_output_depth3),
        .out_color(fragment_output_color3)
    );

    task advance_quad;
        begin
            if (!quad_advance_x_q && !quad_advance_y_q) begin
                state <= texture_enable_q ? ST_TEX_WAIT : ST_FLUSH;
            end else begin
                state <= overlap_quad_capture ? ST_DEPTH_COMPARE : ST_RUN;
            end
        end
    endtask

    // Payload registers are deliberately not reset. Their corresponding
    // pending_write_en bit is reset and is the only validity token. Keeping
    // reset out of these wide banks prevents the global GPU reset from being
    // folded into a high-fanout clock-enable network.
    always @(posedge clk) begin
        if (capture_pending0) begin
            pending_write_addr0 <= quad_bank_addr;
            pending_write_depth0 <= cur_depth;
            pending_destination_color0 <= tile_destination_color0;
            pending_destination_depth0 <= tile_destination_depth0;
            pending_primary_color0 <= interpolated_color0;
        end
        if (capture_depth_relation0) begin
            pending_depth_high_less[0] <=
                $signed(pending_write_depth0[31:16]) <
                $signed(pending_destination_depth0[31:16]);
            pending_depth_high_equal[0] <=
                pending_write_depth0[31:16] ==
                pending_destination_depth0[31:16];
            pending_depth_low_less[0] <=
                pending_write_depth0[15:0] <
                pending_destination_depth0[15:0];
            pending_depth_low_equal[0] <=
                pending_write_depth0[15:0] ==
                pending_destination_depth0[15:0];
        end
    end

    always @(posedge clk) begin
        if (capture_pending1) begin
            pending_write_addr1 <= quad_bank_addr;
            pending_write_depth1 <= cur_depth_next;
            pending_destination_color1 <= tile_destination_color1;
            pending_destination_depth1 <= tile_destination_depth1;
            pending_right_color_a <= cur_color_a_next;
            pending_right_color_r <= cur_color_r_next;
            pending_right_color_g <= cur_color_g_next;
            pending_right_color_b <= cur_color_b_next;
        end
        if (capture_depth_relation1) begin
            pending_depth_high_less[1] <=
                $signed(pending_write_depth1[31:16]) <
                $signed(pending_destination_depth1[31:16]);
            pending_depth_high_equal[1] <=
                pending_write_depth1[31:16] ==
                pending_destination_depth1[31:16];
            pending_depth_low_less[1] <=
                pending_write_depth1[15:0] <
                pending_destination_depth1[15:0];
            pending_depth_low_equal[1] <=
                pending_write_depth1[15:0] ==
                pending_destination_depth1[15:0];
        end
    end

    always @(posedge clk) begin
        if (capture_pending2) begin
            pending_write_addr2 <= quad_bank_addr;
            pending_write_depth2 <= bottom_depth;
            pending_destination_color2 <= tile_destination_color2;
            pending_destination_depth2 <= tile_destination_depth2;
            pending_primary_color2 <= interpolated_color2;
        end
        if (capture_depth_relation2) begin
            pending_depth_high_less[2] <=
                $signed(pending_write_depth2[31:16]) <
                $signed(pending_destination_depth2[31:16]);
            pending_depth_high_equal[2] <=
                pending_write_depth2[31:16] ==
                pending_destination_depth2[31:16];
            pending_depth_low_less[2] <=
                pending_write_depth2[15:0] <
                pending_destination_depth2[15:0];
            pending_depth_low_equal[2] <=
                pending_write_depth2[15:0] ==
                pending_destination_depth2[15:0];
        end
    end

    always @(posedge clk) begin
        if (capture_pending3) begin
            pending_write_addr3 <= quad_bank_addr;
            pending_write_depth3 <= bottom_depth_next;
            pending_destination_color3 <= tile_destination_color3;
            pending_destination_depth3 <= tile_destination_depth3;
            pending_bottom_right_color_a <= bottom_color_a_next;
            pending_bottom_right_color_r <= bottom_color_r_next;
            pending_bottom_right_color_g <= bottom_color_g_next;
            pending_bottom_right_color_b <= bottom_color_b_next;
        end
        if (capture_depth_relation3) begin
            pending_depth_high_less[3] <=
                $signed(pending_write_depth3[31:16]) <
                $signed(pending_destination_depth3[31:16]);
            pending_depth_high_equal[3] <=
                pending_write_depth3[31:16] ==
                pending_destination_depth3[31:16];
            pending_depth_low_less[3] <=
                pending_write_depth3[15:0] <
                pending_destination_depth3[15:0];
            pending_depth_low_equal[3] <=
                pending_write_depth3[15:0] ==
                pending_destination_depth3[15:0];
        end
    end

    // The preceding eval event loads row_right and cur_right identically.
    // Both banks can use the same bottom-right edge sums at row init.
    wire signed [31:0] init_bottom_right_edge0 = row_right_edge0 + b0_q;
    wire signed [31:0] init_bottom_right_edge1 = row_right_edge1 + b1_q;
    wire signed [31:0] init_bottom_right_edge2 = row_right_edge2 + b2_q;

    // The complete raster recurrence bank is initialized or advanced only by
    // registered FSM state. Keep it in a reset-independent process so the
    // global reset does not become the clock enable for sixty 32-bit payload
    // registers in every lane.
    always @(posedge clk) begin
        if (recurrence_eval_event) begin
            row_edge0 <= eval_edge0_start;
            row_edge1 <= eval_edge1_start;
            row_edge2 <= eval_edge2_start;
            row_right_edge0 <= eval_edge0_start + a0_q;
            row_right_edge1 <= eval_edge1_start + a1_q;
            row_right_edge2 <= eval_edge2_start + a2_q;
            row_depth <= eval_depth_start;
            row_u <= eval_u_start;
            row_v <= eval_v_start;
            row_inv_w <= eval_inv_w_start;
            row_right_inv_w <= eval_inv_w_start + inv_w_dx_q;
            row_color_a <= eval_color_a_start;
            row_color_r <= eval_color_r_start;
            row_color_g <= eval_color_g_start;
            row_color_b <= eval_color_b_start;

            cur_edge0 <= eval_edge0_start;
            cur_edge1 <= eval_edge1_start;
            cur_edge2 <= eval_edge2_start;
            cur_right_edge0 <= eval_edge0_start + a0_q;
            cur_right_edge1 <= eval_edge1_start + a1_q;
            cur_right_edge2 <= eval_edge2_start + a2_q;
            cur_depth <= eval_depth_start;
            cur_u <= eval_u_start;
            cur_v <= eval_v_start;
            cur_inv_w <= eval_inv_w_start;
            cur_right_inv_w <= eval_inv_w_start + inv_w_dx_q;
            cur_color_a <= eval_color_a_start;
            cur_color_r <= eval_color_r_start;
            cur_color_g <= eval_color_g_start;
            cur_color_b <= eval_color_b_start;
        end else if (recurrence_row_init_event) begin
            row_bottom_edge0 <= row_edge0 + b0_q;
            row_bottom_edge1 <= row_edge1 + b1_q;
            row_bottom_edge2 <= row_edge2 + b2_q;
            row_bottom_right_edge0 <= init_bottom_right_edge0;
            row_bottom_right_edge1 <= init_bottom_right_edge1;
            row_bottom_right_edge2 <= init_bottom_right_edge2;
            row_bottom_depth <= row_depth + z_dy_q;
            row_bottom_u <= row_u + u_dy_q;
            row_bottom_v <= row_v + v_dy_q;
            row_bottom_inv_w <= row_inv_w + inv_w_dy_q;
            row_bottom_right_inv_w <=
                row_right_inv_w + inv_w_dy_q;
            row_bottom_color_a <= row_color_a + color_a_dy_ext;
            row_bottom_color_r <= row_color_r + color_r_dy_ext;
            row_bottom_color_g <= row_color_g + color_g_dy_ext;
            row_bottom_color_b <= row_color_b + color_b_dy_ext;

            cur_bottom_edge0 <= cur_edge0 + b0_q;
            cur_bottom_edge1 <= cur_edge1 + b1_q;
            cur_bottom_edge2 <= cur_edge2 + b2_q;
            cur_bottom_right_edge0 <= init_bottom_right_edge0;
            cur_bottom_right_edge1 <= init_bottom_right_edge1;
            cur_bottom_right_edge2 <= init_bottom_right_edge2;
            cur_bottom_depth <= cur_depth + z_dy_q;
            cur_bottom_u <= cur_u + u_dy_q;
            cur_bottom_v <= cur_v + v_dy_q;
            cur_bottom_inv_w <= cur_inv_w + inv_w_dy_q;
            cur_bottom_right_inv_w <=
                cur_right_inv_w + inv_w_dy_q;
            cur_bottom_color_a <= cur_color_a + color_a_dy_ext;
            cur_bottom_color_r <= cur_color_r + color_r_dy_ext;
            cur_bottom_color_g <= cur_color_g + color_g_dy_ext;
            cur_bottom_color_b <= cur_color_b + color_b_dy_ext;
        end else if (recurrence_advance_x_event) begin
            cur_edge0 <= cur_edge0 + a0_step2;
            cur_edge1 <= cur_edge1 + a1_step2;
            cur_edge2 <= cur_edge2 + a2_step2;
            cur_right_edge0 <= cur_right_edge0 + a0_step2;
            cur_right_edge1 <= cur_right_edge1 + a1_step2;
            cur_right_edge2 <= cur_right_edge2 + a2_step2;
            cur_bottom_edge0 <= cur_bottom_edge0 + a0_step2;
            cur_bottom_edge1 <= cur_bottom_edge1 + a1_step2;
            cur_bottom_edge2 <= cur_bottom_edge2 + a2_step2;
            cur_bottom_right_edge0 <=
                cur_bottom_right_edge0 + a0_step2;
            cur_bottom_right_edge1 <=
                cur_bottom_right_edge1 + a1_step2;
            cur_bottom_right_edge2 <=
                cur_bottom_right_edge2 + a2_step2;
            cur_depth <= cur_depth + z_dx_step2;
            cur_bottom_depth <= cur_bottom_depth + z_dx_step2;
            cur_u <= cur_u + u_dx_step2;
            cur_v <= cur_v + v_dx_step2;
            cur_inv_w <= cur_inv_w + inv_w_dx_step2;
            cur_right_inv_w <= cur_right_inv_w + inv_w_dx_step2;
            cur_bottom_u <= cur_bottom_u + u_dx_step2;
            cur_bottom_v <= cur_bottom_v + v_dx_step2;
            cur_bottom_inv_w <= cur_bottom_inv_w + inv_w_dx_step2;
            cur_bottom_right_inv_w <=
                cur_bottom_right_inv_w + inv_w_dx_step2;
            cur_color_a <= cur_color_a + color_a_dx_step2;
            cur_color_r <= cur_color_r + color_r_dx_step2;
            cur_color_g <= cur_color_g + color_g_dx_step2;
            cur_color_b <= cur_color_b + color_b_dx_step2;
            cur_bottom_color_a <=
                cur_bottom_color_a + color_a_dx_step2;
            cur_bottom_color_r <=
                cur_bottom_color_r + color_r_dx_step2;
            cur_bottom_color_g <=
                cur_bottom_color_g + color_g_dx_step2;
            cur_bottom_color_b <=
                cur_bottom_color_b + color_b_dx_step2;
        end else if (recurrence_advance_y_event) begin
            row_edge0 <= row_edge0 + b0_step2;
            row_edge1 <= row_edge1 + b1_step2;
            row_edge2 <= row_edge2 + b2_step2;
            row_right_edge0 <= row_right_edge0 + b0_step2;
            row_right_edge1 <= row_right_edge1 + b1_step2;
            row_right_edge2 <= row_right_edge2 + b2_step2;
            row_bottom_edge0 <= row_bottom_edge0 + b0_step2;
            row_bottom_edge1 <= row_bottom_edge1 + b1_step2;
            row_bottom_edge2 <= row_bottom_edge2 + b2_step2;
            row_bottom_right_edge0 <=
                row_bottom_right_edge0 + b0_step2;
            row_bottom_right_edge1 <=
                row_bottom_right_edge1 + b1_step2;
            row_bottom_right_edge2 <=
                row_bottom_right_edge2 + b2_step2;
            row_depth <= row_depth + z_dy_step2;
            row_bottom_depth <= row_bottom_depth + z_dy_step2;
            row_u <= row_u + u_dy_step2;
            row_v <= row_v + v_dy_step2;
            row_inv_w <= row_inv_w + inv_w_dy_step2;
            row_right_inv_w <= row_right_inv_w + inv_w_dy_step2;
            row_bottom_u <= row_bottom_u + u_dy_step2;
            row_bottom_v <= row_bottom_v + v_dy_step2;
            row_bottom_inv_w <= row_bottom_inv_w + inv_w_dy_step2;
            row_bottom_right_inv_w <=
                row_bottom_right_inv_w + inv_w_dy_step2;
            row_color_a <= row_color_a + color_a_dy_step2;
            row_color_r <= row_color_r + color_r_dy_step2;
            row_color_g <= row_color_g + color_g_dy_step2;
            row_color_b <= row_color_b + color_b_dy_step2;
            row_bottom_color_a <=
                row_bottom_color_a + color_a_dy_step2;
            row_bottom_color_r <=
                row_bottom_color_r + color_r_dy_step2;
            row_bottom_color_g <=
                row_bottom_color_g + color_g_dy_step2;
            row_bottom_color_b <=
                row_bottom_color_b + color_b_dy_step2;

            cur_edge0 <= row_edge0 + b0_step2;
            cur_edge1 <= row_edge1 + b1_step2;
            cur_edge2 <= row_edge2 + b2_step2;
            cur_right_edge0 <= row_right_edge0 + b0_step2;
            cur_right_edge1 <= row_right_edge1 + b1_step2;
            cur_right_edge2 <= row_right_edge2 + b2_step2;
            cur_bottom_edge0 <= row_bottom_edge0 + b0_step2;
            cur_bottom_edge1 <= row_bottom_edge1 + b1_step2;
            cur_bottom_edge2 <= row_bottom_edge2 + b2_step2;
            cur_bottom_right_edge0 <=
                row_bottom_right_edge0 + b0_step2;
            cur_bottom_right_edge1 <=
                row_bottom_right_edge1 + b1_step2;
            cur_bottom_right_edge2 <=
                row_bottom_right_edge2 + b2_step2;
            cur_depth <= row_depth + z_dy_step2;
            cur_bottom_depth <= row_bottom_depth + z_dy_step2;
            cur_u <= row_u + u_dy_step2;
            cur_v <= row_v + v_dy_step2;
            cur_inv_w <= row_inv_w + inv_w_dy_step2;
            cur_right_inv_w <= row_right_inv_w + inv_w_dy_step2;
            cur_bottom_u <= row_bottom_u + u_dy_step2;
            cur_bottom_v <= row_bottom_v + v_dy_step2;
            cur_bottom_inv_w <= row_bottom_inv_w + inv_w_dy_step2;
            cur_bottom_right_inv_w <=
                row_bottom_right_inv_w + inv_w_dy_step2;
            cur_color_a <= row_color_a + color_a_dy_step2;
            cur_color_r <= row_color_r + color_r_dy_step2;
            cur_color_g <= row_color_g + color_g_dy_step2;
            cur_color_b <= row_color_b + color_b_dy_step2;
            cur_bottom_color_a <=
                row_bottom_color_a + color_a_dy_step2;
            cur_bottom_color_r <=
                row_bottom_color_r + color_r_dy_step2;
            cur_bottom_color_g <=
                row_bottom_color_g + color_g_dy_step2;
            cur_bottom_color_b <=
                row_bottom_color_b + color_b_dy_step2;
        end

        if (capture_quad) begin
            pending_coordinate_probe_pixel <= probe_coordinate_pixel;
            pending_coordinate_probe_bounds_pass <=
                probe_coordinate_bounds_pass;
        end
        if (state == ST_PROBE_CONVERT) begin
            // Preserve the Z-test decision with this probe record. The live
            // pending_* bank can advance to the following quad before the
            // registered diagnostic event is emitted.
            pending_coordinate_probe_depth_pass_q <=
                pending_coordinate_probe_depth_pass;
            pending_coordinate_probe_status <=
                PROBE_STATUS_COORDINATE |
                (texture_enable_q ? PROBE_STATUS_TEXTURED : 32'd0) |
                (pending_coordinate_probe_bounds_pass ?
                    PROBE_STATUS_BOUNDS_PASS : 32'd0) |
                (pending_coordinate_probe_bounds_pass &&
                 pending_coordinate_probe_inv_w_positive ?
                    PROBE_STATUS_INV_W_PASS : 32'd0) |
                (pending_coordinate_probe_edge_pass &&
                 pending_coordinate_probe_inv_w_positive ?
                    PROBE_STATUS_COVERAGE_PASS : 32'd0);
        end
    end

    // These payloads are visible only behind their matching valid/pending
    // control bits. Sample them independently of reset so resetn does not
    // become a clock-enable input for the wide texture and probe datapaths.
    always @(posedge clk) begin
        texture_meta_commit_data <= texture_issue_meta;
        texture_probe_meta_commit_data <= texture_issue_probe_data;
        texture_probe_u_commit_data <= texture_issue_probe_u;
        texture_probe_v_commit_data <= texture_issue_probe_v;

        perspective_probe_report_pixel <= perspective_meta_probe_pixel;
        perspective_probe_report_triangle <= perspective_meta_probe_triangle;
        perspective_probe_report_u_over_w <=
            perspective_meta_probe_u_over_w;
        perspective_probe_report_v_over_w <=
            perspective_meta_probe_v_over_w;
        perspective_probe_report_inv_w <= perspective_meta_probe_inv_w;
        perspective_probe_report_u <= perspective_commit_probe_u;
        perspective_probe_report_v <= perspective_commit_probe_v;

        probe_capture_textured <= fragment_stage_textured;
        probe_capture_pixel <= fragment_stage_probe_pixel;
        probe_capture_triangle <= fragment_stage_probe_triangle;
        probe_capture_u_over_w <= fragment_stage_probe_u_over_w;
        probe_capture_v_over_w <= fragment_stage_probe_v_over_w;
        probe_capture_inv_w <= fragment_stage_probe_inv_w;
        probe_capture_u <= fragment_stage_probe_u;
        probe_capture_v <= fragment_stage_probe_v;
        probe_capture_texel0 <= fragment_stage_texel0;
        probe_capture_texel1 <= fragment_stage_texel1;
        probe_capture_texel2 <= fragment_stage_texel2;
        probe_capture_texel3 <= fragment_stage_texel3;
        probe_capture_primary0 <= fragment_stage_primary0;
        probe_capture_primary1 <= fragment_stage_primary1;
        probe_capture_primary2 <= fragment_stage_primary2;
        probe_capture_primary3 <= fragment_stage_primary3;
        probe_capture_destination0 <= fragment_stage_destination0;
        probe_capture_destination1 <= fragment_stage_destination1;
        probe_capture_destination2 <= fragment_stage_destination2;
        probe_capture_destination3 <= fragment_stage_destination3;
        probe_capture_depth0 <= fragment_stage_depth0;
        probe_capture_depth1 <= fragment_stage_depth1;
        probe_capture_depth2 <= fragment_stage_depth2;
        probe_capture_depth3 <= fragment_stage_depth3;
        probe_capture_texture_debug <= fragment_stage_texture_debug;
    end

    // Isolate probe predicates that include pipeline/FSM state before they
    // enable the wide diagnostic result. The coordinate payload remains stable
    // through the following cycle, so registering its visibility token changes
    // diagnostic latency only and leaves raster/fragment sequencing untouched.
    always @(posedge clk) begin
        perspective_probe_event_pixel <= perspective_probe_report_pixel;
        perspective_probe_event_triangle <= perspective_probe_report_triangle;
        perspective_probe_event_u_over_w <=
            perspective_probe_report_u_over_w;
        perspective_probe_event_v_over_w <=
            perspective_probe_report_v_over_w;
        perspective_probe_event_inv_w <= perspective_probe_report_inv_w;
        perspective_probe_event_u <= perspective_probe_report_u;
        perspective_probe_event_v <= perspective_probe_report_v;

        if (!resetn) begin
            probe_event_perspective <= 1'b0;
            probe_event_coordinate <= 1'b0;
        end else begin
            probe_event_perspective <= perspective_probe_report_pending &&
                !fragment_probe_output_valid && !fragment_pipeline_flush;
            probe_event_coordinate <= probe_coordinate_event_raw &&
                !fragment_pipeline_flush;
        end
    end

    // The backend holds the setup record stable for the complete lane job.
    // Sample its static payload continuously so the accepted-start pulse only
    // controls the narrow FSM and dynamic scan origin, not 1,106 register CEs.
    always @(posedge clk) begin
        color_q <= setup_color;
        texture_enable_q <= setup_texture_enable;
        pipeline_state_q <= setup_pipeline_state;
        clear_color_q <= setup_clear_color;
        clip_min_x_abs_q <= clip_min_x_abs;
        clip_max_x_abs_q <= clip_max_x_abs;
        clip_min_y_abs_q <= clip_min_y_abs;
        clip_max_y_abs_q <= clip_max_y_abs;
        tile_x_upper_q <= clip_min_x_abs[10:4];
        tile_y_upper_q <= clip_min_y_abs[9:4];
        clip_min_x_rel_q <= clip_min_x_rel_even;
        clip_min_x_bound_q <= clip_min_x_abs[3:0];
        clip_max_x_bound_q <= clip_max_x_abs[3:0];
        clip_min_y_bound_q <= clip_min_y_abs[3:0];
        clip_max_y_bound_q <= clip_max_y_abs[3:0];
        a0_q <= setup_a0;
        b0_q <= setup_b0;
        c0_q <= setup_c0;
        a1_q <= setup_a1;
        b1_q <= setup_b1;
        c1_q <= setup_c1;
        a2_q <= setup_a2;
        b2_q <= setup_b2;
        c2_q <= setup_c2;
        z_dx_q <= setup_z_dx;
        z_dy_q <= setup_z_dy;
        z_c_q <= setup_z_c;
        u_dx_q <= setup_u_dx;
        precision_boost_q <= EXTRA_PRECISION != 0 && setup_precision_boost;
        color_fractional_q <= setup_color_fractional;
        u_dy_q <= setup_u_dy;
        u_c_q <= setup_u_c;
        v_dx_q <= setup_v_dx;
        v_dy_q <= setup_v_dy;
        v_c_q <= setup_v_c;
        inv_w_dx_q <= setup_inv_w_dx;
        inv_w_dy_q <= setup_inv_w_dy;
        inv_w_c_q <= setup_inv_w_c;
        color_a_dx_q <= setup_color_a_dx;
        color_a_dy_q <= setup_color_a_dy;
        color_a_c_q <= setup_color_a_c;
        color_r_dx_q <= setup_color_r_dx;
        color_r_dy_q <= setup_color_r_dy;
        color_r_c_q <= setup_color_r_c;
        color_g_dx_q <= setup_color_g_dx;
        color_g_dy_q <= setup_color_g_dy;
        color_g_c_q <= setup_color_g_c;
        color_b_dx_q <= setup_color_b_dx;
        color_b_dy_q <= setup_color_b_dy;
        color_b_c_q <= setup_color_b_c;
        triangle_index_q <= setup_triangle_index;
        texture_index_q <= setup_texture_index;
    end

    // probe_result_valid is the visibility token for this diagnostic record.
    // Initialize it at an accepted lane job and keep the 708-bit payload out
    // of global reset and out of the main raster-control write mux. Event
    // ordering below matches the original sequential process exactly.
    always @(posedge clk) begin
        if (state == ST_IDLE && start) begin
            probe_result_status <= 32'd0;
            probe_result_output_enabled <= 1'b0;
            probe_result_textured <= 1'b0;
            probe_result_pixel <= 2'd0;
            probe_result_triangle <= 32'd0;
            probe_result_u_over_w <= 32'sd0;
            probe_result_v_over_w <= 32'sd0;
            probe_result_inv_w <= 32'sd0;
            probe_result_u <= 32'sd0;
            probe_result_v <= 32'sd0;
            probe_result_texel <= 32'd0;
            probe_result_primary <= 32'd0;
            probe_result_destination <= 32'd0;
            probe_result_final <= 32'd0;
            probe_result_depth <= 32'sd0;
            probe_result_texture_debug <= 32'd0;
            probe_result_pipeline_state <= 32'd0;
            probe_result_stored_depth <= DEPTH_CLEAR;
            probe_result_texture_index <= 32'hffff_ffff;
            probe_result_u_dx <= 32'sd0;
            probe_result_u_dy <= 32'sd0;
            probe_result_u_c <= 32'sd0;
            probe_result_v_dx <= 32'sd0;
            probe_result_v_dy <= 32'sd0;
            probe_result_v_c <= 32'sd0;
        end

        if (probe_event_perspective) begin
            probe_result_status <= probe_result_status |
                PROBE_STATUS_TEXTURED |
                PROBE_STATUS_PERSPECTIVE;
            probe_result_output_enabled <= 1'b0;
            probe_result_textured <= 1'b1;
            probe_result_pixel <= perspective_probe_event_pixel;
            probe_result_triangle <= perspective_probe_event_triangle;
            probe_result_u_over_w <= perspective_probe_event_u_over_w;
            probe_result_v_over_w <= perspective_probe_event_v_over_w;
            probe_result_inv_w <= perspective_probe_event_inv_w;
            probe_result_u <= perspective_probe_event_u;
            probe_result_v <= perspective_probe_event_v;
            probe_result_texture_debug <= 32'd0;
        end

        if (probe_texture_event) begin
            probe_result_status <= probe_result_status |
                PROBE_STATUS_TEXTURED |
                PROBE_STATUS_TEXTURE_RSP;
            probe_result_output_enabled <= 1'b0;
            probe_result_textured <= 1'b1;
            probe_result_pixel <= probe_pending_pixel;
            probe_result_triangle <= probe_pending_triangle;
            probe_result_u_over_w <= probe_pending_u_over_w;
            probe_result_v_over_w <= probe_pending_v_over_w;
            probe_result_inv_w <= probe_pending_inv_w;
            probe_result_u <= probe_pending_u;
            probe_result_v <= probe_pending_v;
            probe_result_texel <= probe_pending_texel;
            probe_result_primary <= probe_pending_primary;
            probe_result_destination <= probe_pending_destination;
            probe_result_depth <= probe_pending_depth;
            probe_result_texture_debug <= probe_pending_texture_debug;
        end

        if (fragment_probe_output_valid) begin
            probe_result_status <= probe_result_status |
                PROBE_STATUS_VALID |
                PROBE_STATUS_FRAGMENT_OUT |
                (probe_pending_textured ?
                    PROBE_STATUS_TEXTURED : 32'd0) |
                (fragment_probe_output_enable ?
                    PROBE_STATUS_OUTPUT_ENABLED |
                    PROBE_STATUS_TILE_WRITE : 32'd0);
            probe_result_output_enabled <= fragment_probe_output_enable;
            probe_result_textured <= probe_pending_textured;
            probe_result_pixel <= fragment_probe_output_pixel;
            probe_result_triangle <= probe_pending_triangle;
            probe_result_u_over_w <= probe_pending_u_over_w;
            probe_result_v_over_w <= probe_pending_v_over_w;
            probe_result_inv_w <= probe_pending_inv_w;
            probe_result_u <= probe_pending_u;
            probe_result_v <= probe_pending_v;
            probe_result_texel <= probe_pending_texel;
            probe_result_primary <= probe_pending_primary;
            probe_result_destination <= probe_pending_destination;
            probe_result_final <= fragment_probe_output_enable ?
                fragment_probe_output_color : probe_pending_destination;
            probe_result_depth <= probe_pending_depth;
            probe_result_texture_debug <= probe_pending_texture_debug;
            probe_result_pipeline_state <=
                {precision_boost_q, 8'd0, pipeline_state_q};
            probe_result_texture_index <= texture_enable_q ?
                {20'd0, texture_index_q} : 32'hffff_ffff;
            probe_result_u_dx <= u_dx_q;
            probe_result_u_dy <= u_dy_q;
            probe_result_u_c <= u_c_q;
            probe_result_v_dx <= v_dx_q;
            probe_result_v_dy <= v_dy_q;
            probe_result_v_c <= v_c_q;
        end

        if (probe_dispatch_event) begin
            probe_result_status <= PROBE_STATUS_TILE_DISPATCH |
                (texture_enable_q ? PROBE_STATUS_TEXTURED : 32'd0);
            probe_result_output_enabled <= 1'b0;
            probe_result_textured <= texture_enable_q;
            probe_result_pixel <= 2'd0;
            probe_result_triangle <= triangle_index_q;
            probe_result_u_over_w <= 32'sd0;
            probe_result_v_over_w <= 32'sd0;
            probe_result_inv_w <= 32'sd0;
            probe_result_u <= 32'sd0;
            probe_result_v <= 32'sd0;
            probe_result_texel <= 32'd0;
            probe_result_primary <= 32'd0;
            probe_result_destination <= 32'd0;
            probe_result_final <= 32'd0;
            probe_result_depth <= 32'sd0;
            probe_result_texture_debug <= 32'd0;
            probe_result_pipeline_state <= {precision_boost_q, 31'd0};
            probe_result_stored_depth <= DEPTH_CLEAR;
            probe_result_texture_index <= texture_enable_q ?
                {20'd0, texture_index_q} : 32'hffff_ffff;
            probe_result_u_dx <= u_dx_q;
            probe_result_u_dy <= u_dy_q;
            probe_result_u_c <= u_c_q;
            probe_result_v_dx <= v_dx_q;
            probe_result_v_dy <= v_dy_q;
            probe_result_v_c <= v_c_q;
        end

        if (probe_event_coordinate) begin
            probe_result_status <= probe_result_status |
                pending_coordinate_probe_final_status;
            probe_result_output_enabled <= 1'b0;
            probe_result_textured <= texture_enable_q;
            probe_result_pixel <= pending_coordinate_probe_pixel;
            probe_result_triangle <= triangle_index_q;
            probe_result_u_over_w <= pending_probe_u_over_w;
            probe_result_v_over_w <= pending_probe_v_over_w;
            probe_result_inv_w <= pending_probe_inv_w;
            probe_result_u <= 32'sd0;
            probe_result_v <= 32'sd0;
            probe_result_texel <= 32'd0;
            probe_result_primary <= pending_coordinate_probe_primary;
            probe_result_destination <= pending_coordinate_probe_destination;
            probe_result_final <= pending_coordinate_probe_destination;
            probe_result_depth <= pending_coordinate_probe_depth;
            probe_result_texture_debug <= 32'd0;
            probe_result_pipeline_state <=
                {precision_boost_q, 8'd0, pipeline_state_q};
            probe_result_stored_depth <=
                pending_coordinate_probe_stored_depth;
            probe_result_texture_index <= texture_enable_q ?
                {20'd0, texture_index_q} : 32'hffff_ffff;
            probe_result_u_dx <= u_dx_q;
            probe_result_u_dy <= u_dy_q;
            probe_result_u_c <= u_c_q;
            probe_result_v_dx <= v_dx_q;
            probe_result_v_dy <= v_dy_q;
            probe_result_v_c <= v_c_q;
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            state <= ST_IDLE;
            pending_write_en0 <= 1'b0;
            pending_inv_w_pass0 <= 1'b0;
            pending_write_depth_en0 <= 1'b0;
            pending_write_en1 <= 1'b0;
            pending_inv_w_pass1 <= 1'b0;
            pending_write_depth_en1 <= 1'b0;
            pending_write_en2 <= 1'b0;
            pending_inv_w_pass2 <= 1'b0;
            pending_write_depth_en2 <= 1'b0;
            pending_write_en3 <= 1'b0;
            pending_inv_w_pass3 <= 1'b0;
            pending_write_depth_en3 <= 1'b0;
            pending_quad_coverage_nonempty_q <= 1'b0;
            pending_probe_valid <= 1'b0;
            pending_coordinate_probe_valid <= 1'b0;
            quad_advance_x_q <= 1'b0;
            quad_advance_y_q <= 1'b0;
            recurrence_eval_q <= 1'b0;
            recurrence_row_init_q <= 1'b0;
            recurrence_scan_q <= 1'b0;
            recurrence_dispatch_q <= 1'b0;
            quad_commit_valid <= 1'b0;
            quad_alloc_ptr <= {QUAD_QUEUE_PTR_WIDTH{1'b0}};
            perspective_issue_ptr <= {QUAD_QUEUE_PTR_WIDTH{1'b0}};
            perspective_rsp_ptr <= {QUAD_QUEUE_PTR_WIDTH{1'b0}};
            texture_issue_ptr <= {QUAD_QUEUE_PTR_WIDTH{1'b0}};
            texture_meta_commit_valid <= 1'b0;
            texture_meta_write_ptr <=
                {TEXTURE_CONTEXT_PTR_WIDTH{1'b0}};
            texture_meta_read_ptr <=
                {TEXTURE_CONTEXT_PTR_WIDTH{1'b0}};
            texture_meta_committed_count <=
                {(TEXTURE_CONTEXT_PTR_WIDTH + 1){1'b0}};
            quad_total_count <= {QUAD_QUEUE_COUNT_WIDTH{1'b0}};
            perspective_wait_count <=
                {QUAD_QUEUE_COUNT_WIDTH{1'b0}};
            perspective_inflight_count <=
                {QUAD_QUEUE_COUNT_WIDTH{1'b0}};
            texture_ready_count <= {QUAD_QUEUE_COUNT_WIDTH{1'b0}};
            texture_inflight_count <=
                {QUAD_QUEUE_COUNT_WIDTH{1'b0}};
            quad_pipeline_fault <= 1'b0;
            fragment_inflight_count <= 5'd0;
            dispatch_probe_eval_pending <= 1'b0;
            dispatch_probe_pending <= 1'b0;
            probe_pending_textured <= 1'b0;
            perspective_probe_report_pending <= 1'b0;
            texture_probe_report_pending <= 1'b0;
            probe_capture_valid <= 1'b0;
            tile_write_en0 <= 1'b0;
            tile_write_depth_en0 <= 1'b0;
            tile_write_en1 <= 1'b0;
            tile_write_depth_en1 <= 1'b0;
            tile_write_en2 <= 1'b0;
            tile_write_depth_en2 <= 1'b0;
            tile_write_en3 <= 1'b0;
            tile_write_depth_en3 <= 1'b0;
            probe_result_valid <= 1'b0;
            busy <= 1'b0;
            done <= 1'b0;
            error <= 1'b0;
        end else begin
            tile_write_en0 <= 1'b0;
            tile_write_en1 <= 1'b0;
            tile_write_en2 <= 1'b0;
            tile_write_en3 <= 1'b0;
            tile_write_depth_en0 <= 1'b0;
            tile_write_depth_en1 <= 1'b0;
            tile_write_depth_en2 <= 1'b0;
            tile_write_depth_en3 <= 1'b0;
            done <= 1'b0;
            probe_result_valid <= 1'b0;
            quad_commit_valid <= 1'b0;
            recurrence_eval_q <= 1'b0;
            recurrence_row_init_q <= 1'b0;
            recurrence_scan_q <= 1'b0;
            recurrence_dispatch_q <= 1'b0;
            dispatch_probe_eval_pending <= 1'b0;
            dispatch_probe_pending <= 1'b0;
            texture_probe_report_pending <= 1'b0;
            // Metadata and the perspective payload are both local registered
            // response records when this token is formed.  The diagnostic
            // event is delayed by one cycle; raster and texture scheduling do
            // not consume it.
            perspective_probe_report_pending <=
                perspective_commit_valid &&
                perspective_meta_probe_valid &&
                !fragment_pipeline_flush;
            probe_capture_valid <= fragment_stage_valid &&
                (|fragment_stage_probe);
            texture_meta_commit_valid <= texture_request_accepted;

            if (dispatch_probe_eval_pending) begin
                dispatch_probe_pending <=
                    probe_x >= clip_min_x_abs_q &&
                    probe_x <= clip_max_x_abs_q &&
                    probe_y >= clip_min_y_abs_q &&
                    probe_y <= clip_max_y_abs_q;
            end

            if (fragment_output_valid) begin
                if (fragment_output_enable0) begin
                    tile_write_en0 <= 1'b1;
                    tile_write_depth_en0 <= fragment_output_depth_write0;
                    tile_write_addr0 <= fragment_output_addr0;
                    tile_write_depth0 <= fragment_output_depth0;
                    tile_write_color0 <= fragment_output_color0;
                end
                if (fragment_output_enable1) begin
                    tile_write_en1 <= 1'b1;
                    tile_write_depth_en1 <= fragment_output_depth_write1;
                    tile_write_addr1 <= fragment_output_addr1;
                    tile_write_depth1 <= fragment_output_depth1;
                    tile_write_color1 <= fragment_output_color1;
                end
                if (fragment_output_enable2) begin
                    tile_write_en2 <= 1'b1;
                    tile_write_depth_en2 <= fragment_output_depth_write2;
                    tile_write_addr2 <= fragment_output_addr2;
                    tile_write_depth2 <= fragment_output_depth2;
                    tile_write_color2 <= fragment_output_color2;
                end
                if (fragment_output_enable3) begin
                    tile_write_en3 <= 1'b1;
                    tile_write_depth_en3 <= fragment_output_depth_write3;
                    tile_write_addr3 <= fragment_output_addr3;
                    tile_write_depth3 <= fragment_output_depth3;
                    tile_write_color3 <= fragment_output_color3;
                end
            end

            if (quad_slot_allocate)
                quad_alloc_ptr <= quad_alloc_ptr + 1'b1;

            if (perspective_request_accepted)
                perspective_issue_ptr <= perspective_issue_ptr + 1'b1;

            if (perspective_response)
                perspective_rsp_ptr <= perspective_rsp_ptr + 1'b1;

            if (texture_meta_commit_valid) begin
                texture_meta_fifo[texture_meta_write_ptr] <=
                    texture_meta_commit_data;
                texture_probe_meta_fifo[texture_meta_write_ptr] <=
                    texture_probe_meta_commit_data;
                texture_probe_u_fifo[texture_meta_write_ptr] <=
                    texture_probe_u_commit_data;
                texture_probe_v_fifo[texture_meta_write_ptr] <=
                    texture_probe_v_commit_data;
                texture_meta_write_ptr <= texture_meta_write_ptr + 1'b1;
            end
            if (texture_request_accepted) begin
                texture_issue_ptr <= texture_issue_ptr + 1'b1;
            end
            if (texture_response)
                texture_meta_read_ptr <= texture_meta_read_ptr + 1'b1;
            case ({texture_meta_commit_valid, texture_response})
                2'b10: texture_meta_committed_count <=
                    texture_meta_committed_count + 1'b1;
                2'b01: texture_meta_committed_count <=
                    texture_meta_committed_count - 1'b1;
                default: begin end
            endcase

            if (!quad_pipeline_fault) begin
                case ({quad_slot_allocate, texture_request_accepted})
                    2'b10: quad_total_count <= quad_total_count + 1'b1;
                    2'b01: quad_total_count <= quad_total_count - 1'b1;
                    default: begin end
                endcase
                case ({quad_slot_allocate,
                       perspective_request_accepted})
                    2'b10: perspective_wait_count <=
                        perspective_wait_count + 1'b1;
                    2'b01: perspective_wait_count <=
                        perspective_wait_count - 1'b1;
                    default: begin end
                endcase
                case ({perspective_request_accepted,
                       perspective_response})
                    2'b10: perspective_inflight_count <=
                        perspective_inflight_count + 1'b1;
                    2'b01: perspective_inflight_count <=
                        perspective_inflight_count - 1'b1;
                    default: begin end
                endcase
                case ({perspective_commit_valid,
                       texture_request_accepted})
                    2'b10: texture_ready_count <=
                        texture_ready_count + 1'b1;
                    2'b01: texture_ready_count <=
                        texture_ready_count - 1'b1;
                    default: begin end
                endcase
                case ({texture_request_accepted, texture_response})
                    2'b10: texture_inflight_count <=
                        texture_inflight_count + 1'b1;
                    2'b01: texture_inflight_count <=
                        texture_inflight_count - 1'b1;
                    default: begin end
                endcase
            end else begin
                if (perspective_response)
                    perspective_inflight_count <=
                        perspective_inflight_count - 1'b1;
                if (texture_response)
                    texture_inflight_count <=
                        texture_inflight_count - 1'b1;
            end

            // Probe payloads and their visibility token consume the registered
            // event stage above. The raw pipeline predicates therefore fan out
            // only to five local event flops.
            if (probe_event_any || fragment_probe_output_valid)
                probe_result_valid <= 1'b1;

            // Probe capture is diagnostic-only.  First register the four raw
            // pixel payloads and selector, then select one pixel locally on
            // the following cycle.  This keeps the TMU response FIFO output
            // away from a wide selector on the 400 MHz render path.
            // A flush suppresses the visibility token below. Let the
            // diagnostic payload consume only the registered capture token,
            // so the FSM-derived flush predicate does not drive hundreds of
            // payload clock-enable pins across the lane.
            if (probe_capture_valid) begin
                probe_pending_textured <= probe_capture_textured;
                probe_pending_pixel <= probe_capture_pixel;
                probe_pending_triangle <= probe_capture_triangle;
                probe_pending_u_over_w <= probe_capture_u_over_w;
                probe_pending_v_over_w <= probe_capture_v_over_w;
                probe_pending_inv_w <= probe_capture_inv_w;
                probe_pending_u <= probe_capture_u;
                probe_pending_v <= probe_capture_v;
                case (probe_capture_pixel)
                    2'd0: begin
                        probe_pending_texel <= probe_capture_textured ?
                            probe_capture_texel0 : 32'd0;
                        probe_pending_primary <= probe_capture_primary0;
                        probe_pending_destination <=
                            probe_capture_destination0;
                        probe_pending_depth <= probe_capture_depth0;
                    end
                    2'd1: begin
                        probe_pending_texel <= probe_capture_textured ?
                            probe_capture_texel1 : 32'd0;
                        probe_pending_primary <= probe_capture_primary1;
                        probe_pending_destination <=
                            probe_capture_destination1;
                        probe_pending_depth <= probe_capture_depth1;
                    end
                    2'd2: begin
                        probe_pending_texel <= probe_capture_textured ?
                            probe_capture_texel2 : 32'd0;
                        probe_pending_primary <= probe_capture_primary2;
                        probe_pending_destination <=
                            probe_capture_destination2;
                        probe_pending_depth <= probe_capture_depth2;
                    end
                    default: begin
                        probe_pending_texel <= probe_capture_textured ?
                            probe_capture_texel3 : 32'd0;
                        probe_pending_primary <= probe_capture_primary3;
                        probe_pending_destination <=
                            probe_capture_destination3;
                        probe_pending_depth <= probe_capture_depth3;
                    end
                endcase
                probe_pending_texture_debug <=
                    probe_capture_texture_debug;
                texture_probe_report_pending <= probe_capture_textured;
            end

            if (fragment_pipeline_flush) begin
                fragment_inflight_count <= 5'd0;
                texture_probe_report_pending <= 1'b0;
            end else begin
                case ({fragment_stage_valid, fragment_output_valid})
                    2'b10: fragment_inflight_count <=
                        fragment_inflight_count + 5'd1;
                    2'b01: fragment_inflight_count <=
                        fragment_inflight_count - 5'd1;
                    default: begin end
                endcase
            end

            // The pending bank can capture its successor on the edge that
            // dispatch consumes the current record. Scan advances once on
            // the following depth edge and then holds through backpressure.
            if (capture_quad) begin
                quad_advance_x_q <= quad_has_next_x;
                quad_advance_y_q <= quad_has_next_y;
                pending_write_en0 <= pixel0_edge_coverage_pass;
                pending_inv_w_pass0 <= pixel0_inv_w_positive;
                pending_write_depth_en0 <=
                    fragment_depth_write_enable;
                pending_write_en1 <= pixel1_edge_coverage_pass;
                pending_inv_w_pass1 <= pixel1_inv_w_positive;
                pending_write_depth_en1 <=
                    fragment_depth_write_enable;
                pending_write_en2 <= pixel2_edge_coverage_pass;
                pending_inv_w_pass2 <= pixel2_inv_w_positive;
                pending_write_depth_en2 <=
                    fragment_depth_write_enable;
                pending_write_en3 <= pixel3_edge_coverage_pass;
                pending_inv_w_pass3 <= pixel3_inv_w_positive;
                pending_write_depth_en3 <=
                    fragment_depth_write_enable;
                pending_probe_valid <= probe_coordinate_any;
                pending_probe_pixel <= probe_coordinate_pixel;
                // Probe payload is ignored unless pending_probe_valid is
                // set. Sample it on every raster step so the distributed
                // coordinate match does not drive three wide register
                // clock enables across the lane.
                pending_probe_u_over_w_raw <=
                    current_probe_u_over_w_raw;
                pending_probe_v_over_w_raw <=
                    current_probe_v_over_w_raw;
                pending_probe_inv_w_raw <=
                    current_probe_inv_w_raw;
                pending_probe_triangle <= triangle_index_q;
                pending_coordinate_probe_valid <= probe_enable && probe_coordinate_any;
                recurrence_scan_q <= 1'b1;
            end
            if (recurrence_scan_q && !quad_pipeline_fault) begin
                if (quad_advance_x_q) begin
                    scan_x_rel <= scan_x_rel + 4'd2;
                end else if (quad_advance_y_q) begin
                    scan_y_rel <= scan_y_rel + 4'd2;
                    scan_x_rel <= clip_min_x_rel_q;
                end
            end

            case (state)
                ST_IDLE: begin
                    busy <= 1'b0;
                    pending_quad_coverage_nonempty_q <= 1'b0;
                    pending_write_en0 <= 1'b0;
                    pending_write_en1 <= 1'b0;
                    pending_write_en2 <= 1'b0;
                    pending_write_en3 <= 1'b0;
                    pending_write_depth_en0 <= 1'b0;
                    pending_write_depth_en1 <= 1'b0;
                    pending_write_depth_en2 <= 1'b0;
                    pending_write_depth_en3 <= 1'b0;
                    pending_probe_valid <= 1'b0;
                    quad_alloc_ptr <=
                        {QUAD_QUEUE_PTR_WIDTH{1'b0}};
                    perspective_issue_ptr <=
                        {QUAD_QUEUE_PTR_WIDTH{1'b0}};
                    perspective_rsp_ptr <=
                        {QUAD_QUEUE_PTR_WIDTH{1'b0}};
                    texture_issue_ptr <=
                        {QUAD_QUEUE_PTR_WIDTH{1'b0}};
                    texture_meta_commit_valid <= 1'b0;
                    texture_meta_write_ptr <=
                        {TEXTURE_CONTEXT_PTR_WIDTH{1'b0}};
                    texture_meta_read_ptr <=
                        {TEXTURE_CONTEXT_PTR_WIDTH{1'b0}};
                    texture_meta_committed_count <=
                        {(TEXTURE_CONTEXT_PTR_WIDTH + 1){1'b0}};
                    quad_total_count <=
                        {QUAD_QUEUE_COUNT_WIDTH{1'b0}};
                    perspective_wait_count <=
                        {QUAD_QUEUE_COUNT_WIDTH{1'b0}};
                    perspective_inflight_count <=
                        {QUAD_QUEUE_COUNT_WIDTH{1'b0}};
                    texture_ready_count <=
                        {QUAD_QUEUE_COUNT_WIDTH{1'b0}};
                    texture_inflight_count <=
                        {QUAD_QUEUE_COUNT_WIDTH{1'b0}};
                    quad_pipeline_fault <= 1'b0;
                    if (start) begin
                        dispatch_probe_eval_pending <= probe_enable;
                        scan_x_rel <= clip_min_x_rel_even;
                        scan_y_rel <= clip_min_y_rel_even;
                        busy <= 1'b1;
                        error <= 1'b0;
                        state <= ST_EVAL_MUL;
                    end
                end

                ST_EVAL_MUL: begin
                    state <= ST_EVAL_PIPE;
                end

                ST_EVAL_PIPE: begin
                    if (plane_eval_done) begin
                        recurrence_eval_q <= 1'b1;
                        state <= ST_EVAL_SUM;
                    end
                end

                ST_EVAL_SUM: begin
                    recurrence_row_init_q <= 1'b1;
                    state <= ST_ROW_INIT;
                end

                ST_ROW_INIT: begin
                    state <= ST_RUN;
                end

                ST_RUN: begin
                    state <= ST_DEPTH_COMPARE;
                end

                ST_DEPTH_COMPARE: begin
                    // Debug metadata conversion runs alongside the existing
                    // depth stage, without entering the legacy probe state.
                    if (ENABLE_WRITE_DETAILS != 0) begin
                        pending_probe_u_over_w <= varying_to_native(pending_probe_u_over_w_raw);
                        pending_probe_v_over_w <= varying_to_native(pending_probe_v_over_w_raw);
                        pending_probe_inv_w <= varying_to_native(pending_probe_inv_w_raw);
                    end
                    pending_quad_coverage_nonempty_q <=
                        pending_quad_coverage_nonempty;
                    if (!pending_coordinate_probe_valid &&
                        dispatch_can_advance_pending)
                        recurrence_dispatch_q <= 1'b1;
                    state <= pending_coordinate_probe_valid ?
                        ST_PROBE_CONVERT : ST_QUAD_DISPATCH;
                end

                ST_PROBE_CONVERT: begin
                    // This diagnostic conversion only runs for the selected
                    // probe coordinate. Keeping it out of ST_RUN removes its
                    // carry chain from the 400 MHz interpolant recurrence.
                    pending_probe_u_over_w <=
                        varying_to_native(pending_probe_u_over_w_raw);
                    pending_probe_v_over_w <=
                        varying_to_native(pending_probe_v_over_w_raw);
                    pending_probe_inv_w <=
                        varying_to_native(pending_probe_inv_w_raw);
                    // Reuse the registered raster decisions from ST_RUN.  This
                    // keeps the pixel-1 edge recurrence carry chain local to
                    // the real coverage register instead of duplicating it in
                    // the diagnostic status path.
                    if (dispatch_can_advance_q)
                        recurrence_dispatch_q <= 1'b1;
                    state <= ST_QUAD_DISPATCH;
                end

                ST_QUAD_DISPATCH: begin
                    // Capacity is normally reserved in DEPTH_COMPARE (or the
                    // optional probe stage). If the quad arrived while the
                    // queue was full, arm the same local token once a slot is
                    // released and consume it on the following cycle.
                    if (!recurrence_dispatch_q && dispatch_can_advance_q)
                        recurrence_dispatch_q <= 1'b1;
                    if (quad_slot_reserve) begin
                        quad_commit_valid <= pending_quad_nonempty;
                    end
                    if (recurrence_dispatch_q) begin
                        if (texture_enable_q) begin
                            if (!pending_quad_coverage_nonempty_q) begin
                                advance_quad();
                            end else if (quad_slot_reserve) begin
                                advance_quad();
                            end
                        end else begin
                            advance_quad();
                        end
                    end
                end

                ST_PERSPECTIVE_START: begin
                    state <= ST_TEX_WAIT;
                end

                ST_PERSPECTIVE_WAIT: begin
                    state <= ST_TEX_WAIT;
                end

                ST_TEX_WAIT: begin
                    if (((quad_pipeline_fault &&
                          perspective_inflight_count == 0 &&
                         texture_inflight_count == 0) ||
                         (!quad_pipeline_fault &&
                          quad_total_count == 0 &&
                          texture_inflight_count == 0 &&
                          !quad_commit_valid)) &&
                        fragment_pipeline_drained) begin
                        pending_write_en0 <= 1'b0;
                        pending_write_en1 <= 1'b0;
                        pending_write_en2 <= 1'b0;
                        pending_write_en3 <= 1'b0;
                        pending_write_depth_en0 <= 1'b0;
                        pending_write_depth_en1 <= 1'b0;
                        pending_write_depth_en2 <= 1'b0;
                        pending_write_depth_en3 <= 1'b0;
                        pending_probe_valid <= 1'b0;
                        busy <= 1'b0;
                        done <= 1'b1;
                        error <= quad_pipeline_fault;
                        state <= ST_IDLE;
                    end
                end

                ST_FLUSH: begin
                    if (fragment_pipeline_drained) begin
                        pending_write_en0 <= 1'b0;
                        pending_write_en1 <= 1'b0;
                        pending_write_en2 <= 1'b0;
                        pending_write_en3 <= 1'b0;
                        pending_write_depth_en0 <= 1'b0;
                        pending_write_depth_en1 <= 1'b0;
                        pending_write_depth_en2 <= 1'b0;
                        pending_write_depth_en3 <= 1'b0;
                        pending_probe_valid <= 1'b0;
                        busy <= 1'b0;
                        done <= 1'b1;
                        state <= ST_IDLE;
                    end
                end

                default: begin
                    busy <= 1'b0;
                    pending_write_en0 <= 1'b0;
                    pending_write_en1 <= 1'b0;
                    pending_write_en2 <= 1'b0;
                    pending_write_en3 <= 1'b0;
                    pending_write_depth_en0 <= 1'b0;
                    pending_write_depth_en1 <= 1'b0;
                    pending_write_depth_en2 <= 1'b0;
                    pending_write_depth_en3 <= 1'b0;
                    pending_probe_valid <= 1'b0;
                    state <= ST_IDLE;
                end
            endcase

            if (quad_pipeline_fault_event) begin
                texture_meta_commit_valid <= 1'b0;
                pending_write_en0 <= 1'b0;
                pending_write_en1 <= 1'b0;
                pending_write_en2 <= 1'b0;
                pending_write_en3 <= 1'b0;
                pending_write_depth_en0 <= 1'b0;
                pending_write_depth_en1 <= 1'b0;
                pending_write_depth_en2 <= 1'b0;
                pending_write_depth_en3 <= 1'b0;
                pending_probe_valid <= 1'b0;
                quad_total_count <=
                    {QUAD_QUEUE_COUNT_WIDTH{1'b0}};
                perspective_wait_count <=
                    {QUAD_QUEUE_COUNT_WIDTH{1'b0}};
                texture_ready_count <=
                    {QUAD_QUEUE_COUNT_WIDTH{1'b0}};
                texture_meta_committed_count <=
                    {(TEXTURE_CONTEXT_PTR_WIDTH + 1){1'b0}};
                quad_pipeline_fault <= 1'b1;
                pending_quad_coverage_nonempty_q <= 1'b0;
                error <= 1'b1;
                state <= ST_TEX_WAIT;
            end
        end
    end

endmodule
