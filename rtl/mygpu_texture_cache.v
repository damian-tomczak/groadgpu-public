`timescale 1ns / 1ps

module mygpu_texture_cache #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer CACHE_INDEX_WIDTH = 10,
    parameter integer SINGLE_CONTEXT = 0
) (
    input wire clk,
    input wire resetn,
    input wire flush,

    input wire [ADDR_WIDTH-1:0] texture_base_addr,
    input wire texture_indexed,
    input wire [ADDR_WIDTH-1:0] texture_palette_base_addr,
    input wire [14:0] texture_palette_key,
    input wire [31:0] texture_width,
    input wire [31:0] texture_height,
    input wire [31:0] texture_stride_bytes,
    input wire [7:0] texture_mip_level_count,
    input wire [2:0] texture_min_filter,
    input wire texture_mag_filter_linear,
    input wire [1:0] texture_wrap_s,
    input wire [1:0] texture_wrap_t,

    input wire req_valid,
    output wire req_ready,
    input wire req_fast_nearest,
    input wire signed [31:0] req_u0,
    input wire signed [31:0] req_v0,
    input wire signed [31:0] req_u1,
    input wire signed [31:0] req_v1,
    input wire signed [31:0] req_u2,
    input wire signed [31:0] req_v2,
    input wire signed [31:0] req_u3,
    input wire signed [31:0] req_v3,

    output reg rsp_valid,
    output reg rsp_error,
    output reg [31:0] rsp_texel0,
    output reg [31:0] rsp_texel1,
    output reg [31:0] rsp_texel2,
    output reg [31:0] rsp_texel3,
    output reg [31:0] rsp_debug,

    output wire mem_read_req,
    output reg [ADDR_WIDTH-1:0] mem_read_addr,
    input wire mem_read_grant,
    input wire [DATA_WIDTH-1:0] mem_read_rdata,
    input wire [1:0] mem_read_rresp,
    input wire mem_read_rvalid,
    output wire mem_read_rready,

    output reg [31:0] debug_hits,
    output reg [31:0] debug_misses,
    output reg [31:0] debug_fills,
    output reg [31:0] debug_flushes,
    output reg [31:0] debug_mshr_allocations,
    output reg [31:0] debug_mshr_coalesces,
    output reg [31:0] debug_hit_under_miss_cycles,
    output reg [31:0] debug_mshr_max_occupancy
);

    localparam integer CACHE_LINE_BEATS = 1;
    localparam integer CACHE_LINE_OFFSET_BITS = 4;
    localparam integer CACHE_TAG_WIDTH =
        ADDR_WIDTH - CACHE_INDEX_WIDTH - CACHE_LINE_OFFSET_BITS;
    localparam integer CONTEXT_COUNT = 4;
    localparam integer CONTEXT_SLOT_WIDTH = 2;
    localparam integer CONTEXT_INDEX_WIDTH = CONTEXT_SLOT_WIDTH + 2;
    // All project VRAM allocations live below 4 GiB. Keep offsets local to the
    // TMU at that natural width; the clock bridge restores the zero-extended
    // 64-bit AXI address at the domain boundary.
    localparam integer FAST_OFFSET_WIDTH = 32;
    localparam [1:0] AXI_RESP_OKAY = 2'b00;

    localparam [4:0] FE_IDLE = 5'd0;
    localparam [4:0] FE_LOD_ISSUE = 5'd1;
    localparam [4:0] FE_LOD_WAIT = 5'd2;
    localparam [4:0] FE_MIP_ISSUE = 5'd3;
    localparam [4:0] FE_MIP_WAIT = 5'd4;
    localparam [4:0] FE_SCALE_ISSUE = 5'd5;
    localparam [4:0] FE_SCALE_WAIT = 5'd6;
    localparam [4:0] FE_ROW_ISSUE = 5'd7;
    localparam [4:0] FE_ROW_WAIT = 5'd8;
    localparam [4:0] FE_ADDRESS_COMMIT = 5'd9;
    localparam [4:0] FE_LOD_LEVEL = 5'd10;
    localparam [4:0] FE_LOD_FRACTION = 5'd11;
    localparam [4:0] FE_LOD_COMMIT = 5'd12;
    localparam [4:0] FE_LOD_GROUP = 5'd13;
    localparam [4:0] FE_LOD_FLOOR = 5'd14;
    localparam [4:0] FE_LOD_SELECT = 5'd15;
    localparam [4:0] FE_LOD_REDUCE_PAIRS = 5'd16;
    localparam [4:0] FE_LOD_REDUCE_FINAL = 5'd17;
    localparam [4:0] FE_LOD_CLAMP = 5'd18;
    localparam [4:0] FE_SCALE_PREP = 5'd19;
    localparam [4:0] FE_LOD_ABS = 5'd20;
    localparam [4:0] FE_MIP_PREP = 5'd21;

    localparam [3:0] BE_IDLE = 4'd0;
    localparam [3:0] BE_LOOKUP = 4'd1;
    localparam [3:0] BE_LOOKUP_WAIT = 4'd2;
    localparam [3:0] BE_CONTEXT_LOAD = 4'd3;
    localparam [3:0] BE_ADDR_SELECT = 4'd4;
    localparam [3:0] BE_FILTER_H = 4'd7;
    localparam [3:0] BE_FILTER_V = 4'd8;
    localparam [3:0] BE_RESPONSE = 4'd10;
    localparam [3:0] BE_RESTORE = 4'd11;
    localparam [3:0] BE_SAVE_MISS = 4'd12;
    localparam [3:0] BE_SAVE_RESPONSE = 4'd13;
    localparam [3:0] BE_MISS_RESOLVE = 4'd14;
    localparam [2:0] MISS_IDLE = 3'd0;
    localparam [2:0] MISS_REQ = 3'd1;
    localparam [2:0] MISS_FILL = 3'd2;
    localparam [2:0] MISS_COMMIT = 3'd3;
    localparam [2:0] MISS_ERROR = 3'd4;
    localparam [2:0] PALETTE_REQ = 3'd5;
    localparam [2:0] PALETTE_FILL = 3'd6;
    localparam [2:0] PALETTE_STORE = 3'd7;

    localparam [4:0] MUL_TAG_LOD0 = 5'd0;
    localparam [4:0] MUL_TAG_LOD1 = 5'd1;
    localparam [4:0] MUL_TAG_LOD2 = 5'd2;
    localparam [4:0] MUL_TAG_LOD3 = 5'd3;
    localparam [4:0] MUL_TAG_MIP_AREA = 5'd4;
    localparam [4:0] MUL_TAG_SCALE_BASE = 5'd8;
    localparam [4:0] MUL_TAG_ROW_BASE = 5'd16;

    reg [4:0] fe_state;
    reg general_start_pending;
    reg [CONTEXT_SLOT_WIDTH-1:0] fe_slot;
    reg [3:0] fe_issue_index;
    reg [7:0] fe_target_level;
    reg [7:0] fe_current_level;
    reg [63:0] fe_lod_product0;
    reg [63:0] fe_lod_product1;
    reg [63:0] fe_lod_product2;
    reg [63:0] fe_lod_product3;
    reg [63:0] fe_lod_pair_max01;
    reg [63:0] fe_lod_pair_max23;
    reg [63:0] fe_lod_rho;
    reg [5:0] fe_lod_group_mask;
    reg [7:0] fe_lod_group_bits;
    reg [7:0] fe_lod_group_base;
    reg [7:0] fe_lod_raw_level;
    reg [7:0] fe_lod_floor;
    reg [7:0] fe_lod_fraction;
    reg [14:0] fe_lod_fraction_window;
    reg [2:0] fe_lod_fraction_shift;
    reg fe_lod_is_magnification;
    reg [7:0] fe_selected_level_reg;
    reg fe_selected_linear_reg;
    reg [ADDR_WIDTH-1:0] fe_texture_base;
    reg fe_texture_indexed;
    reg [31:0] fe_texture_width;
    reg [31:0] fe_texture_height;
    reg [31:0] fe_texture_stride;
    reg [7:0] fe_texture_mip_count;
    reg [2:0] fe_texture_min_filter;
    reg fe_texture_mag_linear;
    reg [1:0] fe_texture_wrap_s;
    reg [1:0] fe_texture_wrap_t;
    reg signed [31:0] fe_u [0:3];
    reg signed [31:0] fe_v [0:3];
    reg [15:0] fe_normalized [0:7];
    reg signed [32:0] fe_lod_signed_delta [0:3];
    reg [31:0] fe_lod_delta [0:3];
    reg [ADDR_WIDTH-1:0] fe_level_base;
    reg [31:0] fe_level_width;
    reg [31:0] fe_level_height;
    reg [31:0] fe_level_stride;
    reg [31:0] fe_next_width_q;
    reg [31:0] fe_next_height_q;
    reg [31:0] fe_next_stride_q;
    reg [31:0] fe_x [0:3];
    reg [31:0] fe_y [0:3];
    reg [31:0] fe_x_next [0:3];
    reg [31:0] fe_y_next [0:3];
    reg [7:0] fe_frac_x [0:3];
    reg [7:0] fe_frac_y [0:3];
    reg [63:0] fe_row0 [0:3];
    reg [63:0] fe_row1 [0:3];
    reg [31:0] fe_row_operand [0:7];
    reg [3:0] fe_commit_index;
    reg fe_commit_issue_done;
    reg fe_commit_coord_valid;
    reg [ADDR_WIDTH-1:0] fe_commit_base_q;
    reg [31:0] fe_commit_x_q;
    reg [31:0] fe_commit_y_q;
    reg [63:0] fe_commit_row_q;
    reg fe_commit_indexed_q;
    reg [1:0] fe_commit_tap_q;
    reg [CONTEXT_INDEX_WIDTH-1:0] fe_commit_context_index_q;
    reg [7:0] fe_commit_frac_x_q;
    reg [7:0] fe_commit_frac_y_q;
    reg fe_commit_offset_valid;
    reg [ADDR_WIDTH-1:0] fe_commit_base_row_q;
    reg [ADDR_WIDTH-1:0] fe_commit_offset_q;
    reg [1:0] fe_commit_offset_tap_q;
    reg [CONTEXT_INDEX_WIDTH-1:0] fe_commit_offset_context_index_q;
    reg [7:0] fe_commit_offset_frac_x_q;
    reg [7:0] fe_commit_offset_frac_y_q;
    reg fe_commit_addr_valid;
    reg [ADDR_WIDTH-1:0] fe_commit_addr_q;
    reg [1:0] fe_commit_addr_tap_q;
    reg [CONTEXT_INDEX_WIDTH-1:0] fe_commit_addr_context_index_q;
    reg [7:0] fe_commit_addr_frac_x_q;
    reg [7:0] fe_commit_addr_frac_y_q;

    reg [CONTEXT_COUNT-1:0] context_busy;
    reg [CONTEXT_COUNT-1:0] context_ready;
    reg [CONTEXT_SLOT_WIDTH-1:0] context_order [0:CONTEXT_COUNT-1];
    reg [CONTEXT_SLOT_WIDTH-1:0] context_order_wr;
    reg [CONTEXT_SLOT_WIDTH-1:0] context_order_rd;
    reg [CONTEXT_SLOT_WIDTH:0] context_count;
    reg response_stage_valid;
    reg [CONTEXT_SLOT_WIDTH-1:0] response_stage_slot;
    reg context_filter_linear [0:CONTEXT_COUNT-1];
    reg [7:0] context_mip0 [0:CONTEXT_COUNT-1];
    reg context_magnification [0:CONTEXT_COUNT-1];
    reg [2:0] context_min_filter [0:CONTEXT_COUNT-1];
    reg [CONTEXT_COUNT-1:0] context_uses_fast_offsets;
    reg [CONTEXT_COUNT-1:0] context_indexed;
    reg [ADDR_WIDTH-1:0]
        context_fast_base [0:CONTEXT_COUNT-1];
    (* ram_style = "distributed" *) reg [ADDR_WIDTH-1:0]
        context_fast_addr0 [0:CONTEXT_COUNT-1];
    (* ram_style = "distributed" *) reg [ADDR_WIDTH-1:0]
        context_fast_addr1 [0:CONTEXT_COUNT-1];
    (* ram_style = "distributed" *) reg [ADDR_WIDTH-1:0]
        context_fast_addr2 [0:CONTEXT_COUNT-1];
    (* ram_style = "distributed" *) reg [ADDR_WIDTH-1:0]
        context_fast_addr3 [0:CONTEXT_COUNT-1];
    (* ram_style = "distributed" *) reg [ADDR_WIDTH-1:0]
        context_addr0 [0:CONTEXT_COUNT*4-1];
    (* ram_style = "distributed" *) reg [ADDR_WIDTH-1:0]
        context_addr1 [0:CONTEXT_COUNT*4-1];
    (* ram_style = "distributed" *) reg [ADDR_WIDTH-1:0]
        context_addr2 [0:CONTEXT_COUNT*4-1];
    (* ram_style = "distributed" *) reg [ADDR_WIDTH-1:0]
        context_addr3 [0:CONTEXT_COUNT*4-1];
    reg [7:0] context_frac_x [0:CONTEXT_COUNT*4-1];
    reg [7:0] context_frac_y [0:CONTEXT_COUNT*4-1];
    reg [CONTEXT_COUNT-1:0] context_done;
    reg [CONTEXT_COUNT-1:0] context_waiting;
    reg [CONTEXT_COUNT-1:0] context_fast_probe;
    reg [CONTEXT_COUNT-1:0] context_error;
    reg [1:0] context_backend_sample [0:CONTEXT_COUNT-1];
    reg [1:0] context_backend_tap [0:CONTEXT_COUNT-1];
    reg [CONTEXT_SLOT_WIDTH-1:0]
        context_wait_mshr_slot [0:CONTEXT_COUNT-1];
    reg [31:0] context_tap0 [0:CONTEXT_COUNT*4-1];
    reg [31:0] context_tap1 [0:CONTEXT_COUNT*4-1];
    reg [31:0] context_tap2 [0:CONTEXT_COUNT*4-1];
    reg [31:0] context_tap3 [0:CONTEXT_COUNT*4-1];
    // Keep one texel from every quad in a separate bank.  A flat 16-entry
    // array made the dynamic context/tap decoder drive every write-enable at
    // 480 MHz; four banks reduce that cone to the context slot only.
    reg [31:0] context_pass0_bank0 [0:CONTEXT_COUNT-1];
    reg [31:0] context_pass0_bank1 [0:CONTEXT_COUNT-1];
    reg [31:0] context_pass0_bank2 [0:CONTEXT_COUNT-1];
    reg [31:0] context_pass0_bank3 [0:CONTEXT_COUNT-1];

    reg [1:0] scheduler_rr;
    reg scheduler_pick_valid;
    reg [CONTEXT_SLOT_WIDTH-1:0] scheduler_pick_slot;
    reg [CONTEXT_COUNT-1:0] mshr_valid;
    reg [ADDR_WIDTH-1:0] mshr_line_addr [0:CONTEXT_COUNT-1];
    reg [CACHE_INDEX_WIDTH-1:0] mshr_set [0:CONTEXT_COUNT-1];
    reg [CACHE_TAG_WIDTH-1:0] mshr_tag [0:CONTEXT_COUNT-1];
    reg [1:0] mshr_way [0:CONTEXT_COUNT-1];
    reg [2:0] miss_state;
    reg [CONTEXT_SLOT_WIDTH-1:0] miss_active_slot;
    reg [1:0] miss_fill_beat;
    reg mem_response_valid_q;
    reg [DATA_WIDTH-1:0] mem_response_data_q;
    reg [1:0] mem_response_resp_q;
    reg palette_valid;
    reg [14:0] palette_loaded_key;
    reg [ADDR_WIDTH-1:0] palette_loaded_base;
    reg [14:0] palette_target_key;
    reg [ADDR_WIDTH-1:0] palette_target_base;
    reg palette_probe_valid;
    reg palette_probe_indexed;
    reg [14:0] palette_probe_key;
    reg [ADDR_WIDTH-1:0] palette_probe_base;
    reg palette_probe_ready;
    reg palette_probe_load_needed;
    reg palette_load_command_valid;
    reg [14:0] palette_load_command_key;
    reg [ADDR_WIDTH-1:0] palette_load_command_base;
    reg [5:0] palette_fill_line;
    reg [1:0] palette_fill_word;
    reg [DATA_WIDTH-1:0] palette_fill_data;
    reg palette_store_drain;
    reg l1_admission_ready;
    wire palette_write_issue = resetn && l1_admission_ready &&
        miss_state == PALETTE_STORE && !palette_store_drain;
    wire [7:0] palette_write_issue_addr =
        {palette_fill_line, palette_fill_word};
    reg [31:0] palette_write_issue_data;
    reg palette_write_valid_q;
    reg [7:0] palette_write_addr_q;
    reg [31:0] palette_write_data_q;
    reg [7:0] palette_read_addr;
    wire [31:0] palette_read_data;
    // The request input remains stable until its ready/valid handshake. After
    // accepting it, invalidate this admission result for one cycle so the
    // next descriptor is probed before it can fire. The fast frontend needs
    // four cycles per quad, so this boundary does not reduce throughput.
    wire palette_request_ready =
        palette_probe_valid && palette_probe_ready;
    wire palette_load_needed =
        palette_probe_valid && palette_probe_load_needed;
    // FuryGPU documents an in-order, blocking texture miss path. Keep the
    // existing four-entry context pipeline for hit throughput, but expose
    // only one miss slot and stop admitting new quads until that line has
    // committed. The full debug ABI remains intact; occupancy now tops at 1.
    wire mshr_pending_valid = mshr_valid[0];
    wire [2:0] mshr_occupancy = {2'd0, mshr_valid[0]};
    wire [CONTEXT_SLOT_WIDTH-1:0] mshr_pending_slot = 2'd0;

    reg mul_in_valid;
    reg [31:0] mul_in_a;
    reg [31:0] mul_in_b;
    reg [4:0] mul_in_tag;
    reg mul_stage_valid;
    reg [31:0] mul_stage_a;
    reg [31:0] mul_stage_b;
    reg [4:0] mul_stage_tag;
    wire mul_out_valid;
    wire [63:0] mul_out_product;
    reg mul_result_valid;
    reg [63:0] mul_result_product;
    reg [4:0] mul_result_tag;
    reg scale_coord_stage_valid;
    reg [1:0] scale_coord_stage_index;
    reg scale_coord_stage_is_v;
    reg [31:0] scale_coord_stage_coord;
    reg [7:0] scale_coord_stage_fraction;
    reg [31:0] scale_coord_stage_limit;
    reg [1:0] scale_coord_stage_wrap;
    reg scale_next_stage_valid;
    reg [1:0] scale_next_stage_index;
    reg scale_next_stage_is_v;
    reg [31:0] scale_next_stage_coord;
    reg [31:0] scale_next_stage_coord_plus_one;
    reg [31:0] scale_next_stage_limit;
    reg [31:0] scale_next_stage_limit_minus_one;
    reg [1:0] scale_next_stage_wrap;
    reg [7:0] scale_next_stage_fraction;
    reg scale_commit_stage_valid;
    reg [1:0] scale_commit_stage_index;
    reg scale_commit_stage_is_v;
    reg [31:0] scale_commit_stage_coord;
    reg [31:0] scale_commit_stage_next;
    reg [7:0] scale_commit_stage_fraction;
    reg [4:0] mul_tag_fifo [0:15];
    reg [3:0] mul_tag_wr_ptr;
    reg [3:0] mul_tag_rd_ptr;
    reg [4:0] mul_tag_count;
    wire [4:0] mul_out_tag = mul_tag_fifo[mul_tag_rd_ptr];

    reg [3:0] be_state;
    reg mshr_allocation_event_q;
    reg mshr_coalesce_event_q;
    // Keep deterministic event timing for unit-level counter tests. In the
    // no-debug raster top this pulse and its lifetime counter are unobserved.
    reg fill_event_q;
    reg [CONTEXT_SLOT_WIDTH-1:0] be_slot;
    reg [CONTEXT_SLOT_WIDTH-1:0] be_addr_slot;
    reg [1:0] be_sample;
    reg [1:0] be_tap;
    reg be_error;
    reg [2:0] be_filter_issue;
    reg [2:0] be_filter_collect;
    reg [31:0] be_tap0 [0:3];
    reg [31:0] be_tap1 [0:3];
    reg [31:0] be_tap2 [0:3];
    reg [31:0] be_tap3 [0:3];
    reg [31:0] be_filter_h0 [0:3];
    reg [31:0] be_filter_h1 [0:3];
    reg [31:0] be_pass0 [0:3];
    reg [ADDR_WIDTH-1:0] be_addr_tap0 [0:3];
    reg [ADDR_WIDTH-1:0] be_addr_tap1 [0:3];
    reg [ADDR_WIDTH-1:0] be_addr_tap2 [0:3];
    reg [ADDR_WIDTH-1:0] be_addr_tap3 [0:3];
    reg [ADDR_WIDTH-1:0] be_current_addr_tap0;
    reg [ADDR_WIDTH-1:0] be_current_addr_tap1;
    reg [ADDR_WIDTH-1:0] be_current_addr_tap2;
    reg [ADDR_WIDTH-1:0] be_current_addr_tap3;
    reg [ADDR_WIDTH-1:0] be_next_addr_tap0;
    reg [ADDR_WIDTH-1:0] be_next_addr_tap1;
    reg [ADDR_WIDTH-1:0] be_next_addr_tap2;
    reg [ADDR_WIDTH-1:0] be_next_addr_tap3;
    reg fast_issue_active;
    reg [CONTEXT_SLOT_WIDTH-1:0] fast_issue_slot;
    reg [1:0] fast_issue_sample;
    reg [ADDR_WIDTH-1:0] fast_issue_addr0_q;
    reg [ADDR_WIDTH-1:0] fast_issue_addr1_q;
    reg [ADDR_WIDTH-1:0] fast_issue_addr2_q;
    reg [ADDR_WIDTH-1:0] fast_issue_addr3_q;
    reg [CONTEXT_SLOT_WIDTH-1:0] fast_scheduler_rr;
    reg fast_scheduler_pick_valid;
    reg [CONTEXT_SLOT_WIDTH-1:0] fast_scheduler_pick_slot;
    reg [CONTEXT_COUNT-1:0] fast_probe_inflight;
    reg [CONTEXT_COUNT-1:0] fast_probe_missed;
    reg [2:0] fast_probe_collected [0:CONTEXT_COUNT-1];
    wire palette_engine_idle = context_count == 0 &&
        !response_stage_valid &&
        mshr_valid == {CONTEXT_COUNT{1'b0}} && fe_state == FE_IDLE &&
        be_state == BE_IDLE && !fast_issue_active;

    reg lerp0_in_valid;
    reg [31:0] lerp0_in_color_a;
    reg [31:0] lerp0_in_color_b;
    reg [7:0] lerp0_in_fraction;
    reg lerp0_stage_valid;
    reg [31:0] lerp0_stage_color_a;
    reg [31:0] lerp0_stage_color_b;
    reg [7:0] lerp0_stage_fraction;
    wire lerp0_out_valid;
    wire [31:0] lerp0_out_color;
    reg lerp1_in_valid;
    reg [31:0] lerp1_in_color_a;
    reg [31:0] lerp1_in_color_b;
    reg [7:0] lerp1_in_fraction;
    reg lerp1_stage_valid;
    reg [31:0] lerp1_stage_color_a;
    reg [31:0] lerp1_stage_color_b;
    reg [7:0] lerp1_stage_fraction;
    wire lerp1_out_valid;
    wire [31:0] lerp1_out_color;

    wire l1_lookup_valid;
    wire [ADDR_WIDTH-1:0] l1_lookup_addr;
    wire [CONTEXT_SLOT_WIDTH+2:0] l1_lookup_token;
    wire l1_ready;
    wire l1_rsp_valid;
    wire l1_rsp_hit;
    wire [DATA_WIDTH-1:0] l1_rsp_data;
    wire [CONTEXT_SLOT_WIDTH+2:0] l1_rsp_token;
    wire [ADDR_WIDTH-1:0] l1_rsp_line_addr;
    wire [CACHE_INDEX_WIDTH-1:0] l1_rsp_set;
    wire [CACHE_TAG_WIDTH-1:0] l1_rsp_tag;
    wire [1:0] l1_rsp_beat;
    wire [1:0] l1_rsp_word;
    wire [1:0] l1_rsp_byte;
    wire [1:0] l1_rsp_way;
    wire [1:0] l1_rsp_fill_way;
    reg l1_decode_valid;
    reg l1_decode_hit;
    wire [DATA_WIDTH-1:0] l1_decode_data;
    reg [CONTEXT_SLOT_WIDTH+2:0] l1_decode_token;
    reg [ADDR_WIDTH-1:0] l1_decode_line_addr;
    reg [CACHE_INDEX_WIDTH-1:0] l1_decode_set;
    reg [CACHE_TAG_WIDTH-1:0] l1_decode_tag;
    reg [1:0] l1_decode_word;
    reg [1:0] l1_decode_byte;
    reg [1:0] l1_decode_fill_way;
    wire l1_reserve_decision;
    reg l1_reserve_valid;
    reg [CACHE_INDEX_WIDTH-1:0] l1_reserve_set;
    reg [1:0] l1_reserve_way;
    wire l1_fill_write_valid;
    wire l1_fill_commit_valid;

    reg sample_event_valid;
    reg sample_event_hit;
    reg sample_event_is_fast;
    reg [CONTEXT_SLOT_WIDTH-1:0] sample_event_context;
    reg [1:0] sample_event_sample;
    reg [ADDR_WIDTH-1:0] sample_event_line_addr;
    reg [CACHE_INDEX_WIDTH-1:0] sample_event_set;
    reg [CACHE_TAG_WIDTH-1:0] sample_event_tag;
    reg mshr_coalesce_event;
    reg [1:0] sample_event_fill_way;
    reg [31:0] sample_event_texel;
    reg [CONTEXT_COUNT-1:0] fast_replay_ready_q;
    reg [1:0] debug_hit_under_miss_increment_q;
    reg [2:0] debug_hit_increment_q;
    reg debug_miss_event_q;
    reg debug_flush_event_q;
    // These source-local pulses retain the original counter semantics for
    // standalone tests. They may be pruned with the unobserved diagnostics.
    reg [2:0] debug_hit_increment_local_q;
    reg debug_miss_event_local_q;
    wire debug_fast_hit_under_miss_event =
        sample_event_valid && sample_event_is_fast && sample_event_hit &&
        fast_probe_inflight[sample_event_context] &&
        fast_probe_collected[sample_event_context] == 3'd3 &&
        !fast_probe_missed[sample_event_context] &&
        (mshr_occupancy != 3'd0 || miss_state != MISS_IDLE);
    wire debug_backend_hit_under_miss_event =
        be_state == BE_LOOKUP_WAIT && sample_event_valid &&
        !sample_event_is_fast && sample_event_hit &&
        (mshr_occupancy != 3'd0 || miss_state != MISS_IDLE);
    wire debug_fast_quad_hit_event = sample_event_valid &&
        sample_event_is_fast && sample_event_hit &&
        fast_probe_inflight[sample_event_context] &&
        fast_probe_collected[sample_event_context] == 3'd3 &&
        !fast_probe_missed[sample_event_context];
    wire debug_backend_hit_event = be_state == BE_LOOKUP_WAIT &&
        sample_event_valid && !sample_event_is_fast && sample_event_hit;
    wire debug_backend_miss_event = be_state == BE_LOOKUP_WAIT &&
        sample_event_valid && !sample_event_is_fast && !sample_event_hit;
    wire [2:0] debug_hit_increment = debug_fast_quad_hit_event ? 3'd4 :
        (debug_backend_hit_event ? 3'd1 : 3'd0);
    reg miss_probe_match_valid;
    reg [CONTEXT_SLOT_WIDTH-1:0] miss_probe_match_slot;
    reg miss_probe_free_valid;
    reg [CONTEXT_SLOT_WIDTH-1:0] miss_probe_free_slot;
    reg miss_allocate_pending;
    reg [ADDR_WIDTH-1:0] miss_probe_line_addr;
    reg [CACHE_INDEX_WIDTH-1:0] miss_probe_set;
    reg [CACHE_TAG_WIDTH-1:0] miss_probe_tag;
    reg [1:0] miss_probe_fill_way;

    // This request was always architecturally registered, but synthesis could
    // fold it into the miss-state decode because the bridge normally grants
    // immediately. Preserve the actual protocol boundary at 480 MHz.
    (* DONT_TOUCH = "TRUE", KEEP = "TRUE", max_fanout = 4 *)
    reg mem_read_req_q;
    assign mem_read_req = mem_read_req_q;

    reg palette_lookup_valid;
    reg palette_lookup_hit;
    reg palette_lookup_is_fast;
    reg palette_lookup_indexed;
    reg [CONTEXT_SLOT_WIDTH-1:0] palette_lookup_context;
    reg [1:0] palette_lookup_sample;
    reg [ADDR_WIDTH-1:0] palette_lookup_line_addr;
    reg [CACHE_INDEX_WIDTH-1:0] palette_lookup_set;
    reg [CACHE_TAG_WIDTH-1:0] palette_lookup_tag;
    reg [1:0] palette_lookup_fill_way;
    reg [31:0] palette_lookup_argb;
    reg palette_result_valid;
    reg palette_result_hit;
    reg palette_result_is_fast;
    reg palette_result_indexed;
    reg [CONTEXT_SLOT_WIDTH-1:0] palette_result_context;
    reg [1:0] palette_result_sample;
    reg [ADDR_WIDTH-1:0] palette_result_line_addr;
    reg [CACHE_INDEX_WIDTH-1:0] palette_result_set;
    reg [CACHE_TAG_WIDTH-1:0] palette_result_tag;
    reg [1:0] palette_result_fill_way;
    reg [31:0] palette_result_argb;

    integer init_i;
    wire fast_frontend_ready;
    // FuryGPU's published TMU is an ordered, blocking pipeline.  In the Fury
    // clock profile, keep queued quads in the CDC FIFO and use one execution
    // context in the cache instead of four speculative save/restore contexts.
    // The constant slot lets synthesis remove the unused distributed context
    // RAM, schedulers and wide dynamic muxes that otherwise dominate a TMU.
    wire [CONTEXT_SLOT_WIDTH-1:0] free_context_slot = SINGLE_CONTEXT ?
        2'd0 :
        (!context_busy[0] ? 2'd0 :
         !context_busy[1] ? 2'd1 :
         !context_busy[2] ? 2'd2 : 2'd3);
    wire context_available = SINGLE_CONTEXT ?
        !context_busy[0] :
        context_busy != {CONTEXT_COUNT{1'b1}};
    // This classification is registered at the request ingress. Keeping it
    // out of the ready path avoids decoding the wide descriptor between the
    // request FIFO BRAM and the frontend state enables.
    wire request_uses_fast_nearest = req_fast_nearest;
    // palette_probe_ready and l1_admission_ready are both cleared by reset
    // and flush. Do not also feed the replicated reset tree into the broad
    // request-fire decode: at 480 MHz that path drives hundreds of context
    // register enables and is needlessly timing-critical.
    wire request_common_ready =
        palette_request_ready && l1_admission_ready && context_available &&
        mshr_valid == {CONTEXT_COUNT{1'b0}} &&
        miss_state == MISS_IDLE && !miss_allocate_pending;
    // Keep the fast-nearest admission path out of the general LOD FSM enable.
    // Both paths allocate the same context, but only the general request may
    // start fe_state.  Expressing the handshakes independently creates the
    // same registered queue boundary used by a deeply pipelined TMU frontend.
    wire fast_request_fire = req_valid && request_common_ready &&
        request_uses_fast_nearest && fast_frontend_ready;
    wire general_request_fire = req_valid && request_common_ready &&
        !request_uses_fast_nearest && !general_start_pending &&
        fe_state == FE_IDLE;
    wire request_fire = fast_request_fire || general_request_fire;
    // The producer keeps a valid request stable until it is accepted.  Stage
    // the general descriptor while its frontend is idle, independently of
    // context allocation and palette/cache admission.  This prevents the
    // context-busy priority encoder from becoming the clock enable for the
    // wide coordinate/descriptor register bank at 480 MHz.
    wire general_descriptor_capture = req_valid &&
        !request_uses_fast_nearest && !general_start_pending &&
        fe_state == FE_IDLE;
    wire [CONTEXT_SLOT_WIDTH-1:0] ordered_context_slot = SINGLE_CONTEXT ?
        2'd0 : context_order[context_order_rd];
    wire response_enqueue = context_count != 0 &&
        context_done[ordered_context_slot];
    reg [ADDR_WIDTH-1:0] fast_issue_addr;
    reg [ADDR_WIDTH-1:0] be_lookup_addr;
    reg [CONTEXT_SLOT_WIDTH+2:0] be_lookup_token;
    // This token is the registered command boundary between the backend FSM
    // and the L1 lookup port.  Preserve it so synthesis cannot fold the token
    // back into a wide backend-state decode at 480 MHz.
    (* KEEP = "TRUE", DONT_TOUCH = "TRUE" *) reg be_lookup_pending;
    wire backend_lookup_hit_complete =
        be_state == BE_LOOKUP_WAIT &&
        sample_event_valid &&
        !sample_event_is_fast &&
        sample_event_hit;
    wire backend_lookup_next_sample_capture =
        backend_lookup_hit_complete &&
        be_sample != 2'd3 &&
        (!context_filter_linear[be_slot] || be_tap == 2'd3);
    wire backend_lookup_next_tap_capture =
        backend_lookup_hit_complete &&
        context_filter_linear[be_slot] &&
        be_tap != 2'd3;
    wire backend_lookup_restore_capture = be_state == BE_RESTORE;
    wire backend_lookup_payload_capture =
        backend_lookup_restore_capture ||
        backend_lookup_next_sample_capture ||
        backend_lookup_next_tap_capture;
    wire [1:0] backend_lookup_payload_sample =
        backend_lookup_next_sample_capture ? be_sample + 2'd1 : be_sample;
    wire [1:0] backend_lookup_payload_tap =
        backend_lookup_next_tap_capture ? be_tap + 2'd1 : be_tap;
    wire [ADDR_WIDTH-1:0] backend_lookup_current_addr =
        backend_lookup_payload_tap == 2'd0 ? be_current_addr_tap0 :
        backend_lookup_payload_tap == 2'd1 ? be_current_addr_tap1 :
        backend_lookup_payload_tap == 2'd2 ? be_current_addr_tap2 :
                                             be_current_addr_tap3;
    wire [ADDR_WIDTH-1:0] backend_lookup_payload_addr =
        backend_lookup_next_sample_capture ? be_next_addr_tap0 :
                                             backend_lookup_current_addr;
    wire general_lookup_request = be_lookup_pending;
    wire fast_lookup_request = fast_issue_active;
    wire general_lookup_fire = l1_ready && general_lookup_request;
    wire fast_lookup_fire = l1_ready && !general_lookup_request &&
        fast_lookup_request;
    wire l1_rsp_is_fast = l1_rsp_token[CONTEXT_SLOT_WIDTH+2];
    wire [CONTEXT_SLOT_WIDTH-1:0] l1_rsp_context =
        l1_rsp_token[CONTEXT_SLOT_WIDTH+1:2];
    wire [1:0] l1_rsp_sample = l1_rsp_token[1:0];
    wire l1_decode_is_fast =
        l1_decode_token[CONTEXT_SLOT_WIDTH+2];
    wire [CONTEXT_SLOT_WIDTH-1:0] l1_decode_context =
        l1_decode_token[CONTEXT_SLOT_WIDTH+1:2];
    wire [1:0] l1_decode_sample = l1_decode_token[1:0];
    wire [CONTEXT_COUNT-1:0] l1_mshr_line_match = {
        3'b000,
        mshr_valid[0] && mshr_line_addr[0] == l1_rsp_line_addr
    };
    wire l1_mshr_match_valid = |l1_mshr_line_match;
    wire [CONTEXT_COUNT-1:0] mshr_line_match = {
        3'b000,
        mshr_valid[0] && mshr_line_addr[0] == sample_event_line_addr
    };
    wire mshr_match_valid = |mshr_line_match;
    wire [CONTEXT_SLOT_WIDTH-1:0] mshr_match_slot = 2'd0;
    wire mshr_free_valid = !mshr_valid[0];
    wire [CONTEXT_SLOT_WIDTH-1:0] mshr_free_slot = 2'd0;
    wire cache_fill_write = resetn && l1_admission_ready &&
        miss_state == MISS_FILL && mem_response_valid_q &&
        mem_response_resp_q == AXI_RESP_OKAY;
    assign l1_lookup_valid = general_lookup_fire || fast_lookup_fire;
    assign l1_lookup_addr = general_lookup_fire ?
        be_lookup_addr : fast_issue_addr;
    assign l1_lookup_token = general_lookup_fire ?
        be_lookup_token :
        {1'b1, fast_issue_slot, fast_issue_sample};
    assign l1_reserve_decision = be_state == BE_LOOKUP_WAIT &&
        l1_rsp_valid && !l1_rsp_is_fast && !l1_rsp_hit &&
        !l1_mshr_match_valid &&
        mshr_free_valid;
    assign l1_fill_write_valid = cache_fill_write;
    assign l1_fill_commit_valid = miss_state == MISS_COMMIT;
    wire [1:0] fe_commit_sample = fe_commit_index[3:2];
    wire [1:0] fe_commit_tap = fe_commit_index[1:0];
    wire [CONTEXT_INDEX_WIDTH-1:0] fe_commit_context_index =
        {fe_slot, 2'b00} + fe_commit_sample;
    reg [31:0] fe_commit_x;
    reg [31:0] fe_commit_y;
    reg [63:0] fe_commit_row;

    wire [5:0] fe_lod_group_mask_next = {
        |fe_lod_rho[63:56],
        |fe_lod_rho[55:48],
        |fe_lod_rho[47:40],
        |fe_lod_rho[39:32],
        |fe_lod_rho[31:24],
        |fe_lod_rho[23:16]
    };
    reg [7:0] fe_lod_selected_group_bits;
    reg [7:0] fe_lod_selected_group_base;
    always @* begin
        fe_lod_selected_group_bits = 8'd0;
        fe_lod_selected_group_base = 8'd0;
        casez (fe_lod_group_mask)
            6'b1?????: begin
                fe_lod_selected_group_bits = fe_lod_rho[63:56];
                fe_lod_selected_group_base = 8'd41;
            end
            6'b01????: begin
                fe_lod_selected_group_bits = fe_lod_rho[55:48];
                fe_lod_selected_group_base = 8'd33;
            end
            6'b001???: begin
                fe_lod_selected_group_bits = fe_lod_rho[47:40];
                fe_lod_selected_group_base = 8'd25;
            end
            6'b0001??: begin
                fe_lod_selected_group_bits = fe_lod_rho[39:32];
                fe_lod_selected_group_base = 8'd17;
            end
            6'b00001?: begin
                fe_lod_selected_group_bits = fe_lod_rho[31:24];
                fe_lod_selected_group_base = 8'd9;
            end
            6'b000001: begin
                fe_lod_selected_group_bits = fe_lod_rho[23:16];
                fe_lod_selected_group_base = 8'd1;
            end
            default: begin
                fe_lod_selected_group_bits = 8'd0;
                fe_lod_selected_group_base = 8'd0;
            end
        endcase
    end
    wire [7:0] fe_lod_floor_next =
        fe_lod_group_bits == 8'd0 || fe_texture_mip_count <= 8'd1 ?
            8'd0 :
        fe_lod_raw_level >= fe_texture_mip_count ?
            fe_texture_mip_count - 8'd1 : fe_lod_raw_level;
    wire [14:0] fe_lod_fraction_window_next =
        select_mip_fraction_window(fe_lod_rho, fe_lod_floor_next);
    wire [14:0] fe_lod_fraction_shifted =
        fe_lod_fraction_window >> fe_lod_fraction_shift;
    wire [7:0] fe_lod_fraction_next =
        fe_lod_fraction_shifted[7:0];
    wire fe_min_uses_mips = fe_texture_min_filter >= 3'd2;
    wire fe_min_linear = fe_texture_min_filter == 3'd1 ||
        fe_texture_min_filter == 3'd3 ||
        fe_texture_min_filter == 3'd5;
    wire [7:0] fe_lod_nearest =
        fe_lod_fraction >= 8'd128 &&
        fe_lod_floor + 8'd1 < fe_texture_mip_count ?
            fe_lod_floor + 8'd1 : fe_lod_floor;
    wire [7:0] fe_selected_level =
        fe_lod_is_magnification || !fe_min_uses_mips ?
            8'd0 : fe_lod_nearest;
    wire fe_selected_linear = fe_lod_is_magnification ?
        fe_texture_mag_linear : fe_min_linear;
    wire [31:0] fe_next_width = fe_level_width > 32'd1 ?
        fe_level_width >> 1 : 32'd1;
    wire [31:0] fe_next_height = fe_level_height > 32'd1 ?
        fe_level_height >> 1 : 32'd1;
    wire [31:0] fe_next_stride_from_q =
        ((fe_next_width_q + 32'd3) >> 2) <<
            (fe_texture_indexed ? 4 : 6);

    wire fast_frontend_valid;
    wire [CONTEXT_SLOT_WIDTH-1:0] fast_frontend_slot;
    wire [FAST_OFFSET_WIDTH-1:0] fast_frontend_offset0;
    wire [FAST_OFFSET_WIDTH-1:0] fast_frontend_offset1;
    wire [FAST_OFFSET_WIDTH-1:0] fast_frontend_offset2;
    wire [FAST_OFFSET_WIDTH-1:0] fast_frontend_offset3;
    reg fast_address_stage_valid;
    reg [CONTEXT_SLOT_WIDTH-1:0] fast_address_stage_slot;
    reg [ADDR_WIDTH-1:0] fast_address_stage_base;
    reg [FAST_OFFSET_WIDTH-1:0] fast_address_stage_offset0;
    reg [FAST_OFFSET_WIDTH-1:0] fast_address_stage_offset1;
    reg [FAST_OFFSET_WIDTH-1:0] fast_address_stage_offset2;
    reg [FAST_OFFSET_WIDTH-1:0] fast_address_stage_offset3;

    assign req_ready = request_common_ready &&
        (request_uses_fast_nearest ?
            fast_frontend_ready :
            (!general_start_pending && fe_state == FE_IDLE));
    assign mem_read_rready = !mem_response_valid_q &&
        (miss_state == MISS_FILL || miss_state == PALETTE_FILL);

    always @* begin
        case (palette_fill_word)
            2'd0: palette_write_issue_data = palette_fill_data[31:0];
            2'd1: palette_write_issue_data = palette_fill_data[63:32];
            2'd2: palette_write_issue_data = palette_fill_data[95:64];
            default: palette_write_issue_data = palette_fill_data[127:96];
        endcase
    end

    always @* begin
        case (fast_issue_sample)
            2'd0: fast_issue_addr = fast_issue_addr0_q;
            2'd1: fast_issue_addr = fast_issue_addr1_q;
            2'd2: fast_issue_addr = fast_issue_addr2_q;
            default: fast_issue_addr = fast_issue_addr3_q;
        endcase
    end

    always @* begin
        scheduler_pick_valid = 1'b0;
        scheduler_pick_slot = scheduler_rr;
        if (SINGLE_CONTEXT) begin
            scheduler_pick_slot = 2'd0;
            scheduler_pick_valid =
                (context_ready[0] || fast_replay_ready_q[0]) &&
                !context_fast_probe[0];
        end else case (scheduler_rr)
            2'd0: begin
                if ((context_ready[0] || fast_replay_ready_q[0]) &&
                    !context_fast_probe[0]) begin
                    scheduler_pick_valid = 1'b1;
                    scheduler_pick_slot = 2'd0;
                end else if ((context_ready[1] || fast_replay_ready_q[1]) &&
                             !context_fast_probe[1]) begin
                    scheduler_pick_valid = 1'b1;
                    scheduler_pick_slot = 2'd1;
                end else if ((context_ready[2] || fast_replay_ready_q[2]) &&
                             !context_fast_probe[2]) begin
                    scheduler_pick_valid = 1'b1;
                    scheduler_pick_slot = 2'd2;
                end else if ((context_ready[3] || fast_replay_ready_q[3]) &&
                             !context_fast_probe[3]) begin
                    scheduler_pick_valid = 1'b1;
                    scheduler_pick_slot = 2'd3;
                end
            end
            2'd1: begin
                if ((context_ready[1] || fast_replay_ready_q[1]) &&
                    !context_fast_probe[1]) begin
                    scheduler_pick_valid = 1'b1;
                    scheduler_pick_slot = 2'd1;
                end else if ((context_ready[2] || fast_replay_ready_q[2]) &&
                             !context_fast_probe[2]) begin
                    scheduler_pick_valid = 1'b1;
                    scheduler_pick_slot = 2'd2;
                end else if ((context_ready[3] || fast_replay_ready_q[3]) &&
                             !context_fast_probe[3]) begin
                    scheduler_pick_valid = 1'b1;
                    scheduler_pick_slot = 2'd3;
                end else if ((context_ready[0] || fast_replay_ready_q[0]) &&
                             !context_fast_probe[0]) begin
                    scheduler_pick_valid = 1'b1;
                    scheduler_pick_slot = 2'd0;
                end
            end
            2'd2: begin
                if ((context_ready[2] || fast_replay_ready_q[2]) &&
                    !context_fast_probe[2]) begin
                    scheduler_pick_valid = 1'b1;
                    scheduler_pick_slot = 2'd2;
                end else if ((context_ready[3] || fast_replay_ready_q[3]) &&
                             !context_fast_probe[3]) begin
                    scheduler_pick_valid = 1'b1;
                    scheduler_pick_slot = 2'd3;
                end else if ((context_ready[0] || fast_replay_ready_q[0]) &&
                             !context_fast_probe[0]) begin
                    scheduler_pick_valid = 1'b1;
                    scheduler_pick_slot = 2'd0;
                end else if ((context_ready[1] || fast_replay_ready_q[1]) &&
                             !context_fast_probe[1]) begin
                    scheduler_pick_valid = 1'b1;
                    scheduler_pick_slot = 2'd1;
                end
            end
            default: begin
                if ((context_ready[3] || fast_replay_ready_q[3]) &&
                    !context_fast_probe[3]) begin
                    scheduler_pick_valid = 1'b1;
                    scheduler_pick_slot = 2'd3;
                end else if ((context_ready[0] || fast_replay_ready_q[0]) &&
                             !context_fast_probe[0]) begin
                    scheduler_pick_valid = 1'b1;
                    scheduler_pick_slot = 2'd0;
                end else if ((context_ready[1] || fast_replay_ready_q[1]) &&
                             !context_fast_probe[1]) begin
                    scheduler_pick_valid = 1'b1;
                    scheduler_pick_slot = 2'd1;
                end else if ((context_ready[2] || fast_replay_ready_q[2]) &&
                             !context_fast_probe[2]) begin
                    scheduler_pick_valid = 1'b1;
                    scheduler_pick_slot = 2'd2;
                end
            end
        endcase
        if (mshr_pending_valid || miss_state != MISS_IDLE ||
            miss_allocate_pending)
            scheduler_pick_valid = 1'b0;
    end

    always @* begin
        fast_scheduler_pick_valid = 1'b0;
        fast_scheduler_pick_slot = fast_scheduler_rr;
        if (SINGLE_CONTEXT) begin
            fast_scheduler_pick_slot = 2'd0;
            fast_scheduler_pick_valid =
                context_ready[0] && context_fast_probe[0];
        end else case (fast_scheduler_rr)
            2'd0: begin
                if (context_ready[0] && context_fast_probe[0]) begin
                    fast_scheduler_pick_valid = 1'b1;
                    fast_scheduler_pick_slot = 2'd0;
                end else if (context_ready[1] && context_fast_probe[1]) begin
                    fast_scheduler_pick_valid = 1'b1;
                    fast_scheduler_pick_slot = 2'd1;
                end else if (context_ready[2] && context_fast_probe[2]) begin
                    fast_scheduler_pick_valid = 1'b1;
                    fast_scheduler_pick_slot = 2'd2;
                end else if (context_ready[3] && context_fast_probe[3]) begin
                    fast_scheduler_pick_valid = 1'b1;
                    fast_scheduler_pick_slot = 2'd3;
                end
            end
            2'd1: begin
                if (context_ready[1] && context_fast_probe[1]) begin
                    fast_scheduler_pick_valid = 1'b1;
                    fast_scheduler_pick_slot = 2'd1;
                end else if (context_ready[2] && context_fast_probe[2]) begin
                    fast_scheduler_pick_valid = 1'b1;
                    fast_scheduler_pick_slot = 2'd2;
                end else if (context_ready[3] && context_fast_probe[3]) begin
                    fast_scheduler_pick_valid = 1'b1;
                    fast_scheduler_pick_slot = 2'd3;
                end else if (context_ready[0] && context_fast_probe[0]) begin
                    fast_scheduler_pick_valid = 1'b1;
                    fast_scheduler_pick_slot = 2'd0;
                end
            end
            2'd2: begin
                if (context_ready[2] && context_fast_probe[2]) begin
                    fast_scheduler_pick_valid = 1'b1;
                    fast_scheduler_pick_slot = 2'd2;
                end else if (context_ready[3] && context_fast_probe[3]) begin
                    fast_scheduler_pick_valid = 1'b1;
                    fast_scheduler_pick_slot = 2'd3;
                end else if (context_ready[0] && context_fast_probe[0]) begin
                    fast_scheduler_pick_valid = 1'b1;
                    fast_scheduler_pick_slot = 2'd0;
                end else if (context_ready[1] && context_fast_probe[1]) begin
                    fast_scheduler_pick_valid = 1'b1;
                    fast_scheduler_pick_slot = 2'd1;
                end
            end
            default: begin
                if (context_ready[3] && context_fast_probe[3]) begin
                    fast_scheduler_pick_valid = 1'b1;
                    fast_scheduler_pick_slot = 2'd3;
                end else if (context_ready[0] && context_fast_probe[0]) begin
                    fast_scheduler_pick_valid = 1'b1;
                    fast_scheduler_pick_slot = 2'd0;
                end else if (context_ready[1] && context_fast_probe[1]) begin
                    fast_scheduler_pick_valid = 1'b1;
                    fast_scheduler_pick_slot = 2'd1;
                end else if (context_ready[2] && context_fast_probe[2]) begin
                    fast_scheduler_pick_valid = 1'b1;
                    fast_scheduler_pick_slot = 2'd2;
                end
            end
        endcase
        if (mshr_pending_valid || miss_state != MISS_IDLE ||
            miss_allocate_pending)
            fast_scheduler_pick_valid = 1'b0;
    end

    always @* begin
        fe_commit_x = fe_commit_tap[0] ?
            fe_x_next[fe_commit_sample] : fe_x[fe_commit_sample];
        fe_commit_y = fe_commit_tap[1] ?
            fe_y_next[fe_commit_sample] : fe_y[fe_commit_sample];
        fe_commit_row = fe_commit_tap[1] ?
            fe_row1[fe_commit_sample] : fe_row0[fe_commit_sample];
    end

    function [15:0] normalize_q15;
        input signed [31:0] value;
        input [1:0] wrap_mode;
        begin
            if (wrap_mode == 2'd0)
                normalize_q15 = {1'b0, value[14:0]};
            else if (value < 32'sd0)
                normalize_q15 = 16'd0;
            else if (value >= 32'sd32768)
                normalize_q15 = 16'd32767;
            else
                normalize_q15 = value[15:0];
        end
    endfunction

    function [31:0] abs_diff32;
        input signed [31:0] a;
        input signed [31:0] b;
        reg signed [32:0] delta;
        begin
            delta = {a[31], a} - {b[31], b};
            abs_diff32 = delta[32] ? -delta : delta;
        end
    endfunction

    function [31:0] abs_delta33;
        input signed [32:0] delta;
        begin
            abs_delta33 = delta[32] ? -delta : delta;
        end
    endfunction

    function [7:0] select_mip_level_from_group;
        input [7:0] group_bits;
        input [7:0] group_base;
        begin
            casez (group_bits)
                8'b1???????: select_mip_level_from_group =
                    group_base + 8'd7;
                8'b01??????: select_mip_level_from_group =
                    group_base + 8'd6;
                8'b001?????: select_mip_level_from_group =
                    group_base + 8'd5;
                8'b0001????: select_mip_level_from_group =
                    group_base + 8'd4;
                8'b00001???: select_mip_level_from_group =
                    group_base + 8'd3;
                8'b000001??: select_mip_level_from_group =
                    group_base + 8'd2;
                8'b0000001?: select_mip_level_from_group =
                    group_base + 8'd1;
                8'b00000001: select_mip_level_from_group = group_base;
                default: select_mip_level_from_group = 8'd0;
            endcase
        end
    endfunction

    function [14:0] select_mip_fraction_window;
        input [63:0] rho_q15;
        input [7:0] level;
        begin
            if (level >= 8'd49)
                select_mip_fraction_window = 15'd0;
            else
                case (level[5:3])
                    3'd0: select_mip_fraction_window = rho_q15[21:7];
                    3'd1: select_mip_fraction_window = rho_q15[29:15];
                    3'd2: select_mip_fraction_window = rho_q15[37:23];
                    3'd3: select_mip_fraction_window = rho_q15[45:31];
                    3'd4: select_mip_fraction_window = rho_q15[53:39];
                    3'd5: select_mip_fraction_window = rho_q15[61:47];
                    default:
                        select_mip_fraction_window = {6'd0, rho_q15[63:55]};
                endcase
        end
    endfunction

    function [31:0] next_texel_coord;
        input [31:0] coord;
        input [31:0] limit;
        input [1:0] wrap_mode;
        begin
            if (coord + 32'd1 < limit)
                next_texel_coord = coord + 32'd1;
            else if (wrap_mode == 2'd0)
                next_texel_coord = 32'd0;
            else
                next_texel_coord = limit - 32'd1;
        end
    endfunction

    function [ADDR_WIDTH-1:0] tiled_texel_offset;
        input [31:0] x;
        input [31:0] y;
        input indexed;
        reg [31:0] offset32;
        begin
            if (indexed)
                offset32 = {x[29:2], y[1:0], x[1:0]};
            else
                offset32 = {x[27:2], y[1:0], x[1:0], 2'b00};
            tiled_texel_offset = offset32;
        end
    endfunction

    function [31:0] select_beat_word;
        input [DATA_WIDTH-1:0] beat;
        input [1:0] word_index;
        begin
            case (word_index)
                2'd0: select_beat_word = beat[31:0];
                2'd1: select_beat_word = beat[63:32];
                2'd2: select_beat_word = beat[95:64];
                default: select_beat_word = beat[127:96];
            endcase
        end
    endfunction

    function [7:0] select_beat_byte;
        input [DATA_WIDTH-1:0] beat;
        input [1:0] word_index;
        input [1:0] byte_index;
        reg [31:0] word;
        begin
            word = select_beat_word(beat, word_index);
            case (byte_index)
                2'd0: select_beat_byte = word[7:0];
                2'd1: select_beat_byte = word[15:8];
                2'd2: select_beat_byte = word[23:16];
                default: select_beat_byte = word[31:24];
            endcase
        end
    endfunction

    // Select only among the four taps of the registered current sample. The
    // sample mux is handled separately by BE_ADDR_SELECT and the rolling next
    // window, keeping it out of the per-texel lookup-address path at 480 MHz.
    task stage_backend_lookup;
        input [1:0] sample_value;
        input [1:0] tap_value;
        begin
            be_lookup_pending <= 1'b1;
        end
    endtask

    task stage_backend_next_sample_lookup;
        input [1:0] sample_value;
        begin
            be_lookup_pending <= 1'b1;
        end
    endtask

    task advance_backend_address_window;
        begin
            be_current_addr_tap0 <= be_next_addr_tap0;
            be_current_addr_tap1 <= be_next_addr_tap1;
            be_current_addr_tap2 <= be_next_addr_tap2;
            be_current_addr_tap3 <= be_next_addr_tap3;
            case (be_sample)
                2'd0: begin
                    be_next_addr_tap0 <= be_addr_tap0[2];
                    be_next_addr_tap1 <= be_addr_tap1[2];
                    be_next_addr_tap2 <= be_addr_tap2[2];
                    be_next_addr_tap3 <= be_addr_tap3[2];
                end
                2'd1: begin
                    be_next_addr_tap0 <= be_addr_tap0[3];
                    be_next_addr_tap1 <= be_addr_tap1[3];
                    be_next_addr_tap2 <= be_addr_tap2[3];
                    be_next_addr_tap3 <= be_addr_tap3[3];
                end
                default: begin
                    be_next_addr_tap0 <= {ADDR_WIDTH{1'b0}};
                    be_next_addr_tap1 <= {ADDR_WIDTH{1'b0}};
                    be_next_addr_tap2 <= {ADDR_WIDTH{1'b0}};
                    be_next_addr_tap3 <= {ADDR_WIDTH{1'b0}};
                end
            endcase
        end
    endtask

    task finish_backend_pass;
        begin
            be_state <= BE_RESPONSE;
        end
    endtask

    task store_backend_pass_texel;
        input [31:0] texel;
        begin
            case (be_sample)
                2'd0: be_pass0[0] <= texel;
                2'd1: be_pass0[1] <= texel;
                2'd2: be_pass0[2] <= texel;
                default: be_pass0[3] <= texel;
            endcase
        end
    endtask

    task complete_backend_lookup;
        input [31:0] texel;
        begin
            if (!context_filter_linear[be_slot]) begin
                store_backend_pass_texel(texel);
                if (be_sample == 2'd3)
                    finish_backend_pass();
                else begin
                    stage_backend_next_sample_lookup(be_sample + 2'd1);
                    advance_backend_address_window();
                    be_sample <= be_sample + 2'd1;
                    be_tap <= 2'd0;
                    be_state <= BE_LOOKUP;
                end
            end else begin
                case (be_tap)
                    2'd0: be_tap0[be_sample] <= texel;
                    2'd1: be_tap1[be_sample] <= texel;
                    2'd2: be_tap2[be_sample] <= texel;
                    default: be_tap3[be_sample] <= texel;
                endcase
                if (be_tap == 2'd3) begin
                    be_tap <= 2'd0;
                    if (be_sample == 2'd3) begin
                        be_filter_issue <= 3'd0;
                        be_filter_collect <= 3'd0;
                        be_state <= BE_FILTER_H;
                    end else begin
                        stage_backend_next_sample_lookup(be_sample + 2'd1);
                        advance_backend_address_window();
                        be_sample <= be_sample + 2'd1;
                        be_state <= BE_LOOKUP;
                    end
                end else begin
                    stage_backend_lookup(be_sample, be_tap + 2'd1);
                    be_tap <= be_tap + 2'd1;
                    be_state <= BE_LOOKUP;
                end
            end
        end
    endtask

    task save_backend_context;
        input [CONTEXT_SLOT_WIDTH-1:0] slot;
        begin
            context_tap0[{slot, 2'b00} + 4'd0] <= be_tap0[0];
            context_tap0[{slot, 2'b00} + 4'd1] <= be_tap0[1];
            context_tap0[{slot, 2'b00} + 4'd2] <= be_tap0[2];
            context_tap0[{slot, 2'b00} + 4'd3] <= be_tap0[3];
            context_tap1[{slot, 2'b00} + 4'd0] <= be_tap1[0];
            context_tap1[{slot, 2'b00} + 4'd1] <= be_tap1[1];
            context_tap1[{slot, 2'b00} + 4'd2] <= be_tap1[2];
            context_tap1[{slot, 2'b00} + 4'd3] <= be_tap1[3];
            context_tap2[{slot, 2'b00} + 4'd0] <= be_tap2[0];
            context_tap2[{slot, 2'b00} + 4'd1] <= be_tap2[1];
            context_tap2[{slot, 2'b00} + 4'd2] <= be_tap2[2];
            context_tap2[{slot, 2'b00} + 4'd3] <= be_tap2[3];
            context_tap3[{slot, 2'b00} + 4'd0] <= be_tap3[0];
            context_tap3[{slot, 2'b00} + 4'd1] <= be_tap3[1];
            context_tap3[{slot, 2'b00} + 4'd2] <= be_tap3[2];
            context_tap3[{slot, 2'b00} + 4'd3] <= be_tap3[3];
            context_pass0_bank0[slot] <= be_pass0[0];
            context_pass0_bank1[slot] <= be_pass0[1];
            context_pass0_bank2[slot] <= be_pass0[2];
            context_pass0_bank3[slot] <= be_pass0[3];
        end
    endtask

    task restore_backend_context;
        input [CONTEXT_SLOT_WIDTH-1:0] slot;
        begin
            be_tap0[0] <= context_tap0[{slot, 2'b00} + 4'd0];
            be_tap0[1] <= context_tap0[{slot, 2'b00} + 4'd1];
            be_tap0[2] <= context_tap0[{slot, 2'b00} + 4'd2];
            be_tap0[3] <= context_tap0[{slot, 2'b00} + 4'd3];
            be_tap1[0] <= context_tap1[{slot, 2'b00} + 4'd0];
            be_tap1[1] <= context_tap1[{slot, 2'b00} + 4'd1];
            be_tap1[2] <= context_tap1[{slot, 2'b00} + 4'd2];
            be_tap1[3] <= context_tap1[{slot, 2'b00} + 4'd3];
            be_tap2[0] <= context_tap2[{slot, 2'b00} + 4'd0];
            be_tap2[1] <= context_tap2[{slot, 2'b00} + 4'd1];
            be_tap2[2] <= context_tap2[{slot, 2'b00} + 4'd2];
            be_tap2[3] <= context_tap2[{slot, 2'b00} + 4'd3];
            be_tap3[0] <= context_tap3[{slot, 2'b00} + 4'd0];
            be_tap3[1] <= context_tap3[{slot, 2'b00} + 4'd1];
            be_tap3[2] <= context_tap3[{slot, 2'b00} + 4'd2];
            be_tap3[3] <= context_tap3[{slot, 2'b00} + 4'd3];
            be_pass0[0] <= context_pass0_bank0[slot];
            be_pass0[1] <= context_pass0_bank1[slot];
            be_pass0[2] <= context_pass0_bank2[slot];
            be_pass0[3] <= context_pass0_bank3[slot];
        end
    endtask

    mygpu_texture_nearest_frontend #(
        .SLOT_WIDTH(CONTEXT_SLOT_WIDTH),
        .OFFSET_WIDTH(FAST_OFFSET_WIDTH)
    ) nearest_frontend (
        .clk(clk),
        .resetn(resetn),
        .in_valid(fast_request_fire),
        .in_ready(fast_frontend_ready),
        .in_slot(free_context_slot),
        .in_texture_width(texture_width[15:0]),
        .in_texture_height(texture_height[15:0]),
        .in_indexed(texture_indexed),
        .in_u0(req_u0),
        .in_v0(req_v0),
        .in_u1(req_u1),
        .in_v1(req_v1),
        .in_u2(req_u2),
        .in_v2(req_v2),
        .in_u3(req_u3),
        .in_v3(req_v3),
        .out_valid(fast_frontend_valid),
        .out_slot(fast_frontend_slot),
        .out_offset0(fast_frontend_offset0),
        .out_offset1(fast_frontend_offset1),
        .out_offset2(fast_frontend_offset2),
        .out_offset3(fast_frontend_offset3)
    );

    mygpu_texture_l1_store #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .SET_INDEX_WIDTH(CACHE_INDEX_WIDTH),
        .TOKEN_WIDTH(CONTEXT_SLOT_WIDTH + 3)
    ) l1_store (
        .clk(clk),
        .resetn(resetn),
        .flush(flush),
        .ready(l1_ready),
        .lookup_valid(l1_lookup_valid),
        .lookup_addr(l1_lookup_addr),
        .lookup_token(l1_lookup_token),
        .lookup_rsp_valid(l1_rsp_valid),
        .lookup_rsp_hit(l1_rsp_hit),
        .lookup_rsp_data(l1_rsp_data),
        .lookup_decode_data(l1_decode_data),
        .lookup_rsp_token(l1_rsp_token),
        .lookup_rsp_line_addr(l1_rsp_line_addr),
        .lookup_rsp_set(l1_rsp_set),
        .lookup_rsp_tag(l1_rsp_tag),
        .lookup_rsp_beat(l1_rsp_beat),
        .lookup_rsp_word(l1_rsp_word),
        .lookup_rsp_byte(l1_rsp_byte),
        .lookup_rsp_way(l1_rsp_way),
        .lookup_rsp_fill_way(l1_rsp_fill_way),
        .reserve_valid(l1_reserve_valid),
        .reserve_set(l1_reserve_set),
        .reserve_way(l1_reserve_way),
        .fill_write_valid(l1_fill_write_valid),
        .fill_write_set(mshr_set[miss_active_slot]),
        .fill_write_way(mshr_way[miss_active_slot]),
        .fill_write_beat(miss_fill_beat),
        .fill_write_data(mem_response_data_q),
        .fill_commit_valid(l1_fill_commit_valid),
        .fill_commit_set(mshr_set[miss_active_slot]),
        .fill_commit_way(mshr_way[miss_active_slot]),
        .fill_commit_tag(mshr_tag[miss_active_slot]),
        .fill_abort_valid(miss_state == MISS_ERROR),
        .fill_abort_set(mshr_set[miss_active_slot]),
        .fill_abort_way(mshr_way[miss_active_slot])
    );

    mygpu_palette_ram palette_ram (
        .clk(clk),
        .write_enable(palette_write_valid_q),
        .write_addr(palette_write_addr_q),
        .write_data(palette_write_data_q),
        .read_addr(palette_read_addr),
        .read_data(palette_read_data)
    );

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32),
        .B_WIDTH(32),
        .SIGNED_MULTIPLY(0)
    ) texture_frontend_multiply (
        .clk(clk),
        .resetn(resetn),
        .in_valid(mul_stage_valid),
        .in_a(mul_stage_a),
        .in_b(mul_stage_b),
        .out_valid(mul_out_valid),
        .out_product(mul_out_product)
    );

    mygpu_color_lerp_pipeline color_lerp0 (
        .clk(clk),
        .resetn(resetn),
        .in_valid(lerp0_stage_valid),
        .in_color_a(lerp0_stage_color_a),
        .in_color_b(lerp0_stage_color_b),
        .in_fraction(lerp0_stage_fraction),
        .out_valid(lerp0_out_valid),
        .out_color(lerp0_out_color)
    );

    mygpu_color_lerp_pipeline color_lerp1 (
        .clk(clk),
        .resetn(resetn),
        .in_valid(lerp1_stage_valid),
        .in_color_a(lerp1_stage_color_a),
        .in_color_b(lerp1_stage_color_b),
        .in_fraction(lerp1_stage_fraction),
        .out_valid(lerp1_out_valid),
        .out_color(lerp1_out_color)
    );

    always @* begin
        mul_in_valid = 1'b0;
        mul_in_a = 32'd0;
        mul_in_b = 32'd0;
        mul_in_tag = 5'd0;
        case (fe_state)
                FE_LOD_ISSUE: begin
                    mul_in_valid = 1'b1;
                    mul_in_tag = MUL_TAG_LOD0 + fe_issue_index;
                    case (fe_issue_index)
                        4'd0: begin
                            mul_in_a = fe_lod_delta[0];
                            mul_in_b = fe_texture_width;
                        end
                        4'd1: begin
                            mul_in_a = fe_lod_delta[1];
                            mul_in_b = fe_texture_height;
                        end
                        4'd2: begin
                            mul_in_a = fe_lod_delta[2];
                            mul_in_b = fe_texture_width;
                        end
                        default: begin
                            mul_in_a = fe_lod_delta[3];
                            mul_in_b = fe_texture_height;
                        end
                    endcase
                end

                FE_MIP_ISSUE: begin
                    mul_in_valid = 1'b1;
                    mul_in_tag = MUL_TAG_MIP_AREA;
                    mul_in_a = fe_level_stride;
                    mul_in_b = (fe_level_height + 32'd3) >> 2;
                end

                FE_SCALE_ISSUE: begin
                    mul_in_valid = 1'b1;
                    mul_in_tag = MUL_TAG_SCALE_BASE + fe_issue_index;
                    case (fe_issue_index)
                        4'd0: mul_in_a = {16'd0, fe_normalized[0]};
                        4'd1: mul_in_a = {16'd0, fe_normalized[1]};
                        4'd2: mul_in_a = {16'd0, fe_normalized[2]};
                        4'd3: mul_in_a = {16'd0, fe_normalized[3]};
                        4'd4: mul_in_a = {16'd0, fe_normalized[4]};
                        4'd5: mul_in_a = {16'd0, fe_normalized[5]};
                        4'd6: mul_in_a = {16'd0, fe_normalized[6]};
                        default: mul_in_a = {16'd0, fe_normalized[7]};
                    endcase
                    mul_in_b = fe_issue_index[0] ?
                        fe_level_height : fe_level_width;
                end

                FE_ROW_ISSUE: begin
                    mul_in_valid = 1'b1;
                    mul_in_tag = MUL_TAG_ROW_BASE + fe_issue_index;
                    mul_in_a = fe_row_operand[0];
                    mul_in_b = fe_level_stride;
                end

            default: begin
            end
        endcase
    end

    // Keep coordinate differences, wrap selection and state decoding out of
    // the 480 MHz DSP input path. The frontend still issues one multiply per
    // cycle after this single startup stage.
    always @(posedge clk) begin
        if (!resetn || flush)
            l1_admission_ready <= 1'b0;
        else
            l1_admission_ready <= l1_ready;
    end

    // Register the complete palette write command next to the palette BRAM.
    // The fill-word selector no longer drives BRAM data inputs in the same
    // 480 MHz cycle. PALETTE_STORE keeps one drain cycle after word three so
    // palette_valid cannot become visible before the registered write commits.
    always @(posedge clk) begin
        if (palette_write_issue) begin
            palette_write_addr_q <= palette_write_issue_addr;
            palette_write_data_q <= palette_write_issue_data;
        end
    end

    // Lookup visibility is controlled by be_lookup_pending. Keep the wide
    // address and token beside the L1 request boundary instead of placing
    // them in the resettable backend FSM and its state-dependent tasks.
    always @(posedge clk) begin
        if (backend_lookup_payload_capture) begin
            be_lookup_addr <= backend_lookup_payload_addr;
            be_lookup_token <= {
                1'b0, be_addr_slot, backend_lookup_payload_sample
            };
        end
    end

    always @(posedge clk) begin
        if (!resetn || flush) begin
            palette_write_valid_q <= 1'b0;
        end else begin
            palette_write_valid_q <= palette_write_issue;
        end
    end

    // Reservation matching compares the returned line against every MSHR.
    // Register that decision and payload before the L1 metadata write mux so
    // the four wide comparators do not share a 480 MHz path with BRAM address
    // selection. This affects miss latency by one cycle, not lookup throughput.
    always @(posedge clk) begin
        if (!resetn || flush) begin
            l1_reserve_valid <= 1'b0;
        end else begin
            l1_reserve_valid <= l1_reserve_decision;
        end
        // Payload is ignored unless l1_reserve_valid is asserted. Sampling it
        // every cycle keeps the MSHR compare out of these register enables.
        l1_reserve_set <= l1_rsp_set;
        l1_reserve_way <= l1_rsp_fill_way;
    end

    // Multiplier, coordinate and lerp payload is visible only through the
    // valid pipeline below. Keep these wide datapaths independent of reset and
    // flush so those controls terminate at the narrow valid registers.
    always @(posedge clk) begin
        if (mul_in_valid) begin
            mul_stage_a <= mul_in_a;
            mul_stage_b <= mul_in_b;
            mul_stage_tag <= mul_in_tag;
        end

        if (mul_out_valid) begin
            mul_result_product <= mul_out_product;
            mul_result_tag <= mul_out_tag;
        end

        if (mul_result_valid &&
            mul_result_tag >= MUL_TAG_SCALE_BASE &&
            mul_result_tag < MUL_TAG_ROW_BASE) begin
            scale_coord_stage_index <=
                (mul_result_tag - MUL_TAG_SCALE_BASE) >> 1;
            scale_coord_stage_is_v <= mul_result_tag[0];
            scale_coord_stage_coord <= mul_result_product[46:15];
            scale_coord_stage_fraction <= mul_result_product[14:7];
            scale_coord_stage_limit <= mul_result_tag[0] ?
                fe_level_height : fe_level_width;
            scale_coord_stage_wrap <= mul_result_tag[0] ?
                fe_texture_wrap_t : fe_texture_wrap_s;
        end

        if (scale_coord_stage_valid) begin
            scale_next_stage_index <= scale_coord_stage_index;
            scale_next_stage_is_v <= scale_coord_stage_is_v;
            scale_next_stage_coord <= scale_coord_stage_coord;
            scale_next_stage_coord_plus_one <=
                scale_coord_stage_coord + 32'd1;
            scale_next_stage_limit <= scale_coord_stage_limit;
            scale_next_stage_limit_minus_one <=
                scale_coord_stage_limit - 32'd1;
            scale_next_stage_wrap <= scale_coord_stage_wrap;
            scale_next_stage_fraction <= scale_coord_stage_fraction;
        end

        if (scale_next_stage_valid) begin
            scale_commit_stage_index <= scale_next_stage_index;
            scale_commit_stage_is_v <= scale_next_stage_is_v;
            scale_commit_stage_coord <= scale_next_stage_coord;
            if (scale_next_stage_coord_plus_one < scale_next_stage_limit) begin
                scale_commit_stage_next <= scale_next_stage_coord_plus_one;
            end else if (scale_next_stage_wrap == 2'd0) begin
                scale_commit_stage_next <= 32'd0;
            end else begin
                scale_commit_stage_next <= scale_next_stage_limit_minus_one;
            end
            scale_commit_stage_fraction <= scale_next_stage_fraction;
        end

        if (lerp0_in_valid) begin
            lerp0_stage_color_a <= lerp0_in_color_a;
            lerp0_stage_color_b <= lerp0_in_color_b;
            lerp0_stage_fraction <= lerp0_in_fraction;
        end
        if (lerp1_in_valid) begin
            lerp1_stage_color_a <= lerp1_in_color_a;
            lerp1_stage_color_b <= lerp1_in_color_b;
            lerp1_stage_fraction <= lerp1_in_fraction;
        end
    end

    always @(posedge clk) begin
        if (!resetn)
            mul_stage_valid <= 1'b0;
        else
            mul_stage_valid <= mul_in_valid;
    end

    // Keep the fill statistic physically independent of the flush-controlled
    // frontend/backend process. A flush is issued only when the TMU is idle,
    // so the event register needs reset handling but no flush handling.
    always @(posedge clk) begin
        if (!resetn) begin
            fill_event_q <= 1'b0;
            debug_fills <= 32'd0;
        end else begin
            fill_event_q <= miss_state == MISS_COMMIT;
            if (fill_event_q)
                debug_fills <= debug_fills + 32'd1;
        end
    end

    // The DSP product can be physically far from the frontend state and LOD
    // registers.  Capture product and tag together before comparison/address
    // work so the 480 MHz DSP output is never followed by a wide carry chain.
    always @(posedge clk) begin
        if (!resetn || flush) begin
            mul_result_valid <= 1'b0;
        end else begin
            mul_result_valid <= mul_out_valid;
        end
    end

    // Keep coordinate increment/clamp arithmetic out of the product-to-array
    // path. Every stage accepts one scale result per cycle, so the general TMU
    // frontend retains its issue rate while the 480 MHz add and compare live in
    // separate cycles.
    always @(posedge clk) begin
        if (!resetn || flush) begin
            scale_coord_stage_valid <= 1'b0;
            scale_next_stage_valid <= 1'b0;
            scale_commit_stage_valid <= 1'b0;
        end else begin
            scale_coord_stage_valid <= mul_result_valid &&
                mul_result_tag >= MUL_TAG_SCALE_BASE &&
                mul_result_tag < MUL_TAG_ROW_BASE;
            scale_next_stage_valid <= scale_coord_stage_valid;
            scale_commit_stage_valid <= scale_next_stage_valid;
        end
    end

    always @* begin
        lerp0_in_valid = 1'b0;
        lerp0_in_color_a = 32'd0;
        lerp0_in_color_b = 32'd0;
        lerp0_in_fraction = 8'd0;
        lerp1_in_valid = 1'b0;
        lerp1_in_color_a = 32'd0;
        lerp1_in_color_b = 32'd0;
        lerp1_in_fraction = 8'd0;
        case (be_state)
                BE_FILTER_H: begin
                    if (be_filter_issue < 3'd4) begin
                        lerp0_in_valid = 1'b1;
                        lerp0_in_color_a = be_tap0[be_filter_issue[1:0]];
                        lerp0_in_color_b = be_tap1[be_filter_issue[1:0]];
                        lerp0_in_fraction = context_frac_x[
                            {be_slot, 2'b00} + be_filter_issue[1:0]];
                        lerp1_in_valid = 1'b1;
                        lerp1_in_color_a = be_tap2[be_filter_issue[1:0]];
                        lerp1_in_color_b = be_tap3[be_filter_issue[1:0]];
                        lerp1_in_fraction = lerp0_in_fraction;
                    end
                end

                BE_FILTER_V: begin
                    if (be_filter_issue < 3'd4) begin
                        lerp0_in_valid = 1'b1;
                        lerp0_in_color_a =
                            be_filter_h0[be_filter_issue[1:0]];
                        lerp0_in_color_b =
                            be_filter_h1[be_filter_issue[1:0]];
                        lerp0_in_fraction = context_frac_y[
                            {be_slot, 2'b00} + be_filter_issue[1:0]];
                    end
                end

            default: begin
            end
        endcase
    end

    // Register the dynamic tap selection before the DSP interpolation pipe.
    // This keeps the backend scheduler and its indexed arrays out of the
    // 480 MHz DSP input path while retaining one filter issue per cycle.
    always @(posedge clk) begin
        if (!resetn) begin
            lerp0_stage_valid <= 1'b0;
            lerp1_stage_valid <= 1'b0;
        end else begin
            lerp0_stage_valid <= lerp0_in_valid;
            lerp1_stage_valid <= lerp1_in_valid;
        end
    end

    // Isolate the slow URAM output from texel extraction. The valid pipeline
    // is reset below; its wide payload is kept in a separate process so reset
    // does not become a clock enable across every decode/palette stage bit.
    always @(posedge clk) begin
        if (l1_rsp_valid) begin
            l1_decode_hit <= l1_rsp_hit;
            l1_decode_token <= l1_rsp_token;
            l1_decode_line_addr <= l1_rsp_line_addr;
            l1_decode_set <= l1_rsp_set;
            l1_decode_tag <= l1_rsp_tag;
            l1_decode_word <= l1_rsp_word;
            l1_decode_byte <= l1_rsp_byte;
            l1_decode_fill_way <= l1_rsp_fill_way;
        end

        if (l1_decode_valid) begin
            palette_read_addr <= select_beat_byte(
                l1_decode_data, l1_decode_word, l1_decode_byte);
            palette_lookup_hit <= l1_decode_hit;
            palette_lookup_is_fast <= l1_decode_is_fast;
            palette_lookup_indexed <= context_indexed[l1_decode_context];
            palette_lookup_context <= l1_decode_context;
            palette_lookup_sample <= l1_decode_sample;
            palette_lookup_line_addr <= l1_decode_line_addr;
            palette_lookup_set <= l1_decode_set;
            palette_lookup_tag <= l1_decode_tag;
            palette_lookup_fill_way <= l1_decode_fill_way;
            palette_lookup_argb <=
                select_beat_word(l1_decode_data, l1_decode_word);
        end

        if (palette_lookup_valid) begin
            palette_result_hit <= palette_lookup_hit;
            palette_result_is_fast <= palette_lookup_is_fast;
            palette_result_indexed <= palette_lookup_indexed;
            palette_result_context <= palette_lookup_context;
            palette_result_sample <= palette_lookup_sample;
            palette_result_line_addr <= palette_lookup_line_addr;
            palette_result_set <= palette_lookup_set;
            palette_result_tag <= palette_lookup_tag;
            palette_result_fill_way <= palette_lookup_fill_way;
            palette_result_argb <= palette_lookup_argb;
        end

        if (palette_result_valid) begin
            sample_event_hit <= palette_result_hit;
            sample_event_is_fast <= palette_result_is_fast;
            sample_event_context <= palette_result_context;
            sample_event_sample <= palette_result_sample;
            sample_event_line_addr <= palette_result_line_addr;
            sample_event_set <= palette_result_set;
            sample_event_tag <= palette_result_tag;
            sample_event_fill_way <= palette_result_fill_way;
            if (palette_result_hit)
                sample_event_texel <= palette_result_indexed ?
                    palette_read_data : palette_result_argb;
        end
    end

    // Both the payload and valid stages sustain one response per cycle.
    always @(posedge clk) begin
        if (!resetn) begin
            l1_decode_valid <= 1'b0;
            palette_lookup_valid <= 1'b0;
            palette_result_valid <= 1'b0;
            sample_event_valid <= 1'b0;
        end else begin
            l1_decode_valid <= l1_rsp_valid;
            palette_lookup_valid <= l1_decode_valid;
            palette_result_valid <= palette_lookup_valid;
            sample_event_valid <= palette_result_valid;
        end
    end

    // Preserve the debug counter, but register its two event sources before
    // the counter enable.  This avoids broadcasting the cache response/state
    // decode across the TMU just to update a non-architectural statistic.
    always @(posedge clk) begin
        if (!resetn || flush) begin
            debug_hit_under_miss_increment_q <= 2'd0;
        end else begin
            debug_hit_under_miss_increment_q <=
                {1'b0, debug_fast_hit_under_miss_event} +
                {1'b0, debug_backend_hit_under_miss_event};
        end
    end

    // Probe the descriptor at the request head one cycle before it can fire.
    // Clearing valid after a handshake prevents the registered result from
    // being reused by the following FIFO entry and keeps the palette key out
    // of the 480 MHz request-ready path.
    always @(posedge clk) begin
        palette_probe_indexed <= texture_indexed;
        palette_probe_key <= texture_palette_key;
        palette_probe_base <= texture_palette_base_addr;
        if (!resetn || flush) begin
            palette_probe_valid <= 1'b0;
            palette_probe_ready <= 1'b0;
            palette_probe_load_needed <= 1'b0;
        end else if (request_fire) begin
            palette_probe_valid <= 1'b0;
            palette_probe_ready <= 1'b0;
            palette_probe_load_needed <= 1'b0;
        end else begin
            palette_probe_valid <= 1'b1;
            palette_probe_ready <= !texture_indexed ||
                (palette_valid &&
                 palette_loaded_key == texture_palette_key);
            palette_probe_load_needed <= texture_indexed &&
                (!palette_valid ||
                 palette_loaded_key != texture_palette_key);
        end
    end

    // Form a one-cycle palette-load command before the miss FSM consumes it.
    // The broad engine-idle decode now terminates at one valid bit rather than
    // at every bit of the active palette base/key registers.
    always @(posedge clk) begin
        palette_load_command_base <= palette_probe_base;
        palette_load_command_key <= palette_probe_key;
        if (!resetn || flush) begin
            palette_load_command_valid <= 1'b0;
        end else begin
            palette_load_command_valid <=
                miss_state == MISS_IDLE && palette_load_needed &&
                palette_engine_idle;
        end
    end

    // These two per-context flags used to be assigned from the monolithic
    // frontend, miss and backend FSM block. Synthesis consequently merged all
    // of those state decoders into their D-input cones. Keep their small,
    // independent lifecycle explicit so a cache miss cannot become a 480 MHz
    // fast-probe or error-register timing path.
    integer context_error_i;
    always @(posedge clk) begin
        if (!resetn) begin
            context_fast_probe <= {CONTEXT_COUNT{1'b0}};
        end else begin
            if (fast_address_stage_valid)
                context_fast_probe[fast_address_stage_slot] <= 1'b1;
            if (sample_event_valid && sample_event_is_fast &&
                fast_probe_inflight[sample_event_context] &&
                fast_probe_collected[sample_event_context] == 3'd3)
                context_fast_probe[sample_event_context] <= 1'b0;
            if (response_stage_valid)
                context_fast_probe[response_stage_slot] <= 1'b0;
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            context_error <= {CONTEXT_COUNT{1'b0}};
        end else begin
            // A context is reusable only after its ordered response retires,
            // so clearing here removes request admission from this cone.
            if (response_stage_valid)
                context_error[response_stage_slot] <= 1'b0;

            if (miss_state == MISS_ERROR) begin
                for (context_error_i = 0;
                     context_error_i < CONTEXT_COUNT;
                     context_error_i = context_error_i + 1) begin
                    if (context_waiting[context_error_i] &&
                        context_wait_mshr_slot[context_error_i] ==
                            miss_active_slot)
                        context_error[context_error_i] <= 1'b1;
                end
            end

            if (be_state == BE_MISS_RESOLVE &&
                miss_probe_match_valid &&
                miss_state == MISS_ERROR &&
                miss_probe_match_slot == miss_active_slot)
                context_error[be_slot] <= 1'b1;

            if (be_state == BE_SAVE_RESPONSE)
                context_error[be_slot] <= be_error;
        end
    end

    // Pair reduction is a payload pipeline stage, not architectural state.
    // Capturing it every cycle removes the high-fanout frontend-state decode
    // from 128 register enables while preserving the existing PAIRS -> FINAL
    // latency.
    always @(posedge clk) begin
        fe_lod_pair_max01 <=
            fe_lod_product0 > fe_lod_product1 ?
                fe_lod_product0 : fe_lod_product1;
        fe_lod_pair_max23 <=
            fe_lod_product2 > fe_lod_product3 ?
                fe_lod_product2 : fe_lod_product3;
    end

    // These payloads are observable only with valid/state owned by the main
    // control process below. Keep their write ports independent of reset so
    // resetn does not become a CE or RAM write-enable input at 480 MHz.
    always @(posedge clk) begin
        if (fast_frontend_valid) begin
            fast_address_stage_slot <= fast_frontend_slot;
            fast_address_stage_base <= context_fast_base[fast_frontend_slot];
            fast_address_stage_offset0 <= fast_frontend_offset0;
            fast_address_stage_offset1 <= fast_frontend_offset1;
            fast_address_stage_offset2 <= fast_frontend_offset2;
            fast_address_stage_offset3 <= fast_frontend_offset3;
        end

        if (mem_read_rvalid && mem_read_rready) begin
            mem_response_data_q <= mem_read_rdata;
            mem_response_resp_q <= mem_read_rresp;
        end

        if (mul_stage_valid)
            mul_tag_fifo[mul_tag_wr_ptr] <= mul_stage_tag;

        if (general_descriptor_capture) begin
            fe_texture_base <= texture_base_addr;
            fe_texture_indexed <= texture_indexed;
            fe_texture_width <= texture_width;
            fe_texture_height <= texture_height;
            fe_texture_stride <= texture_stride_bytes;
            fe_texture_mip_count <= texture_mip_level_count;
            fe_texture_min_filter <= texture_min_filter;
            fe_texture_mag_linear <= texture_mag_filter_linear;
            fe_texture_wrap_s <= texture_wrap_s;
            fe_texture_wrap_t <= texture_wrap_t;
            fe_u[0] <= req_u0;
            fe_v[0] <= req_v0;
            fe_u[1] <= req_u1;
            fe_v[1] <= req_v1;
            fe_u[2] <= req_u2;
            fe_v[2] <= req_v2;
            fe_u[3] <= req_u3;
            fe_v[3] <= req_v3;
        end

        if (fast_scheduler_pick_valid &&
            (!fast_issue_active ||
             (fast_lookup_fire && fast_issue_sample == 2'd3))) begin
            fast_issue_addr0_q <=
                context_fast_addr0[fast_scheduler_pick_slot];
            fast_issue_addr1_q <=
                context_fast_addr1[fast_scheduler_pick_slot];
            fast_issue_addr2_q <=
                context_fast_addr2[fast_scheduler_pick_slot];
            fast_issue_addr3_q <=
                context_fast_addr3[fast_scheduler_pick_slot];
        end

        if (fast_address_stage_valid) begin
            context_fast_addr0[fast_address_stage_slot] <=
                fast_address_stage_base +
                {{(ADDR_WIDTH-FAST_OFFSET_WIDTH){1'b0}},
                 fast_address_stage_offset0};
            context_fast_addr1[fast_address_stage_slot] <=
                fast_address_stage_base +
                {{(ADDR_WIDTH-FAST_OFFSET_WIDTH){1'b0}},
                 fast_address_stage_offset1};
            context_fast_addr2[fast_address_stage_slot] <=
                fast_address_stage_base +
                {{(ADDR_WIDTH-FAST_OFFSET_WIDTH){1'b0}},
                 fast_address_stage_offset2};
            context_fast_addr3[fast_address_stage_slot] <=
                fast_address_stage_base +
                {{(ADDR_WIDTH-FAST_OFFSET_WIDTH){1'b0}},
                 fast_address_stage_offset3};
        end

        // Context address RAMs are visible only after context_ready is set.
        // Keep reset out of their distributed-RAM write enables while
        // retaining the quiescent flush qualification.
        if (!flush && fe_commit_addr_valid) begin
            case (fe_commit_addr_tap_q)
                2'd0: context_addr0[
                    fe_commit_addr_context_index_q] <= fe_commit_addr_q;
                2'd1: context_addr1[
                    fe_commit_addr_context_index_q] <= fe_commit_addr_q;
                2'd2: context_addr2[
                    fe_commit_addr_context_index_q] <= fe_commit_addr_q;
                default: context_addr3[
                    fe_commit_addr_context_index_q] <= fe_commit_addr_q;
            endcase
            if (fe_commit_addr_tap_q == 2'd0) begin
                context_frac_x[fe_commit_addr_context_index_q] <=
                    fe_commit_addr_frac_x_q;
                context_frac_y[fe_commit_addr_context_index_q] <=
                    fe_commit_addr_frac_y_q;
            end
        end

        // rsp_valid is the visibility guard for this complete response.
        if (response_stage_valid) begin
            rsp_error <= context_error[response_stage_slot];
            rsp_debug <= {
                1'b1,
                1'b0,
                context_min_filter[response_stage_slot],
                context_magnification[response_stage_slot],
                1'b0,
                context_filter_linear[response_stage_slot],
                8'd0,
                context_mip0[response_stage_slot],
                context_mip0[response_stage_slot]
            };
            rsp_texel0 <= context_pass0_bank0[response_stage_slot];
            rsp_texel1 <= context_pass0_bank1[response_stage_slot];
            rsp_texel2 <= context_pass0_bank2[response_stage_slot];
            rsp_texel3 <= context_pass0_bank3[response_stage_slot];
        end

        if (mul_result_valid) begin
            case (mul_result_tag)
                MUL_TAG_LOD0: fe_lod_product0 <= mul_result_product;
                MUL_TAG_LOD1: fe_lod_product1 <= mul_result_product;
                MUL_TAG_LOD2: fe_lod_product2 <= mul_result_product;
                MUL_TAG_LOD3: fe_lod_product3 <= mul_result_product;
                default: begin end
            endcase
        end
    end

    // Reset only architectural control. Wide request, context and filter
    // payloads are consumed exclusively behind the valid/state bits reset
    // below, so resetting them would add thousands of unnecessary endpoints
    // to the 480 MHz reset network and prevent efficient register packing.
    always @(posedge clk) begin
        if (!resetn) begin
            fe_state <= FE_IDLE;
            general_start_pending <= 1'b0;
            fe_slot <= {CONTEXT_SLOT_WIDTH{1'b0}};
            fe_issue_index <= 4'd0;
            fe_target_level <= 8'd0;
            fe_current_level <= 8'd0;
            fe_lod_group_mask <= 6'd0;
            fe_lod_group_bits <= 8'd0;
            fe_lod_group_base <= 8'd0;
            fe_lod_raw_level <= 8'd0;
            fe_lod_floor <= 8'd0;
            fe_lod_fraction <= 8'd0;
            fe_lod_fraction_window <= 15'd0;
            fe_lod_fraction_shift <= 3'd0;
            fe_lod_is_magnification <= 1'b0;
            fe_selected_level_reg <= 8'd0;
            fe_selected_linear_reg <= 1'b0;
            fe_commit_index <= 4'd0;
            fe_commit_issue_done <= 1'b0;
            fe_commit_coord_valid <= 1'b0;
            fe_commit_offset_valid <= 1'b0;
            fe_commit_addr_valid <= 1'b0;
            fast_address_stage_valid <= 1'b0;
            context_busy <= {CONTEXT_COUNT{1'b0}};
            context_ready <= {CONTEXT_COUNT{1'b0}};
            context_done <= {CONTEXT_COUNT{1'b0}};
            context_waiting <= {CONTEXT_COUNT{1'b0}};
            context_order_wr <= {CONTEXT_SLOT_WIDTH{1'b0}};
            context_order_rd <= {CONTEXT_SLOT_WIDTH{1'b0}};
            context_count <= {(CONTEXT_SLOT_WIDTH+1){1'b0}};
            response_stage_valid <= 1'b0;
            response_stage_slot <= {CONTEXT_SLOT_WIDTH{1'b0}};
            scheduler_rr <= 2'd0;
            mshr_valid <= {CONTEXT_COUNT{1'b0}};
            miss_state <= MISS_IDLE;
            miss_active_slot <= {CONTEXT_SLOT_WIDTH{1'b0}};
            miss_fill_beat <= 2'd0;
            mem_response_valid_q <= 1'b0;
            palette_valid <= 1'b0;
            palette_fill_line <= 6'd0;
            palette_fill_word <= 2'd0;
            palette_store_drain <= 1'b0;
            mul_tag_wr_ptr <= 4'd0;
            mul_tag_rd_ptr <= 4'd0;
            mul_tag_count <= 5'd0;
            be_state <= BE_IDLE;
            be_slot <= {CONTEXT_SLOT_WIDTH{1'b0}};
            be_addr_slot <= {CONTEXT_SLOT_WIDTH{1'b0}};
            be_sample <= 2'd0;
            be_tap <= 2'd0;
            be_error <= 1'b0;
            be_filter_issue <= 3'd0;
            be_filter_collect <= 3'd0;
            be_lookup_pending <= 1'b0;
            fast_issue_active <= 1'b0;
            fast_scheduler_rr <= {CONTEXT_SLOT_WIDTH{1'b0}};
            fast_probe_inflight <= {CONTEXT_COUNT{1'b0}};
            fast_probe_missed <= {CONTEXT_COUNT{1'b0}};
            fast_replay_ready_q <= {CONTEXT_COUNT{1'b0}};
            rsp_valid <= 1'b0;
            mem_read_req_q <= 1'b0;
            debug_hits <= 32'd0;
            debug_misses <= 32'd0;
            debug_flushes <= 32'd0;
            debug_mshr_allocations <= 32'd0;
            mshr_allocation_event_q <= 1'b0;
            debug_mshr_coalesces <= 32'd0;
            mshr_coalesce_event <= 1'b0;
            mshr_coalesce_event_q <= 1'b0;
            debug_hit_increment_q <= 3'd0;
            debug_miss_event_q <= 1'b0;
            debug_flush_event_q <= 1'b0;
            debug_hit_increment_local_q <= 3'd0;
            debug_miss_event_local_q <= 1'b0;
            miss_probe_match_valid <= 1'b0;
            miss_probe_free_valid <= 1'b0;
            miss_allocate_pending <= 1'b0;
            debug_hit_under_miss_cycles <= 32'd0;
            debug_mshr_max_occupancy <= 32'd0;
        end else begin
            // Decouple event generation from the 32-bit diagnostic counters.
            // These delayed pulses remain exact, while their counter enables
            // can be placed locally in the 480 MHz TMU clock region.
            mshr_allocation_event_q <=
                be_state == BE_SAVE_MISS && miss_allocate_pending;
            mshr_coalesce_event_q <= mshr_coalesce_event;
            debug_hit_increment_local_q <=
                flush ? 3'd0 : debug_hit_increment;
            debug_miss_event_local_q <=
                !flush && debug_backend_miss_event;
            debug_hit_increment_q <= debug_hit_increment_local_q;
            debug_miss_event_q <= debug_miss_event_local_q;
            debug_flush_event_q <= flush;
            if (debug_hit_increment_q != 3'd0)
                debug_hits <= debug_hits + {29'd0, debug_hit_increment_q};
            if (debug_miss_event_q)
                debug_misses <= debug_misses + 32'd1;
            if (debug_flush_event_q)
                debug_flushes <= debug_flushes + 32'd1;
            if (mshr_allocation_event_q)
                debug_mshr_allocations <=
                    debug_mshr_allocations + 32'd1;
            if (mshr_coalesce_event_q)
                debug_mshr_coalesces <=
                    debug_mshr_coalesces + 32'd1;
            fast_address_stage_valid <= fast_frontend_valid;
            rsp_valid <= 1'b0;
            response_stage_valid <= response_enqueue;
            if (response_enqueue) begin
                response_stage_slot <= ordered_context_slot;
                context_order_rd <= context_order_rd + 1'b1;
            end
            mshr_coalesce_event <= 1'b0;
            if (mem_response_valid_q)
                mem_response_valid_q <= 1'b0;
            if (mem_read_rvalid && mem_read_rready) begin
                mem_response_valid_q <= 1'b1;
            end
            if (!flush && debug_hit_under_miss_increment_q != 2'd0)
                debug_hit_under_miss_cycles <=
                    debug_hit_under_miss_cycles +
                    {30'd0, debug_hit_under_miss_increment_q};

            if ({29'd0, mshr_occupancy} >
                    debug_mshr_max_occupancy)
                debug_mshr_max_occupancy <= {29'd0, mshr_occupancy};

            if (general_lookup_fire)
                be_lookup_pending <= 1'b0;

                if (mul_stage_valid) begin
                    mul_tag_wr_ptr <= mul_tag_wr_ptr + 4'd1;
                end
                if (mul_out_valid)
                    mul_tag_rd_ptr <= mul_tag_rd_ptr + 4'd1;
                case ({mul_stage_valid, mul_out_valid})
                    2'b10: mul_tag_count <= mul_tag_count + 5'd1;
                    2'b01: mul_tag_count <= mul_tag_count - 5'd1;
                    default: mul_tag_count <= mul_tag_count;
                endcase

                if (request_fire) begin
                    context_busy[free_context_slot] <= 1'b1;
                    context_waiting[free_context_slot] <= 1'b0;
                    context_uses_fast_offsets[free_context_slot] <=
                        request_uses_fast_nearest;
                    context_indexed[free_context_slot] <= texture_indexed;
                    context_wait_mshr_slot[free_context_slot] <=
                        {CONTEXT_SLOT_WIDTH{1'b0}};
                    context_order[context_order_wr] <= free_context_slot;
                    context_order_wr <= context_order_wr + 1'b1;
                    context_fast_base[free_context_slot] <=
                        texture_base_addr;
                    fast_probe_inflight[free_context_slot] <= 1'b0;
                    fast_probe_missed[free_context_slot] <= 1'b0;
                    if (general_request_fire) begin
                        fe_slot <= free_context_slot;
                        fe_issue_index <= 4'd0;
                        fe_commit_index <= 4'd0;
                        fe_commit_issue_done <= 1'b0;
                        fe_commit_coord_valid <= 1'b0;
                        fe_commit_offset_valid <= 1'b0;
                        fe_commit_addr_valid <= 1'b0;
                        general_start_pending <= 1'b1;
                    end
                end

                if (fast_address_stage_valid) begin
                    context_filter_linear[fast_address_stage_slot] <= 1'b0;
                    context_mip0[fast_address_stage_slot] <= 8'd0;
                    context_magnification[fast_address_stage_slot] <= 1'b1;
                    context_min_filter[fast_address_stage_slot] <= 3'd0;
                    context_ready[fast_address_stage_slot] <= 1'b1;
                    fast_probe_collected[fast_address_stage_slot] <= 3'd0;
                end

                if (!fast_issue_active) begin
                    if (fast_scheduler_pick_valid) begin
                        fast_issue_active <= 1'b1;
                        fast_issue_slot <= fast_scheduler_pick_slot;
                        fast_issue_sample <= 2'd0;
                        fast_scheduler_rr <=
                            fast_scheduler_pick_slot + 2'd1;
                        context_ready[fast_scheduler_pick_slot] <= 1'b0;
                        fast_probe_inflight[
                            fast_scheduler_pick_slot] <= 1'b1;
                        fast_probe_missed[
                            fast_scheduler_pick_slot] <= 1'b0;
                    end
                end else if (fast_lookup_fire) begin
                    if (fast_issue_sample == 2'd3) begin
                        if (fast_scheduler_pick_valid) begin
                            fast_issue_slot <= fast_scheduler_pick_slot;
                            fast_issue_sample <= 2'd0;
                            fast_scheduler_rr <=
                                fast_scheduler_pick_slot + 2'd1;
                            context_ready[
                                fast_scheduler_pick_slot] <= 1'b0;
                            fast_probe_inflight[
                                fast_scheduler_pick_slot] <= 1'b1;
                            fast_probe_missed[
                                fast_scheduler_pick_slot] <= 1'b0;
                        end else begin
                            fast_issue_active <= 1'b0;
                        end
                    end else begin
                        fast_issue_sample <= fast_issue_sample + 2'd1;
                    end
                end

                if (sample_event_valid && sample_event_is_fast &&
                    fast_probe_inflight[sample_event_context]) begin
                    if (sample_event_hit) begin
                        case (sample_event_sample)
                            2'd0: context_pass0_bank0[
                                sample_event_context] <= sample_event_texel;
                            2'd1: context_pass0_bank1[
                                sample_event_context] <= sample_event_texel;
                            2'd2: context_pass0_bank2[
                                sample_event_context] <= sample_event_texel;
                            default: context_pass0_bank3[
                                sample_event_context] <= sample_event_texel;
                        endcase
                    end else begin
                        fast_probe_missed[sample_event_context] <= 1'b1;
                    end

                    if (fast_probe_collected[sample_event_context] ==
                        3'd3) begin
                        fast_probe_inflight[sample_event_context] <= 1'b0;
                        fast_probe_collected[sample_event_context] <= 3'd0;
                        if (fast_probe_missed[sample_event_context] ||
                            !sample_event_hit) begin
                            // Keep replay readiness in a dedicated one-hot
                            // queue. The backend scheduler can consume it on
                            // the next cycle, just as it consumed context_ready
                            // before, while the event tag no longer drives the
                            // broad context_ready register bank.
                            case (sample_event_context)
                                2'd0: begin
                                    context_backend_sample[0] <= 2'd0;
                                    context_backend_tap[0] <= 2'd0;
                                    fast_replay_ready_q[0] <= 1'b1;
                                end
                                2'd1: begin
                                    context_backend_sample[1] <= 2'd0;
                                    context_backend_tap[1] <= 2'd0;
                                    fast_replay_ready_q[1] <= 1'b1;
                                end
                                2'd2: begin
                                    context_backend_sample[2] <= 2'd0;
                                    context_backend_tap[2] <= 2'd0;
                                    fast_replay_ready_q[2] <= 1'b1;
                                end
                                default: begin
                                    context_backend_sample[3] <= 2'd0;
                                    context_backend_tap[3] <= 2'd0;
                                    fast_replay_ready_q[3] <= 1'b1;
                                end
                            endcase
                        end else begin
                            context_done[sample_event_context] <= 1'b1;
                        end
                    end else begin
                        fast_probe_collected[sample_event_context] <=
                            fast_probe_collected[sample_event_context] +
                            3'd1;
                    end
                end

                if (response_stage_valid) begin
                    rsp_valid <= 1'b1;
                    context_busy[response_stage_slot] <= 1'b0;
                    context_ready[response_stage_slot] <= 1'b0;
                    context_done[response_stage_slot] <= 1'b0;
                    context_waiting[response_stage_slot] <= 1'b0;
                    context_uses_fast_offsets[response_stage_slot] <= 1'b0;
                    context_indexed[response_stage_slot] <= 1'b0;
                    fast_probe_inflight[response_stage_slot] <= 1'b0;
                    fast_probe_missed[response_stage_slot] <= 1'b0;
                end
                case ({request_fire, response_enqueue})
                    2'b10: context_count <= context_count + 1'b1;
                    2'b01: context_count <= context_count - 1'b1;
                    default: context_count <= context_count;
                endcase

                // Context allocation and descriptor capture form the ingress
                // stage.  Start the general frontend from this local pulse on
                // the following cycle so context availability does not drive
                // the wide fe_state enable cone at the TMU clock rate.
                if (general_start_pending) begin
                    general_start_pending <= 1'b0;
                    fe_lod_signed_delta[0] <=
                        {fe_u[1][31], fe_u[1]} -
                        {fe_u[0][31], fe_u[0]};
                    fe_lod_signed_delta[1] <=
                        {fe_v[1][31], fe_v[1]} -
                        {fe_v[0][31], fe_v[0]};
                    fe_lod_signed_delta[2] <=
                        {fe_u[2][31], fe_u[2]} -
                        {fe_u[0][31], fe_u[0]};
                    fe_lod_signed_delta[3] <=
                        {fe_v[2][31], fe_v[2]} -
                        {fe_v[0][31], fe_v[0]};
                    fe_normalized[0] <= normalize_q15(
                        fe_u[0], fe_texture_wrap_s);
                    fe_normalized[1] <= normalize_q15(
                        fe_v[0], fe_texture_wrap_t);
                    fe_normalized[2] <= normalize_q15(
                        fe_u[1], fe_texture_wrap_s);
                    fe_normalized[3] <= normalize_q15(
                        fe_v[1], fe_texture_wrap_t);
                    fe_normalized[4] <= normalize_q15(
                        fe_u[2], fe_texture_wrap_s);
                    fe_normalized[5] <= normalize_q15(
                        fe_v[2], fe_texture_wrap_t);
                    fe_normalized[6] <= normalize_q15(
                        fe_u[3], fe_texture_wrap_s);
                    fe_normalized[7] <= normalize_q15(
                        fe_v[3], fe_texture_wrap_t);
                    fe_state <= FE_LOD_ABS;
                end

                // The address pipeline valid bit is the complete write
                // qualification. Keeping this write outside the frontend
                // state case prevents the high-fanout state decoder from
                // driving the distributed context-memory write enables at
                // the 480 MHz TMU clock.
                case (fe_state)
                    FE_LOD_ABS: begin
                        fe_lod_delta[0] <=
                            abs_delta33(fe_lod_signed_delta[0]);
                        fe_lod_delta[1] <=
                            abs_delta33(fe_lod_signed_delta[1]);
                        fe_lod_delta[2] <=
                            abs_delta33(fe_lod_signed_delta[2]);
                        fe_lod_delta[3] <=
                            abs_delta33(fe_lod_signed_delta[3]);
                        fe_state <= FE_LOD_ISSUE;
                    end

                    FE_LOD_ISSUE: begin
                        if (fe_issue_index == 4'd3) begin
                            fe_issue_index <= 4'd0;
                            fe_state <= FE_LOD_WAIT;
                        end else begin
                            fe_issue_index <= fe_issue_index + 4'd1;
                        end
                    end

                    FE_LOD_REDUCE_PAIRS: begin
                        fe_state <= FE_LOD_REDUCE_FINAL;
                    end

                    FE_LOD_REDUCE_FINAL: begin
                        fe_lod_rho <=
                            fe_lod_pair_max01 > fe_lod_pair_max23 ?
                                fe_lod_pair_max01 : fe_lod_pair_max23;
                        fe_state <= FE_LOD_LEVEL;
                    end

                    FE_LOD_LEVEL: begin
                        fe_lod_group_mask <= fe_lod_group_mask_next;
                        fe_lod_is_magnification <=
                            fe_lod_rho <= 64'd32768;
                        fe_state <= FE_LOD_GROUP;
                    end

                    FE_LOD_GROUP: begin
                        fe_lod_group_bits <=
                            fe_lod_selected_group_bits;
                        fe_lod_group_base <=
                            fe_lod_selected_group_base;
                        fe_state <= FE_LOD_FLOOR;
                    end

                    FE_LOD_FLOOR: begin
                        fe_lod_raw_level <= select_mip_level_from_group(
                            fe_lod_group_bits,
                            fe_lod_group_base);
                        fe_state <= FE_LOD_CLAMP;
                    end

                    FE_LOD_CLAMP: begin
                        fe_lod_floor <= fe_lod_floor_next;
                        fe_lod_fraction_window <=
                            fe_lod_fraction_window_next;
                        fe_lod_fraction_shift <=
                            fe_lod_floor_next[2:0];
                        fe_state <= FE_LOD_FRACTION;
                    end

                    FE_LOD_FRACTION: begin
                        fe_lod_fraction <= fe_lod_fraction_next;
                        fe_state <= FE_LOD_SELECT;
                    end

                    FE_LOD_SELECT: begin
                        fe_selected_level_reg <= fe_selected_level;
                        fe_selected_linear_reg <= fe_selected_linear;
                        fe_state <= FE_LOD_COMMIT;
                    end

                    FE_LOD_COMMIT: begin
                        context_filter_linear[fe_slot] <=
                            fe_selected_linear_reg;
                        context_mip0[fe_slot] <= fe_selected_level_reg;
                        context_magnification[fe_slot] <=
                            fe_lod_is_magnification;
                        context_min_filter[fe_slot] <=
                            fe_texture_min_filter;
                        fe_level_base <= fe_texture_base;
                        fe_level_width <= fe_texture_width;
                        fe_level_height <= fe_texture_height;
                        fe_level_stride <= fe_texture_stride;
                        fe_current_level <= 8'd0;
                        fe_target_level <= fe_selected_level_reg;
                        fe_issue_index <= 4'd0;
                        if (fe_selected_level_reg == 8'd0)
                            fe_state <= FE_SCALE_PREP;
                        else
                            fe_state <= FE_MIP_PREP;
                    end

                    FE_SCALE_PREP: begin
                        fe_issue_index <= 4'd0;
                        fe_state <= FE_SCALE_ISSUE;
                    end

                    FE_MIP_PREP: begin
                        // Width/height clamping and stride rounding are two
                        // separate 480 MHz stages. The mip-area multiply still
                        // starts on every FE_MIP_ISSUE cycle.
                        fe_next_width_q <= fe_next_width;
                        fe_next_height_q <= fe_next_height;
                        fe_state <= FE_MIP_ISSUE;
                    end

                    FE_MIP_ISSUE: begin
                        fe_next_stride_q <= fe_next_stride_from_q;
                        fe_state <= FE_MIP_WAIT;
                    end

                    FE_SCALE_ISSUE: begin
                        if (fe_issue_index == 4'd7) begin
                            fe_issue_index <= 4'd0;
                            fe_state <= FE_SCALE_WAIT;
                        end else begin
                            fe_issue_index <= fe_issue_index + 4'd1;
                        end
                    end

                    FE_ROW_ISSUE: begin
                        fe_row_operand[0] <= fe_row_operand[1];
                        fe_row_operand[1] <= fe_row_operand[2];
                        fe_row_operand[2] <= fe_row_operand[3];
                        fe_row_operand[3] <= fe_row_operand[4];
                        fe_row_operand[4] <= fe_row_operand[5];
                        fe_row_operand[5] <= fe_row_operand[6];
                        fe_row_operand[6] <= fe_row_operand[7];
                        if (fe_issue_index == 4'd7) begin
                            fe_issue_index <= 4'd0;
                            fe_state <= FE_ROW_WAIT;
                        end else begin
                            fe_issue_index <= fe_issue_index + 4'd1;
                        end
                    end

                    FE_ADDRESS_COMMIT: begin
                        // A FuryGPU-like staged address frontend keeps wrap,
                        // row/base addition, final offset addition, and the
                        // context-RAM write in separate cycles. Once filled,
                        // the pipe still accepts one bilinear tap per cycle.
                        fe_commit_coord_valid <= 1'b0;
                        fe_commit_offset_valid <= fe_commit_coord_valid;
                        fe_commit_addr_valid <= fe_commit_offset_valid;

                        if (fe_commit_offset_valid) begin
                            fe_commit_addr_q <= fe_commit_base_row_q +
                                fe_commit_offset_q;
                            fe_commit_addr_tap_q <=
                                fe_commit_offset_tap_q;
                            fe_commit_addr_context_index_q <=
                                fe_commit_offset_context_index_q;
                            fe_commit_addr_frac_x_q <=
                                fe_commit_offset_frac_x_q;
                            fe_commit_addr_frac_y_q <=
                                fe_commit_offset_frac_y_q;
                        end

                        if (fe_commit_coord_valid) begin
                            fe_commit_base_row_q <= fe_commit_base_q +
                                fe_commit_row_q;
                            fe_commit_offset_q <= tiled_texel_offset(
                                fe_commit_x_q, fe_commit_y_q,
                                fe_commit_indexed_q);
                            fe_commit_offset_tap_q <= fe_commit_tap_q;
                            fe_commit_offset_context_index_q <=
                                fe_commit_context_index_q;
                            fe_commit_offset_frac_x_q <=
                                fe_commit_frac_x_q;
                            fe_commit_offset_frac_y_q <=
                                fe_commit_frac_y_q;
                        end

                        if (!fe_commit_issue_done) begin
                            fe_commit_coord_valid <= 1'b1;
                            fe_commit_base_q <= fe_level_base;
                            fe_commit_x_q <= fe_commit_x;
                            fe_commit_y_q <= fe_commit_y;
                            fe_commit_row_q <= fe_commit_row;
                            fe_commit_indexed_q <= fe_texture_indexed;
                            fe_commit_tap_q <= fe_commit_tap;
                            fe_commit_context_index_q <=
                                fe_commit_context_index;
                            fe_commit_frac_x_q <=
                                fe_frac_x[fe_commit_sample];
                            fe_commit_frac_y_q <=
                                fe_frac_y[fe_commit_sample];
                            if (fe_commit_index == 4'd15)
                                fe_commit_issue_done <= 1'b1;
                            else
                                fe_commit_index <= fe_commit_index + 4'd1;
                        end

                        if (fe_commit_issue_done &&
                            !fe_commit_coord_valid &&
                            !fe_commit_offset_valid &&
                            !fe_commit_addr_valid) begin
                            fe_commit_index <= 4'd0;
                            fe_commit_issue_done <= 1'b0;
                            context_backend_sample[fe_slot] <= 2'd0;
                            context_backend_tap[fe_slot] <= 2'd0;
                            context_ready[fe_slot] <= 1'b1;
                            fe_state <= FE_IDLE;
                        end
                    end

                    default: begin
                    end
                endcase

                if (mul_result_valid) begin
                    case (mul_result_tag)
                        MUL_TAG_LOD3: begin
                            fe_state <= FE_LOD_REDUCE_PAIRS;
                        end

                        MUL_TAG_LOD0, MUL_TAG_LOD1, MUL_TAG_LOD2: begin
                        end

                        MUL_TAG_MIP_AREA: begin
                            fe_level_base <=
                                fe_level_base + mul_result_product;
                            fe_level_width <= fe_next_width_q;
                            fe_level_height <= fe_next_height_q;
                            fe_level_stride <= fe_next_stride_q;
                            fe_current_level <= fe_current_level + 8'd1;
                            if (fe_current_level + 8'd1 >= fe_target_level) begin
                                fe_issue_index <= 4'd0;
                                fe_state <= FE_SCALE_PREP;
                            end else begin
                                fe_state <= FE_MIP_PREP;
                            end
                        end

                        5'd16, 5'd18, 5'd20, 5'd22: begin
                            fe_row0[(mul_result_tag - MUL_TAG_ROW_BASE) >> 1] <=
                                mul_result_product;
                        end

                        5'd17, 5'd19, 5'd21: begin
                            fe_row1[(mul_result_tag - MUL_TAG_ROW_BASE) >> 1] <=
                                mul_result_product;
                        end

                        5'd23: begin
                            fe_row1[3] <= mul_result_product;
                            fe_commit_index <= 4'd0;
                            fe_commit_issue_done <= 1'b0;
                            fe_commit_coord_valid <= 1'b0;
                            fe_commit_offset_valid <= 1'b0;
                            fe_commit_addr_valid <= 1'b0;
                            fe_state <= FE_ADDRESS_COMMIT;
                        end

                        default: begin
                        end
                    endcase
                end

                if (scale_commit_stage_valid) begin
                    if (scale_commit_stage_is_v) begin
                        fe_y[scale_commit_stage_index] <=
                            scale_commit_stage_coord;
                        fe_y_next[scale_commit_stage_index] <=
                            scale_commit_stage_next;
                        fe_frac_y[scale_commit_stage_index] <=
                            scale_commit_stage_fraction;
                        fe_row_operand[{scale_commit_stage_index, 1'b0}] <=
                            scale_commit_stage_coord >> 2;
                        fe_row_operand[{scale_commit_stage_index, 1'b1}] <=
                            scale_commit_stage_next >> 2;
                        if (scale_commit_stage_index == 2'd3) begin
                            fe_issue_index <= 4'd0;
                            fe_state <= FE_ROW_ISSUE;
                        end
                    end else begin
                        fe_x[scale_commit_stage_index] <=
                            scale_commit_stage_coord;
                        fe_x_next[scale_commit_stage_index] <=
                            scale_commit_stage_next;
                        fe_frac_x[scale_commit_stage_index] <=
                            scale_commit_stage_fraction;
                    end
                end

                case (miss_state)
                    MISS_IDLE: begin
                        mem_read_req_q <= 1'b0;
                        if (palette_load_command_valid) begin
                            palette_target_base <=
                                palette_load_command_base;
                            palette_target_key <= palette_load_command_key;
                            palette_fill_line <= 6'd0;
                            palette_fill_word <= 2'd0;
                            miss_state <= PALETTE_REQ;
                        end else if (mshr_pending_valid) begin
                            miss_active_slot <= mshr_pending_slot;
                            miss_fill_beat <= 2'd0;
                            miss_state <= MISS_REQ;
                        end
                    end

                    MISS_REQ: begin
                        if (!mem_read_req_q) begin
                            mem_read_addr <=
                                mshr_line_addr[miss_active_slot];
                            mem_read_req_q <= 1'b1;
                        end else if (mem_read_grant) begin
                            mem_read_req_q <= 1'b0;
                            miss_fill_beat <= 2'd0;
                            miss_state <= MISS_FILL;
                        end
                    end

                    MISS_FILL: begin
                        if (mem_response_valid_q) begin
                            if (mem_response_resp_q != AXI_RESP_OKAY) begin
                                miss_state <= MISS_ERROR;
                            end else if (miss_fill_beat ==
                                         CACHE_LINE_BEATS - 1) begin
                                miss_state <= MISS_COMMIT;
                            end else begin
                                miss_fill_beat <= miss_fill_beat + 2'd1;
                            end
                        end
                    end

                    MISS_COMMIT: begin
                        mshr_valid[miss_active_slot] <= 1'b0;
                        for (init_i = 0; init_i < CONTEXT_COUNT;
                             init_i = init_i + 1) begin
                            if (context_waiting[init_i] &&
                                context_wait_mshr_slot[init_i] ==
                                    miss_active_slot) begin
                                context_waiting[init_i] <= 1'b0;
                                context_ready[init_i] <= 1'b1;
                            end
                        end
                        miss_state <= MISS_IDLE;
                    end

                    MISS_ERROR: begin
                        mshr_valid[miss_active_slot] <= 1'b0;
                        for (init_i = 0; init_i < CONTEXT_COUNT;
                             init_i = init_i + 1) begin
                            if (context_waiting[init_i] &&
                                context_wait_mshr_slot[init_i] ==
                                    miss_active_slot) begin
                                context_waiting[init_i] <= 1'b0;
                                context_done[init_i] <= 1'b1;
                            end
                        end
                        miss_state <= MISS_IDLE;
                    end

                    PALETTE_REQ: begin
                        if (!mem_read_req_q) begin
                            mem_read_addr <= palette_target_base +
                                ({58'd0, palette_fill_line} << 4);
                            mem_read_req_q <= 1'b1;
                        end else if (mem_read_grant) begin
                            mem_read_req_q <= 1'b0;
                            miss_state <= PALETTE_FILL;
                        end
                    end

                    PALETTE_FILL: begin
                        if (mem_response_valid_q) begin
                            if (mem_response_resp_q != AXI_RESP_OKAY) begin
                                palette_valid <= 1'b0;
                                miss_state <= MISS_IDLE;
                            end else begin
                                palette_fill_data <= mem_response_data_q;
                                palette_fill_word <= 2'd0;
                                palette_store_drain <= 1'b0;
                                miss_state <= PALETTE_STORE;
                            end
                        end
                    end

                    PALETTE_STORE: begin
                        if (palette_store_drain) begin
                            palette_store_drain <= 1'b0;
                            if (palette_fill_line == 6'd63) begin
                                palette_valid <= 1'b1;
                                palette_loaded_key <= palette_target_key;
                                palette_loaded_base <= palette_target_base;
                                miss_state <= MISS_IDLE;
                            end else begin
                                palette_fill_line <=
                                    palette_fill_line + 6'd1;
                                palette_fill_word <= 2'd0;
                                miss_state <= PALETTE_REQ;
                            end
                        end else if (palette_fill_word == 2'd3) begin
                            palette_store_drain <= 1'b1;
                        end else begin
                            palette_fill_word <= palette_fill_word + 2'd1;
                        end
                    end

                    default: begin
                        mem_read_req_q <= 1'b0;
                        miss_state <= MISS_IDLE;
                    end
                endcase

            case (be_state)
                    BE_IDLE: begin
                        if (scheduler_pick_valid) begin
                            case (scheduler_pick_slot)
                                2'd0: fast_replay_ready_q[0] <= 1'b0;
                                2'd1: fast_replay_ready_q[1] <= 1'b0;
                                2'd2: fast_replay_ready_q[2] <= 1'b0;
                                default: fast_replay_ready_q[3] <= 1'b0;
                            endcase
                            be_slot <= scheduler_pick_slot;
                            be_addr_slot <= scheduler_pick_slot;
                            be_sample <= context_backend_sample[
                                scheduler_pick_slot];
                            be_tap <= context_backend_tap[
                                scheduler_pick_slot];
                            be_error <= context_error[
                                scheduler_pick_slot];
                            context_ready[scheduler_pick_slot] <= 1'b0;
                            scheduler_rr <= scheduler_pick_slot + 2'd1;
                            be_state <= BE_CONTEXT_LOAD;
                        end
                    end

                    // The scheduler decision depends on global miss/MSHR
                    // state.  Keep that cone away from the enables of these
                    // sixteen wide address registers by loading the reserved
                    // context in its own local backend stage.
                    BE_CONTEXT_LOAD: begin
                            if (context_uses_fast_offsets[be_slot]) begin
                                be_addr_tap0[0] <= context_fast_addr0[
                                    be_slot];
                                be_addr_tap0[1] <= context_fast_addr1[
                                    be_slot];
                                be_addr_tap0[2] <= context_fast_addr2[
                                    be_slot];
                                be_addr_tap0[3] <= context_fast_addr3[
                                    be_slot];
                            end else begin
                                be_addr_tap0[0] <= context_addr0[
                                    {be_slot, 2'b00}];
                                be_addr_tap0[1] <= context_addr0[
                                    {be_slot, 2'b00} + 4'd1];
                                be_addr_tap0[2] <= context_addr0[
                                    {be_slot, 2'b00} + 4'd2];
                                be_addr_tap0[3] <= context_addr0[
                                    {be_slot, 2'b00} + 4'd3];
                                be_addr_tap1[0] <= context_addr1[
                                    {be_slot, 2'b00}];
                                be_addr_tap1[1] <= context_addr1[
                                    {be_slot, 2'b00} + 4'd1];
                                be_addr_tap1[2] <= context_addr1[
                                    {be_slot, 2'b00} + 4'd2];
                                be_addr_tap1[3] <= context_addr1[
                                    {be_slot, 2'b00} + 4'd3];
                                be_addr_tap2[0] <= context_addr2[
                                    {be_slot, 2'b00}];
                                be_addr_tap2[1] <= context_addr2[
                                    {be_slot, 2'b00} + 4'd1];
                                be_addr_tap2[2] <= context_addr2[
                                    {be_slot, 2'b00} + 4'd2];
                                be_addr_tap2[3] <= context_addr2[
                                    {be_slot, 2'b00} + 4'd3];
                                be_addr_tap3[0] <= context_addr3[
                                    {be_slot, 2'b00}];
                                be_addr_tap3[1] <= context_addr3[
                                    {be_slot, 2'b00} + 4'd1];
                                be_addr_tap3[2] <= context_addr3[
                                    {be_slot, 2'b00} + 4'd2];
                                be_addr_tap3[3] <= context_addr3[
                                    {be_slot, 2'b00} + 4'd3];
                            end
                            be_state <= BE_ADDR_SELECT;
                    end

                    BE_ADDR_SELECT: begin
                        case (be_sample)
                            2'd0: begin
                                be_current_addr_tap0 <= be_addr_tap0[0];
                                be_current_addr_tap1 <= be_addr_tap1[0];
                                be_current_addr_tap2 <= be_addr_tap2[0];
                                be_current_addr_tap3 <= be_addr_tap3[0];
                                be_next_addr_tap0 <= be_addr_tap0[1];
                                be_next_addr_tap1 <= be_addr_tap1[1];
                                be_next_addr_tap2 <= be_addr_tap2[1];
                                be_next_addr_tap3 <= be_addr_tap3[1];
                            end
                            2'd1: begin
                                be_current_addr_tap0 <= be_addr_tap0[1];
                                be_current_addr_tap1 <= be_addr_tap1[1];
                                be_current_addr_tap2 <= be_addr_tap2[1];
                                be_current_addr_tap3 <= be_addr_tap3[1];
                                be_next_addr_tap0 <= be_addr_tap0[2];
                                be_next_addr_tap1 <= be_addr_tap1[2];
                                be_next_addr_tap2 <= be_addr_tap2[2];
                                be_next_addr_tap3 <= be_addr_tap3[2];
                            end
                            2'd2: begin
                                be_current_addr_tap0 <= be_addr_tap0[2];
                                be_current_addr_tap1 <= be_addr_tap1[2];
                                be_current_addr_tap2 <= be_addr_tap2[2];
                                be_current_addr_tap3 <= be_addr_tap3[2];
                                be_next_addr_tap0 <= be_addr_tap0[3];
                                be_next_addr_tap1 <= be_addr_tap1[3];
                                be_next_addr_tap2 <= be_addr_tap2[3];
                                be_next_addr_tap3 <= be_addr_tap3[3];
                            end
                            default: begin
                                be_current_addr_tap0 <= be_addr_tap0[3];
                                be_current_addr_tap1 <= be_addr_tap1[3];
                                be_current_addr_tap2 <= be_addr_tap2[3];
                                be_current_addr_tap3 <= be_addr_tap3[3];
                                be_next_addr_tap0 <= {ADDR_WIDTH{1'b0}};
                                be_next_addr_tap1 <= {ADDR_WIDTH{1'b0}};
                                be_next_addr_tap2 <= {ADDR_WIDTH{1'b0}};
                                be_next_addr_tap3 <= {ADDR_WIDTH{1'b0}};
                            end
                        endcase
                        be_state <= BE_RESTORE;
                    end

                    BE_RESTORE: begin
                        restore_backend_context(be_slot);
                        stage_backend_lookup(be_sample, be_tap);
                        be_state <= BE_LOOKUP;
                    end

                    BE_LOOKUP: begin
                        if (general_lookup_fire)
                            be_state <= BE_LOOKUP_WAIT;
                    end

                    BE_LOOKUP_WAIT: begin
                        if (sample_event_valid &&
                            !sample_event_is_fast) begin
                            if (sample_event_hit) begin
                                complete_backend_lookup(sample_event_texel);
                            end else begin
                                miss_probe_match_valid <= mshr_match_valid;
                                miss_probe_match_slot <= mshr_match_slot;
                                miss_probe_free_valid <= mshr_free_valid;
                                miss_probe_free_slot <= mshr_free_slot;
                                miss_probe_line_addr <=
                                    sample_event_line_addr;
                                miss_probe_set <= sample_event_set;
                                miss_probe_tag <= sample_event_tag;
                                miss_probe_fill_way <=
                                    sample_event_fill_way;
                                miss_allocate_pending <= 1'b0;
                                be_state <= BE_MISS_RESOLVE;
                            end
                        end
                    end

                    BE_MISS_RESOLVE: begin
                        if (miss_probe_match_valid &&
                            !mshr_valid[miss_probe_match_slot]) begin
                            be_lookup_pending <= 1'b1;
                            be_state <= BE_LOOKUP;
                        end else if (miss_probe_match_valid &&
                                     miss_state == MISS_COMMIT &&
                                     miss_probe_match_slot ==
                                         miss_active_slot) begin
                            be_lookup_pending <= 1'b1;
                            be_state <= BE_LOOKUP;
                        end else if (miss_probe_match_valid &&
                                     miss_state == MISS_ERROR &&
                                     miss_probe_match_slot ==
                                         miss_active_slot) begin
                            context_done[be_slot] <= 1'b1;
                            be_state <= BE_IDLE;
                        end else if (miss_probe_match_valid ||
                                     (miss_probe_free_valid &&
                                      !mshr_valid[
                                          miss_probe_free_slot])) begin
                            context_backend_sample[be_slot] <= be_sample;
                            context_backend_tap[be_slot] <= be_tap;
                            context_wait_mshr_slot[be_slot] <=
                                miss_probe_match_valid ?
                                    miss_probe_match_slot :
                                    miss_probe_free_slot;
                            context_waiting[be_slot] <= 1'b1;
                            context_ready[be_slot] <= 1'b0;
                            if (miss_probe_match_valid) begin
                                mshr_coalesce_event <= 1'b1;
                                miss_allocate_pending <= 1'b0;
                            end else begin
                                miss_allocate_pending <= 1'b1;
                            end
                            be_state <= BE_SAVE_MISS;
                        end else begin
                            be_lookup_pending <= 1'b1;
                            be_state <= BE_LOOKUP;
                        end
                    end

                    BE_FILTER_H: begin
                        if (be_filter_issue < 3'd4)
                            be_filter_issue <= be_filter_issue + 3'd1;
                        if (lerp0_out_valid && lerp1_out_valid) begin
                            be_filter_h0[be_filter_collect[1:0]] <=
                                lerp0_out_color;
                            be_filter_h1[be_filter_collect[1:0]] <=
                                lerp1_out_color;
                            if (be_filter_collect == 3'd3) begin
                                be_filter_issue <= 3'd0;
                                be_filter_collect <= 3'd0;
                                be_state <= BE_FILTER_V;
                            end else begin
                                be_filter_collect <=
                                    be_filter_collect + 3'd1;
                            end
                        end
                    end

                    BE_FILTER_V: begin
                        if (be_filter_issue < 3'd4)
                            be_filter_issue <= be_filter_issue + 3'd1;
                        if (lerp0_out_valid) begin
                            be_pass0[be_filter_collect[1:0]] <=
                                lerp0_out_color;
                            if (be_filter_collect == 3'd3) begin
                                be_filter_collect <= 3'd0;
                                finish_backend_pass();
                            end else begin
                                be_filter_collect <=
                                    be_filter_collect + 3'd1;
                            end
                        end
                    end

                    BE_RESPONSE: begin
                        be_state <= BE_SAVE_RESPONSE;
                    end

                    BE_SAVE_MISS: begin
                        // Register the wide match/free decision in
                        // BE_MISS_RESOLVE, then perform the LUTRAM write in
                        // this already-required context-save cycle. This
                        // breaks the 480 MHz match-to-WE path without adding
                        // another backend state or reducing throughput.
                        if (miss_allocate_pending) begin
                            mshr_valid[miss_probe_free_slot] <= 1'b1;
                            mshr_line_addr[miss_probe_free_slot] <=
                                miss_probe_line_addr;
                            mshr_set[miss_probe_free_slot] <= miss_probe_set;
                            mshr_tag[miss_probe_free_slot] <= miss_probe_tag;
                            mshr_way[miss_probe_free_slot] <=
                                miss_probe_fill_way;
                            miss_allocate_pending <= 1'b0;
                        end
                        save_backend_context(be_slot);
                        be_state <= BE_IDLE;
                    end

                    BE_SAVE_RESPONSE: begin
                        context_backend_sample[be_slot] <= be_sample;
                        context_backend_tap[be_slot] <= be_tap;
                        save_backend_context(be_slot);
                        context_done[be_slot] <= 1'b1;
                        context_waiting[be_slot] <= 1'b0;
                        be_state <= BE_IDLE;
                    end

                    default: begin
                        be_error <= 1'b1;
                        be_state <= BE_RESPONSE;
                    end
            endcase

            // Flush is issued only at a renderer quiescent boundary.  Treat it
            // as cache-generation invalidation instead of synchronously
            // resetting every frontend/backend register in the 480 MHz domain.
            // The L1 store clears its metadata independently and request
            // admission remains blocked until that clear has completed.
            if (flush) begin
                palette_valid <= 1'b0;
                palette_store_drain <= 1'b0;
                mem_response_valid_q <= 1'b0;
                general_start_pending <= 1'b0;
                fast_address_stage_valid <= 1'b0;
                fast_replay_ready_q <= {CONTEXT_COUNT{1'b0}};
                be_lookup_pending <= 1'b0;
            end
        end
    end

endmodule
