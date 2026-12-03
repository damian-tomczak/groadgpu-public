`timescale 1ns / 1ps

// Dedicated Fury-profile texture unit. It follows the published FuryGPU
// organization: one ordered four-stage request window, one private 4-way L1,
// one blocking miss, a local palette, POT textures and 4x4 tiled storage.
// The generic project TMU remains available for non-Fury builds.
module mygpu_fury_texture_unit #(
    parameter integer ADDR_WIDTH = 32,
    parameter integer DATA_WIDTH = 128,
    parameter integer CACHE_INDEX_WIDTH = 10
) (
    input wire clk,
    input wire resetn,
    input wire flush,
    input wire descriptor_update,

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
    input wire [3:0] req_mask,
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
    // Inactive lanes are selected as zero data, not reset events. Prevent
    // synthesis from turning that mux arm into distant slice-reset routing.
    (* EXTRACT_RESET = "NO" *) output reg [31:0] rsp_texel0,
    (* EXTRACT_RESET = "NO" *) output reg [31:0] rsp_texel1,
    (* EXTRACT_RESET = "NO" *) output reg [31:0] rsp_texel2,
    (* EXTRACT_RESET = "NO" *) output reg [31:0] rsp_texel3,
    output reg [31:0] rsp_debug,

    output wire mem_read_req,
    output wire [ADDR_WIDTH-1:0] mem_read_addr,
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

    localparam integer CONTEXT_COUNT = 4;
    localparam integer SLOT_WIDTH = 2;
    localparam integer TAPS_PER_PIXEL = 4;
    localparam integer TOKEN_WIDTH = 2;
    localparam integer CACHE_TAG_WIDTH =
        ADDR_WIDTH - CACHE_INDEX_WIDTH - 4;
    localparam [1:0] AXI_RESP_OKAY = 2'b00;

    localparam [3:0] BACKEND_IDLE = 4'd0;
    localparam [3:0] BACKEND_LOOKUP = 4'd1;
    localparam [3:0] BACKEND_WAIT_MISS = 4'd2;
    localparam [2:0] FILTER_IDLE = 3'd0;
    localparam [2:0] FILTER_H_ISSUE = 3'd1;
    localparam [2:0] FILTER_H_WAIT = 3'd2;
    localparam [2:0] FILTER_V_ISSUE = 3'd3;
    localparam [2:0] FILTER_V_WAIT = 3'd4;
    localparam [2:0] FILTER_NEAREST_COMMIT = 3'd5;

    localparam [3:0] MEM_IDLE = 4'd0;
    localparam [3:0] MEM_MISS_REQ = 4'd1;
    localparam [3:0] MEM_MISS_WAIT = 4'd2;
    localparam [3:0] MEM_MISS_WRITE = 4'd3;
    localparam [3:0] MEM_MISS_DRAIN = 4'd4;
    localparam [3:0] MEM_MISS_COMMIT = 4'd5;
    localparam [3:0] MEM_MISS_COMMIT_DRAIN = 4'd6;
    localparam [3:0] MEM_MISS_DONE = 4'd7;
    localparam [3:0] MEM_MISS_ABORT = 4'd8;
    localparam [3:0] MEM_PALETTE_REQ = 4'd9;
    localparam [3:0] MEM_PALETTE_WAIT = 4'd10;
    localparam [3:0] MEM_PALETTE_STORE = 4'd11;

    reg [SLOT_WIDTH-1:0] allocate_slot;
    reg [SLOT_WIDTH-1:0] lod_slot;
    reg [SLOT_WIDTH-1:0] head_slot;
    // Keep the ordered response pointer local to each texel bank. One shared
    // two-bit pointer otherwise drives more than 200 LUTRAM address pins at
    // 480 MHz and dominates routing delay after placement.
    (* KEEP = "TRUE", DONT_TOUCH = "TRUE", max_fanout = 40 *)
        reg [SLOT_WIDTH-1:0] response_head_slot0;
    (* KEEP = "TRUE", DONT_TOUCH = "TRUE", max_fanout = 40 *)
        reg [SLOT_WIDTH-1:0] response_head_slot1;
    (* KEEP = "TRUE", DONT_TOUCH = "TRUE", max_fanout = 40 *)
        reg [SLOT_WIDTH-1:0] response_head_slot2;
    (* KEEP = "TRUE", DONT_TOUCH = "TRUE", max_fanout = 40 *)
        reg [SLOT_WIDTH-1:0] response_head_slot3;
    reg response_stage_valid;
    reg [3:0] response_stage_mask;
    reg response_stage_error;
    reg response_stage_linear;
    reg [3:0] response_stage_level;
    reg [31:0] response_stage_texel0;
    reg [31:0] response_stage_texel1;
    reg [31:0] response_stage_texel2;
    reg [31:0] response_stage_texel3;
    reg [2:0] context_count;
    reg request_count_commit_valid;
    reg [SLOT_WIDTH-1:0] request_commit_slot;
    reg request_commit_error;
    reg [CONTEXT_COUNT-1:0] context_ready;
    reg [CONTEXT_COUNT-1:0] context_ready_set_q;
    reg [CONTEXT_COUNT-1:0] context_ready_clear_q;
    reg [CONTEXT_COUNT-1:0] context_error;
    reg [CONTEXT_COUNT-1:0] context_linear;
    reg [CONTEXT_COUNT-1:0] context_mip_ready;
    reg [CONTEXT_COUNT-1:0] context_mip_set_q;
    reg [CONTEXT_COUNT-1:0] context_mip_clear_q;
    reg context_completion_valid;
    reg [SLOT_WIDTH-1:0] context_completion_slot;
    reg [3:0] context_completion_done_mask;
    reg context_completion_ready;
    reg [3:0] context_mask [0:CONTEXT_COUNT-1];
    reg [3:0] context_done_mask [0:CONTEXT_COUNT-1];
    reg [3:0] context_level [0:CONTEXT_COUNT-1];
    reg [17:0] context_mip_offset [0:CONTEXT_COUNT-1];
    reg [ADDR_WIDTH-1:0] texture_base_addr_q;
    reg texture_indexed_q;
    reg [ADDR_WIDTH-1:0] texture_palette_base_addr_q;
    reg [14:0] texture_palette_key_q;
    reg [31:0] texture_width_q;
    reg [31:0] texture_height_q;
    reg [7:0] texture_mip_level_count_q;
    reg [2:0] texture_min_filter_q;
    reg texture_mag_filter_linear_q;
    reg [1:0] texture_wrap_s_q;
    reg [1:0] texture_wrap_t_q;
    reg [3:0] texture_width_log2_q;
    reg [3:0] texture_height_log2_q;
    reg [11:0] descriptor_width_low_q;
    reg [11:0] descriptor_height_low_q;
    reg [11:0] descriptor_width_minus_one_q;
    reg [11:0] descriptor_height_minus_one_q;
    reg descriptor_width_range_q;
    reg descriptor_height_range_q;
    reg descriptor_width_power_two_q;
    reg descriptor_height_power_two_q;
    reg descriptor_controls_valid_q;
    reg descriptor_is_valid_q;
    reg [3:0] descriptor_pipeline_valid_q;
    reg lod_request_valid;
    reg [3:0] lod_request_mask;
    reg signed [31:0] lod_request_u0;
    reg signed [31:0] lod_request_v0;
    reg signed [31:0] lod_request_u1;
    reg signed [31:0] lod_request_v1;
    reg signed [31:0] lod_request_u2;
    reg signed [31:0] lod_request_v2;
    reg signed [31:0] lod_request_u3;
    reg signed [31:0] lod_request_v3;
    reg [3:0] lod_request_width_log2;
    reg [3:0] lod_request_height_log2;
    // Keep each quad position in a separate single-write bank. A flattened
    // context array needs four writes per accepted quad, which Vivado cannot
    // infer as a legal RAM primitive.
    (* ram_style = "distributed" *)
    reg [63:0] context_uv0 [0:CONTEXT_COUNT-1];
    (* ram_style = "distributed" *)
    reg [63:0] context_uv1 [0:CONTEXT_COUNT-1];
    (* ram_style = "distributed" *)
    reg [63:0] context_uv2 [0:CONTEXT_COUNT-1];
    (* ram_style = "distributed" *)
    reg [63:0] context_uv3 [0:CONTEXT_COUNT-1];
    // Each quad position has a private bank. This matches the four-pixel
    // datapath and avoids routing a dynamic pixel selector through every
    // context texel bit at 480 MHz.
    reg [31:0] context_texel0 [0:CONTEXT_COUNT-1];
    reg [31:0] context_texel1 [0:CONTEXT_COUNT-1];
    reg [31:0] context_texel2 [0:CONTEXT_COUNT-1];
    reg [31:0] context_texel3 [0:CONTEXT_COUNT-1];
    wire nearest_commit_valid;
    wire [SLOT_WIDTH-1:0] nearest_commit_slot;
    wire [1:0] nearest_commit_pixel;
    wire [31:0] nearest_commit_texel;
    wire filter_v_commit_valid;
    wire [SLOT_WIDTH-1:0] filter_v_commit_slot;
    wire [1:0] filter_v_commit_pixel;
    wire [31:0] filter_v_commit_texel;

    (* max_fanout = 32 *) reg [SLOT_WIDTH-1:0] address_emit_slot;
    reg [1:0] address_emit_pixel;
    reg address_emit_active;
    reg [3:0] address_emit_mask_q;
    reg address_scan_valid;
    reg [SLOT_WIDTH-1:0] address_scan_slot;
    reg address_scan_mip_ready;
    reg address_scan_error;
    reg [3:0] address_scan_mask;
    reg address_issue_valid;
    reg [SLOT_WIDTH-1:0] address_issue_slot;
    reg [1:0] address_issue_pixel;
    reg address_issue_last;
    reg [ADDR_WIDTH-1:0] address_issue_base_addr;
    reg [17:0] address_issue_mip_offset;
    reg address_issue_indexed;
    reg [3:0] address_issue_width_log2;
    reg [3:0] address_issue_height_log2;
    reg [3:0] address_issue_level;
    reg [1:0] address_issue_wrap_s;
    reg [1:0] address_issue_wrap_t;
    reg address_issue_linear;
    reg signed [31:0] address_issue_u;
    reg signed [31:0] address_issue_v;
    reg address_stage_valid;
    reg [SLOT_WIDTH-1:0] address_stage_slot;
    reg [1:0] address_stage_pixel;
    reg address_stage_last;
    reg address_stage_linear;
    reg [7:0] address_stage_frac_x;
    reg [7:0] address_stage_frac_y;
    reg [ADDR_WIDTH*TAPS_PER_PIXEL-1:0] address_stage_values;
    reg address_stage_error;
    reg address_execute_valid;
    reg [SLOT_WIDTH-1:0] address_execute_slot;
    reg [1:0] address_execute_pixel;
    reg address_execute_last;
    reg address_execute_linear;
    reg [7:0] address_execute_frac_x;
    reg [7:0] address_execute_frac_y;
    reg [ADDR_WIDTH*TAPS_PER_PIXEL-1:0] address_execute_values;
    reg address_execute_error;

    reg [3:0] backend_state;
    reg [SLOT_WIDTH-1:0] active_slot;
    reg [1:0] active_pixel;
    reg active_last;
    reg active_linear;
    reg [7:0] active_frac_x;
    reg [7:0] active_frac_y;
    reg [ADDR_WIDTH-1:0] active_addr [0:TAPS_PER_PIXEL-1];
    reg [ADDR_WIDTH-1:0] lookup_issue_addr_q;
    reg lookup_prepare_tap1_q;
    reg lookup_prepare_tap2_q;
    (* EXTRACT_ENABLE = "NO" *) reg [2:0] lookup_issue_index;
    (* EXTRACT_ENABLE = "NO" *) reg [2:0] lookup_inflight;
    (* EXTRACT_ENABLE = "NO" *) reg [2:0] lookup_received;
    reg miss_seen;
    reg [ADDR_WIDTH-1:0] miss_line_addr;
    reg [ADDR_WIDTH-1:0] miss_request_addr_q;
    reg [CACHE_INDEX_WIDTH-1:0] miss_set;
    reg [CACHE_TAG_WIDTH-1:0] miss_tag;
    reg [1:0] miss_way;
    reg [31:0] active_tap [0:TAPS_PER_PIXEL-1];
    // The published FuryGPU filter is fully pipelined. This implementation
    // uses separate horizontal and vertical arithmetic and keeps nearest on
    // its original two-edge commit path. Context ownership lasts until every
    // accepted filter token for that slot has committed.
    wire filter_input_ready;
    wire filter_h_active;
    wire filter_v_active;
    wire filter_any_active;
    wire [2:0] filter_state = filter_h_active ? FILTER_H_WAIT :
        filter_v_active ? FILTER_V_WAIT :
        filter_any_active ? FILTER_NEAREST_COMMIT : FILTER_IDLE;
    reg [3:0] filter_pending [0:CONTEXT_COUNT-1];
    reg tap_commit_valid;
    reg [TOKEN_WIDTH-1:0] tap_commit_token;
    reg [31:0] tap_commit_data;

    reg [3:0] memory_state;
    reg miss_launch_pending;
    reg memory_miss_done_q;
    reg memory_miss_abort_q;
    reg [DATA_WIDTH-1:0] memory_response_data;
    reg memory_response_command_valid;
    (* KEEP = "TRUE" *) reg memory_response_command_ready_q;
    reg [DATA_WIDTH-1:0] memory_response_command_data;
    reg [1:0] memory_response_command_resp;

    reg palette_valid;
    reg [14:0] palette_loaded_key;
    reg [ADDR_WIDTH-1:0] palette_loaded_base;
    reg [14:0] palette_target_key;
    reg [ADDR_WIDTH-1:0] palette_target_base;
    reg palette_load_command_valid;
    reg [14:0] palette_load_command_key;
    reg [ADDR_WIDTH-1:0] palette_load_command_base;
    reg [5:0] palette_line;
    reg [1:0] palette_word;
    reg [DATA_WIDTH-1:0] palette_line_data;
    wire palette_write_enable = memory_state == MEM_PALETTE_STORE;
    wire [7:0] palette_write_addr = {palette_line, palette_word};
    reg [31:0] palette_write_data;
    reg [7:0] palette_read_addr;
    wire [31:0] palette_read_data;
    reg palette_lookup_valid;
    reg [TOKEN_WIDTH-1:0] palette_lookup_token;
    reg palette_result_valid;
    reg [TOKEN_WIDTH-1:0] palette_result_token;
    reg palette_capture_valid;
    reg [TOKEN_WIDTH-1:0] palette_capture_token;
    (* KEEP = "TRUE", EXTRACT_ENABLE = "NO" *)
    reg [31:0] palette_capture_data;

    wire palette_matches_comb = !texture_indexed_q ||
        (palette_valid && palette_loaded_key == texture_palette_key_q &&
         palette_loaded_base == texture_palette_base_addr_q);
    reg palette_matches_q;
    wire palette_matches = palette_matches_q;
    wire l1_ready;

    wire request_fire = req_valid && req_ready;
    // A last-pixel fault can mark a context ready before its older filter
    // tokens finish. Other slots may still be filtering when this head retires.
    wire response_retire = backend_state == BACKEND_IDLE &&
        filter_pending[head_slot] == 4'd0 &&
        !(context_completion_valid && context_completion_slot == head_slot) &&
        context_ready[head_slot];
    assign req_ready = resetn && !flush &&
        context_count < CONTEXT_COUNT &&
        descriptor_pipeline_valid_q[3] && l1_ready && palette_matches &&
        memory_state != MEM_PALETTE_REQ &&
        memory_state != MEM_PALETTE_WAIT &&
        memory_state != MEM_PALETTE_STORE;

    function [3:0] dimension_log2;
        input [31:0] value;
        begin
            case (value[11:0])
                12'd1:    dimension_log2 = 4'd0;
                12'd2:    dimension_log2 = 4'd1;
                12'd4:    dimension_log2 = 4'd2;
                12'd8:    dimension_log2 = 4'd3;
                12'd16:   dimension_log2 = 4'd4;
                12'd32:   dimension_log2 = 4'd5;
                12'd64:   dimension_log2 = 4'd6;
                12'd128:  dimension_log2 = 4'd7;
                12'd256:  dimension_log2 = 4'd8;
                12'd512:  dimension_log2 = 4'd9;
                12'd1024: dimension_log2 = 4'd10;
                12'd2048: dimension_log2 = 4'd11;
                default:  dimension_log2 = 4'd0;
            endcase
        end
    endfunction

    function [1:0] first_valid_pixel;
        input [3:0] mask;
        begin
            if (mask[0])
                first_valid_pixel = 2'd0;
            else if (mask[1])
                first_valid_pixel = 2'd1;
            else if (mask[2])
                first_valid_pixel = 2'd2;
            else
                first_valid_pixel = 2'd3;
        end
    endfunction

    function [CONTEXT_COUNT-1:0] context_slot_mask;
        input [SLOT_WIDTH-1:0] slot;
        begin
            case (slot)
                2'd0: context_slot_mask = 4'b0001;
                2'd1: context_slot_mask = 4'b0010;
                2'd2: context_slot_mask = 4'b0100;
                default: context_slot_mask = 4'b1000;
            endcase
        end
    endfunction

    function [1:0] next_valid_pixel;
        input [3:0] mask;
        input [1:0] pixel;
        begin
            if (pixel < 2'd1 && mask[1])
                next_valid_pixel = 2'd1;
            else if (pixel < 2'd2 && mask[2])
                next_valid_pixel = 2'd2;
            else
                next_valid_pixel = 2'd3;
        end
    endfunction

    function is_last_valid_pixel;
        input [3:0] mask;
        input [1:0] pixel;
        begin
            case (pixel)
                2'd0: is_last_valid_pixel = !(mask[1] | mask[2] | mask[3]);
                2'd1: is_last_valid_pixel = !(mask[2] | mask[3]);
                2'd2: is_last_valid_pixel = !mask[3];
                default: is_last_valid_pixel = 1'b1;
            endcase
        end
    endfunction

    function [7:0] select_byte;
        input [31:0] word;
        input [1:0] byte_index;
        begin
            case (byte_index)
                2'd0: select_byte = word[7:0];
                2'd1: select_byte = word[15:8];
                2'd2: select_byte = word[23:16];
                default: select_byte = word[31:24];
            endcase
        end
    endfunction

    // A descriptor commit is an ordered control token, not continuously
    // changing sideband. Capture it only on that token so these registers are
    // functionally required pipeline boundaries; synthesis must not collapse
    // them back into the bridge's 128-bit descriptor register.
    always @(posedge clk) begin
        if (descriptor_update) begin
            texture_base_addr_q <= texture_base_addr;
            texture_indexed_q <= texture_indexed;
            texture_palette_base_addr_q <= texture_palette_base_addr;
            texture_palette_key_q <= texture_palette_key;
            texture_width_q <= texture_width;
            texture_height_q <= texture_height;
            texture_mip_level_count_q <= texture_mip_level_count;
            texture_min_filter_q <= texture_min_filter;
            texture_mag_filter_linear_q <= texture_mag_filter_linear;
            texture_wrap_s_q <= texture_wrap_s;
            texture_wrap_t_q <= texture_wrap_t;
            texture_width_log2_q <= dimension_log2(texture_width);
            texture_height_log2_q <= dimension_log2(texture_height);
            descriptor_width_low_q <= texture_width[11:0];
            descriptor_height_low_q <= texture_height[11:0];
            descriptor_width_minus_one_q <= texture_width[11:0] - 12'd1;
            descriptor_height_minus_one_q <= texture_height[11:0] - 12'd1;
        end

        if (!resetn || flush) begin
            descriptor_width_range_q <= 1'b0;
            descriptor_height_range_q <= 1'b0;
            descriptor_width_power_two_q <= 1'b0;
            descriptor_height_power_two_q <= 1'b0;
            descriptor_controls_valid_q <= 1'b0;
            descriptor_is_valid_q <= 1'b0;
            descriptor_pipeline_valid_q <= 4'd0;
        end else if (descriptor_update) begin
            descriptor_width_range_q <= !(|texture_width[31:12]) &&
                |texture_width[11:0];
            descriptor_height_range_q <= !(|texture_height[31:12]) &&
                |texture_height[11:0];
            descriptor_width_power_two_q <= 1'b0;
            descriptor_height_power_two_q <= 1'b0;
            descriptor_controls_valid_q <=
                texture_mip_level_count != 8'd0 &&
                texture_mip_level_count <= 8'd16 &&
                texture_min_filter <= 3'd5 &&
                texture_wrap_s <= 2'd1 && texture_wrap_t <= 2'd1;
            descriptor_is_valid_q <= 1'b0;
            descriptor_pipeline_valid_q <= 4'd0;
        end else begin
            descriptor_pipeline_valid_q <=
                {descriptor_pipeline_valid_q[2:0], 1'b1};
            descriptor_width_power_two_q <= descriptor_width_range_q &&
                ((descriptor_width_low_q &
                  descriptor_width_minus_one_q) == 12'd0);
            descriptor_height_power_two_q <= descriptor_height_range_q &&
                ((descriptor_height_low_q &
                  descriptor_height_minus_one_q) == 12'd0);
            descriptor_is_valid_q <= descriptor_width_power_two_q &&
                descriptor_height_power_two_q &&
                descriptor_controls_valid_q;
        end
    end

    // Palette identity is descriptor-level state. Register the wide address
    // comparison before it reaches request admission and FIFO backpressure;
    // descriptor validity already provides the required refill latency.
    always @(posedge clk) begin
        if (!resetn || flush || descriptor_update)
            palette_matches_q <= 1'b0;
        else
            palette_matches_q <= palette_matches_comb;
    end

    // Terminate the broad backend-idle and palette-identity decision at one
    // command bit. The memory FSM consumes this registered token one cycle
    // later, so backend_state no longer reaches the palette line-counter CE.
    // Palette changes are infrequent state updates; this boundary does not
    // reduce steady-state texture sampling throughput.
    always @(posedge clk) begin
        palette_load_command_base <= texture_palette_base_addr_q;
        palette_load_command_key <= texture_palette_key_q;
        if (!resetn || flush) begin
            palette_load_command_valid <= 1'b0;
        end else begin
            palette_load_command_valid <=
                memory_state == MEM_IDLE && texture_indexed_q &&
                !palette_matches_comb && context_count == 3'd0 &&
                backend_state == BACKEND_IDLE;
        end
    end
    wire lod_input_valid;
    wire [15:0] lod_scaled_u_x;
    wire [15:0] lod_scaled_v_x;
    wire [15:0] lod_scaled_u_y;
    wire [15:0] lod_scaled_v_y;

    mygpu_fury_lod_input_pipeline lod_input_pipeline (
        .clk(clk), .resetn(resetn), .flush(flush),
        .in_valid(lod_request_valid), .in_mask(lod_request_mask),
        .in_u0(lod_request_u0), .in_v0(lod_request_v0),
        .in_u1(lod_request_u1), .in_v1(lod_request_v1),
        .in_u2(lod_request_u2), .in_v2(lod_request_v2),
        .in_u3(lod_request_u3), .in_v3(lod_request_v3),
        .in_width_log2(lod_request_width_log2),
        .in_height_log2(lod_request_height_log2),
        .out_valid(lod_input_valid),
        .out_scaled_u_x(lod_scaled_u_x),
        .out_scaled_v_x(lod_scaled_v_x),
        .out_scaled_u_y(lod_scaled_u_y),
        .out_scaled_v_y(lod_scaled_v_y)
    );
    wire lod_valid0;
    wire lod_valid1;
    wire lod_valid2;
    wire lod_valid3;
    wire [31:0] lod_product0;
    wire [31:0] lod_product1;
    wire [31:0] lod_product2;
    wire [31:0] lod_product3;
    wire lod_products_valid = lod_valid0 && lod_valid1 &&
        lod_valid2 && lod_valid3;

    wire lod_math_resetn = resetn && !flush;

    // Preserve the short post-DSP delay as FFs, not an SRL hold endpoint.
    // All four LOD products retain the same data/valid pipeline length.
    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(16), .B_WIDTH(16), .SIGNED_MULTIPLY(0),
        .POST_PRODUCT_SHREG_EXTRACT("no")
    ) lod_multiply_u_x (
        .clk(clk), .resetn(lod_math_resetn), .in_valid(lod_input_valid),
        .in_a(lod_scaled_u_x), .in_b(lod_scaled_u_x),
        .out_valid(lod_valid0), .out_product(lod_product0)
    );
    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(16), .B_WIDTH(16), .SIGNED_MULTIPLY(0),
        .POST_PRODUCT_SHREG_EXTRACT("no")
    ) lod_multiply_v_x (
        .clk(clk), .resetn(lod_math_resetn), .in_valid(lod_input_valid),
        .in_a(lod_scaled_v_x), .in_b(lod_scaled_v_x),
        .out_valid(lod_valid1), .out_product(lod_product1)
    );
    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(16), .B_WIDTH(16), .SIGNED_MULTIPLY(0),
        .POST_PRODUCT_SHREG_EXTRACT("no")
    ) lod_multiply_u_y (
        .clk(clk), .resetn(lod_math_resetn), .in_valid(lod_input_valid),
        .in_a(lod_scaled_u_y), .in_b(lod_scaled_u_y),
        .out_valid(lod_valid2), .out_product(lod_product2)
    );
    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(16), .B_WIDTH(16), .SIGNED_MULTIPLY(0),
        .POST_PRODUCT_SHREG_EXTRACT("no")
    ) lod_multiply_v_y (
        .clk(clk), .resetn(lod_math_resetn), .in_valid(lod_input_valid),
        .in_a(lod_scaled_v_y), .in_b(lod_scaled_v_y),
        .out_valid(lod_valid3), .out_product(lod_product3)
    );

    wire lod_select_valid;
    wire [SLOT_WIDTH-1:0] lod_select_slot;
    wire [3:0] lod_selected_level;
    wire lod_selected_linear;
    mygpu_fury_lod_pipeline #(
        .SLOT_WIDTH(SLOT_WIDTH)
    ) lod_pipeline (
        .clk(clk), .resetn(resetn), .flush(flush),
        .in_valid(lod_products_valid && context_count != 3'd0),
        .in_slot(lod_slot),
        .in_product0(lod_product0), .in_product1(lod_product1),
        .in_product2(lod_product2), .in_product3(lod_product3),
        .in_mip_count(texture_mip_level_count_q),
        .in_min_filter(texture_min_filter_q),
        .in_mag_filter_linear(texture_mag_filter_linear_q),
        .out_valid(lod_select_valid), .out_slot(lod_select_slot),
        .out_level(lod_selected_level),
        .out_linear(lod_selected_linear)
    );

    wire mip_rom_valid;
    wire [SLOT_WIDTH-1:0] mip_rom_slot;
    wire [17:0] mip_rom_tile_offset;
    wire mip_rom_resetn = resetn && !flush;
    mygpu_fury_mip_offset_rom #(
        .SLOT_WIDTH(SLOT_WIDTH)
    ) mip_offset_rom (
        .clk(clk), .resetn(mip_rom_resetn),
        .in_valid(lod_select_valid),
        .in_slot(lod_select_slot),
        .in_width_log2(texture_width_log2_q),
        .in_height_log2(texture_height_log2_q),
        .in_level(lod_selected_level),
        .out_valid(mip_rom_valid), .out_slot(mip_rom_slot),
        .out_tile_offset(mip_rom_tile_offset)
    );

    wire address_input_ready;
    wire address_emit_last_now = is_last_valid_pixel(
        address_emit_mask_q, address_emit_pixel);
    reg [63:0] address_emit_uv;
    always @* begin
        case (address_emit_pixel)
            2'd0: address_emit_uv = context_uv0[address_emit_slot];
            2'd1: address_emit_uv = context_uv1[address_emit_slot];
            2'd2: address_emit_uv = context_uv2[address_emit_slot];
            default: address_emit_uv = context_uv3[address_emit_slot];
        endcase
    end
    wire signed [31:0] address_emit_u = address_emit_uv[63:32];
    wire signed [31:0] address_emit_v = address_emit_uv[31:0];
    wire address_issue_ready = !address_issue_valid || address_input_ready;

    wire address_valid;
    wire address_ready = !address_stage_valid;
    wire address_stage_take = address_valid && address_ready;
    wire address_stage_consume = address_stage_valid &&
        backend_state == BACKEND_IDLE && !context_ready[head_slot];
    wire [SLOT_WIDTH-1:0] address_slot;
    wire [1:0] address_pixel;
    wire address_last;
    wire address_linear;
    wire [7:0] address_frac_x;
    wire [7:0] address_frac_y;
    wire [ADDR_WIDTH*TAPS_PER_PIXEL-1:0] address_values;

    mygpu_fury_texture_address_pipeline #(
        .ADDR_WIDTH(ADDR_WIDTH), .SLOT_WIDTH(SLOT_WIDTH)
    ) address_pipeline (
        .clk(clk), .resetn(resetn), .flush(flush),
        .in_valid(address_issue_valid), .in_ready(address_input_ready),
        .in_slot(address_issue_slot), .in_pixel(address_issue_pixel),
        .in_last(address_issue_last), .in_base_addr(address_issue_base_addr),
        .in_mip_tile_offset(address_issue_mip_offset),
        .in_indexed(address_issue_indexed),
        .in_width_log2(address_issue_width_log2),
        .in_height_log2(address_issue_height_log2),
        .in_level(address_issue_level),
        .in_wrap_s(address_issue_wrap_s), .in_wrap_t(address_issue_wrap_t),
        .in_linear(address_issue_linear),
        .in_u(address_issue_u), .in_v(address_issue_v),
        .out_valid(address_valid), .out_ready(address_ready),
        .out_slot(address_slot), .out_pixel(address_pixel),
        .out_last(address_last),
        .out_linear(address_linear), .out_frac_x(address_frac_x),
        .out_frac_y(address_frac_y), .out_addr(address_values)
    );

    wire [2:0] lookup_limit = active_linear ? 3'd4 : 3'd1;
    wire lookup_slot_available = backend_state == BACKEND_LOOKUP &&
        !miss_seen && lookup_issue_index < lookup_limit;
    wire l1_lookup_valid = lookup_slot_available;
    wire l1_raw_rsp_valid;
    wire l1_raw_rsp_hit;
    wire [TOKEN_WIDTH-1:0] l1_raw_rsp_token;
    wire [ADDR_WIDTH-1:0] l1_raw_rsp_line_addr;
    wire [CACHE_INDEX_WIDTH-1:0] l1_raw_rsp_set;
    wire [CACHE_TAG_WIDTH-1:0] l1_raw_rsp_tag;
    wire [1:0] l1_raw_rsp_byte;
    wire [1:0] l1_raw_rsp_fill_way;
    reg l1_rsp_valid;
    reg l1_rsp_hit;
    wire [31:0] l1_rsp_texel_word;
    reg [TOKEN_WIDTH-1:0] l1_rsp_token;
    reg [ADDR_WIDTH-1:0] l1_rsp_line_addr;
    reg [CACHE_INDEX_WIDTH-1:0] l1_rsp_set;
    reg [CACHE_TAG_WIDTH-1:0] l1_rsp_tag;
    reg [1:0] l1_rsp_byte;
    reg [1:0] l1_rsp_fill_way;
    wire l1_reserve_valid = l1_rsp_valid && !l1_rsp_hit && !miss_seen &&
        backend_state == BACKEND_LOOKUP;
    wire debug_hit_event = l1_rsp_valid && l1_rsp_hit &&
        backend_state == BACKEND_LOOKUP;
    wire debug_miss_event = l1_rsp_valid && !l1_rsp_hit &&
        backend_state == BACKEND_LOOKUP;
    wire debug_fill_event = memory_state == MEM_MISS_COMMIT_DRAIN;
    // Keep deterministic event timing for unit-level counter tests. In the
    // no-debug raster top these pulses are unobserved and synthesis may prune
    // them together with the lifetime counters.
    reg debug_hit_event_q;
    reg debug_miss_event_q;
    reg debug_fill_event_q;
    reg debug_flush_event_q;
    reg debug_mshr_allocation_event_q;
    wire l1_fill_write_valid = memory_state == MEM_MISS_WRITE;
    wire l1_fill_commit_valid = memory_state == MEM_MISS_COMMIT;
    wire l1_fill_abort_valid = memory_state == MEM_MISS_ABORT;
    wire direct_tap_capture = l1_rsp_valid && l1_rsp_hit && !miss_seen &&
        backend_state == BACKEND_LOOKUP && !texture_indexed_q;
    wire palette_tap_capture = palette_capture_valid && !miss_seen &&
        backend_state == BACKEND_LOOKUP;
    wire tap_capture_valid = direct_tap_capture || palette_tap_capture;
    wire [TOKEN_WIDTH-1:0] tap_capture_token = direct_tap_capture ?
        l1_rsp_token : palette_capture_token;
    wire [31:0] tap_capture_data = direct_tap_capture ?
        l1_rsp_texel_word : palette_capture_data;

    mygpu_texture_l1_store #(
        .ADDR_WIDTH(ADDR_WIDTH), .DATA_WIDTH(DATA_WIDTH),
        .SET_INDEX_WIDTH(CACHE_INDEX_WIDTH), .TOKEN_WIDTH(TOKEN_WIDTH)
    ) l1_store (
        .clk(clk), .resetn(resetn), .flush(flush), .ready(l1_ready),
        .lookup_valid(l1_lookup_valid), .lookup_addr(lookup_issue_addr_q),
        .lookup_token(lookup_issue_index[1:0]),
        .lookup_rsp_valid(l1_raw_rsp_valid),
        .lookup_rsp_hit(l1_raw_rsp_hit),
        .lookup_rsp_data(), .lookup_decode_data(),
        .lookup_decode_word(l1_rsp_texel_word),
        .lookup_rsp_token(l1_raw_rsp_token),
        .lookup_rsp_line_addr(l1_raw_rsp_line_addr),
        .lookup_rsp_set(l1_raw_rsp_set), .lookup_rsp_tag(l1_raw_rsp_tag),
        .lookup_rsp_beat(), .lookup_rsp_word(),
        .lookup_rsp_byte(l1_raw_rsp_byte), .lookup_rsp_way(),
        .lookup_rsp_fill_way(l1_raw_rsp_fill_way),
        .reserve_valid(l1_reserve_valid), .reserve_set(l1_rsp_set),
        .reserve_way(l1_rsp_fill_way),
        .fill_write_valid(l1_fill_write_valid), .fill_write_set(miss_set),
        .fill_write_way(miss_way), .fill_write_beat(2'd0),
        .fill_write_data(memory_response_data),
        .fill_commit_valid(l1_fill_commit_valid),
        .fill_commit_set(miss_set), .fill_commit_way(miss_way),
        .fill_commit_tag(miss_tag), .fill_abort_valid(l1_fill_abort_valid),
        .fill_abort_set(miss_set), .fill_abort_way(miss_way)
    );

    always @(posedge clk) begin
        if (!resetn) begin
            debug_hit_event_q <= 1'b0;
            debug_miss_event_q <= 1'b0;
            debug_fill_event_q <= 1'b0;
            debug_flush_event_q <= 1'b0;
            debug_mshr_allocation_event_q <= 1'b0;
        end else begin
            debug_hit_event_q <= !flush && debug_hit_event;
            debug_miss_event_q <= !flush && debug_miss_event;
            debug_fill_event_q <= !flush && debug_fill_event;
            debug_flush_event_q <= flush;
            debug_mshr_allocation_event_q <= !flush && l1_reserve_valid;
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            debug_hits <= 32'd0;
            debug_misses <= 32'd0;
            debug_fills <= 32'd0;
            debug_flushes <= 32'd0;
            debug_mshr_allocations <= 32'd0;
            debug_mshr_coalesces <= 32'd0;
            debug_hit_under_miss_cycles <= 32'd0;
            debug_mshr_max_occupancy <= 32'd0;
        end else begin
            if (debug_hit_event_q)
                debug_hits <= debug_hits + 32'd1;
            if (debug_miss_event_q)
                debug_misses <= debug_misses + 32'd1;
            if (debug_fill_event_q)
                debug_fills <= debug_fills + 32'd1;
            if (debug_flush_event_q)
                debug_flushes <= debug_flushes + 32'd1;
            if (debug_mshr_allocation_event_q) begin
                debug_mshr_allocations <=
                    debug_mshr_allocations + 32'd1;
                debug_mshr_max_occupancy <= 32'd1;
            end
        end
    end

    mygpu_palette_ram palette_ram (
        .clk(clk), .write_enable(palette_write_enable),
        .write_addr(palette_write_addr), .write_data(palette_write_data),
        .read_addr(palette_read_addr), .read_data(palette_read_data)
    );

    always @* begin
        case (palette_word)
            2'd0: palette_write_data = palette_line_data[31:0];
            2'd1: palette_write_data = palette_line_data[63:32];
            2'd2: palette_write_data = palette_line_data[95:64];
            default: palette_write_data = palette_line_data[127:96];
        endcase
    end

    wire palette_addr_valid;
    wire signed [63:0] palette_addr_sum;
    mygpu_s64_add_pipeline palette_addr_add (
        .clk(clk),
        .resetn(resetn),
        .in_valid(memory_state == MEM_PALETTE_REQ),
        .in_a({{(64-ADDR_WIDTH){1'b0}}, palette_target_base}),
        .in_b({54'd0, palette_line, 4'd0}),
        .out_valid(palette_addr_valid),
        .out_value(palette_addr_sum)
    );
    assign mem_read_req = memory_state == MEM_MISS_REQ ||
        (memory_state == MEM_PALETTE_REQ && palette_addr_valid);
    assign mem_read_addr = memory_state == MEM_PALETTE_REQ ?
        palette_addr_sum : miss_request_addr_q;
    // Terminate the response-FIFO control path at a registered local credit.
    // Fury uses one blocking miss at a time, so a drain cycle after consuming
    // this one-entry command slot cannot reduce useful memory throughput. It
    // does keep memory_state away from the distant 130-bit bridge FIFO CEs.
    wire memory_response_command_consume =
        memory_response_command_valid &&
        (memory_state == MEM_MISS_WAIT ||
         memory_state == MEM_PALETTE_WAIT);
    wire memory_response_command_accept =
        mem_read_rvalid && memory_response_command_ready_q;
    assign mem_read_rready = memory_response_command_ready_q;

    always @(posedge clk) begin
        if (!resetn || flush) begin
            memory_response_command_valid <= 1'b0;
            memory_response_command_ready_q <= 1'b1;
        end else if (memory_response_command_accept) begin
            memory_response_command_valid <= 1'b1;
            memory_response_command_ready_q <= 1'b0;
            memory_response_command_data <= mem_read_rdata;
            memory_response_command_resp <= mem_read_rresp;
        end else if (memory_response_command_consume) begin
            memory_response_command_valid <= 1'b0;
            memory_response_command_ready_q <= 1'b1;
        end
    end

    wire backend_commit_valid =
        nearest_commit_valid || filter_v_commit_valid;
    wire [SLOT_WIDTH-1:0] backend_commit_slot =
        nearest_commit_valid ? nearest_commit_slot : filter_v_commit_slot;
    wire [1:0] backend_commit_pixel = nearest_commit_valid ?
        nearest_commit_pixel : filter_v_commit_pixel;
    wire [31:0] backend_commit_texel = nearest_commit_valid ?
        nearest_commit_texel : filter_v_commit_texel;
    wire [3:0] backend_commit_pixel_mask =
        4'b0001 << backend_commit_pixel;
    // The previous commit has not reached the context RAM yet. Forward its
    // mask so II=1 commits from the same context cannot erase an older pixel.
    wire [3:0] backend_commit_previous_mask =
        context_completion_valid &&
        context_completion_slot == backend_commit_slot ?
        context_completion_done_mask : context_done_mask[backend_commit_slot];
    wire [3:0] backend_commit_done_mask =
        backend_commit_previous_mask | backend_commit_pixel_mask;
    wire backend_commit_context_complete =
        (backend_commit_done_mask & context_mask[backend_commit_slot]) ==
        context_mask[backend_commit_slot];
    wire lookup_complete = !miss_seen && lookup_inflight == 3'd0 &&
        lookup_issue_index == lookup_limit &&
        lookup_received == lookup_limit;
    wire filter_stage_take = backend_state == BACKEND_LOOKUP &&
        lookup_complete && filter_input_ready;
    wire backend_pixel_complete = backend_commit_valid;

    mygpu_fury_bilinear_stream filter_pipeline (
        .clk(clk), .resetn(resetn), .flush(flush),
        .in_valid(filter_stage_take), .in_ready(filter_input_ready),
        .in_linear(active_linear), .in_slot(active_slot),
        .in_pixel(active_pixel), .in_frac_x(active_frac_x),
        .in_frac_y(active_frac_y),
        .in_tap0(active_tap[0]), .in_tap1(active_tap[1]),
        .in_tap2(active_tap[2]), .in_tap3(active_tap[3]),
        .nearest_valid(nearest_commit_valid),
        .nearest_slot(nearest_commit_slot),
        .nearest_pixel(nearest_commit_pixel),
        .nearest_texel(nearest_commit_texel),
        .linear_valid(filter_v_commit_valid),
        .linear_slot(filter_v_commit_slot),
        .linear_pixel(filter_v_commit_pixel),
        .linear_texel(filter_v_commit_texel),
        .horizontal_active(filter_h_active),
        .vertical_active(filter_v_active), .any_active(filter_any_active)
    );

    // Each pixel is accepted once and clears precisely at the common commit.
    // A mask avoids a global drain dependency and cannot overflow on long
    // streams. Set and clear may affect different pixels of one slot together.
    genvar pending_slot;
    generate for (pending_slot = 0; pending_slot < CONTEXT_COUNT;
                  pending_slot = pending_slot + 1) begin : filter_ownership
        wire [3:0] pending_set = filter_stage_take &&
            active_slot == pending_slot ? 4'b0001 << active_pixel : 4'd0;
        wire [3:0] pending_clear = backend_commit_valid &&
            backend_commit_slot == pending_slot ?
            4'b0001 << backend_commit_pixel : 4'd0;
        always @(posedge clk) begin
            if (!resetn || flush)
                filter_pending[pending_slot] <= 4'd0;
            else
                filter_pending[pending_slot] <=
                    (filter_pending[pending_slot] | pending_set) &
                    ~pending_clear;
        end
    end endgenerate


    wire address_scan_complete = !address_emit_active &&
        address_scan_valid && address_scan_mip_ready;
    wire address_emit_empty_complete = address_scan_complete &&
        (address_scan_error || address_scan_mask == 4'd0);
    wire address_emit_last_complete = address_emit_active &&
        address_issue_ready && address_emit_last_now;
    wire address_error_complete = backend_state == BACKEND_IDLE &&
        address_execute_valid && address_execute_error &&
        address_execute_last;
    wire miss_abort_complete = backend_state == BACKEND_WAIT_MISS &&
        memory_miss_abort_q && active_last;

    wire [CONTEXT_COUNT-1:0] context_ready_set_events =
        (context_completion_valid && context_completion_ready ?
            context_slot_mask(context_completion_slot) : 4'd0) |
        (address_emit_empty_complete ?
            context_slot_mask(address_scan_slot) : 4'd0) |
        (address_error_complete ?
            context_slot_mask(address_execute_slot) : 4'd0) |
        (miss_abort_complete ? context_slot_mask(active_slot) : 4'd0);
    wire [CONTEXT_COUNT-1:0] context_ready_clear_events =
        (request_fire ? context_slot_mask(allocate_slot) : 4'd0) |
        (response_retire ? context_slot_mask(head_slot) : 4'd0);
    wire [CONTEXT_COUNT-1:0] context_mip_set_events = mip_rom_valid ?
        context_slot_mask(mip_rom_slot) : 4'd0;
    wire [CONTEXT_COUNT-1:0] context_mip_clear_events =
        (request_fire ? context_slot_mask(allocate_slot) : 4'd0) |
        (address_emit_empty_complete ?
            context_slot_mask(address_scan_slot) : 4'd0) |
        (address_emit_last_complete ?
            context_slot_mask(address_emit_slot) : 4'd0);

    // Wide ingress payload has no reset. Capture it whenever the bridge
    // presents a token; request_count_commit_valid consumes the previous
    // cycle's registered token. This removes context-count feedback from the
    // clock-enable cone of the LOD payload while preserving back-to-back
    // admission.
    always @(posedge clk) begin
        if (req_valid) begin
            lod_request_mask <= req_mask;
            lod_request_u0 <= req_u0;
            lod_request_v0 <= req_v0;
            lod_request_u1 <= req_u1;
            lod_request_v1 <= req_v1;
            lod_request_u2 <= req_u2;
            lod_request_v2 <= req_v2;
            lod_request_u3 <= req_u3;
            lod_request_v3 <= req_v3;
            lod_request_width_log2 <= texture_width_log2_q;
            lod_request_height_log2 <= texture_height_log2_q;
        end

        if (request_fire) begin
            request_commit_slot <= allocate_slot;
            request_commit_error <= !descriptor_is_valid_q;
        end

        if (request_count_commit_valid) begin
            context_uv0[request_commit_slot] <= {
                lod_request_u0, lod_request_v0};
            context_uv1[request_commit_slot] <= {
                lod_request_u1, lod_request_v1};
            context_uv2[request_commit_slot] <= {
                lod_request_u2, lod_request_v2};
            context_uv3[request_commit_slot] <= {
                lod_request_u3, lod_request_v3};
            context_mask[request_commit_slot] <= lod_request_mask;
        end

        if (lod_select_valid) begin
            context_level[lod_select_slot] <= lod_selected_level;
            context_linear[lod_select_slot] <= lod_selected_linear;
        end

        if (mip_rom_valid)
            context_mip_offset[mip_rom_slot] <= mip_rom_tile_offset;

        // The address pipeline may advance as soon as this one-entry stage is
        // empty. A second one-bit execute token then isolates context/head
        // arbitration from the backend FSM and lookup-counter enables.
        if (address_stage_take) begin
            address_stage_slot <= address_slot;
            address_stage_pixel <= address_pixel;
            address_stage_last <= address_last;
            address_stage_linear <= address_linear;
            address_stage_frac_x <= address_frac_x;
            address_stage_frac_y <= address_frac_y;
            address_stage_values <= address_values;
            address_stage_error <= context_error[address_slot];
        end
        address_execute_slot <= address_stage_slot;
        address_execute_pixel <= address_stage_pixel;
        address_execute_last <= address_stage_last;
        address_execute_linear <= address_stage_linear;
        address_execute_frac_x <= address_stage_frac_x;
        address_execute_frac_y <= address_stage_frac_y;
        address_execute_values <= address_stage_values;
        address_execute_error <= address_stage_error;
        context_completion_slot <= backend_commit_slot;
        context_completion_done_mask <= backend_commit_done_mask;
        context_completion_ready <= backend_commit_context_complete;

        if (address_execute_valid && !address_execute_error) begin
            active_slot <= address_execute_slot;
            active_pixel <= address_execute_pixel;
            active_last <= address_execute_last;
            active_linear <= address_execute_linear;
            active_frac_x <= address_execute_frac_x;
            active_frac_y <= address_execute_frac_y;
            active_addr[0] <= address_execute_values[ADDR_WIDTH-1:0];
            active_addr[1] <=
                address_execute_values[ADDR_WIDTH*2-1:ADDR_WIDTH];
            active_addr[2] <=
                address_execute_values[ADDR_WIDTH*3-1:ADDR_WIDTH*2];
            active_addr[3] <=
                address_execute_values[ADDR_WIDTH*4-1:ADDR_WIDTH*3];
        end

        // L1 accepts a tap every clock while lookup_valid is asserted.
        // A new pixel or a miss restart seeds the same sequence: tap zero
        // now, then taps one, two and three on consecutive clocks. During
        // the miss, keep reloading the original tap zero until lookup resumes.
        // Values between valid issues are unobserved, so the address needs
        // no enable from the backend state or the binary issue counter.
        lookup_prepare_tap1_q <= address_execute_valid || miss_seen;
        lookup_prepare_tap2_q <= lookup_prepare_tap1_q;
        if (address_execute_valid)
            lookup_issue_addr_q <= address_execute_values[ADDR_WIDTH-1:0];
        else if (miss_seen)
            lookup_issue_addr_q <= active_addr[0];
        else if (lookup_prepare_tap1_q)
            lookup_issue_addr_q <= active_addr[1];
        else if (lookup_prepare_tap2_q)
            lookup_issue_addr_q <= active_addr[2];
        else
            lookup_issue_addr_q <= active_addr[3];

        if (address_issue_ready && address_emit_active) begin
            address_issue_slot <= address_emit_slot;
            address_issue_pixel <= address_emit_pixel;
            address_issue_last <= address_emit_last_now;
            address_issue_base_addr <= texture_base_addr_q;
            address_issue_mip_offset <=
                context_mip_offset[address_emit_slot];
            address_issue_indexed <= texture_indexed_q;
            address_issue_width_log2 <= texture_width_log2_q;
            address_issue_height_log2 <= texture_height_log2_q;
            address_issue_level <= context_level[address_emit_slot];
            address_issue_wrap_s <= texture_wrap_s_q;
            address_issue_wrap_t <= texture_wrap_t_q;
            address_issue_linear <= context_linear[address_emit_slot];
            address_issue_u <= address_emit_u;
            address_issue_v <= address_emit_v;
        end

        if (l1_raw_rsp_valid) begin
            l1_rsp_hit <= l1_raw_rsp_hit;
            l1_rsp_token <= l1_raw_rsp_token;
            l1_rsp_line_addr <= l1_raw_rsp_line_addr;
            l1_rsp_set <= l1_raw_rsp_set;
            l1_rsp_tag <= l1_raw_rsp_tag;
            l1_rsp_byte <= l1_raw_rsp_byte;
            l1_rsp_fill_way <= l1_raw_rsp_fill_way;
        end

        // End the inferred palette BRAM read at a dedicated local register.
        // The following cycle may select this indexed result or the direct
        // ARGB path without placing that mux on the RAMB18 output path.
        palette_capture_token <= palette_result_token;
        palette_capture_data <= palette_read_data;
        tap_commit_token <= tap_capture_token;
        tap_commit_data <= tap_capture_data;
        if (tap_commit_valid)
            active_tap[tap_commit_token] <= tap_commit_data;

        if (backend_commit_valid) begin
            case (backend_commit_pixel)
                2'd0: context_texel0[backend_commit_slot] <=
                    backend_commit_texel;
                2'd1: context_texel1[backend_commit_slot] <=
                    backend_commit_texel;
                2'd2: context_texel2[backend_commit_slot] <=
                    backend_commit_texel;
                default: context_texel3[backend_commit_slot] <=
                    backend_commit_texel;
            endcase
        end

        if (response_retire) begin
            response_stage_texel0 <=
                context_texel0[response_head_slot0];
            response_stage_texel1 <=
                context_texel1[response_head_slot1];
            response_stage_texel2 <=
                context_texel2[response_head_slot2];
            response_stage_texel3 <=
                context_texel3[response_head_slot3];
            response_stage_mask <= context_mask[head_slot];
            response_stage_error <= context_error[head_slot];
            response_stage_linear <= context_linear[head_slot];
            response_stage_level <= context_level[head_slot];
        end

        if (response_stage_valid) begin
            rsp_texel0 <= response_stage_mask[0] ?
                response_stage_texel0 : 32'd0;
            rsp_texel1 <= response_stage_mask[1] ?
                response_stage_texel1 : 32'd0;
            rsp_texel2 <= response_stage_mask[2] ?
                response_stage_texel2 : 32'd0;
            rsp_texel3 <= response_stage_mask[3] ?
                response_stage_texel3 : 32'd0;
            rsp_debug <= {1'b1, texture_indexed_q,
                          response_stage_linear, 10'd0,
                          response_stage_level, 15'd0};
        end
    end

    always @(posedge clk) begin
        if (!resetn || flush)
            rsp_error <= 1'b0;
        else if (response_stage_valid)
            rsp_error <= response_stage_error;
    end

    always @(posedge clk) begin
        if (!resetn || flush) begin
            allocate_slot <= 2'd0;
            lod_slot <= 2'd0;
            head_slot <= 2'd0;
            response_head_slot0 <= 2'd0;
            response_head_slot1 <= 2'd0;
            response_head_slot2 <= 2'd0;
            response_head_slot3 <= 2'd0;
            response_stage_valid <= 1'b0;
            address_emit_slot <= 2'd0;
            address_emit_pixel <= 2'd0;
            address_emit_active <= 1'b0;
            address_emit_mask_q <= 4'd0;
            address_scan_valid <= 1'b0;
            address_scan_slot <= 2'd0;
            address_scan_mip_ready <= 1'b0;
            address_scan_error <= 1'b0;
            address_scan_mask <= 4'd0;
            address_issue_valid <= 1'b0;
            address_stage_valid <= 1'b0;
            address_execute_valid <= 1'b0;
            lod_request_valid <= 1'b0;
            request_count_commit_valid <= 1'b0;
            context_count <= 3'd0;
            context_ready <= 4'd0;
            context_ready_set_q <= 4'd0;
            context_ready_clear_q <= 4'd0;
            context_mip_ready <= 4'd0;
            context_mip_set_q <= 4'd0;
            context_mip_clear_q <= 4'd0;
            context_completion_valid <= 1'b0;
            backend_state <= BACKEND_IDLE;
            lookup_issue_index <= 3'd0;
            lookup_inflight <= 3'd0;
            lookup_received <= 3'd0;
            miss_seen <= 1'b0;
            miss_request_addr_q <= {ADDR_WIDTH{1'b0}};
            memory_state <= MEM_IDLE;
            miss_launch_pending <= 1'b0;
            memory_miss_done_q <= 1'b0;
            memory_miss_abort_q <= 1'b0;
            palette_valid <= 1'b0;
            palette_line <= 6'd0;
            palette_word <= 2'd0;
            palette_lookup_valid <= 1'b0;
            palette_result_valid <= 1'b0;
            palette_capture_valid <= 1'b0;
            tap_commit_valid <= 1'b0;
            l1_rsp_valid <= 1'b0;
            rsp_valid <= 1'b0;
        end else begin
            memory_miss_done_q <= memory_state == MEM_MISS_DONE;
            memory_miss_abort_q <= memory_state == MEM_MISS_ABORT;
            rsp_valid <= response_stage_valid;
            response_stage_valid <= response_retire;
            lod_request_valid <= request_fire;
            request_count_commit_valid <= request_fire;
            context_completion_valid <= backend_pixel_complete;
            address_execute_valid <= address_stage_consume;
            case ({address_stage_take, address_stage_consume})
                2'b10: address_stage_valid <= 1'b1;
                2'b01: address_stage_valid <= 1'b0;
                default: begin end
            endcase
            if (address_issue_ready)
                address_issue_valid <= address_emit_active;
            palette_lookup_valid <= 1'b0;
            palette_result_valid <= palette_lookup_valid;
            palette_result_token <= palette_lookup_token;
            palette_capture_valid <= palette_result_valid;
            tap_commit_valid <= tap_capture_valid;
            l1_rsp_valid <= l1_raw_rsp_valid;

            // Register all dynamic slot events before they touch the state
            // vectors. This keeps slot decoders and backend control out of the
            // context-state clock-enable cones at the Fury TMU clock.
            context_ready_set_q <= context_ready_set_events;
            context_ready_clear_q <= context_ready_clear_events;
            context_mip_set_q <= context_mip_set_events;
            context_mip_clear_q <= context_mip_clear_events;
            context_ready <=
                (context_ready & ~context_ready_clear_q) |
                context_ready_set_q;
            context_mip_ready <=
                (context_mip_ready | context_mip_set_q) &
                ~context_mip_clear_q;

            if (request_fire) begin
                allocate_slot <= allocate_slot + 1'b1;
            end
            // Commit compact per-context control one cycle after admission.
            // This keeps descriptor/palette readiness away from the context
            // array write enables and leaves each array with one RTL writer.
            if (request_count_commit_valid) begin
                context_error[request_commit_slot] <= request_commit_error;
                context_done_mask[request_commit_slot] <= 4'd0;
            end
            if (lod_products_valid && context_count != 3'd0)
                lod_slot <= lod_slot + 1'b1;
            if (context_completion_valid) begin
                context_done_mask[context_completion_slot] <=
                    context_completion_done_mask;
            end

            // Read the compact context control into a local stage before
            // selecting the first pixel. In particular, do not combine the
            // slot-addressed context_mask LUTRAM read with first_valid_pixel
            // and all context-state event decoders in one 480 MHz cycle.
            if (!address_emit_active) begin
                if (address_scan_valid && address_scan_mip_ready) begin
                    address_scan_valid <= 1'b0;
                    if (address_scan_error || address_scan_mask == 4'd0) begin
                        address_emit_slot <= address_scan_slot + 1'b1;
                    end else begin
                        address_emit_mask_q <= address_scan_mask;
                        address_emit_pixel <= first_valid_pixel(
                            address_scan_mask);
                        address_emit_active <= 1'b1;
                    end
                end else begin
                    address_scan_valid <= 1'b1;
                    address_scan_slot <= address_emit_slot;
                    address_scan_mip_ready <=
                        context_mip_ready[address_emit_slot];
                    address_scan_error <= context_error[address_emit_slot];
                    address_scan_mask <= context_mask[address_emit_slot];
                end
            end else if (address_issue_ready) begin
                address_scan_valid <= 1'b0;
                if (address_emit_last_now) begin
                    address_emit_slot <= address_emit_slot + 1'b1;
                    address_emit_active <= 1'b0;
                end else begin
                    address_emit_pixel <= next_valid_pixel(
                        address_emit_mask_q, address_emit_pixel);
                end
            end

            if (response_retire) begin
                head_slot <= head_slot + 1'b1;
                response_head_slot0 <= response_head_slot0 + 1'b1;
                response_head_slot1 <= response_head_slot1 + 1'b1;
                response_head_slot2 <= response_head_slot2 + 1'b1;
                response_head_slot3 <= response_head_slot3 + 1'b1;
            end
            case ({request_fire, response_retire})
                2'b10: context_count <= context_count + 1'b1;
                2'b01: context_count <= context_count - 1'b1;
                default: begin end
            endcase

            if (l1_lookup_valid)
                lookup_issue_index <= lookup_issue_index + 1'b1;
            case ({l1_lookup_valid, l1_rsp_valid})
                2'b10: lookup_inflight <= lookup_inflight + 1'b1;
                2'b01: lookup_inflight <= lookup_inflight - 1'b1;
                default: begin end
            endcase

            if (l1_rsp_valid && backend_state == BACKEND_LOOKUP) begin
                if (l1_rsp_hit) begin
                    if (!miss_seen) begin
                        if (texture_indexed_q) begin
                            palette_read_addr <= select_byte(
                                l1_rsp_texel_word, l1_rsp_byte);
                            palette_lookup_valid <= 1'b1;
                            palette_lookup_token <= l1_rsp_token;
                        end
                    end
                end else begin
                    if (!miss_seen) begin
                        miss_seen <= 1'b1;
                        miss_line_addr <= l1_rsp_line_addr;
                        miss_set <= l1_rsp_set;
                        miss_tag <= l1_rsp_tag;
                        miss_way <= l1_rsp_fill_way;
                    end
                end
            end
            if (tap_commit_valid && !miss_seen &&
                backend_state == BACKEND_LOOKUP)
                lookup_received <= lookup_received + 1'b1;

            case (backend_state)
                BACKEND_IDLE: begin
                    if (address_execute_valid) begin
                        if (address_execute_error) begin
                        end else begin
                            lookup_issue_index <= 3'd0;
                            lookup_inflight <= 3'd0;
                            lookup_received <= 3'd0;
                            miss_seen <= 1'b0;
                            backend_state <= BACKEND_LOOKUP;
                        end
                    end
                end

                BACKEND_LOOKUP: begin
                    if (miss_seen && lookup_inflight == 3'd0) begin
                        // Cut the cache-to-bridge route at the request
                        // boundary. The miss address is stable here and this
                        // local copy remains valid until the later grant.
                        miss_request_addr_q <= miss_line_addr;
                        miss_launch_pending <= 1'b1;
                        backend_state <= BACKEND_WAIT_MISS;
                    end else if (filter_stage_take) begin
                        backend_state <= BACKEND_IDLE;
                    end
                end

                BACKEND_WAIT_MISS: begin
                    // Rewind alongside the tap-zero address while the fill
                    // is pending. The first replay issue is in LOOKUP.
                    lookup_issue_index <= 3'd0;
                    if (memory_miss_done_q) begin
                        lookup_inflight <= 3'd0;
                        lookup_received <= 3'd0;
                        miss_seen <= 1'b0;
                        backend_state <= BACKEND_LOOKUP;
                    end else if (memory_miss_abort_q) begin
                        context_error[active_slot] <= 1'b1;
                        backend_state <= BACKEND_IDLE;
                    end
                end

                default: backend_state <= BACKEND_IDLE;
            endcase

            case (memory_state)
                MEM_IDLE: begin
                    if (miss_launch_pending) begin
                        miss_launch_pending <= 1'b0;
                        memory_state <= MEM_MISS_REQ;
                    end else if (palette_load_command_valid) begin
                        palette_target_key <= palette_load_command_key;
                        palette_target_base <= palette_load_command_base;
                        palette_line <= 6'd0;
                        palette_word <= 2'd0;
                        memory_state <= MEM_PALETTE_REQ;
                    end
                end
                MEM_MISS_REQ: begin
                    if (mem_read_grant)
                        memory_state <= MEM_MISS_WAIT;
                end
                MEM_MISS_WAIT: begin
                    if (memory_response_command_valid) begin
                        memory_response_data <=
                            memory_response_command_data;
                        if (memory_response_command_resp != AXI_RESP_OKAY)
                            memory_state <= MEM_MISS_ABORT;
                        else
                            memory_state <= MEM_MISS_WRITE;
                    end
                end
                MEM_MISS_WRITE: memory_state <= MEM_MISS_DRAIN;
                MEM_MISS_DRAIN: memory_state <= MEM_MISS_COMMIT;
                MEM_MISS_COMMIT:
                    memory_state <= MEM_MISS_COMMIT_DRAIN;
                MEM_MISS_COMMIT_DRAIN: begin
                    memory_state <= MEM_MISS_DONE;
                end
                MEM_MISS_DONE: memory_state <= MEM_IDLE;
                MEM_MISS_ABORT: memory_state <= MEM_IDLE;
                MEM_PALETTE_REQ: begin
                    if (mem_read_req && mem_read_grant)
                        memory_state <= MEM_PALETTE_WAIT;
                end
                MEM_PALETTE_WAIT: begin
                    if (memory_response_command_valid) begin
                        if (memory_response_command_resp != AXI_RESP_OKAY) begin
                            palette_valid <= 1'b0;
                            memory_state <= MEM_IDLE;
                        end else begin
                            palette_line_data <=
                                memory_response_command_data;
                            palette_word <= 2'd0;
                            memory_state <= MEM_PALETTE_STORE;
                        end
                    end
                end
                MEM_PALETTE_STORE: begin
                    if (palette_word == 2'd3) begin
                        if (palette_line == 6'd63) begin
                            palette_valid <= 1'b1;
                            palette_loaded_key <= palette_target_key;
                            palette_loaded_base <= palette_target_base;
                            memory_state <= MEM_IDLE;
                        end else begin
                            palette_line <= palette_line + 1'b1;
                            palette_word <= 2'd0;
                            memory_state <= MEM_PALETTE_REQ;
                        end
                    end else begin
                        palette_word <= palette_word + 1'b1;
                    end
                end
                default: memory_state <= MEM_IDLE;
            endcase
        end
    end

    // The bridge keeps this hint for the generic fast path. The Fury pipeline
    // handles nearest requests through the same ordered stages as all others.
    wire unused_req_fast_nearest = req_fast_nearest;
    wire [31:0] unused_texture_stride = texture_stride_bytes;

`ifndef SYNTHESIS
    always @(posedge clk) begin
        if (resetn && !flush) begin
            if (filter_stage_take &&
                filter_pending[active_slot][active_pixel])
                $fatal(1, "Fury stream accepted duplicate pending pixel");
            if (backend_commit_valid &&
                !filter_pending[backend_commit_slot][backend_commit_pixel])
                $fatal(1, "Fury stream committed a pixel without ownership");
            if (response_retire && filter_pending[head_slot] != 4'd0)
                $fatal(1, "Fury stream retired a context with pending pixels");
        end
    end
`endif
endmodule

`timescale 1ns / 1ps

// Streaming bilinear filter. H is rounded/clamped by the existing color
// lerps before V consumes it. Three independent arithmetic units admit one
// bilinear sample per clock. Nearest preserves the old one-edge result token
// (two edges to the parent context write) and does not enter the lerps.
module mygpu_fury_bilinear_stream (
    input wire clk,
    input wire resetn,
    input wire flush,
    input wire in_valid,
    output wire in_ready,
    input wire in_linear,
    input wire [1:0] in_slot,
    input wire [1:0] in_pixel,
    input wire [7:0] in_frac_x,
    input wire [7:0] in_frac_y,
    input wire [31:0] in_tap0,
    input wire [31:0] in_tap1,
    input wire [31:0] in_tap2,
    input wire [31:0] in_tap3,
    output reg nearest_valid,
    output reg [1:0] nearest_slot,
    output reg [1:0] nearest_pixel,
    output reg [31:0] nearest_texel,
    output reg linear_valid,
    output reg [1:0] linear_slot,
    output reg [1:0] linear_pixel,
    output reg [31:0] linear_texel,
    output wire horizontal_active,
    output wire vertical_active,
    output wire any_active
);
    // mygpu_color_lerp_pipeline has seven registered stages, including its
    // input and output edges. Keep tags beside those exact arithmetic stages.
    localparam integer LERP_STAGES = 7;
    wire math_resetn = resetn && !flush;
    reg ingress_valid;
    reg ingress_linear;
    reg [1:0] ingress_slot;
    reg [1:0] ingress_pixel;
    reg [7:0] ingress_frac_x;
    reg [7:0] ingress_frac_y;
    reg [31:0] ingress_tap0;
    reg [31:0] ingress_tap1;
    reg [31:0] ingress_tap2;
    reg [31:0] ingress_tap3;
    reg [LERP_STAGES-1:0] horizontal_valid;
    reg [11:0] horizontal_tag [0:LERP_STAGES-1];
    reg [LERP_STAGES-1:0] vertical_valid;
    reg [3:0] vertical_tag [0:LERP_STAGES-1];
    wire horizontal_math_valid0;
    wire horizontal_math_valid1;
    wire [31:0] horizontal_texel0;
    wire [31:0] horizontal_texel1;
    wire vertical_math_valid;
    wire [31:0] vertical_texel;
    wire horizontal_issue = ingress_valid && ingress_linear;
    wire vertical_issue = horizontal_math_valid0 && horizontal_math_valid1;

    // A nearest accepted at edge N emits its result after edge N+1. A V
    // result due then is visible at its penultimate metadata stage before N.
    // Delaying that handoff by one edge avoids losing either result at the
    // parent's single commit port. A continuous bilinear stream never stalls.
    assign in_ready = math_resetn &&
        (in_linear || !vertical_valid[LERP_STAGES-2]);
    assign horizontal_active = |horizontal_valid || horizontal_issue;
    assign vertical_active = |vertical_valid || linear_valid;
    assign any_active = ingress_valid || horizontal_active ||
        vertical_active || nearest_valid;

    mygpu_color_lerp_pipeline horizontal0 (
        .clk(clk), .resetn(math_resetn), .in_valid(horizontal_issue),
        .in_color_a(ingress_tap0), .in_color_b(ingress_tap1),
        .in_fraction(ingress_frac_x), .out_valid(horizontal_math_valid0),
        .out_color(horizontal_texel0)
    );
    mygpu_color_lerp_pipeline horizontal1 (
        .clk(clk), .resetn(math_resetn), .in_valid(horizontal_issue),
        .in_color_a(ingress_tap2), .in_color_b(ingress_tap3),
        .in_fraction(ingress_frac_x), .out_valid(horizontal_math_valid1),
        .out_color(horizontal_texel1)
    );
    mygpu_color_lerp_pipeline vertical (
        .clk(clk), .resetn(math_resetn), .in_valid(vertical_issue),
        .in_color_a(horizontal_texel0), .in_color_b(horizontal_texel1),
        .in_fraction(horizontal_tag[LERP_STAGES-1][7:0]),
        .out_valid(vertical_math_valid), .out_color(vertical_texel)
    );

    integer stage;
    always @(posedge clk) begin
        // Payload registers need no reset. Valid cancellation owns all stages.
        if (in_valid && in_ready) begin
            ingress_linear <= in_linear;
            ingress_slot <= in_slot;
            ingress_pixel <= in_pixel;
            ingress_frac_x <= in_frac_x;
            ingress_frac_y <= in_frac_y;
            ingress_tap0 <= in_tap0;
            ingress_tap1 <= in_tap1;
            ingress_tap2 <= in_tap2;
            ingress_tap3 <= in_tap3;
        end
        if (horizontal_issue)
            horizontal_tag[0] <= {
                ingress_slot, ingress_pixel, ingress_frac_y};
        if (vertical_issue)
            vertical_tag[0] <= horizontal_tag[LERP_STAGES-1][11:8];
        for (stage = 1; stage < LERP_STAGES; stage = stage + 1) begin
            if (horizontal_valid[stage-1])
                horizontal_tag[stage] <= horizontal_tag[stage-1];
            if (vertical_valid[stage-1])
                vertical_tag[stage] <= vertical_tag[stage-1];
        end
        if (ingress_valid && !ingress_linear) begin
            nearest_slot <= ingress_slot;
            nearest_pixel <= ingress_pixel;
            nearest_texel <= ingress_tap0;
        end
        if (vertical_math_valid) begin
            linear_slot <= vertical_tag[LERP_STAGES-1][3:2];
            linear_pixel <= vertical_tag[LERP_STAGES-1][1:0];
            linear_texel <= vertical_texel;
        end
        if (!math_resetn) begin
            ingress_valid <= 1'b0;
            horizontal_valid <= {LERP_STAGES{1'b0}};
            vertical_valid <= {LERP_STAGES{1'b0}};
            nearest_valid <= 1'b0;
            linear_valid <= 1'b0;
        end else begin
            ingress_valid <= in_valid && in_ready;
            horizontal_valid <= {horizontal_valid[LERP_STAGES-2:0],
                                 horizontal_issue};
            vertical_valid <= {vertical_valid[LERP_STAGES-2:0],
                               vertical_issue};
            nearest_valid <= ingress_valid && !ingress_linear;
            linear_valid <= vertical_math_valid;
        end
    end

`ifndef SYNTHESIS
    always @(posedge clk) begin
        if (math_resetn) begin
            if (horizontal_math_valid0 !== horizontal_valid[LERP_STAGES-1] ||
                horizontal_math_valid1 !== horizontal_valid[LERP_STAGES-1] ||
                vertical_math_valid !== vertical_valid[LERP_STAGES-1])
                $fatal(1, "Fury stream arithmetic/tag latency mismatch");
            if (nearest_valid && linear_valid)
                $fatal(1, "Fury stream nearest/linear commit collision");
        end
    end
`endif
endmodule
